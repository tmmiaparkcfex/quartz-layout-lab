import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Drive: String, Codable, CaseIterable {
    case aliyun, quark, pan115, baidu, mobile_cloud, tianyi_cloud, pan123, uc, xunlei, pikpak, openlist, magnet
    var name: String {
        switch self {
        case .mobile_cloud: "移动云盘"
        case .tianyi_cloud: "天翼云盘"
        case .quark: "夸克网盘"
        case .pan115: "115 网盘"
        case .uc: "UC 网盘"
        case .aliyun: "阿里云盘"
        case .baidu: "百度网盘"
        case .pan123: "123 云盘"
        case .xunlei: "迅雷云盘"
        case .pikpak: "PikPak"
        case .openlist: "OpenList"
        case .magnet: "磁力"
        }
    }
}

struct Probe: Codable {
    var width: Int?
    var height: Int?
    var bitrate_mbps: Double?
    var codec: String?
    var hdr: String?
    var audio: String?
    var fps: Double?
    var has_zh_sub: Bool?
    var resolution: String?

    var verified: Bool {
        guard (width ?? 0) >= 3800 || (height ?? 0) >= 2100,
              let bitrate_mbps, let codec else { return false }
        let value = codec.lowercased().replacingOccurrences(of: ".", with: "")
        if ["hevc","h265","av1","vp9"].contains(where: { value.hasPrefix($0) }) { return bitrate_mbps >= 8 }
        return ["h264","avc"].contains(where: { value.hasPrefix($0) }) && bitrate_mbps >= 14
    }
    var summary: String {
        var parts = [String]()
        if let width, let height { parts.append("\(width)×\(height)") }
        if let bitrate_mbps { parts.append(String(format: "%.1f Mbps", bitrate_mbps)) }
        parts += [codec, hdr, audio].compactMap { $0 }
        if let fps { parts.append(String(format: "%.3f fps", fps)) }
        if has_zh_sub == true { parts.append("内封中字") }
        return parts.joined(separator: " · ")
    }
}

struct Episode: Codable {
    var episode_number: Int?
    var episode: Int?
    var title: String?
    var name: String?
    var overview: String?
    var still_url: String?
    var intro_start_sec: Double?
    var intro_end_sec: Double?
    var number: Int { episode_number ?? episode ?? 1 }
}
struct Season: Codable {
    var season_number: Int?
    var season: Int?
    var episodes: [Episode]
    var number: Int { season_number ?? season ?? 1 }
}
struct ActorCredit: Codable { var name: String; var profile_url: String?; var character: String? }

