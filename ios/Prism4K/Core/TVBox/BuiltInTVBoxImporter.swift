import Foundation

struct TVBoxVideo: Equatable {
    let name: String
    let url: URL
    let drive: Drive?
}

struct BuiltInTVBoxImporter {
    var http = EngineHTTP()
    var require4K = true
    static let cap = 2_097_152
    static func webURL(_ string: String) -> URL? {
        guard let u = URL(string:string), Endpoint.valid(u),
              u.scheme == "https" || Endpoint.isLocal(u) else { return nil }
        return u
    }
    private func parse(_ bytes: Data) throws -> ([TVBoxVideo],[URL]) {
        guard bytes.count <= Self.cap else { throw PrismError.malformed }
        let object = try JSONSerialization.jsonObject(with:bytes)
        var videos = [TVBoxVideo](), feeds = [URL](), seen = Set<String>()
        func add(_ value: String,_ title: String,_ meta: String) {
            for group in value.components(separatedBy:"$$$") {
                for entry in group.components(separatedBy:"#") where videos.count < 2000 {
                    let split = entry.components(separatedBy:"$")
                    let label = split.count > 1 ? split[0] : ""
                    let link = split.dropFirst(split.count > 1 ? 1:0).joined(separator:"$").trimmingCharacters(in:.whitespacesAndNewlines)
                    guard link.utf8.count < 4096, let url = Self.webURL(link), !seen.contains(link) else { continue }
                    let drive = Drive.allCases.first { (try? DriveShare($0,url:url,password:"")) != nil }
                    guard drive != nil || VideoChoice.supports(url.lastPathComponent) ||
                            url.pathExtension.lowercased() == "m3u8" else { continue }
                    let hint = [title,label,meta,url.lastPathComponent].joined(separator:" ")
                    if require4K && hint.capture(#"(?<![0-9])(?:4k|2160p?|uhd|3840x2160)(?![0-9])"#) == nil { continue }
                    let name = title.isEmpty ? (label.isEmpty ? url.lastPathComponent:label) : title
                    let ep = label.capture(#"^(?:第)?(\d{1,4})(?:集|话)?$"#,1)
                    let suffix = ep.map { " 第\($0)集" } ?? ""
                    videos.append(TVBoxVideo(name:String(name.prefix(180))+suffix,url:url,drive:drive))
                    seen.insert(link)
                }
            }
        }
        func walk(_ node: Any, depth: Int) {
            guard depth < 9, videos.count < 2000 else { return }
            if let list = node as? [Any] { for item in list { walk(item,depth:depth+1) }; return }
            guard let row = node as? ObjectMap else { return }
            let title = row.str("vod_name","title","name")
            let meta = row.str("vod_remarks","quality","resolution")
            for key in ["vod_play_url","play_url","url"] {
                if let value = row[key] as? String { add(value,title,meta) }
            }
            for url in row["urls"] as? [String] ?? [] { add(url,title,meta) }
            for key in ["sites","lives","channels","groups","vod_list","list","data","videos"] {
                if let child = row[key] { walk(child,depth:depth+1) }
            }
            if ["0","1"].contains(row.str("type")), let api = Self.webURL(row.str("api")),
               !Endpoint.isLocal(api), api.scheme == "https", !["js","jar","py"].contains(api.pathExtension.lowercased()),
               feeds.count < 6 { feeds.append(api) }
        }
        walk(object,depth:0)
        return (videos,feeds)
    }
    func extract(_ data: Data) throws -> [TVBoxVideo] { try parse(data).0 }
    func load(_ input: String) async throws -> [TVBoxVideo] {
        let raw = input.trimmingCharacters(in:.whitespacesAndNewlines)
        let bytes: Data
        if raw.hasPrefix("{") || raw.hasPrefix("[") { bytes = Data(raw.utf8) }
        else {
            guard let url = Self.webURL(raw) else { throw PrismError.denied }
            bytes = try await http.bytes(url.absoluteString,limit:Self.cap)
        }
        var (rows,sites) = try parse(bytes)
        for site in sites {
            try Task.checkCancellation()
            guard let page = try? await http.bytes(site.absoluteString,["ac":"detail","pg":"1"],limit:Self.cap),
                  let entries = try? extract(page) else { continue }
            rows += entries
        }
        var seen = Set<URL>()
        return Array(rows.filter { seen.insert($0.url).inserted }.prefix(2000))
    }
    // Only explicit opt-in. Never forward subscription credentials, arbitrary site
    // definitions, crawler code or local services to a remote importer.
    func sync(_ videos: [TVBoxVideo],api: PrismAPI) async throws -> Int {
        let clean = videos.filter { !Endpoint.isLocal($0.url) && $0.url.query == nil }
        guard !clean.isEmpty else { throw PrismError.denied }
        let rows = clean.map { ["vod_name":$0.name,"vod_play_url":$0.url.absoluteString] }
        let body: ObjectMap = ["name":"Prism","raw_json":["vod_list":rows],"require_4k":require4K]
        _ = try await http.transport.data(api.request("tvbox/import",body:JSONSerialization.data(withJSONObject:body)))
        let response = try await http.transport.data(api.request("tvbox/sources"))
        guard let obj = try JSONSerialization.jsonObject(with:response) as? ObjectMap,
              let count = Int(obj.str("total")) else { throw PrismError.malformed }
        return count
    }
}
