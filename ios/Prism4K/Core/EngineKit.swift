import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

typealias ObjectMap = [String:Any]
extension Dictionary where Key == String, Value == Any {
    func str(_ keys: String...) -> String {
        for k in keys {
            if let s = self[k] as? String, !s.isEmpty { return s }
            if let n = self[k] as? NSNumber { return n.stringValue }
        }
        return ""
    }
    func mapAt(_ key: String) -> ObjectMap { self[key] as? ObjectMap ?? [:] }
    func rows(_ key: String) -> [ObjectMap] { self[key] as? [ObjectMap] ?? [] }
}

extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in:.whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    func capture(_ pattern: String, _ index: Int = 0) -> String? {
        guard let regex = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive),
              let match = regex.firstMatch(in:self,range:NSRange(startIndex...,in:self)),
              index < match.numberOfRanges, let r = Range(match.range(at:index),in:self) else { return nil }
        return String(self[r])
    }
    func replacingPattern(_ pattern: String, with replacement: String = "") -> String {
        replacingOccurrences(of:pattern,with:replacement,options:[.regularExpression,.caseInsensitive])
    }
    var normalizedTitle: String { lowercased().replacingPattern(#"[^\p{L}\p{N}]"#) }
    var fingerprint: String {
        String(utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 },radix:16)
    }
}

struct MediaKey: Hashable {
    var title: String
    var year: Int?
    var season: Int?
    var episode: Int?
    var series: Bool { episode != nil || season != nil }
    var slot: String { "\(title.normalizedTitle.fingerprint)-\(year ?? 0)-s\(season ?? -1)e\(episode ?? -1)" }
    var query: [String:String] {
        var q = ["title":title]
        if let year { q["year"] = String(year) }
        if let season { q["season"] = String(season) }
        if let episode { q["episode"] = String(episode) }
        return q
    }
}
extension Selection {
    var key: MediaKey {
        MediaKey(title:movie.title,year:movie.year,season:season,episode:episode?.number)
    }
}

struct EngineCache {
    var root: URL = (FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first ??
                     FileManager.default.temporaryDirectory).appendingPathComponent("Prism4K",isDirectory:true)
    func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    func artwork(_ link: String) -> Data? {
        let file = url("MetadataCache/Art/"+link.fingerprint)
        guard let bytes = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              (1...12_582_912).contains(bytes),
              let data = try? Data(contentsOf:file,options:.mappedIfSafe), data.count == bytes else { return nil }
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        #else
        guard data.starts(with:[0xff,0xd8,0xff]) || data.starts(with:[0x89,0x50,0x4e,0x47]) else { return nil }
        #endif
        return data
    }
    func write(_ bytes: Data,_ path: String) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try bytes.write(to:file,options:.atomic)
    }
    func load<T:Decodable>(_ path: String) -> T? {
        guard let data = try? Data(contentsOf:url(path)) else { return nil }
        return try? JSONDecoder().decode(T.self,from:data)
    }
    func save<T:Encodable>(_ model: T,_ path: String) { try? write(JSONEncoder().encode(model),path) }
}

struct EngineHTTP {
    var transport = Transport()
    func bytes(_ address: String, _ query: [String:String] = [:], headers: [String:String] = [:],
               post: Data? = nil, limit: Int = 5_242_880, allowPlainHTTP: Bool = false) async throws -> Data {
        guard var parts = URLComponents(string:address), let u = parts.url, Endpoint.valid(u),
              u.scheme == "https" || Endpoint.isLocal(u) ||
              (allowPlainHTTP && u.scheme == "http") else { throw PrismError.denied }
        if !query.isEmpty {
            parts.queryItems = (parts.queryItems ?? []) + query.map { URLQueryItem(name:$0.key,value:$0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        }
        guard let url = parts.url else { throw PrismError.malformed }
        var req = URLRequest(url:url,timeoutInterval:8)
        req.allHTTPHeaderFields = headers
        if let post {
            req.httpMethod = "POST"
            req.httpBody = post
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let reply = try await transport.send(req,limit:limit)
        if reply.code == 429 { throw PrismError.busy }
        guard (200..<300).contains(reply.code) else { throw PrismError.denied }
        return reply.data
    }
    func json(_ address: String, _ query: [String:String] = [:], headers: [String:String] = [:],
              post: Data? = nil, limit: Int = 5_242_880,
              allowPlainHTTP: Bool = false) async throws -> ObjectMap {
        let data = try await bytes(address,query,headers:headers,post:post,
                                   limit:limit,allowPlainHTTP:allowPlainHTTP)
        guard let object = try JSONSerialization.jsonObject(with:data) as? ObjectMap else { throw PrismError.malformed }
        return object
    }
}

enum NavigationOrbit {
    static let titles = ["首页","片库","搜索","我的"]
    static let stars = [(-114,-42),(-44,-110),(44,-110),(114,-42)]
    static let petals = [(-10,-166),(-64,-154),(-111,-126),(-146,-85),(-164,-33)]
    static func direction(x: Double,y: Double) -> Int? {
        guard hypot(x,y) > 16 else { return nil }
        if -y >= abs(x) { return 2 }
        if abs(x) > abs(y) { return x < 0 ? 1:3 }
        return nil
    }
    static func depth(_ offset: Double) -> Double { HomeStage(scrollOffset:-offset).fold }
    static let shadeHeight = 240.0
    static let shadeStops = [(0.0,0.78),(140.0,0.36),(shadeHeight,0.0)]
}

struct HomeStage {
    let fold: Double
    init(scrollOffset: Double) { fold = min(1,max(0,scrollOffset/240)) }
    var degrees: Double { -22*fold }
    var scale: Double { 1-0.26*fold }
    var blur: Double { 10*fold }
    var opacity: Double { 1-0.65*fold }
    var miniature: Bool { fold > 0.62 }
    static func capsuleWidth(_ width: Double) -> Double { min(204,max(0,width-208)) }
}

enum ShelfCopy {
    static let order = ["正在热映","杜比精选","高分经典","热门剧集","动画","纪录片"]
    static func clean(_ title: String) -> String {
        // Only remove promotional fragments, never classify a shelf by its index.
        let blacklist = #"(?:爆炸[级]|盲盒[神]片|纯榨[洗]白|[洗]白|虫洞[跃]迁|[臻]映|[天]花板|(?:保底|免费)[真]\s*(?:4K)?)"#
        guard title.capture(blacklist) != nil else { return title }
        let stripped = title.replacingPattern(blacklist)
            .trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        if stripped.contains("杜比") { return "杜比精选" }
        if stripped.contains("高分") { return "高分经典" }
        return stripped.isEmpty ? "更多影片":stripped
    }
}

enum ControlGeometry {
    // Safe-area height; reserve 40pt header, 14pt gap and the 52pt control dock.
    static func height(_ available: Double) -> Double {
        min(256,max(150,available-124))
    }
}
