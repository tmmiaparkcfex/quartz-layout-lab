import SwiftUI
import UIKit

@main struct Prism4KApp: App {
    @UIApplicationDelegateAdaptor(Orientation.self) var orientation
    @StateObject private var store = Cinema()
    var body: some Scene {
        WindowGroup {
            Theatre().environmentObject(store).preferredColorScheme(.dark)
                .tint(.white).buttonStyle(.plain).foregroundStyle(Ink.primary)
                .task { await store.boot() }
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
    @Published var addingKind: Connection.Kind?
    @Published var adding = false
    @Published var binding = false
    @Published var drives = Drives.bound
    @Published var detail: FocusCard?
    @Published var preview: FocusCard?
    @Published var expanded: Shelf?
    @Published var pending: Selection?
    @Published var playing: Selection?
    @Published var pill: String?
    @Published var working = false
    @Published var reclaimed: Int64 = 0
    @Published var occupied: Int64 = 0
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
    var backend: PrismAPI? {
        guard !offline, UserDefaults.standard.string(forKey:"service") != nil else { return nil }
        return api
    }
    var scraper: BuiltInTMDBScraper {
        let personal = Vault.read(String.self,"tmdb") ?? ""
        let built = Bundle.main.object(forInfoDictionaryKey:"PrismMovieKey") as? String ?? ""
        return BuiltInTMDBScraper(key:personal.isEmpty ? built:personal)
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
        return connections.first { $0.id == row.source }?.enrich ?? true
    }
    func preheat(_ m: Movie) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest") { return }
        #endif
        guard mayEnrich(m), m.tmdb_id > 0 else { return }
        let first = Selection(movie:m).initialPart
        let item = m.media_type == "tv" && first.season == nil ? Selection(movie:m,season:1,episode:Episode(episode_number:1)):first
        guard warming.insert(item.key.slot).inserted else { return }
        let captions = subtitles, comments = danmaku
        Task(priority:.background) {
            defer { warming.remove(item.key.slot) }
            async let sub = captions.warm(item)
            async let dm = comments.load(item.key)
            _ = await (sub,dm)
        }
    }
    func switchPart(_ part: Selection) {
        guard part.movie.localID != nil else { playing = part; return }
        guard let row = library[part.movie.id], let entry = library.values.first(where: {
            $0.source == row.source && $0.movie.tmdb_id == part.movie.tmdb_id &&
            $0.movie.fileSeason == part.season && $0.movie.fileEpisode == part.episode?.number
        }) else { notice("片库中未找到该集"); return }
        playing = Selection(movie:entry.movie,season:part.season,episode:part.episode)
    }
    private var generation = UUID()

    func boot() async {
        UserDefaults.standard.register(defaults:["cleanup":true,"magnet":true,"subtitle":"zh,chi,zho","intro":false])
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest") { seedForSnapshots(); return }
        #endif
        await stats()
        async let refreshed: Void = refreshLibraries()
        await refresh()
        await refreshed
    }
    func refresh() async {
        let id = UUID()
        generation = id
        loading = true
        let page = try? await api.home()
        guard generation == id else { return }
        offline = page == nil
        var shelves = (page?.shelves ?? []).enumerated().map { i,shelf in
            Shelf(id:shelf.id,title:Self.shelfName(shelf.title,index:i),items:shelf.items)
        }
        home = Home(hero_banners:page?.hero_banners ?? [],shelves:shelves)
        let source = scraper
        await withTaskGroup(of:Shelf?.self) { group in
            for i in BuiltInTMDBScraper.collections.indices where !shelves.contains(where:{ $0.title == BuiltInTMDBScraper.collections[i].0 }) {
                group.addTask { await source.collection(i) }
            }
            for await result in group {
                if let result { shelves.append(result) }
            }
        }
        guard generation == id else { return }
        let order = BuiltInTMDBScraper.collections.map { $0.0 }
        shelves.sort { (order.firstIndex(of:$0.title) ?? 99) < (order.firstIndex(of:$1.title) ?? 99) }
        home.shelves = shelves
        loading = false
        if home.hero_banners.isEmpty { home.hero_banners = Array(shelves.flatMap(\.items).prefix(8)) }
        for m in home.hero_banners.prefix(2) { preheat(m) }
    }
    static func shelfName(_ title: String,index: Int) -> String {
        let names = ["正在热映","高分精选","热门剧集","动画","纪录片"]
        for (i,pattern) in ["院线|新片|热映","高分|杜比","剧集|电视剧","动画|动漫","纪录"].enumerated() {
            if title.capture(pattern) != nil { return names[i] }
        }
        return names.indices.contains(index) ? names[index]:"更多影片"
    }
    func refreshLibraries() async {
        for c in connections {
            do {
                let rows = try await c.fetch()
                if connections.contains(where:{ $0.id == c.id }) { install(c,rows) }
            } catch PrismError.reauthorize {
                online.remove(c.id)
                drives = Drives.bound
                notice("115 授权已失效，请在「我的」重新扫码")
            } catch { online.remove(c.id) }
        }
    }
    func add(_ c: Connection) async throws {
        let entries = try await c.fetch()
        try Task.checkCancellation()
        try Vault.store(connections + [c],"sources")
        connections.append(c)
        install(c,entries)
        if c.kind == .tvbox, c.sync == true {
            Task {
                do {
                    let total = try await BuiltInTVBoxImporter(require4K:c.require4K ?? true).sync(entries.compactMap(\.subscription),api:api)
                    notice("已同步 · 服务端共 \(total) 个订阅")
                } catch { notice("已在本机添加，未同步到影片服务") }
            }
        }
        withAnimation(Motion.stage) { adding = false; tab = 1 }
    }
    func remove(_ id: String) {
        let rest = connections.filter { $0.id != id }
        do { try Vault.store(rest,"sources") } catch { return }
        ingest.removeValue(forKey:id)?.cancel()
        connections = rest
        online.remove(id)
        library = library.filter { $0.value.source != id }
    }
    private func install(_ c: Connection, _ entries: [LibraryEntry]) {
        library = library.filter { $0.value.source != c.id }
        library.merge(entries.map { ($0.movie.id,$0) }, uniquingKeysWith:{ _,new in new })
        online.insert(c.id)
        ingest[c.id]?.cancel()
        guard c.enrich != false else { return }
        let source = scraper
        ingest[c.id] = Task(priority:.utility) {
            for var row in entries {
                if Task.isCancelled { return }
                let media = ReleaseName(row.movie.title).media
                guard var m = try? await source.scrape(media), !Task.isCancelled, library[row.movie.id]?.source == c.id else { continue }
                m.localID = row.movie.id
                if m.media_type == "tv" {
                    m.fileSeason = media.season ?? 1
                    m.fileEpisode = media.episode ?? 1
                    if Selection(movie:m).parts.allSatisfy({ $0.season != m.fileSeason || $0.episode?.number != m.fileEpisode }) {
                        m.seasons = [Season(season_number:m.fileSeason,episodes:[Episode(episode_number:m.fileEpisode)])]
                    }
                }
                row.movie = m
                // No original Emby/Plex headers on TMDB artwork.
                row.artHeaders = [:]
                library[m.id] = row
                while warming.count >= 3 {
                    if Task.isCancelled { return }
                    try? await Task.sleep(for:.milliseconds(280))
                }
                preheat(m)
            }
        }
    }
    func favorite(_ m: Movie) {
        Motion.magneticTick.fire()
        if !favorites.insert(m.id).inserted { favorites.remove(m.id) }
        UserDefaults.standard.set(Array(favorites),forKey:"favorites")
    }
    func resume(_ m: Movie) -> Selection? {
        let prefix = m.id + ":"
        guard let h = history.filter({ $0.key.hasPrefix(prefix) }).values.max(by: { $0.date < $1.date }) else { return nil }
        if m.media_type == "movie" { return Selection(movie:m) }
        return Selection(movie:m).parts.first { $0.season == h.season && $0.episode?.number == h.episode }
    }
    func save(_ item: Selection,at t: Double,total: Double,ended: Bool = false) {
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
    func play(_ m: Movie, selection: Selection? = nil) {
        if let subscription = library[m.id]?.subscription, let drive = subscription.drive {
            notice(drive.name+" · 暂无分享接收权限，可从官方应用保存后导入",seconds:3)
            return
        }
        if m.localID == nil && offline {
            if let local = wall.first(where:{ $0.tmdb_id == m.tmdb_id && $0.media_type == m.media_type }) { play(local) }
            else { notice("仅有影片资料，请添加可播放的来源"); tab = 1; detail = nil; adding = true }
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