struct Movie: Codable, Identifiable {
    var tmdb_id: Int
    var media_type: String
    var title: String
    var original_title: String?
    var logo_url: String?
    var backdrop_url: String?
    var poster_url: String?
    var aura_colors: [String]?
    var year: Int?
    var rating: Double?
    var genres: [String]?
    var best_spec: Probe?
    var overview: String?
    var seasons: [Season]?
    var cast: [ActorCredit]?
    var recommendations: [Movie]?
    var similar: [Movie]?
    var has_magnet_fallback: Bool?
    var alive_4k_count: Int?
    var has_magnet: Bool?
    var magnet_seeders: Int?
    // Local identities are injected only by Library. Never trust them from the API.
    var catalogSource: String?
    var doubanID: Int?
    var localID: String? = nil
    var fileSeason: Int?
    var fileEpisode: Int?
    enum CodingKeys: String, CodingKey {
        case catalogSource, doubanID
        case tmdb_id, media_type, title, original_title, logo_url, backdrop_url, poster_url
        case aura_colors, year, rating, genres, best_spec, overview, seasons, cast, recommendations
        case alive_4k_count, has_magnet, magnet_seeders, has_magnet_fallback, similar
    }
    var id: String { localID ?? doubanID.map { "douban-\(media_type)-\($0)" } ?? "\(media_type)-\(tmdb_id)" }
    var eligible: Bool {
        guard ["movie","tv"].contains(media_type) else { return false }
        if let doubanID { return doubanID > 0 && tmdb_id == 0 }
        guard tmdb_id > 0 else { return false }
        // v1 cards without counters have already been filtered by the home/search service.
        if let count = alive_4k_count, count <= 0 {
            return (magnet_seeders ?? 0) >= 10 || ((has_magnet == true || has_magnet_fallback == true) && magnet_seeders == nil)
        }
        return true
    }
    var subtitle: String {
        [year.map(String.init), genres?.joined(separator: " / "), rating.map { String(format: "%.1f 分", $0) }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
struct Selection: Identifiable {
    var movie: Movie
    var season: Int?
    var episode: Episode?
    var id: String { "\(movie.id):\(season ?? -1):\(episode?.number ?? -1)" }
    var parts: [Selection] {
        (movie.seasons ?? []).flatMap { s in s.episodes.map { Selection(movie: movie, season: s.number, episode: $0) } }
    }
    var initialPart: Selection {
        parts.first { $0.season == movie.fileSeason && $0.episode?.number == movie.fileEpisode } ?? parts.first ?? self
    }
    var next: Selection? {
        let items = parts
        guard let index = items.firstIndex(where: { $0.id == id }), index+1 < items.count else { return nil }
        return items[index+1]
    }
}
struct Shelf: Codable, Identifiable { let id: String; var title: String; var items: [Movie] }
struct Home: Codable { var hero_banners: [Movie]; var shelves: [Shelf] }
struct BindingInfo: Encodable { let provider: Drive; var is_vip = false }
struct ResolveRequest: Encodable {
    let item: Selection
    let providers: [Drive]
    var exclude: [String] = []
    var remux = false
    enum CodingKeys: String, CodingKey {
        case tmdb_id, media_type, season, episode, user_providers, prefer_remux, exclude_source_ids
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(item.movie.tmdb_id, forKey: .tmdb_id)
        try c.encode(item.movie.media_type, forKey: .media_type)
        try c.encode(item.season, forKey: .season)
        try c.encode(item.episode?.number, forKey: .episode)
        try c.encode(providers.map { BindingInfo(provider: $0) }, forKey: .user_providers)
        try c.encode(remux, forKey: .prefer_remux)
        try c.encode(exclude, forKey: .exclude_source_ids)
    }
}
struct Candidate: Decodable {
    let source_id: String
    let provider: Drive
    var share_url: String?
    var share_pwd: String?
    var file_hint: String?
    var file_size_bytes: Int64?
    var spec: Probe?
    var magnet_uri: String?
    var seeders: Int?
    var priority_score: Double?
    var status: String?
}
struct Resolution: Decodable { let playback_session_id: String; let candidates: [Candidate] }
struct Report: Encodable {
    enum Event: String, Encodable { case share_dead, stalled_fallback, play_ok }
    let source_id: String
    let event: Event
    let latency_ms: Int
}

enum PrismError: Error { case configuration, denied, malformed, unsupported, empty, shareDead, interrupted, quota, reauthorize, engineUnavailable }

final class PrivateHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = PrivateHTTP()
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c, delegate: shared, delegateQueue: nil)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    static func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let r = response as? HTTPURLResponse, (200..<300).contains(r.statusCode) else { throw PrismError.denied }
        return data
    }
}
struct PrismAPI {
    var base: String
    func request(_ path: String, query: [URLQueryItem] = [], body: Data? = nil) throws -> URLRequest {
        guard let u = URL(string: base), u.host != nil, u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil,
              u.scheme == "https" || (u.scheme == "http" && Endpoint.isLocal(u))
        else { throw PrismError.configuration }
        var endpoint = u.appendingPathComponent(path)
        if !query.isEmpty {
            guard var parts = URLComponents(url:endpoint,resolvingAgainstBaseURL:false) else { throw PrismError.configuration }
            parts.queryItems = query
            // FastAPI parses '+' as a space; percent-encode literal pluses such as HDR10+.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
            guard let built = parts.url else { throw PrismError.configuration }
            endpoint = built
        }
        var req = URLRequest(url: endpoint)
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }
    func home(transport: Transport = Transport()) async throws -> Home {
        var request = try request("home")
        request.timeoutInterval = 2.5
        let probe = request
        // URLSession's request timeout resets on activity. Also bound wall time
        // on a slow trickle, cancelling the actual transfer, not just its UI.
        let data = try await withThrowingTaskGroup(of:Data.self) { group in
            group.addTask { try await transport.data(probe,limit:8_388_608) }
            group.addTask {
                try await Task.sleep(for:.milliseconds(2500))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
        var home = try JSONDecoder().decode(Home.self, from: data)
        home.hero_banners = home.hero_banners.filter(\.eligible)
        home.shelves = home.shelves.compactMap {
            let items = $0.items.filter(\.eligible)
            return items.isEmpty ? nil : Shelf(id: $0.id, title: $0.title, items: items)
        }
        return home
    }
    func search(_ q: String) async throws -> [Movie] {
        struct Results: Decodable { var items: [Movie]?; var results: [Movie]? }
        let data = try await PrivateHTTP.fetch(request("search", query: [.init(name: "q", value: q)]))
        let decoder = JSONDecoder()
        if let rows = try? decoder.decode([Movie].self, from: data) { return rows.filter(\.eligible) }
        let page = try decoder.decode(Results.self, from: data)
        return (page.items ?? page.results ?? []).filter(\.eligible)
    }
    func detail(_ m: Movie) async throws -> Movie {
        guard !m.referenceOnly, m.eligible, m.localID == nil else { throw PrismError.malformed }
        let data = try await PrivateHTTP.fetch(request("media/\(m.media_type)/\(m.tmdb_id)"))
        let row = try JSONDecoder().decode(Movie.self, from: data)
        guard row.id == m.id else { throw PrismError.malformed }
        return row
    }
    func resolve(_ r: ResolveRequest) async throws -> Resolution {
        guard !r.item.movie.referenceOnly, r.item.movie.localID == nil else { throw PrismError.denied }
        let data = try await PrivateHTTP.fetch(request("play/resolve", body: JSONEncoder().encode(r)))
        return try JSONDecoder().decode(Resolution.self, from: data)
    }
    func report(_ r: Report, transport: Transport = Transport()) async {
        _ = try? await transport.data(request("play/report", body: JSONEncoder().encode(r)))
    }
}
