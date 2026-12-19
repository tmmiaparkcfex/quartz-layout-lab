import SwiftUI
import AVFoundation
import Metal
import MediaPlayer
import AVKit

final class ScreenLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1 && newValue.height > 1 { super.drawableSize = newValue } }
    }
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue }
            else { DispatchQueue.main.async { [weak self] in self?.wantsExtendedDynamicRangeContent = newValue } }
        }
    }
}
struct FilmSurface: UIViewRepresentable {
    var ready: (ScreenLayer) -> Void
    final class Screen: UIView {
        override class var layerClass: AnyClass { ScreenLayer.self }
        var ready: ((ScreenLayer)->Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 1, bounds.height > 1, let v = layer as? ScreenLayer else { return }
            v.contentsScale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
            v.drawableSize = CGSize(width:bounds.width*v.contentsScale,height:bounds.height*v.contentsScale)
            if let ready { self.ready = nil; DispatchQueue.main.async { ready(v) } }
        }
    }
    func makeUIView(context: Context) -> Screen {
        let view = Screen()
        view.ready = ready
        return view
    }
    func updateUIView(_ uiView: Screen, context: Context) {}
}

@MainActor final class Playback: ObservableObject {
    @Published var frame = Frame()
    @Published var tuning = ViewerSettings.read(Tuning.self,"player.tuning") ?? Tuning() {
        didSet { ViewerSettings.write(tuning,"player.tuning") }
    }
    @Published var rates: [Double] = []
    @Published var paused = false
    @Published var dragging = false
    @Published var waiting = true
    @Published var fault: String?
    @Published var route = ""
    @Published var nextCancelled = false
    @Published var speed = ViewerSettings.read(Double.self,"player.speed") ?? 1.0
    @Published var skipped = false
    @Published var strip = [Int:UIImage]()
    @Published var commentsConfig = ViewerSettings.read(CommentPreferences.self,"player.comments") ?? CommentPreferences() {
        didSet { ViewerSettings.write(commentsConfig,"player.comments") }
    }
    @Published var comments = [Comment]()
    @Published var commentStatus = ""
    @Published var commentsRevision = UUID()
    @Published var seekGeneration = 0
    @Published var light = Ink.cyan
    @Published var native: AVPlayer?
    @Published var line = 0
    @Published var passcode = ""
    @Published var canPiP = false
    @Published var canRoute = false
    @Published var introSeconds = 0.0 { didSet { ViewerSettings.write(introSeconds,"intro."+series) } }
    @Published var outroSeconds = 0.0 { didSet { ViewerSettings.write(outroSeconds,"outro."+series) } }
    private var series: String { item.movie.seriesKey ?? item.movie.id }
    private var relay: HLSRelay?
    private weak var screen: ScreenLayer?
    private var commands = [(MPRemoteCommand,Any)]()
    private var pip: AVPictureInPictureController?
    private var pipObservation: NSKeyValueObservation?
    private let detector = AVRouteDetector()
    private var routeObservation: Task<Void,Never>?
    private var generation = UUID()
    @Published private var nativeLive: Bool?
    var live: Bool {
        if let nativeLive { return nativeLive }
        return item.movie.catalogSource == "live" || store.libraryEntry(for:item.movie.id)?.subscription?.live == true
    }
    var showLive: Bool { live || (frame.loaded && (!frame.duration.isFinite || frame.duration <= 0)) }
    var lineCount: Int { 1 + (store.libraryEntry(for:item.movie.id)?.backups.count ?? 0) }
    var share: Bool { store.libraryEntry(for:item.movie.id)?.subscription?.drive != nil }
    @Published private(set) var captions: [ServerSubtitle] = []
    private(set) var frameStamp = CACurrentMediaTime()
    private var commentTask: Task<Void,Never>?
    private var attachTask: Task<Void,Never>?
    private var manualSubtitle = false
    #if DEBUG && targetEnvironment(simulator)
    var simulatorPlayer: AVPlayer?
    #endif

