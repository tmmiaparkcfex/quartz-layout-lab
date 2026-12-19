import SwiftUI
import UIKit

@main struct Prism4KApp: App {
    @UIApplicationDelegateAdaptor(Orientation.self) var orientation
    @StateObject private var store = Cinema()
    var body: some Scene {
        WindowGroup {
            Theatre().environmentObject(store).preferredColorScheme(.dark)
                .tint(.white).buttonStyle(.plain).foregroundStyle(Ink.primary)
                .task { await store.start() }
                .onOpenURL { store.openDocument($0) }
        }
    }
}

@MainActor final class Orientation: NSObject, UIApplicationDelegate {
    private static var mask = UIInterfaceOrientationMask.portrait
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.mask }
    static func movie(_ enabled: Bool) {
        let next: UIInterfaceOrientationMask = enabled ? .landscape : .portrait
        mask = next
        // 同时触发 UIKit 旋转与场景几何更新：SwiftUI 的 onChange 在某些
        // 播放入口（miniPlay / 剧集续播）上可能晚于 PlayerScreen 出现。
        UIViewController.attemptRotationToDeviceOrientation()
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations:next))
        }
    }
}

struct ImportFailure: Error { let detail: String }
struct History: Codable {
    var time: Double
    var total: Double
    var date = Date()
    var season: Int?
    var episode: Int?
    var fraction: Double { min(1,time/max(total,1)) }
}
struct FocusCard {
    let movie: Movie
    let key: String
}
@MainActor final class Cinema: ObservableObject {
    @Published var tab = 0
    @Published var home = Home(hero_banners:[],shelves:[])
    @Published var loading = false
    @Published var offline = false
    @Published var library = [String:LibraryEntry]()
    @Published var connections = Vault.read([Connection].self,"sources") ?? []
    @Published var online = Set<String>()
    @Published var addingChoices: [Connection.Kind]?
    @Published var addingKind: Connection.Kind?
    @Published var adding = false
    @Published var sourceGuide = false
    @Published var showSettings = false
    @Published var binding = false
    @Published var initialDrive: Drive?
    @Published var pending: Selection?
    @Published var importNotice: String?
    @Published var importNoticeDetail: String?
    @Published var backdropMovie: Movie?
    @Published var splashDone = false
    var livePlaybackEntries = [String:LibraryEntry]()
    @Published var watched = Set(UserDefaults.standard.stringArray(forKey:"watched") ?? [])
    @Published var drives = Drives.bound
    var driveShelf: DriveShelf {
        let subscriptions = connections.filter { $0.kind == .tvbox }.map { $0.requiredDrives ?? [] }
        return DriveShelf(subscriptions:subscriptions,bound:drives)
    }
    @Published var detail: FocusCard?
    @Published var preview: FocusCard?
    @Published var expanded: Shelf?
    @Published var playing: Selection? {
        didSet { Orientation.movie(playing != nil) }
    }
    @Published var pill: String?
    @Published var working = false
    @Published var reclaimed: Int64 = 0
    @Published var occupied: Int64 = 0
    @Published var favoriteCards: [Movie] = []
    @Published var favorites = Set(UserDefaults.standard.stringArray(forKey:"favorites") ?? [])
    @Published var history = (try? JSONDecoder().decode([String:History].self,from:UserDefaults.standard.data(forKey:"history") ?? Data())) ?? [:]

