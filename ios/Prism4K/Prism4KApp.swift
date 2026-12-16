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
    @Published var search = false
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
    @Published var sunk = false
    var api: PrismAPI { PrismAPI(base:UserDefaults.standard.string(forKey:"service") ?? "http://127.0.0.1:8000/api/v1") }
    var wall: [Movie] { library.values.map(\.movie).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
    var catalogue: [Movie] {
        var seen = Set<String>()
        return (home.hero_banners + home.shelves.flatMap(\.items) + wall).filter { seen.insert($0.id).inserted }
    }
    private var pillTask: Task<Void,Never>?
    private var lift: Task<Void,Never>?
    private var generation = UUID()

    func boot() async {
        UserDefaults.standard.register(defaults:["cleanup":true,"magnet":true,"subtitle":"zh,chi,zho","intro":false])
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
        loading = false
        offline = page == nil
        home = page ?? Home(hero_banners:[],shelves:[])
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
        withAnimation(Motion.stage) { adding = false; tab = 1 }
    }
    func remove(_ id: String) {
        let rest = connections.filter { $0.id != id }
        do { try Vault.store(rest,"sources") } catch { return }
        connections = rest
        online.remove(id)
        library = library.filter { $0.value.source != id }
    }
    private func install(_ c: Connection, _ entries: [LibraryEntry]) {
        library = library.filter { $0.value.source != c.id }
        library.merge(entries.map { ($0.movie.id,$0) }, uniquingKeysWith:{ _,new in new })
        online.insert(c.id)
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
        if m.localID == nil && m.media_type == "tv" && m.seasons == nil {
            Task {
                guard let result = try? await api.detail(m), result.seasons != nil else { notice("暂未获取到剧集"); return }
                play(result)
            }
            return
        }
        let item = selection ?? resume(m) ?? Selection(movie:m).parts.first ?? Selection(movie:m)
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
    func scroll(_ down: Bool) {
        lift?.cancel()
        if sunk != down { withAnimation(Motion.pop) { sunk = down } }
        if down {
            lift = Task {
                try? await Task.sleep(for:.milliseconds(300))
                if !Task.isCancelled { withAnimation(Motion.pop) { sunk = false } }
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