    typealias Pick = BuiltInDanmakuEngine.Pick
    @Published private(set) var commentPicks = [Pick]()
    @Published private(set) var selectedPick: Pick?
    @Published private(set) var searchResults = [Pick]()
    @Published private(set) var searchStatus = ""
    private var commentMedia: MediaKey?
    private var searchMedia: MediaKey?
    private var searchTask: Task<Void,Never>?
    private var searchID = UUID()
    private var commentID = UUID()
    private let unavailable = "此版本未配置弹幕服务"

    func cancelSearch() {
        searchTask?.cancel()
        searchID = UUID()
        searchMedia = nil
        searchResults = []
        searchStatus = ""
    }

    func cancelComments() {
        cancelSearch()
        commentTask?.cancel()
        commentID = UUID()
    }

    func match() {
        guard active, !live else { return }
        let engine = store.danmaku
        guard engine.available else { commentStatus = unavailable; return }
        guard store.mayEnrich(item.movie) else { commentStatus = "未开启自动匹配"; return }
        let key = item.key
        cancelComments()
        let id = commentID
        commentStatus = "匹配中…"
        commentTask = Task {
            let result = await engine.prepare(key)
            guard !Task.isCancelled, active, !live, id == commentID, key == item.key else { return }
            present(result,media:key,picks:result.picks)
        }
    }

    func searchComments(_ key: MediaKey) {
        guard active, !live else { return }
        cancelSearch()
        let engine = store.danmaku
        guard engine.available else { searchStatus = unavailable; return }
        let id = searchID
        searchStatus = "搜索中…"
        searchTask = Task {
            do {
                let picks = try await engine.searchCandidates(key.title,season:key.season,episode:key.episode)
                guard !Task.isCancelled, active, !live, id == searchID else { return }
                searchMedia = key
                searchResults = picks
                searchStatus = picks.isEmpty ? "未找到匹配结果" : ""
            } catch {
                guard !Task.isCancelled, active, !live, id == searchID else { return }
                if case PrismError.busy = error { searchStatus = "请求频繁，请稍后再试" }
                else { searchStatus = "搜索失败，请稍后再试" }
            }
        }
    }

    func selectComment(_ pick: Pick,manual: Bool = false) {
        guard active, !live, let media = manual ? searchMedia : commentMedia else { return }
        let picks = manual ? BuiltInDanmakuEngine.siblings(of:pick,in:searchResults) : commentPicks
        guard picks.contains(pick) else { return }
        let engine = store.danmaku
        guard engine.available else { commentStatus = unavailable; return }
        cancelComments()
        let id = commentID
        commentStatus = "正在加载 · "+pick.platform
        commentTask = Task {
            let result = await engine.loadCandidate(pick,media:media)
            guard !Task.isCancelled, active, !live, id == commentID else { return }
            present(result,media:media,picks:picks)
        }
    }

    private func present(_ result: CommentTimeline,media: MediaKey,picks: [Pick]) {
        if !result.rows.isEmpty || comments.isEmpty {
            commentPicks = picks
            commentMedia = media
            selectedPick = result.selected
        }
        guard !result.rows.isEmpty else {
            commentStatus = result.busy ? "请求频繁，请稍后再试" : "暂无匹配弹幕"
            if !comments.isEmpty { commentStatus += " · 已保留原弹幕" }
            return
        }
        comments = result.rows
        commentsRevision = UUID()
        commentStatus = result.source
    }

