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
        }
    }
}

@MainActor final class Orientation: NSObject, UIApplicationDelegate {
    private static var mask = UIInterfaceOrientationMask.portrait
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.mask }
    static func movie(_ enabled: Bool) {
        mask = enabled ? .landscape : .portrait
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:mask))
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
    @Published var showService = false
    @Published var binding = false
    @Published var initialDrive: Drive?
    @Published var importNotice: String?
    @Published var watched = Set(UserDefaults.standard.stringArray(forKey:"watched") ?? [])
    @Published var drives = Drives.bound
    var driveShelf: DriveShelf {
        let subscriptions = connections.filter { $0.kind == .tvbox }.map { $0.requiredDrives ?? [] }
        return DriveShelf(subscriptions:subscriptions,bound:drives)
    }
    @Published var detail: FocusCard?
    @Published var preview: FocusCard?
    @Published var expanded: Shelf?
    @Published var pending: Selection?
    @Published var playing: Selection?
    @Published var pill: String?
    @Published var working = false
    @Published var reclaimed: Int64 = 0
    @Published var occupied: Int64 = 0
    @Published var favoriteCards: [Movie] = []
    @Published var favorites = Set(UserDefaults.standard.stringArray(forKey:"favorites") ?? [])
    @Published var history = (try? JSONDecoder().decode([String:History].self,from:UserDefaults.standard.data(forKey:"history") ?? Data())) ?? [:]

    var api: PrismAPI { PrismAPI(base:UserDefaults.standard.string(forKey:"service") ?? "http://127.0.0.1:8000/api/v1") }
    var wall: [Movie] { library.values.map(\.movie).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
    var catalogue: [Movie] {
        var seen = Set<String>()
        return (home.hero_banners + home.shelves.flatMap(\.items) + wall).filter { seen.insert($0.id).inserted }
    }
    private var pillTask: Task<Void,Never>?
    private var ingest = [String:Task<Void,Never>]()
    private var warming = Set<String>()
    private let pipeline = LibraryIngest()
    private let feed = HomeFeed(seed:BuiltInSeedCatalog.home)
    private var libraryRefresh = UUID()
    private var refreshID = UUID()
    private var revisions = [String:UUID]()
    var backend: PrismAPI? {
        guard !offline, UserDefaults.standard.string(forKey:"service") != nil else { return nil }
        return api
    }
    var scraper: BuiltInTMDBScraper {
        let built = Bundle.main.object(forInfoDictionaryKey:"PrismMovieKey") as? String ?? ""
        return BuiltInTMDBScraper(key:built)
    }
    var danmaku: BuiltInDanmakuEngine {
        BuiltInDanmakuEngine(api:backend,custom:Vault.read(String.self,"danmu") ?? "")
    }
    var subtitles: BuiltInSubtitleEngine {
        BuiltInSubtitleEngine(api:backend,openKey:Vault.read(String.self,"opensubs") ?? "")
    }
    func isSubscription(_ m: Movie) -> Bool { library[m.id]?.subscription != nil }
    func mayEnrich(_ m: Movie) -> Bool {
        guard let row = library[m.id] else { return m.localID == nil }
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
        guard part.movie.localID != nil else { playing = part; return }
        guard let row = library[part.movie.id] else { notice("片库中未找到该集"); return }
        func matches(_ candidate: LibraryEntry) -> Bool {
            candidate.source == row.source && candidate.movie.tmdb_id == part.movie.tmdb_id &&
            candidate.movie.fileSeason == part.season && candidate.movie.fileEpisode == part.episode?.number
        }
        // Multiple encodes can match the same episode. Keep the selected
        // file's stable ID (and input) when starting or resuming playback.
        guard let entry = matches(row) ? row : library.values.first(where:matches) else {
            notice("片库中未找到该集"); return
        }
        playing = Selection(movie:entry.movie,season:part.season,episode:part.episode)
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
        watched.formUnion(history.keys.compactMap { $0.split(separator:":").first.map(String.init) })
        boot()
    }

    private func boot() {
        UserDefaults.standard.register(defaults:["cleanup":true,"magnet":true,"subtitle":"zh,chi,zho","intro":false])
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest") { seedForSnapshots(); return }
        #endif
        feed.restore(HomeSnapshot(cache:homeCache,service:api.base),prepare:{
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
        let service = api, source = scraper
        let completed = await feed.refresh(HomeSnapshot(cache:homeCache,service:service.base),server:{
            try? await service.home()
        },collection:{ index in
            await source.collection(index)
        },discovery:{ await PublicDiscovery().hot($0) }) { value,disconnected in
            home = value
            offline = disconnected
        }
        guard completed, refreshID == id else { return }
        for m in home.hero_banners.prefix(2) { preheat(m) }
    }
    func chooseSource(service: Bool) {
        withAnimation(Motion.stage) {
            sourceGuide = false
            preview = nil
            detail = nil
            expanded = nil
            showService = service
            tab = service ? 3:1
            addingKind = nil
            adding = !service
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
                    updated.requiredDrives = DriveShelf.catalog.filter(result.0.required.contains)
                } else { rows = try await c.fetch() }
                guard generation == libraryRefresh, !Task.isCancelled else { return }
                if let index = connections.firstIndex(where:{ $0.id == c.id }) {
                    if updated.requiredDrives != c.requiredDrives {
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
    func add(_ draft: Connection) async throws {
        var c = draft
        let entries: [LibraryEntry]
        var summary: String?
        if c.kind == .tvbox {
            let (report,rows) = try await c.subscriptionResult()
            guard !rows.isEmpty else { throw ImportFailure(detail:report.message) }
            entries = rows
            summary = report.message
            c.requiredDrives = DriveShelf.catalog.filter(report.required.contains)
        } else { entries = try await c.fetch() }
        try Task.checkCancellation()
        if let drive = c.personal {
            guard !entries.isEmpty else { throw PrismError.empty }
            guard let generation = c.accountGeneration,
                  AccountStore.device.account(drive)?.generation == generation else { throw PrismError.reauthorize }
        }
        try Vault.store(connections + [c],"sources")
        connections.append(c)
        install(c,entries)
        importNotice = summary
        if c.kind == .tvbox, c.sync == true {
            Task {
                do {
                    let total = try await BuiltInTVBoxImporter(require4K:c.require4K ?? false).sync(entries.compactMap(\.subscription),api:api)
                    notice("已同步 · 服务端共 \(total) 个订阅")
                } catch { notice("已在本机添加，未同步到影片服务") }
            }
        }
        withAnimation(Motion.stage) { adding = false; tab = 1 }
    }
    func unbind(_ drive: Drive) async throws {
        if drive == .pan115 { await Pan115Provider.logout() }
        try AccountStore.device.unbind(drive)
        drives = Drives.bound
        for c in connections where c.personal == drive || (drive == .pan115 && c.pan) { remove(c.id) }
    }
    func remove(_ id: String) {
        let rest = connections.filter { $0.id != id }
        do { try Vault.store(rest,"sources") } catch { return }
        revisions.removeValue(forKey:id)
        ingest.removeValue(forKey:id)?.cancel()
        connections = rest
        importNotice = nil
        online.remove(id)
        library = library.filter { $0.value.source != id }
    }
    private func install(_ c: Connection, _ entries: [LibraryEntry]) {
        let token = UUID()
        revisions[c.id] = token
        ingest.removeValue(forKey:c.id)?.cancel()
        var seen = Set<String>()
        let rows = entries.filter { $0.source == c.id && seen.insert($0.movie.id).inserted }
        var next = library.filter { $0.value.source != c.id }
        for row in rows { next[row.movie.id] = row }
        library = next
        online.insert(c.id)
        guard c.enrich != false else { return }
        let source = scraper, owner = c.id, pipeline = self.pipeline
        let movies = rows.filter { $0.subscription?.live != true }.map(\.movie)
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
        if favorites.contains(m.id), m.localID == nil {
            var card = m.forDisk
            card.seasons = nil; card.cast = nil; card.recommendations = nil; card.similar = nil
            favoriteCards.append(card)
        }
        homeCache.save(favoriteCards,"MetadataCache/favorites.json")
        UserDefaults.standard.set(Array(favorites),forKey:"favorites")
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
        withAnimation(Motion.stage) {
            let card = FocusCard(movie:m,key:key)
            if hold { preview = card } else { preview = nil; detail = card }
        }
    }
    // All entry points use the same availability rule, including offline
    // TMDB results. A metadata ID alone is not a playable source.
    private func localMatch(_ m: Movie) -> Movie? {
        guard m.tmdb_id > 0 else { return nil }
        return library.values.lazy.filter {
            $0.movie.tmdb_id == m.tmdb_id && $0.movie.media_type == m.media_type && $0.subscription?.drive == nil
        }.map(\.movie).min { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    func needsSource(_ m: Movie) -> Bool {
        m.localID == nil && (offline || m.referenceOnly) && localMatch(m) == nil
    }
    func play(_ m: Movie, selection: Selection? = nil) {
        if let subscription = library[m.id]?.subscription, let drive = subscription.drive {
            notice(drive.name+" · 暂无分享接收权限，可从官方应用保存后导入",seconds:3)
            return
        }
        if m.localID == nil && (offline || m.referenceOnly) {
            if let local = localMatch(m) { play(local) }
            else { withAnimation(Motion.stage) { sourceGuide = true } }
            return
        }
        if m.localID == nil && m.media_type == "tv" && m.seasons == nil {
            Task {
                guard let result = try? await api.detail(m), result.seasons != nil else { notice("暂未获取到剧集"); return }
                play(result)
            }
            return
        }
        let item = selection ?? resume(m) ?? Selection(movie:m).initialPart
        if m.localID != nil && item.episode != nil { switchPart(item); preview = nil; return }
        if m.media_type == "tv" && item.episode == nil { notice("暂无可播剧集"); return }
        Motion.cinemaStage.fire()
        withAnimation(Motion.stage) {
            preview = nil
            let magnet = UserDefaults.standard.bool(forKey:"magnet") &&
                (item.movie.has_magnet_fallback == true || item.movie.has_magnet == true || (item.movie.magnet_seeders ?? 0) >= 10)
            if m.localID == nil && drives.isEmpty && !magnet {
                pending = item
                binding = true
            } else { playing = item }
        }
    }
    func bound() {
        drives = Drives.bound
        withAnimation(Motion.stage) {
            binding = false
            if let pending { playing = pending; self.pending = nil }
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
