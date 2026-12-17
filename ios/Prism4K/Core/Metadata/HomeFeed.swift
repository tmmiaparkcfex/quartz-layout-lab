import Foundation

// Display-only data. Movie.CodingKeys deliberately excludes the library's
// local identity; no LibraryEntry, provider handles or playback tickets here.
struct HomeSnapshot {
    var cache = EngineCache()
    let service: String
    static let path = "MetadataCache/home-snapshot.json"
    private static let cap = 8_388_608
    private struct Page: Codable {
        let version: Int
        let scope: String
        let hero_banners: [Movie]
        let shelves: [Shelf]
    }

    func read() -> Home? {
        let file = cache.url(Self.path)
        guard let size = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= Self.cap,
              let page: Page = cache.load(Self.path), page.version == 1,
              page.scope == service.fingerprint else { return nil }
        let home = Home(hero_banners:page.hero_banners,shelves:page.shelves).normalized
        return home.isEmpty ? nil : home.forDisk
    }

    @discardableResult func write(_ value: Home) -> Bool {
        let clean = value.normalized.forDisk
        guard !clean.isEmpty else { return false }
        let page = Page(version:1,scope:service.fingerprint,hero_banners:clean.hero_banners,shelves:clean.shelves)
        do {
            let bytes = try JSONEncoder().encode(page)
            guard bytes.count <= Self.cap else { return false }
            try cache.write(bytes,Self.path) // atomic replacement
            return true
        } catch { return false }
    }
}

extension Movie {
    var forDisk: Movie {
        // Do not serialize userinfo, access/signature queries or fragments,
        // including those in nested credits, recommendations and episode art.
        func art(_ value: String?) -> String? {
            guard let value, let url = URL(string:value), Endpoint.valid(url), url.query == nil,
                  url.scheme == "https" || Endpoint.isLocal(url) else { return nil }
            return value
        }
        var m = self
        m.logo_url = art(logo_url)
        if !BuiltInSeedCatalog.names.contains(poster_url ?? "") { m.poster_url = art(poster_url) }
        m.backdrop_url = art(backdrop_url)
        m.cast = cast?.map { var c = $0; c.profile_url = art(c.profile_url); return c }
        m.seasons = seasons?.map { s in
            var result = s
            result.episodes = s.episodes.map { var e = $0; e.still_url = art(e.still_url); return e }
            return result
        }
        m.recommendations = recommendations?.filter { $0.localID == nil }.map(\.forDisk)
        m.similar = similar?.filter { $0.localID == nil }.map(\.forDisk)
        return m
    }
}

private extension Home {
    var isEmpty: Bool { hero_banners.isEmpty && shelves.isEmpty }
    var forDisk: Home {
        Home(hero_banners:hero_banners.map(\.forDisk),shelves:shelves.map {
            Shelf(id:$0.id,title:$0.title,items:$0.items.map(\.forDisk))
        })
    }
    // First nonempty shelf wins by both logical slot and stable identity.
    // Swift's stable sort leaves custom server lanes in their supplied order.
    var normalized: Home {
        func distinct(_ movies: [Movie]) -> [Movie] {
            var ids = Set<String>()
            return movies.filter { $0.localID == nil && $0.eligible && !$0.title.isEmpty && ids.insert($0.id).inserted }
        }
        var ids = Set<String>(), titles = Set<String>()
        var rows = [Shelf]()
        for shelf in shelves {
            let name = ShelfCopy.clean(shelf.title)
            guard !name.isEmpty, !shelf.id.isEmpty, !ids.contains(shelf.id), !titles.contains(name) else { continue }
            let movies = distinct(shelf.items)
            guard !movies.isEmpty else { continue }
            ids.insert(shelf.id)
            titles.insert(name)
            rows.append(Shelf(id:shelf.id,title:name,items:movies))
        }
        rows.sort { (ShelfCopy.order.firstIndex(of:$0.title) ?? 99) < (ShelfCopy.order.firstIndex(of:$1.title) ?? 99) }
        return Home(hero_banners:distinct(hero_banners),shelves:rows)
    }
}

