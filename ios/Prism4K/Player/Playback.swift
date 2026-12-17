import SwiftUI
import AVFoundation
import Metal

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
    @Published var tuning = Tuning()
    @Published var rates: [Double] = []
    @Published var paused = false
    @Published var dragging = false
    @Published var waiting = true
    @Published var fault: String?
    @Published var route = ""
    @Published var nextCancelled = false
    @Published var speed = 1.0
    @Published var skipped = false
    @Published var strip = [Int:UIImage]()
    @Published var commentsConfig = CommentPreferences()
    @Published var comments = [Comment]()
    @Published var commentStatus = ""
    @Published var commentsRevision = UUID()
    @Published var seekGeneration = 0
    @Published var light = Ink.cyan
    private(set) var frameStamp = CACurrentMediaTime()
    private var commentTask: Task<Void,Never>?
    private var fillTask: Task<Void,Never>?
    private var timeline = CommentTimeline()
    private var nextCheck = 0.0
    private var attachTask: Task<Void,Never>?
    private var manualSubtitle = false
    #if DEBUG && targetEnvironment(simulator)
    var simulatorPlayer: AVPlayer?
    #endif

    func match(_ custom: MediaKey? = nil) {
        guard store.mayEnrich(item.movie) || custom != nil else { commentStatus = "未开启自动匹配"; return }
        let key = custom ?? item.key
        let engine = store.danmaku
        commentTask?.cancel()
        fillTask?.cancel()
        fillTask = nil
        timeline = CommentTimeline()
        commentStatus = "匹配中…"
        commentTask = Task {
            let result = await engine.prepare(key,refresh:custom != nil) { [weak self] opening in
                await self?.showComments(opening)
            }
            guard !Task.isCancelled, active else { return }
            timeline = result
            showComments(result.rows)
            nextCheck = 0
            fillGaps(at:frame.position)
        }
    }
    private func showComments(_ rows: [Comment]) {
        guard !Task.isCancelled, active else { return }
        comments = rows
        commentsRevision = UUID()
        var counts = [String:Int]()
        for c in rows { counts[c.source,default:0] += 1 }
        let names = counts.keys.sorted().map { "\($0) \(counts[$0] ?? 0)" }
        commentStatus = rows.isEmpty ? "暂无匹配弹幕" : names.joined(separator:" · ")
    }
    private func fillGaps(at t: Double) {
        guard active, !timeline.feeds.isEmpty, commentsConfig.enabled, !dragging,
              fillTask == nil, clock >= nextCheck else { return }
        nextCheck = clock+3
        let instant = max(0,t-commentsConfig.offset)
        guard timeline.feeds.contains(where:{ !$0.needed(at:instant).isEmpty }) else { return }
        let previous = timeline
        let http = store.danmaku.http
        fillTask = Task {
            let updated = await previous.fill(.nearby(instant),http:http)
            guard !Task.isCancelled, active else { return }
            fillTask = nil
            if updated.feeds.map(\.fetched) != previous.feeds.map(\.fetched) {
                timeline = updated
                showComments(updated.rows)
            } else { nextCheck = clock+15 }
        }
    }
    func mount(_ input: MediaInput,refresh: Bool = false) {
        guard store.mayEnrich(item.movie), item.movie.tmdb_id > 0, input.file?.sequential != true else {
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

    func start(_ layer: ScreenLayer) {
        guard active, session == nil else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback,mode:.moviePlayback)
        try? audio.setActive(true)
        if commentsConfig.enabled { match() }
        session = Task { [weak self] in await self?.run(layer) }
    }
    private func run(_ layer: ScreenLayer) async {
        guard let local = store.libraryEntry(for:item.movie.id) else { fault = "片库中未找到该影片"; return }
        var position = store.history[item.id]?.time ?? 0
        var branches = [local.input] + local.backups
        var switching = false
        while active && !Task.isCancelled && !branches.isEmpty {
            let reason: String
            do {
                route = local.subscription == nil ? store.connections.first(where:{ $0.id == local.source })?.label ?? "私库" : "TVBox"
                let branch = branches.removeFirst()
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
                    if !paused && !f.seeking && clock >= seekGuard { fillGaps(at:f.position) }
                    if !mounted { mounted = true; mount(input) }
                    if clock-sample >= 3 && tuning.ambilight && !f.seeking && !paused {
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
                    if clock - saved > 5 {
                        store.save(item,at:position,total:f.duration)
                        saved = clock
                    }
                    if clock - measured >= 1 {
                        measured = clock
                        if let rate = f.rate { rates = Array((rates + [rate]).suffix(60)) }
                    }
                    let moving = dragging || f.seeking || clock < seekGuard
                    let phase: StallGate.Phase = paused ? .paused : (moving ? .seeking : .playing)
                    let decision = gate.sample(now:clock,position:f.position,phase:phase,hasBackup:!branches.isEmpty)
                    if case .switchAt(let t) = decision {
                        if firstFrame { position = t }
                        switching = true
                        break
                    }
                    if decision == .exhausted {
                        // Keep the last source alive. Recovery may occur; never cycle back to failed sources.
                        store.notice("缓冲中 · 暂无备用线路")
                    }
                    if !firstFrame && !paused && !dragging && clock-opened > 20 { throw PrismError.empty }
                    if !skipped, UserDefaults.standard.bool(forKey:"intro"), let interval = intro,
                       interval.contains(f.position) { skipIntro() }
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
            if branches.isEmpty { fault = reason; return }
            switching = true
        }
        await finishSource()
    }
    private func prepare(_ branch: LibraryInput, local: LibraryEntry) async throws -> MediaInput {
        if case .share(let drive, let url) = branch {
            guard Drives.bound.contains(drive) else { throw PrismError.reauthorize }
            let candidate = Candidate(source_id: item.movie.id, provider: drive,
                                      share_url: url.absoluteString, share_pwd: "",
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
        if tuning.tone > 0 {
            await decoder.set("tone-mapping",["auto","mobius","bt.2390"][tuning.tone])
            await decoder.set("saturation",["0","12","-6"][tuning.tone])
            await decoder.set("brightness",["0","4","-8"][tuning.tone])
        }
        if tuning.fit != 0 { await decoder.set("panscan",["0","0.42","1"][tuning.fit]) }
        if tuning.scale != 1 { await decoder.set("sub-scale",String(tuning.scale)) }
        if tuning.position != 95 { await decoder.set("sub-pos",String(Int(tuning.position))) }
        if tuning.delay != 0 { await decoder.set("sub-delay",String(tuning.delay)) }
    }
    private func finishSource() async {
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
        active = false
        commentTask?.cancel()
        fillTask?.cancel()
        attachTask?.cancel()
        #if DEBUG && targetEnvironment(simulator)
        simulatorPlayer?.pause()
        #endif
        refreshLink?.invalidate()
        refreshLink = nil
        session?.cancel()
        thumbTask?.cancel()
        if frame.position > 0 && frame.end == nil && !completed {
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
        guard let lower = item.episode?.intro_start_sec, let upper = item.episode?.intro_end_sec, lower >= 0, upper > lower else { return nil }
        return lower..<upper
    }
    func skipIntro() { if let intro { skipped = true; seek(intro.upperBound) } }
    func seek(_ t: Double) {
        let target = min(max(t,0),frame.duration)
        frame.position = target
        seekGeneration += 1
        fillTask?.cancel()
        fillTask = nil
        nextCheck = 0
        fillGaps(at:target)
        frameStamp = CACurrentMediaTime()
        seekGuard = clock+0.65
        #if DEBUG && targetEnvironment(simulator)
        if let p = simulatorPlayer { p.seek(to:CMTime(seconds:target,preferredTimescale:600)); return }
        #endif
        Task { await decoder.seek(target) }
    }
    func set(_ name: String,_ value: String) {
        #if DEBUG && targetEnvironment(simulator)
        if let p = simulatorPlayer {
            if name == "pause" || name == "speed" { p.rate = paused ? 0:Float(speed) }
            return
        }
        #endif
        if name == "sid" { manualSubtitle = true; attachTask?.cancel() }
        Task { if !(await decoder.set(name,value)) && active { store.notice("当前设备或媒体不支持该设置") } }
    }
    func pause(_ value: Bool) { paused = value; set("pause",value ? "yes":"no") }
    func rate(_ x: Double) { speed = x; set("speed",String(x)) }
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