    func mount(_ input: MediaInput,refresh: Bool = false) {
        guard !live, store.mayEnrich(item.movie), item.movie.tmdb_id > 0, input.file?.sequential != true else {
            if refresh { cloudStatus = "此来源未启用在线字幕匹配" }
            return
        }
        let engine = store.subtitles
        attachTask?.cancel()
        if refresh { manualSubtitle = false; cloudStatus = "正在重搜…" }
        attachTask = Task {
            let file = await engine.warm(item,input:input,force:refresh)
            guard active, !Task.isCancelled, !manualSubtitle else { return }
            guard let file else {
                if refresh { cloudStatus = "暂无匹配的外部字幕" }
                return
            }
            do {
                try await decoder.addSubtitle(file)
                cloudStatus = "已挂载 · "+file.path.pathExtension.uppercased()
            } catch { if !Task.isCancelled { cloudStatus = "无法挂载该字幕" } }
        }
    }
    func refreshSubtitles() {
        if let video { mount(video,refresh:true) }
        else { cloudStatus = "请等影片加载完成" }
    }
    @Published var cloudStatus = ""
    private let decoder = Decoder()
    private var video: MediaInput?
    private var session: Task<Void,Never>?
    private var seekGuard = 0.0
    private var refreshLink: CADisplayLink?
    private var lastFPS: Double = 0
    private final class Tick: NSObject { @objc func display(_ link: CADisplayLink) {} }
    private func adapt(_ fps: Double) {
        guard fps.isFinite, fps >= 10, fps <= 120, abs(lastFPS-fps) > 0.05 else { return }
        lastFPS = fps
        let cap = Float(UIScreen.main.maximumFramesPerSecond)
        let target = min(cap,max(24,Float(fps.rounded())))
        let preferred = min(cap,target*max(1,(cap/target).rounded(.down)))
        refreshLink?.invalidate()
        let link = CADisplayLink(target:Tick(),selector:#selector(Tick.display(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum:target,maximum:cap,preferred:preferred)
        link.add(to:.main,forMode:.common)
        refreshLink = link
    }
    private var thumbTask: Task<Void,Never>?
    private var ownedCache = [CloudFileHandle]()
    private var clock: Double { ProcessInfo.processInfo.systemUptime }
    private var active = true
    let item: Selection
    let store: Cinema
    init(_ item: Selection,_ store: Cinema) {
        self.item = item
        self.store = store
        introSeconds = ViewerSettings.read(Double.self,"intro."+series) ?? 0
        outroSeconds = ViewerSettings.read(Double.self,"outro."+series) ?? 0
        commentsConfig.enabled = UserDefaults.standard.object(forKey:"comments.enabled") as? Bool ?? true
        tuning.night = UserDefaults.standard.bool(forKey:"night")
        tuning.ambilight = UserDefaults.standard.object(forKey:"ambilight") as? Bool ?? true
        #if DEBUG && targetEnvironment(simulator)
        if let entry = store.library[item.movie.id],case .fixture(let url) = entry.input {
            simulatorPlayer = AVPlayer(url:url)
        }
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    // Hosted simulators need not expose a Metal device. Decode the sample on
    // AVFoundation there, with real presentation timestamps feeding the same HUD.
    func startSample() {
        guard let p = simulatorPlayer, session == nil else { return }
        route = "本地演示"
        let texts = ["风的声音","这一幕好美","本地演示 · 彩色弹幕","光影之间","留意远处的山","细节真好","喜欢这段配乐","又来看一次","这段光线很自然","旅途刚刚开始","原来在这里","看窗外"]
        let colors = [0xFFD166,0x64D2FF,0xFF75AB,0x76F7C0,0xDD99FF,0xFFFFFF]
        var sampleRows = [Comment]()
        for i in 0..<210 {
            let index = i % texts.count
            let mode: String = i.isMultiple(of:13) ? "top" : (i.isMultiple(of:11) ? "bottom":"scroll")
            let instant: Double = Double(i) * 0.55
            if let c = Comment(instant,mode,colors[i % colors.count],texts[index],"本地演示") { sampleRows.append(c) }
        }
        comments = sampleRows
        commentsRevision = UUID()
        commentStatus = "本地演示"
        p.seek(to:CMTime(seconds:15,preferredTimescale:600))
        p.play()
        session = Task {
            var measurements: SampleMeasurements?
            if let asset = p.currentItem?.asset { measurements = await SampleMeasurements.read(asset) }
            while active && !Task.isCancelled {
                if let asset = p.currentItem, asset.status == .readyToPlay, asset.duration.seconds.isFinite, p.currentTime().seconds.isFinite {
                    let size = asset.presentationSize
                    frameStamp = CACurrentMediaTime()
                    frame.position = p.currentTime().seconds
                    frame.duration = asset.duration.seconds
                    frame.size = "\(Int(size.width))×\(Int(size.height))"
                    if !frame.loaded, let track = asset.tracks.first(where:{ $0.assetTrack?.mediaType == .video })?.assetTrack {
                        if let fps = try? await track.load(.nominalFrameRate) { frame.fps = Double(fps) }
                        if let rate = try? await track.load(.estimatedDataRate) { frame.rate = Double(rate)/1e6 }
                    }
                    if let metrics = measurements {
                        frame.codec = metrics.video
                        frame.audio = metrics.audio
                        frame.color = metrics.color
                        frame.hw = "AVPlayer"
                        let end = min(metrics.rates.count,max(0,Int(frame.position)+1))
                        rates = Array(metrics.rates.prefix(end).suffix(60))
                        if let rate = rates.last { frame.rate = rate }
                    }
                    if let range = asset.loadedTimeRanges.first?.timeRangeValue {
                        let cached = CMTimeRangeGetEnd(range).seconds-frame.position
                        frame.cache = cached.isFinite ? max(0,cached):0
                    }
                    frame.loaded = true
                    waiting = false
                }
                try? await Task.sleep(for:.milliseconds(160))
            }
        }
    }
    #endif

    func retry(_ index: Int) {
        guard let screen, active, index >= 0, index < lineCount else { return }
        let old = session
        let token = UUID()
        generation = token
        cancelComments()
        if !live && frame.position > 0 { store.save(item,at:frame.position,total:frame.duration) }
        old?.cancel()
        fault = nil; waiting = true
        session = Task {
            await old?.value
            guard token == generation, active, !Task.isCancelled else { return }
            line = index; frame = Frame()
            await run(screen)
        }
    }
    private func enableControls() {
        let center = MPRemoteCommandCenter.shared()
        for (command,state) in [(center.playCommand,false),(center.pauseCommand,true)] {
            let target = command.addTarget { [weak self] _ in
                Task { @MainActor in self?.pause(state) }
                return .success
            }
            commands.append((command,target))
        }
        let toggle = center.togglePlayPauseCommand
        commands.append((toggle,toggle.addTarget { [weak self] _ in
            Task { @MainActor in if let self { self.pause(!self.paused) } }
            return .success
        }))
        if !live {
            for (command,seconds) in [(center.skipForwardCommand,15.0),(center.skipBackwardCommand,-15.0)] {
                command.preferredIntervals = [15]
                let target = command.addTarget { [weak self] _ in
                    Task { @MainActor in if let self { self.seek(self.frame.position+seconds) } }
                    return .success
                }
                commands.append((command,target))
            }
            let seek = center.changePlaybackPositionCommand
            commands.append((seek,seek.addTarget { [weak self] event in
                guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                let seconds = event.positionTime
                Task { @MainActor in self?.seek(seconds) }
                return .success
            }))
        }
        detector.isRouteDetectionEnabled = true
        routeObservation = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(3))
                guard let self, self.active else { return }
                self.canRoute = self.detector.multipleRoutesDetected
            }
        }
        canRoute = detector.multipleRoutesDetected
        updateNowPlaying()
    }
    private func updateNowPlaying() {
        var info: [String:Any] = [MPMediaItemPropertyTitle:item.movie.title,MPNowPlayingInfoPropertyPlaybackRate:paused ? 0:speed,
                                  MPNowPlayingInfoPropertyIsLiveStream:live]
        if !showLive && frame.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = frame.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = frame.position
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    func connectPiP(_ layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(), let controller = AVPictureInPictureController(playerLayer:layer) else { return }
        pip = controller
        pipObservation = controller.observe(\.isPictureInPicturePossible,options:[.new,.initial]) { [weak self] controller,_ in
            let ready = controller.isPictureInPicturePossible
            Task { @MainActor in self?.canPiP = ready }
        }
    }
    func startPiP() { if pip?.isPictureInPicturePossible == true { pip?.startPictureInPicture() } }
    private func checkSkips() {
        guard !showLive, !dragging, !paused, UserDefaults.standard.bool(forKey:"intro") else { return }
        if !skipped, let intro, intro.contains(frame.position), intro.upperBound < frame.duration { skipIntro() }
        if let next = item.next, !nextCancelled {
            let cutoff = outroSeconds > 0 ? frame.duration-outroSeconds : (item.episode?.creditsStart ?? .infinity)
            if cutoff > 0, frame.position >= cutoff {
                nextCancelled = true
                completed = true
                store.save(item,at:frame.position,total:frame.duration,ended:true)
                store.switchPart(next)
            }
        }
    }
    @MainActor private final class EndFlag { var reached = false }
    private func playHLS(_ address: URL,position: Double,forceRelay: Bool = false) async throws {
        let service = HLSRelay()
        relay = service
        let direct = HLSPlaybackPolicy.direct(address,live:live) && !forceRelay
        let url = try await service.open(address,direct:direct)
        try Task.checkCancellation()
        let loader = HLSAssetLoader(service:service)
        let source = AVURLAsset(url:url)
        if direct { source.resourceLoader.setDelegate(loader,queue:loader.queue) }
        defer { withExtendedLifetime(loader) {} }
        let media = AVPlayerItem(asset:source)
        media.preferredForwardBufferDuration = 4
        let player = AVPlayer(playerItem:media)
        player.automaticallyWaitsToMinimizeStalling = true
        native = player
        // Neither an asset-loader capability nor the loopback URL may be
        // advertised to a remote video receiver.
        player.allowsExternalPlayback = false
        player.rate = paused ? 0:Float(speed)
        let started = clock
        var measured = false
        var resumed = false, saved = clock, progress = clock, last = -1.0
        guard let asset = player.currentItem else { throw PrismError.empty }
        let ending = EndFlag()
        let observer = NotificationCenter.default.addObserver(forName:AVPlayerItem.didPlayToEndTimeNotification,object:asset,queue:.main) { _ in
            Task { @MainActor in ending.reached = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        while active {
            try Task.checkCancellation()
            if asset.status == .failed {
                if direct && !measured && clock-started < 3 {
                    // Some system versions require an HTTP resource for segments.
                    player.pause()
                    await service.close()
                    return try await playHLS(address,position:position,forceRelay:true)
                }
                throw PrismError.empty
            }
            if nativeLive == nil, let isLive = await service.live {
                nativeLive = isLive
                if isLive {
                    cancelComments()
                    comments = []
                    commentPicks = []
                    selectedPick = nil
                    commentsRevision = UUID()
                }
                else if commentsConfig.enabled { match() }
            }
            if ending.reached {
                guard !live else { throw PrismError.empty }
                completed = true
                store.save(item,at:frame.position,total:frame.duration,ended:true)
                if let next = item.next, !nextCancelled { store.switchPart(next) } else { store.playing = nil }
                return
            }
            let now = player.currentTime().seconds, duration = asset.duration.seconds
            if asset.status == .readyToPlay, now.isFinite {
                if live && !measured && now > 0 {
                    store.liveMetrics.record(address,seconds:clock-started)
                    measured = true
                }
                frame.loaded = true; frame.position = now
                frame.duration = duration.isFinite ? duration:0
                if let bps = asset.accessLog()?.events.last?.observedBitrate, bps.isFinite && bps > 0 {
                    frame.rate = bps/1_000_000
                }
                frameStamp = CACurrentMediaTime()
                waiting = !paused && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                if !resumed && !showLive {
                    resumed = true
                    let resume = max(position,store.history[item.id]?.time ?? 0)
                    if resume > 0 && resume < duration { seek(resume) }
                }
                if clock-saved > 5 {
                    if !showLive { store.save(item,at:now,total:frame.duration) }
                    saved = clock; updateNowPlaying()
                }
                checkSkips()
            }
            if paused || (now.isFinite && now != last) { progress = clock; last = now }
            if HLSPlaybackPolicy.stalled(clock-progress,live:live) { throw PrismError.empty }
            try await Task.sleep(for:.milliseconds(250))
        }
    }
    func attach(_ url: URL, headers: [String:String]? = nil) {
        guard !live, native == nil else { return }
        attachTask?.cancel()
        manualSubtitle = true
        attachTask = Task {
            do {
                let bytes: Data
                if let headers {
                    var req = URLRequest(url:url)
                    req.allHTTPHeaderFields = headers
                    let result = try await Transport().media(req,limit:SubtitleService.limit)
                    guard result.code == 200 else { throw PrismError.denied }
                    bytes = result.data
                } else {
                    guard url.isFileURL, url.startAccessingSecurityScopedResource() else { throw PrismError.denied }
                    defer { url.stopAccessingSecurityScopedResource() }
                    let handle = try FileHandle(forReadingFrom:url)
                    defer { try? handle.close() }
                    bytes = try handle.read(upToCount:SubtitleService.limit+1) ?? Data()
                }
                let ext = url.pathExtension.lowercased()
                try SubtitleService.validate(bytes,ext:ext)
                try Task.checkCancellation()
                let file = try SubtitleFile(bytes:bytes,ext:ext,directory:FileManager.default.temporaryDirectory)
                try await decoder.addSubtitle(file)
                store.notice("字幕已挂载")
            } catch { if !Task.isCancelled { store.notice("字幕读取失败或格式不支持") } }
        }
    }
    func start(_ layer: ScreenLayer) {
        guard active, session == nil else { return }
        screen = layer
        enableControls()
        UIApplication.shared.isIdleTimerDisabled = true
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback,mode:.moviePlayback)
        try? audio.setActive(true)
        if commentsConfig.enabled, let row = store.libraryEntry(for:item.movie.id) {
            if case .hls = row.input { /* Wait for the media playlist before looking up comments. */ }
            else { match() }
        }
        session = Task { [weak self] in await self?.run(layer) }
    }
    private func run(_ layer: ScreenLayer) async {
        guard let local = store.libraryEntry(for:item.movie.id) else { fault = "片库中未找到该影片"; return }
        var position = live ? 0 : (store.history[item.id]?.time ?? 0)
        let choices = [local.input] + local.backups
        var branches = (0..<choices.count).map { (line+$0)%choices.count }
        var switching = false
        while active && !Task.isCancelled && !branches.isEmpty {
            let reason: String
            do {
                route = local.subscription == nil ? store.connections.first(where:{ $0.id == local.source })?.label ?? "私库" : "TVBox"
                line = branches.removeFirst()
                let branch = choices[line]
                if case .hls(let address) = branch {
                    try await playHLS(address,position:position)
                    await finishSource()
                    return
                }
                let input = try await prepare(branch, local: local)
                try Task.checkCancellation()
                let lang = SubtitleLanguage.current.rawValue
                try await decoder.load(input,surface:layer,position:position,language:lang,night:tuning.night)
                video = input
                if paused { await decoder.set("pause","yes") }
                if speed != 1 { await decoder.set("speed",String(speed)) }
                await restoreTuning()
                var gate = StallGate()
                var firstFrame = false
                var mounted = false
                var sample = clock-4
                var saved = clock
                var measured = clock - 1
                let opened = clock
                while active && !Task.isCancelled {
                    let f = await decoder.poll()
                    try Task.checkCancellation()
                    if f.end == .error { throw PrismError.empty }
                    if f.end == .eof {
                        if live { throw PrismError.empty }
                        completed = true
                        store.save(item,at:position,total:f.duration,ended:true)
                        if let next = item.next, !nextCancelled { store.playing = nil; store.switchPart(next) }
                        else { store.playing = nil }
                        await finishSource()
                        return
                    }
                    guard f.loaded else {
                        if clock-opened > 15 { throw PrismError.empty }
                        try await Task.sleep(for:.milliseconds(120)); continue
                    }
                    frameStamp = CACurrentMediaTime()
                    frame = f
                    if !live && !mounted { mounted = true; mount(input) }
                    if clock-sample >= 9 && tuning.ambilight && !f.seeking && !paused {
                        sample = clock
                        if let value = await decoder.ambient() { withAnimation(.easeInOut(duration:1.4)) { light = Color(rgb:value) } }
                    }
                    adapt(f.fps)
                    if !firstFrame && !f.seeking && !f.buffering && f.position > 0 {
                        waiting = false
                        firstFrame = true
                        if switching { store.notice("已切换备用线路") }
                    }
                    if !f.seeking && clock >= seekGuard && firstFrame { position = f.position }
                    if !live && clock - saved > 5 {
                        store.save(item,at:position,total:f.duration)
                        saved = clock; updateNowPlaying()
                    }
                    if clock - measured >= 1 {
                        measured = clock
                        if let rate = f.rate { rates = Array((rates + [rate]).suffix(60)) }
                    }
                    let moving = dragging || f.seeking || clock < seekGuard
                    let phase: StallGate.Phase = paused ? .paused : (moving ? .seeking : .playing)
                    let decision = gate.sample(now:clock,position:f.position,phase:phase,hasBackup:!branches.isEmpty,live:live)
                    if case .switchAt(let t) = decision {
                        if firstFrame { position = t }
                        switching = true
                        break
                    }
                    if decision == .exhausted {
                        // Keep the last source alive. Recovery may occur; never cycle back to failed sources.
                        store.notice("缓冲中 · 暂无备用线路")
                    }
                    if !firstFrame && !paused && !dragging && clock-opened > (live ? 6:20) { throw PrismError.empty }
                    checkSkips()
                    try await Task.sleep(for:.milliseconds(200))
                }
                reason = "当前线路缓冲超时"
            } catch is CancellationError { break }
            catch PrismError.shareDead { reason = "分享已失效，暂无其他可用线路" }
            catch PrismError.reauthorize {
                store.drives = Drives.bound
                reason = "网盘授权已失效，请从片库重新绑定"
            }
            catch PrismError.quota { reason = "网盘空间不足，未发现更多可安全清理的临时项" }
            catch PrismError.unsupported { reason = "当前解码或渲染设备不可用" }
            catch { reason = "无法打开私库原片，请检查连接与文件权限" }
            await finishSource()
            guard active, !Task.isCancelled else { return }
            if branches.isEmpty { fault = live ? "直播线路暂不可用，请重试或切换线路":reason; return }
            if live {
                if case .hls(let failed) = choices[line] { store.liveMetrics.record(failed,seconds:.infinity) }
                store.notice("直播线路卡顿 · 正在切换备用线路")
            }
            switching = true
        }
        await finishSource()
    }
    private func prepare(_ branch: LibraryInput, local: LibraryEntry) async throws -> MediaInput {
        if case .server(let key) = branch {
            guard let source = store.connections.first(where:{ $0.id == local.source }),
                  item.movie.media_type != "tv" || item.episode?.serverID != nil else { throw PrismError.denied }
            let media = try await source.server().playback(item.episode?.serverID ?? key)
            try Task.checkCancellation()
            guard store.connections.contains(where:{ $0.id == local.source }) else { throw PrismError.denied }
            captions = media.subtitles
            return try await MediaInput.open(media.ticket)
        }
        if case .share(let drive, let url) = branch {
            guard Drives.bound.contains(drive) else { throw PrismError.reauthorize }
            let candidate = Candidate(source_id: item.movie.id, provider: drive,
                                      share_url: url.absoluteString, share_pwd: passcode.isEmpty ? (local.subscription?.passcode ?? "") : passcode,
                                      file_hint: local.subscription?.name ?? item.movie.title)
            let ticket = try await Drives.ticket(candidate, reportDead: { })
            if let file = ticket.ownedFile { ownedCache.append(file) }
            return try await MediaInput.open(ticket)
        }
        return try await branch.prepare()
    }

    private func restoreTuning() async {
        if tuning.night { _ = await decoder.filters(night:true) }
        if tuning.spatial { await decoder.set("audio-channels","auto") }
        if tuning.anime, let path = Bundle.main.path(forResource:"Anime4K",ofType:"glsl") { await decoder.set("glsl-shaders",path) }
        if tuning.deband { await decoder.set("deband","yes") }
        if tuning.sharp { await decoder.set("sharpen","0.7") }
        if (1...2).contains(tuning.tone) {
            await decoder.set("tone-mapping",["auto","mobius","bt.2390"][tuning.tone])
            await decoder.set("saturation",["0","12","-6"][tuning.tone])
            await decoder.set("brightness",["0","4","-8"][tuning.tone])
        }
        if (1...2).contains(tuning.fit) { await decoder.set("panscan",["0","0.42","1"][tuning.fit]) }
        if tuning.scale != 1 { await decoder.set("sub-scale",String(tuning.scale)) }
        if tuning.position != 95 { await decoder.set("sub-pos",String(Int(tuning.position))) }
        if tuning.delay != 0 { await decoder.set("sub-delay",String(tuning.delay)) }
    }
    private func finishSource() async {
        native?.pause()
        native = nil
        nativeLive = nil
        pipObservation = nil
        pip = nil; canPiP = false
        await relay?.close()
        relay = nil
        attachTask?.cancel()
        cloudStatus = ""
        thumbTask?.cancel()
        video = nil
        waiting = true
        await decoder.close()
        await thumbTask?.value
        if !ownedCache.isEmpty {
            let files = ownedCache
            ownedCache.removeAll()
            for file in files { await AutoCache.shared.release(file) }
        }
    }
    func stop() {
        generation = UUID()
        active = false
        for (command,target) in commands { command.removeTarget(target) }
        commands.removeAll()
        detector.isRouteDetectionEnabled = false
        routeObservation?.cancel()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        cancelComments()
        attachTask?.cancel()
        #if DEBUG && targetEnvironment(simulator)
        simulatorPlayer?.pause()
        #endif
        refreshLink?.invalidate()
        refreshLink = nil
        session?.cancel()
        thumbTask?.cancel()
        if !live && frame.position > 0 && frame.end == nil && !completed {
            store.save(item,at:frame.position,total:frame.duration)
        }
        if store.working { store.notice(nil) }
        UIApplication.shared.isIdleTimerDisabled = false
        Task {
            await session?.value
            await finishSource()
            if store.playing == nil { try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
            await store.cleanup()
        }
    }
    private var completed = false
    var intro: Range<Double>? {
        if introSeconds > 0 { return 0..<introSeconds }
        guard let lower = item.episode?.intro_start_sec, let upper = item.episode?.intro_end_sec, lower >= 0, upper > lower else { return nil }
        return lower..<upper
    }
    func skipIntro() { if let intro { skipped = true; seek(intro.upperBound) } }
    func seek(_ t: Double) {
        guard !showLive else { return }
        let target = min(max(t,0),frame.duration)
        frame.position = target
        seekGeneration += 1
        frameStamp = CACurrentMediaTime()
        seekGuard = clock+0.65
        #if DEBUG && targetEnvironment(simulator)
        if let p = simulatorPlayer { p.seek(to:CMTime(seconds:target,preferredTimescale:600)); return }
        #endif
        if let native { native.seek(to:CMTime(seconds:target,preferredTimescale:600)); return }
        Task { await decoder.seek(target) }
    }
    func set(_ name: String,_ value: String) {
        #if DEBUG && targetEnvironment(simulator)
        if let p = simulatorPlayer {
            if name == "pause" || name == "speed" { p.rate = paused ? 0:Float(speed) }
            return
        }
        #endif
        if let native {
            if name == "pause" || name == "speed" { native.rate = paused ? 0:Float(speed) }
            return
        }
        if name == "sid" { manualSubtitle = true; attachTask?.cancel() }
        Task { if !(await decoder.set(name,value)) && active { store.notice("当前设备或媒体不支持该设置") } }
    }
    func pause(_ value: Bool) { paused = value; set("pause",value ? "yes":"no"); updateNowPlaying() }
    func rate(_ x: Double, temporary: Bool = false) {
        speed = x
        if !temporary { ViewerSettings.write(x,"player.speed") }
        set("speed",String(x))
        updateNowPlaying()
    }
    func night(_ enabled: Bool) {
        Task { if !(await decoder.filters(night:enabled)) { store.notice("当前音轨无法应用人声滤镜") } }
    }
    func thumbnail(_ t: Double?) {
        thumbTask?.cancel()
        strip = [:]
        guard let t, let video else { return }
        thumbTask = Task {
            do {
                try await Task.sleep(for:.milliseconds(115))
                for index in [0,-1,1,-2,2] {
                try Task.checkCancellation()
                let target = min(max(0,t+Double(index)*12),max(0,frame.duration-0.2))
                guard let p = try? await Decoder().thumbnail(video,at:target) else { continue }
                try Task.checkCancellation()
                guard let data = CGDataProvider(data:p.bytes as CFData),
                      let image = CGImage(width:p.w,height:p.h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:p.stride,
                                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
                                          provider:data,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { return }
                strip[index] = UIImage(cgImage:image)
                }
            } catch { }
        }
    }
}