@MainActor final class HomeFeed {
    private let seed: Home
    init(seed: Home = Home(hero_banners:[],shelves:[])) { self.seed = seed }
    typealias Publish = (Home,Bool) -> Void
    private var generation = UUID()
    private var scope: String?
    private var current = Home(hero_banners:[],shelves:[])
    private enum Update {
        case server(Home?)
        case lane(Int,Shelf?)
    }

    // Called synchronously from Cinema's initializer, before SwiftUI builds
    // the first view or launches .task (including any library refresh).
    func restore(_ snapshot: HomeSnapshot, prepare: (Home) -> Home = { $0 },publish: Publish) {
        generation = UUID()
        scope = snapshot.service
        current = prepare(snapshot.read() ?? seed)
        publish(current,true)
    }

    @discardableResult
    func refresh(_ snapshot: HomeSnapshot, server: @escaping @Sendable () async -> Home?,
                 collection: @escaping @Sendable (Int) async -> Shelf?,
                 discovery: (@Sendable (String) async -> Shelf?)? = nil, publish: Publish) async -> Bool {
        if scope != snapshot.service { restore(snapshot,publish:publish) }
        let token = UUID()
        generation = token
        let stale = current
        var backend = Home(hero_banners:[],shelves:[])
        var offline = true
        var lanes = [Int:Shelf]()
        var fallbackHeroes = [Movie]()
        return await withTaskGroup(of:Update.self) { group in
            group.addTask { .server(await server()) }
            for i in BuiltInTMDBScraper.collections.indices {
                group.addTask {
                    if let shelf = await collection(i), !shelf.items.isEmpty { return .lane(i,shelf) }
                    if let discovery, i == 0 || i == 2, !Task.isCancelled {
                        return .lane(i,await discovery(i == 2 ? "tv":"movie"))
                    }
                    return .lane(i,nil)
                }
            }
            for await update in group {
                guard token == generation, !Task.isCancelled else { group.cancelAll(); return false }
                switch update {
                case .server(let page):
                    offline = page == nil
                    if let page { backend = page.normalized }
                case .lane(let i, let lane):
                    guard let lane, !lane.items.isEmpty else { continue }
                    lanes[i] = lane
                }
                // Never let completion order decide priority: fresh backend >
                // indexed TMDB lanes > missing slots from this service only.
                let fresh = lanes.keys.sorted().compactMap { lanes[$0] }
                let live = backend.shelves + fresh
                let replaced = Set(fresh.map(\.id))
                let prior = stale.shelves.filter { lane in
                    guard lane.id.hasPrefix("douban-") else { return true }
                    let slot = lane.id == "douban-tv" ? 2:0
                    return lanes[slot] == nil || replaced.contains(lane.id)
                }
                var next = Home(hero_banners:backend.hero_banners,shelves:live + prior).normalized
                if next.hero_banners.isEmpty {
                    // Keep the visible poster steady during out-of-order
                    // lane arrival; don't start five competing logo requests.
                    let heroes = Home(hero_banners:live.flatMap(\.items),shelves:[]).normalized.hero_banners
                    fallbackHeroes = Array(heroes.prefix(8))
                    next.hero_banners = current.hero_banners.isEmpty ? fallbackHeroes : current.hero_banners
                }
                if !seed.isEmpty {
                    var seen = Set(next.shelves.filter { !$0.id.hasPrefix("seed-") }.flatMap(\.items).map(\.id))
                    next.shelves = next.shelves.filter { !$0.id.hasPrefix("seed-") }
                    for row in seed.shelves where !next.shelves.contains(where:{ $0.title == row.title }) {
                        let extra = row.items.filter { seen.insert($0.id).inserted }
                        if !extra.isEmpty { next.shelves.append(Shelf(id:row.id,title:row.title,items:extra)) }
                    }
                }
                current = next
                publish(next,offline)
            }
            guard generation == token, !Task.isCancelled else { return false }
            if backend.hero_banners.isEmpty, !fallbackHeroes.isEmpty {
                current.hero_banners = fallbackHeroes
                publish(current,offline)
            }
            if !backend.isEmpty || !lanes.isEmpty { snapshot.write(current) }
            return true
        }
    }
}