    private func isSimulatorFixture(_ entry: LibraryEntry) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if case .fixture = entry.input { return true }
        #endif
        return false
    }
    private func grouped(_ entries: [LibraryEntry]) -> [Movie] {
        let groups = Dictionary(grouping:entries.map(\.movie)) { $0.seriesKey ?? $0.id }
        return groups.values.compactMap { rows -> Movie? in
            guard var first = rows.min(by:{ ($0.fileSeason ?? 0,$0.fileEpisode ?? 0,$0.id) < ($1.fileSeason ?? 0,$1.fileEpisode ?? 0,$1.id) }) else { return nil }
            if first.seriesKey != nil && first.fileEpisode != nil { first.seasons = EpisodeIndex.seasons(rows) }
            return first
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    var wall: [Movie] { grouped(library.values.filter { $0.subscription?.live != true }) }
    var realUserEntries: [LibraryEntry] {
        library.values.filter { $0.subscription?.live != true && !isSimulatorFixture($0) }
    }
    var hasRealUserSource: Bool {
        !realUserEntries.isEmpty || library.values.contains { $0.subscription?.live == true && !isSimulatorFixture($0) }
    }
    var realUserMovies: [Movie] {
        grouped(realUserEntries)
    }
    var fixtureMovies: [Movie] {
        library.values.filter { $0.subscription?.live != true && isSimulatorFixture($0) }.map(\.movie)
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    var liveChannels: [LiveChannel] {
        let entries = library.values.compactMap { entry -> LiveChannelEntry? in
            guard let sub = entry.subscription, sub.live else { return nil }
            return LiveChannelEntry(movieID:entry.movie.id,video:sub)
        }
        return LiveChannelGuide.merge(Array(entries))
    }
    var curatedHome: HomeCuratorResult {
        HomeCurator.curate(home:home,userMovies:realUserMovies,live:liveChannels,
                           fixtures:fixtureMovies,hasRealUserSource:hasRealUserSource)
    }
    var backdropPaletteMovie: Movie? {
        detail?.movie ?? preview?.movie ?? backdropMovie ?? curatedHome.heroPool.first ?? wall.first ?? BuiltInSeedCatalog.films.first
    }
    var catalogue: [Movie] {
        var seen = Set<String>()
        if hasRealUserSource {
            return realUserMovies.filter { seen.insert($0.id).inserted }
        }
        return (home.hero_banners + home.shelves.flatMap(\.items) + wall).filter { seen.insert($0.id).inserted }
    }
    func libraryEntry(for id: String) -> LibraryEntry? {
        library[id] ?? livePlaybackEntries[id]
    }
    var liveMetrics = LiveLineMetrics()
    func playLive(_ channel: LiveChannel) {
        let candidates = library.values.filter { entry in
            guard let sub = entry.subscription, sub.live else { return false }
            let canonical = LiveChannelGuide.canonicalName(sub.name)
            let key = canonical.normalizedTitle.isEmpty ? sub.name.normalizedTitle : canonical.normalizedTitle
            return key == channel.id
        }.sorted { $0.movie.id < $1.movie.id }
        var byURL = [URL:LibraryEntry]()
        let urls = candidates.compactMap { entry -> URL? in
            guard let url = entry.subscription?.url else { return nil }
            if byURL[url] == nil { byURL[url] = entry }
            return url
        }
        let matching = liveMetrics.preferred(urls).compactMap { byURL[$0] }
        guard let first = matching.first else { notice("直播频道不可用"); return }
        var movie = Movie(tmdb_id:0,media_type:"tv",title:channel.name)
        movie.localID = "live-"+channel.id
        movie.poster_url = channel.logoURL?.absoluteString
        movie.backdrop_url = channel.logoURL?.absoluteString
        movie.genres = ["直播"]
        movie.catalogSource = "live"
        let backups = matching.dropFirst().map(\.input)
        var entry = first
        entry.movie = movie
        entry.subscription = first.subscription
        entry.backups = Array(backups)
        livePlaybackEntries[movie.id] = entry
        Motion.cinemaStage.fire()
        backdropMovie = movie
        withAnimation(Motion.stage) {
            preview = nil
            detail = nil
            playing = Selection(movie:movie)
        }
    }
    private var pillTask: Task<Void,Never>?
    private var ingest = [String:Task<Void,Never>]()
    private var warming = Set<String>()
    private let pipeline = LibraryIngest()
    private let feed = HomeFeed(seed:BuiltInSeedCatalog.home)
    private var libraryRefresh = UUID()
    private var refreshID = UUID()
    private var revisions = [String:UUID]()
    var scraper: BuiltInTMDBScraper {
        let built = Vault.read(String.self,"metadata.access") ?? ""
        return BuiltInTMDBScraper(key:built)
    }
    var danmaku: BuiltInDanmakuEngine {
        // 内置全网聚合源，不再读取/保存自定义弹幕源。
        BuiltInDanmakuEngine()
    }
    var subtitles: BuiltInSubtitleEngine {
        BuiltInSubtitleEngine(language:.current,openKey:Vault.read(String.self,"opensubs") ?? "")
    }
    func isSubscription(_ m: Movie) -> Bool { libraryEntry(for:m.id)?.subscription != nil }
    func mayEnrich(_ m: Movie) -> Bool {
        guard let row = libraryEntry(for:m.id) else { return m.localID == nil }
        if case .server = row.input { return false }
        return row.subscription?.live != true && (connections.first { $0.id == row.source }?.enrich ?? true)
    }
    func preheat(_ m: Movie) {
        Task(priority:.background) { await warm(m) }
    }
    private func warm(_ m: Movie) async {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest") { return }
        #endif
        guard !Task.isCancelled, mayEnrich(m), m.tmdb_id > 0 else { return }
        let first = Selection(movie:m).initialPart
        let item = m.media_type == "tv" && first.season == nil ? Selection(movie:m,season:1,episode:Episode(episode_number:1)):first
        guard warming.insert(item.key.slot).inserted else { return }
        defer { warming.remove(item.key.slot) }
        let captions = subtitles, comments = danmaku
        async let sub = captions.warm(item)
        if UserDefaults.standard.object(forKey:"comments.enabled") as? Bool != false {
            _ = await comments.load(item.key)
        }
        _ = await sub
    }
    func switchPart(_ part: Selection) {
        guard part.movie.localID != nil else { play(part.movie,selection:part); return }
        guard let row = libraryEntry(for:part.movie.id) else { notice("片库中未找到该集"); return }
        if case .server = row.input {
            guard part.episode?.serverID != nil else { notice("请先选择剧集"); return }
            playing = part
            return
        }
        func matches(_ candidate: LibraryEntry) -> Bool {
            candidate.source == row.source && candidate.movie.seriesKey == part.movie.seriesKey &&
                candidate.movie.tmdb_id == part.movie.tmdb_id &&
            candidate.movie.fileSeason == part.season && candidate.movie.fileEpisode == part.episode?.number
        }
        // Multiple encodes can match the same episode. Keep the selected
        // file's stable ID (and input) when starting or resuming playback.
        guard let entry = matches(row) ? row : (library.values.first(where:matches) ?? livePlaybackEntries.values.first(where:matches)) else {
            notice("片库中未找到该集"); return
        }
        var movie = entry.movie
        movie.seasons = part.movie.seasons
        playing = Selection(movie:movie,season:part.season,episode:part.episode)
    }
    private let homeCache: EngineCache
    init(homeCache: EngineCache = EngineCache()) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismColdOffline") {
            self.homeCache = EngineCache(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        } else { self.homeCache = homeCache }
        #else
        self.homeCache = homeCache
        #endif
        favoriteCards = self.homeCache.load("MetadataCache/favorites.json") ?? []
        let cards = Vault.read([String:Movie].self,"favorite.cards") ?? [:]
        for (key,var card) in cards where favorites.contains(key) {
            card.localID = key
            favoriteCards.append(card)
        }
        watched.formUnion(history.keys.compactMap { $0.split(separator:":").first.map(String.init) })
        boot()
    }

    private func boot() {
        UserDefaults.standard.register(defaults:["cleanup":true,"subtitle":SubtitleLanguage.chinese.rawValue,"intro":false])
        if UserDefaults.standard.string(forKey:"subtitle") != SubtitleLanguage.current.rawValue {
            UserDefaults.standard.set(SubtitleLanguage.current.rawValue,forKey:"subtitle")
        }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest") { seedForSnapshots(); return }
        #endif
        feed.restore(HomeSnapshot(cache:homeCache),prepare:{
            ArtworkCache.shared.firstFrame($0,cache:homeCache)
        }) { value,disconnected in
            home = value
            offline = disconnected
        }
        loading = home.hero_banners.isEmpty && home.shelves.isEmpty
    }
    func start() async {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest") || ProcessInfo.processInfo.arguments.contains("-PrismColdOffline") { return }
        #endif
        for c in connections where c.kind == .tvbox {
            if let videos = SubscriptionSnapshot.read(c.id), !videos.isEmpty {
                install(c,c.subscriptionEntries(videos),restoring:true)
            }
        }
        async let usage: Void = stats()
        async let refreshed: Void = refreshLibraries()
        await refresh()
        _ = await (usage,refreshed)
    }
    func refresh() async {
        let id = UUID()
        refreshID = id
        loading = true
        defer { if refreshID == id { loading = false } }
        let source = scraper
        let completed = await feed.refresh(HomeSnapshot(cache:homeCache),collection:{ index in
            await source.collection(index)
        },discovery:{ await PublicDiscovery().hot($0) }) { value,disconnected in
            home = value
            offline = disconnected
        }
        guard completed, refreshID == id else { return }
        for m in home.hero_banners.prefix(2) { preheat(m) }
    }
    func chooseSource() {
        withAnimation(Motion.stage) {
            sourceGuide = false
            preview = nil
            detail = nil
            expanded = nil
            tab = 1
            addingChoices = nil
            addingKind = nil
            adding = true
        }
    }
    func refreshLibraries() async {
        let generation = UUID()
        libraryRefresh = generation
        for c in connections {
            guard generation == libraryRefresh, !Task.isCancelled else { return }
            do {
                let rows: [LibraryEntry]
                var updated = c
                if c.kind == .tvbox {
                    let result = try await c.subscriptionResult()
                    rows = result.1
                    if !rows.isEmpty {
                    updated.requiredDrives = DriveShelf.catalog.filter(result.0.required.contains)
                    updated.catalogs = result.0.catalogs
                }
                } else { rows = try await c.fetch() }
                guard generation == libraryRefresh, !Task.isCancelled else { return }
                if let index = connections.firstIndex(where:{ $0.id == c.id }) {
                    if updated.requiredDrives != c.requiredDrives || updated.catalogs != c.catalogs {
                        var next = connections
                        next[index] = updated
                        try Vault.store(next,"sources")
                        connections = next
                    }
                    if !rows.isEmpty || c.kind != .tvbox { install(updated,rows) }
                    else { online.remove(c.id) }
                }
            } catch PrismError.reauthorize {
                guard generation == libraryRefresh, !Task.isCancelled else { return }
                online.remove(c.id)
                drives = Drives.bound
                notice(c.label+" 授权已失效，请从片库重新绑定")
            } catch {
                guard generation == libraryRefresh, !Task.isCancelled else { return }
                online.remove(c.id)
            }
        }
    }
    func add(_ draft: Connection, refresh: Bool = false) async throws {
        var c = draft
        let previousRevision = revisions[c.id]
        let entries: [LibraryEntry]
        var summary: String?
        var compactSummary: String?
        var summaryDetail: String?
        if c.kind == .tvbox {
            let identity = BuiltInTVBoxImporter.identity(c.address)
            let existing = connections.first { $0.kind == .tvbox && BuiltInTVBoxImporter.identity($0.address) == identity }
            if let existing { c.id = existing.id; c.nickname = existing.nickname }
            if c.nickname == nil { c.nickname = SubscriptionHTTP.resolve(c.address,from:nil)?.host ?? "自定义订阅" }
            let previous = revisions[c.id]
            let (report,rows) = try await c.subscriptionResult()
            guard previous == revisions[c.id], existing == nil || connections.contains(where:{ $0.id == c.id }),
                  !connections.contains(where:{ $0.kind == .tvbox && $0.id != c.id && BuiltInTVBoxImporter.identity($0.address) == identity }) else { throw CancellationError() }
            c.catalogs = report.catalogs
            guard !rows.isEmpty else { throw ImportFailure(detail:report.message) }
            entries = rows
            summary = report.message
            compactSummary = report.compactNotice ?? report.message
            summaryDetail = report.message
            c.requiredDrives = DriveShelf.catalog.filter(report.required.contains)
        } else { entries = try await c.fetch() }
        try Task.checkCancellation()
        if let drive = c.personal {
            guard !entries.isEmpty else { throw PrismError.empty }
            guard let generation = c.accountGeneration,
                  AccountStore.device.account(drive)?.generation == generation else { throw PrismError.reauthorize }
        }
        if refresh {
            guard previousRevision == revisions[c.id], let current = connections.first(where:{ $0.id == c.id }) else { throw CancellationError() }
            c.nickname = current.nickname
        }
        let next = connections.filter { $0.id != c.id } + [c]
        try Vault.store(next,"sources")
        libraryRefresh = UUID()
        connections = next
        install(c,entries)
        importNotice = compactSummary ?? summary
        importNoticeDetail = summaryDetail ?? summary
        if !refresh { withAnimation(Motion.stage) { adding = false; tab = 1 } }
    }
    func unbind(_ drive: Drive) async throws {
        if drive == .pan115 { await Pan115Provider.logout() }
        if let account = AccountStore.device.account(drive) { remove(account.generation.uuidString) }
        try AccountStore.device.unbind(drive)
        drives = Drives.bound
        for c in connections where c.personal == drive || (drive == .pan115 && c.pan) { remove(c.id) }
    }
    func remove(_ id: String) {
        let rest = connections.filter { $0.id != id }
        do { try Vault.store(rest,"sources") } catch { return }
        libraryRefresh = UUID()
        SubscriptionSnapshot.remove(id)
        revisions.removeValue(forKey:id)
        ingest.removeValue(forKey:id)?.cancel()
        connections = rest
        importNotice = nil
        importNoticeDetail = nil
        online.remove(id)
        library = library.filter { $0.value.source != id }
        livePlaybackEntries = livePlaybackEntries.filter { $0.value.source != id }
    }
    private func install(_ c: Connection, _ entries: [LibraryEntry], restoring: Bool = false) {
        let token = UUID()
        revisions[c.id] = token
        ingest.removeValue(forKey:c.id)?.cancel()
        var seen = Set<String>()
        let rows = entries.filter { $0.source == c.id && seen.insert($0.movie.id).inserted }
        var next = library.filter { $0.value.source != c.id }
        for row in rows { next[row.movie.id] = row }
        library = next
        livePlaybackEntries = livePlaybackEntries.filter { $0.value.source != c.id }
        if restoring { return }
        if c.kind == .tvbox, !rows.isEmpty {
            do { try SubscriptionSnapshot.write(rows.compactMap(\.subscription),c.id) }
            catch { notice("片库已加载，离线缓存保存失败") }
        }
        online.insert(c.id)
        guard c.enrich != false, !c.isMediaServer else { return }
        let source = scraper, owner = c.id, pipeline = self.pipeline
        let movies = rows.filter { $0.subscription?.live != true && $0.movie.seriesKey == nil }.map(\.movie)
        ingest[owner] = Task(priority:.utility) { [weak self] in
            await pipeline.run(movies,scraper:source,publish:{ [weak self] movie in
                guard let self, !Task.isCancelled, self.revisions[owner] == token,
                      var row = self.library[movie.id], row.source == owner else { return false }
                // Keep the actual input, subscription and backups. Never send
                // private server headers when switching to public artwork.
                if movie.poster_url != row.movie.poster_url { row.artHeaders = [:] }
                row.movie = movie
                self.library[movie.id] = row
                return true
            },warm:{ [weak self] movie in
                guard let self, self.revisions[owner] == token,
                      self.library[movie.id]?.source == owner else { return }
                await self.warm(movie)
            })
            if self?.revisions[owner] == token { self?.ingest.removeValue(forKey:owner) }
        }
    }
    func favorite(_ m: Movie) {
        Motion.magneticTick.fire()
        if !favorites.insert(m.id).inserted { favorites.remove(m.id) }
        favoriteCards.removeAll { $0.id == m.id }
        if favorites.contains(m.id) {
            var card = m.forDisk
            card.seasons = nil; card.cast = nil; card.recommendations = nil; card.similar = nil
            card.localID = m.localID
            if m.localID != nil { card.poster_url = nil; card.backdrop_url = nil; card.logo_url = nil }
            favoriteCards.append(card)
        }
        let local = favoriteCards.filter { $0.localID != nil }.reduce(into:[String:Movie]()) { $0[$1.id] = $1 }
        try? Vault.store(local,"favorite.cards")
        homeCache.save(favoriteCards.filter { $0.localID == nil },"MetadataCache/favorites.json")
        UserDefaults.standard.set(Array(favorites),forKey:"favorites")
    }
    func openDriveFile(_ drive: Drive,_ generation: UUID,_ node: DriveNode) {
        guard !node.folder, VideoChoice.supports(node.name), AccountStore.device.account(drive)?.generation == generation else { notice("文件不可播放或授权已失效"); return }
        var c = Connection(kind:.local)
        c.id = generation.uuidString
        let row = c.entry(node.id,node.name,.personal(drive,generation,node.id))
        library[row.movie.id] = row
        binding = false
        play(row.movie)
    }
    func openDocument(_ url: URL) {
        guard url.isFileURL, VideoChoice.supports(url.lastPathComponent) else { notice("请选择本地视频"); return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            var c = Connection(kind:.local)
            c.id = url.path.fingerprint
            let data = try url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
            let row = c.entry(url.lastPathComponent,url.deletingPathExtension().lastPathComponent,.local(data,url.lastPathComponent))
            library[row.movie.id] = row
            splashDone = true
            play(row.movie)
        } catch { notice("无法打开所选文件") }
    }
    func rename(_ id: String,_ name: String) {
        guard let i = connections.firstIndex(where:{ $0.id == id }) else { return }
        var next = connections
        let value = String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(40))
        next[i].nickname = value.isEmpty ? nil:value
        do { try Vault.store(next,"sources"); libraryRefresh = UUID(); connections = next }
        catch { notice("保存失败") }
    }
    func serverSeries(_ id: String) -> Bool {
        guard let entry = libraryEntry(for:id), entry.movie.media_type == "tv", case .server = entry.input else { return false }
        return true
    }
    func loadSeason(_ id: String, number: Int?) async throws -> Movie {
        guard var row = libraryEntry(for:id), case .server(let series) = row.input,
              let source = connections.first(where:{ $0.id == row.source }) else { throw PrismError.empty }
        let client = try source.server(), generation = revisions[row.source]
        var seasons = row.movie.seasons ?? []
        if seasons.isEmpty { seasons = try await client.seasons(series) }
        let latest = history.filter { $0.key.hasPrefix(id+":") }.values.max { $0.date < $1.date }?.season
        guard let index = seasons.firstIndex(where:{ $0.number == (number ?? latest) }) ??
              seasons.firstIndex(where:{ $0.number > 0 }) ?? seasons.indices.first else { throw PrismError.empty }
        if seasons[index].episodes.isEmpty {
            let episodes = try await client.episodes(series,season:seasons[index])
            seasons[index].episodes = episodes
        }
        try Task.checkCancellation()
        guard revisions[row.source] == generation, connections.contains(where:{ $0.id == row.source }) else { throw CancellationError() }
        row.movie.seasons = seasons
        library[id] = row
        return row.movie
    }
    func serverPage(_ page: Int, query: String = "", source: String? = nil, view: MediaCatalog.ViewRef? = nil) async -> [Movie] {
        var results = [Movie]()
        for c in connections where c.isMediaServer && (source == nil || c.id == source) {
            let generation = revisions[c.id]
            guard let rows = try? await c.serverPage(page,view:view,search:query),
                  generation == revisions[c.id], connections.contains(where:{ $0.id == c.id }),
                  !Task.isCancelled else { continue }
            for row in rows {
                if query.isEmpty {
                    if library[row.movie.id] == nil { library[row.movie.id] = row }
                } else if library[row.movie.id] == nil { livePlaybackEntries[row.movie.id] = row }
                results.append(row.movie)
            }
        }
        return results
    }
    func catalogPage(_ page: Int, query: String, source: String? = nil) async -> [Movie] {
        var results = [LibraryEntry](), seen = Set<String>()
        for c in connections where c.kind == .tvbox && (source == nil || c.id == source) {
            let importer = BuiltInTVBoxImporter(require4K:c.require4K == true)
            let generation = revisions[c.id]
            let catalogs = c.catalogs ?? []
            for offset in stride(from:0,to:catalogs.count,by:4) {
                guard !Task.isCancelled, generation == revisions[c.id] else { return [] }
                let videos = await withTaskGroup(of:[TVBoxVideo].self) { group in
                    for endpoint in catalogs.dropFirst(offset).prefix(4) {
                        group.addTask { (try? await importer.catalog(endpoint,page:page,query:query)) ?? [] }
                    }
                    var rows = [TVBoxVideo]()
                    for await batch in group { rows += batch }
                    return rows
                }
                guard !Task.isCancelled, generation == revisions[c.id] else { return [] }
                for row in c.subscriptionEntries(videos) where seen.insert(row.movie.id).inserted {
                    if query.isEmpty { library[row.movie.id] = row } else { livePlaybackEntries[row.movie.id] = row }
                    results.append(row)
                }
            }
        }
        return grouped(results)
    }
    var continuing: [Movie] {
        var seen = Set<String>()
        return history.sorted { $0.value.date > $1.value.date }.compactMap { key,_ in
            let id = String(key.prefix(while:{ $0 != ":" }))
            guard var movie = library[id]?.movie ?? catalogue.first(where:{ $0.id == id }),
                  seen.insert(movie.seriesKey ?? id).inserted else { return nil }
            if let series = movie.seriesKey { movie.seasons = wall.first(where:{ $0.seriesKey == series })?.seasons }
            return movie
        }
    }
    func forgetHistory(_ movie: Movie) {
        var ids: Set<String> = [movie.id]
        if let series = movie.seriesKey { ids.formUnion(library.values.filter { $0.movie.seriesKey == series }.map(\.movie.id)) }
        history = history.filter { !ids.contains(String($0.key.prefix(while:{ $0 != ":" }))) }
        ViewerSettings.write(history,"history")
    }
    func resume(_ m: Movie) -> Selection? {
        let prefix = m.id + ":"
        guard let h = history.filter({ $0.key.hasPrefix(prefix) }).values.max(by: { $0.date < $1.date }) else { return nil }
        if m.media_type == "movie" { return Selection(movie:m) }
        return Selection(movie:m).parts.first { $0.season == h.season && $0.episode?.number == h.episode }
    }
    func save(_ item: Selection,at t: Double,total: Double,ended: Bool = false) {
        if (ended || t > 0) && watched.insert(item.movie.id).inserted {
            UserDefaults.standard.set(Array(watched),forKey:"watched")
        }
        if ended || (total > 0 && t >= total - 1) { history.removeValue(forKey:item.id) }
        else if t > 0 { history[item.id] = History(time:t,total:total,season:item.season,episode:item.episode?.number) }
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data,forKey:"history") }
    }
    func show(_ m: Movie,_ key: String,hold: Bool = false) {
        Motion.cinemaStage.fire()
        backdropMovie = m
        withAnimation(Motion.stage) {
            let card = FocusCard(movie:m,key:key)
            if hold { preview = card } else { preview = nil; detail = card }
        }
    }
    // All entry points use the same availability rule, including offline
    // TMDB results. A metadata ID alone is not a playable source.
    private func localMatch(_ m: Movie, selection: Selection? = nil) -> Movie? {
        guard m.tmdb_id > 0 else { return nil }
        return library.values.lazy.filter {
            $0.movie.tmdb_id == m.tmdb_id && $0.movie.media_type == m.media_type &&
            ($0.subscription?.drive == nil || self.drives.contains($0.subscription!.drive!)) &&
            (selection?.episode == nil || ($0.movie.fileSeason == selection?.season && $0.movie.fileEpisode == selection?.episode?.number))
        }.map(\.movie).min { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    func needsSource(_ m: Movie) -> Bool {
        m.localID == nil && localMatch(m) == nil
    }
    func play(_ m: Movie, selection: Selection? = nil) {
        if m.localID == nil {
            if let local = localMatch(m,selection:selection) {
                play(local,selection:selection.map { Selection(movie:local,season:$0.season,episode:$0.episode) })
            } else { withAnimation(Motion.stage) { sourceGuide = true } }
            return
        }
        if library[m.id] == nil, let result = livePlaybackEntries[m.id] { library[m.id] = result }
        guard library[m.id] != nil else { sourceGuide = true; return }
        if serverSeries(m.id) && selection == nil && (m.seasons ?? []).allSatisfy({ $0.episodes.isEmpty }) {
            if detail?.movie.id != m.id { show(m,"season-"+m.id) }
            else { notice("请稍候，正在读取剧集") }
            return
        }
        let item = selection ?? resume(m) ?? Selection(movie:m).initialPart
        if let local = library[m.id], case .share(let drive, _) = local.input,
           local.backups.allSatisfy({ backup in
               if case .share(let backupDrive, _) = backup { return backupDrive == drive }
               return false
           }), !drives.contains(drive) {
            initialDrive = drive
            pending = item
            preview = nil
            withAnimation(Motion.stage) { binding = true }
            notice("请先扫码绑定 \(drive.name)")
            return
        }
        if item.episode != nil { switchPart(item); preview = nil; return }
        if m.media_type == "tv" && item.episode == nil { notice("暂无可播剧集"); return }
        Motion.cinemaStage.fire()
        withAnimation(Motion.stage) {
            preview = nil
            playing = item
        }
    }
    func notice(_ value: String?, seconds: Double = 1.6, busy: Bool = false) {
        pillTask?.cancel()
        Motion.liquidMorph.fire()
        withAnimation(Motion.liquid) { pill = value; working = busy }
        if !busy {
            pillTask = Task {
                try? await Task.sleep(for:.seconds(seconds))
                if !Task.isCancelled { withAnimation(Motion.liquid) { pill = nil } }
            }
        }
    }
    func stats() async { (reclaimed,occupied) = await AutoCache.shared.stats }
    func cleanup() async {
        guard UserDefaults.standard.bool(forKey:"cleanup") else { return }
        let old = reclaimed
        await Drives.clean(keep:0)
        await stats()
        if reclaimed > old && occupied == 0 { notice("已清理本应用的临时缓存",seconds:1.5) }
    }
}
