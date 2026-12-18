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
    var creditsStart: Double?
    var serverID: String?
    var number: Int { episode_number ?? episode ?? 1 }
}
struct Season: Codable {
    var season_number: Int?
    var season: Int?
    var episodes: [Episode]
    var serverID: String?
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
    var director: String?
    var writers: [String]?
    var runtime: Int?
    var seasons: [Season]?
    var cast: [ActorCredit]?
    var recommendations: [Movie]?
    var similar: [Movie]?
    // Local identities are injected only by Library. Never trust them from the API.
    var catalogSource: String?
    var doubanID: Int?
    var localID: String? = nil
    var fileSeason: Int?
    var fileEpisode: Int?
    var seriesKey: String?
    enum CodingKeys: String, CodingKey {
        case catalogSource, doubanID
        case tmdb_id, media_type, title, original_title, logo_url, backdrop_url, poster_url
        case aura_colors, year, rating, genres, best_spec, overview, director, writers, runtime, seasons, cast, recommendations
        case similar
    }
    var id: String { localID ?? doubanID.map { "douban-\(media_type)-\($0)" } ?? "\(media_type)-\(tmdb_id)" }
    var eligible: Bool {
        guard ["movie","tv"].contains(media_type) else { return false }
        if let doubanID { return doubanID > 0 && tmdb_id == 0 }
        return tmdb_id > 0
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
struct Candidate: Decodable {
    let source_id: String
    let provider: Drive
    var share_url: String?
    var share_pwd: String?
    var file_hint: String?
    var file_size_bytes: Int64?
    var spec: Probe?
    var priority_score: Double?
    var status: String?
}
enum PrismError: Error { case configuration, denied, malformed, unsupported, empty, shareDead, interrupted, quota, reauthorize, busy }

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
