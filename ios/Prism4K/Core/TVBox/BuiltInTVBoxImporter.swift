import Foundation

struct TVBoxVideo: Equatable {
    let name: String
    let url: URL
    let drive: Drive?
    var live = false
    var logo: URL?
    var playlist = false
}

struct TVBoxReport {
    var videos = [TVBoxVideo]()
    var required = Set<Drive>()
    var android = 0, lives = 0, skipped = 0, fetched = 0
    var unreadable = 0, malformed = 0
    var failed: Int { unreadable + malformed }
    var message: String {
        let jar = android > 0 ? "跳过 \(android) 个安卓 JAR 站点（iOS 无法执行），" : ""
        let imported = videos.isEmpty ? "未发现可导入项目":"已导入 \(videos.count) 条（直播 \(videos.filter(\.live).count) 条）"
        return "\(jar)发现 \(lives) 个直播源。\(imported)，另跳过 \(skipped) 项；子源解析 \(fetched) 个，读取失败 \(unreadable) 个，格式错误 \(malformed) 个。未探测各条链接，未验证播放。支持苹果 CMS、T4 HTTP、M3U 与 JSON。"
    }
}

struct BuiltInTVBoxImporter {
    var http = EngineHTTP()
    var require4K = false
    static let cap = 2_097_152
    // Also used by subtitle and comment engines. Keep their policy unchanged.
    static func webURL(_ string: String) -> URL? {
        guard let u = URL(string:string), Endpoint.valid(u),
              u.scheme == "https" || Endpoint.isLocal(u) else { return nil }
        return u
    }
    private struct Feed {
        var url: URL
        var live: Bool
    }
    private struct Page {
        var report = TVBoxReport()
        var feeds = [Feed]()
    }
    private enum Child {
        case parsed(Page), unreadable, malformed
    }
    // EXTINF attribute values (including logo URLs) can contain commas.
    private static func channelTitle(_ entry: String) -> String {
        var quote: Character?
        for index in entry.indices {
            let ch = entry[index]
            if let open = quote {
                if ch == open { quote = nil }
            } else if ch == "\"" || ch == "'" { quote = ch }
            else if ch == "," { return entry[entry.index(after:index)...].trimmingCharacters(in:.whitespaces) }
        }
        return ""
    }
    private func parse(_ bytes: Data, base: URL?, live: Bool = false) throws -> Page {
        guard bytes.count <= Self.cap, let raw = String(data:bytes,encoding:.utf8) else { throw PrismError.malformed }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}")))
        var page = Page(), seen = Set<URL>()
        func feed(_ address: String,live: Bool,cms: Bool = false) {
            guard var url = SubscriptionHTTP.resolve(address,from:base), page.feeds.count < 64 else {
                page.report.skipped += 1; return
            }
            if cms, var parts = URLComponents(url:url,resolvingAgainstBaseURL:false) {
                let keep = (parts.queryItems ?? []).filter { !["ac","pg"].contains($0.name) }
                parts.queryItems = keep + [.init(name:"ac",value:"detail"),.init(name:"pg",value:"1")]
                guard let endpoint = parts.url else { return }
                url = endpoint
            }
            page.feeds.append(Feed(url:url,live:live))
        }
        func add(_ link: String,_ title: String,_ label: String,_ meta: String,_ logo: String,_ channel: Bool,
                 playlist: Bool = false) {
            if let linkURL = URL(string:link), let hint = DriveShelf.provider(linkURL) {
                page.report.required.insert(hint)
            }
            guard page.report.videos.count < 2000, let url = SubscriptionHTTP.resolve(link,from:base), !seen.contains(url) else {
                page.report.skipped += 1; return
            }
            let drive = DriveShelf.provider(url).flatMap { (try? DriveShare($0,url:url,password:""))?.drive }
            let hls = playlist || url.pathExtension.lowercased() == "m3u8"
            guard channel || drive != nil || hls || VideoChoice.supports(url.lastPathComponent) else {
                page.report.skipped += 1; return
            }
            let hint = [title,label,meta,url.lastPathComponent].joined(separator:" ")
            if require4K && hint.capture(#"(?<![0-9])(?:4k|2160p?|uhd|3840x2160)(?![0-9])"#) == nil {
                page.report.skipped += 1; return
            }
            let name = !title.isEmpty ? title : (!label.isEmpty ? label : (channel ? "直播频道":"订阅影片"))
            let ep = label.capture(#"^(?:第)?(\d{1,4})(?:集|话)?$"#,1)
            let suffix = ep.map { " 第\($0)集" } ?? ""
            let art = SubscriptionHTTP.resolve(logo,from:base)
            page.report.videos.append(TVBoxVideo(name:String(name.prefix(180))+suffix,url:url,drive:drive,
                                                live:channel,logo:art,playlist:hls))
            seen.insert(url)
        }
        if text.hasPrefix("#EXT") {
            let lines = text.split(whereSeparator:\.isNewline).map { $0.trimmingCharacters(in:.whitespaces) }
            if lines.contains(where:{ $0.hasPrefix("#EXT-X-TARGETDURATION") || $0.hasPrefix("#EXT-X-STREAM-INF") ||
                $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE") || $0.hasPrefix("#EXT-X-ENDLIST") || $0.hasPrefix("#EXT-X-MAP") }) {
                // A media/master playlist is ONE item. Never import segments.
                if let base { add(base.absoluteString,"直播流","","","",true,playlist:true) }
                return page
            }
            var info: String?
            for line in lines {
                if line.hasPrefix("#EXTINF:") { info = String(line.prefix(4096)); continue }
                if line.hasPrefix("#") || line.isEmpty { continue }
                guard let entry = info else { continue }
                info = nil
                let logo = entry.capture(#"tvg-logo\s*=\s*["']([^"']+)["']"#,1) ?? ""
                let name = Self.channelTitle(entry)
                let fallback = entry.capture(#"tvg-name\s*=\s*["']([^"']+)["']"#,1) ?? ""
                add(line,name.isEmpty ? fallback:name,"",entry,logo,true)
            }
            return page
        }
        let object: Any
        if text.hasPrefix("<") { object = try CMSXML.read(text) }
        else { object = try SubscriptionDocument.json(text) }
        func walk(_ node: Any,depth: Int,kind: String,channel: Bool) {
            guard depth <= 12, page.report.videos.count < 2000 else { page.report.skipped += 1; return }
            if let list = node as? [Any] {
                for item in list { walk(item,depth:depth+1,kind:kind,channel:channel) }
                return
            }
            if let link = node as? String {
                if kind == "lives" { page.report.lives += 1; feed(link,live:true) }
                else { add(link,"","","","",channel) }
                return
            }
            guard let row = node as? ObjectMap else { return }
            // Inspect URL values, not site names or arbitrary text. Never
            // execute or fetch a crawler, even when it contains a drive link.
            for field in ["ext","api","url"] {
                if let url = URL(string:row.str(field)), let hint = DriveShelf.provider(url) {
                    page.report.required.insert(hint)
                }
            }
            let type = row.str("type")
            if type == "3" && (kind == "sites" || row["api"] != nil) { page.report.android += 1; return }
            let api = row.str("api")
            if kind == "sites" || !api.isEmpty {
                if api.lowercased().hasPrefix("csp_") { page.report.android += 1; return }
                if ["0","1","4"].contains(type), !api.isEmpty {
                    feed(api,live:false,cms:true); return
                }
                if kind == "sites" { page.report.skipped += 1; return }
            }
            let title = row.str("vod_name","title","name")
            let meta = row.str("vod_remarks","quality","resolution")
            let logo = row.str("vod_pic","logo","tvg-logo","pic","poster")
            if kind == "lives" { page.report.lives += 1 }
            for key in ["vod_play_url","play_url","url"] {
                guard let value = row[key] as? String, !value.isEmpty else { continue }
                if kind == "lives" && key == "url" {
                    if let url = SubscriptionHTTP.resolve(value,from:base), VideoChoice.supports(url.lastPathComponent) {
                        add(value,title,"",meta,logo,true)
                    } else { feed(value,live:true) }
                } else if key == "url" { add(value,title,"",meta,logo,channel) }
                else {
                    for group in value.components(separatedBy:"$$$") {
                        for part in group.split(separator:"#") {
                            let fields = part.split(separator:"$",maxSplits:1,omittingEmptySubsequences:false)
                            add(String(fields.last ?? ""),title,fields.count > 1 ? String(fields[0]):"",meta,logo,channel)
                        }
                    }
                }
            }
            for link in row["urls"] as? [String] ?? [] { add(link,title,"",meta,logo,channel) }
            for key in ["vod_list","list","data","videos","groups","channels","lives","sites"] {
                if let child = row[key] { walk(child,depth:depth+1,kind:key,channel:channel || key == "lives" || key == "channels") }
            }
        }
        walk(object,depth:0,kind:"root",channel:live)
        return page
    }

    func extract(_ data: Data,base: URL? = nil) throws -> [TVBoxVideo] { try parse(data,base:base).report.videos }
    func load(_ input: String) async throws -> [TVBoxVideo] { try await report(input).videos }

    func report(_ input: String) async throws -> TVBoxReport {
        guard input.utf8.count <= Self.cap else { throw PrismError.malformed }
        let raw = input.trimmingCharacters(in:.whitespacesAndNewlines)
        let client = SubscriptionHTTP(transport:http.transport)
        let root: Page
        var visited = Set<URL>()
        let prefix = raw.prefix(8).lowercased()
        if prefix.hasPrefix("https://") || prefix.hasPrefix("http://") {
            guard let url = SubscriptionHTTP.resolve(raw,from:nil) else { throw PrismError.denied }
            let reply = try await client.get(url)
            visited.insert(url)
            root = try parse(reply.data,base:reply.response.url ?? url)
        } else { root = try parse(Data(raw.utf8),base:nil) }
        var result = root.report
        var seen = Set(result.videos.map(\.url))
        var feeds = root.feeds
        // At most two child levels, 12 distinct fetches, four in flight.
        // Consume results in document order so equal URLs always win stably.
        for _ in 0..<2 {
            var next = [Feed]()
            let candidates = feeds.filter { visited.count < 13 && visited.insert($0.url).inserted }
            let queue = Array(candidates.prefix(12-result.fetched-result.failed))
            result.skipped += feeds.count-queue.count
            for index in stride(from:0,to:queue.count,by:4) {
                try Task.checkCancellation()
                let batch = queue[index..<min(index+4,queue.count)]
                let pages = await withTaskGroup(of:(Int,Child).self) { group in
                    for (i,source) in batch.enumerated() {
                        group.addTask {
                            guard let reply = try? await client.get(source.url) else { return (i,.unreadable) }
                            guard let page = try? parse(reply.data,base:reply.response.url ?? source.url,live:source.live)
                            else { return (i,.malformed) }
                            return (i,.parsed(page))
                        }
                    }
                    var list = [(Int,Child)]()
                    for await page in group { list.append(page) }
                    return list.sorted { $0.0 < $1.0 }
                }
                try Task.checkCancellation()
                for (_,child) in pages {
                    let page: Page
                    switch child {
                    case .unreadable: result.unreadable += 1; continue
                    case .malformed: result.malformed += 1; continue
                    case .parsed(let value): page = value
                    }
                    result.fetched += 1
                    result.required.formUnion(page.report.required)
                    result.android += page.report.android
                    result.lives += page.report.lives
                    result.skipped += page.report.skipped
                    next += page.feeds
                    for video in page.report.videos {
                        guard result.videos.count < 2000, seen.insert(video.url).inserted else { result.skipped += 1; continue }
                        result.videos.append(video)
                    }
                }
            }
            feeds = next
        }
        result.skipped += feeds.count
        return result
    }
    // Only explicit opt-in. Never forward subscription credentials, arbitrary site
    // definitions, crawler code or local services to a remote importer.
    func sync(_ videos: [TVBoxVideo],api: PrismAPI) async throws -> Int {
        let clean = videos.filter { SubscriptionHTTP.allowed($0.url) && $0.url.scheme == "https" && $0.url.query == nil && $0.drive == nil && !$0.live }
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
