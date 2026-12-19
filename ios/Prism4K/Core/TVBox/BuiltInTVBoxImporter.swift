import Foundation

struct TVBoxVideo: Equatable, Codable {
    let name: String
    let url: URL
    let drive: Drive?
    var live = false
    var logo: URL?
    var playlist = false
    var passcode: String?
    var group: String?
    var seriesTitle: String?
    var seriesID: String?
    var episode: Int?
    var episodeTitle: String?
    var remarks: String?
}

struct TVBoxReport {
    var videos = [TVBoxVideo]()
    var catalogs = [URL]()
    var liveFeeds = [URL]()
    var required = Set<Drive>()
    var android = 0, lives = 0, skipped = 0, fetched = 0
    var jsSites = 0
    var unreadable = 0, malformed = 0
    var issue: SubscriptionNetworkIssue?
    var failed: Int { unreadable + malformed }
    var message: String {
        if videos.isEmpty, let issue { return issue.message }
        if videos.isEmpty && unreadable > 0 { return "子源读取失败，请检查网络、DNS 与来源可用性" }
        if videos.isEmpty && malformed > 0 { return "子源内容格式有误，请检查订阅格式" }
        let jar = android > 0 ? "跳过 \(android) 个安卓 JAR 站点（iOS 无法执行），" : ""
        let imported = videos.isEmpty ? "未发现可导入项目":"已导入 \(videos.count) 条（直播 \(videos.filter(\.live).count) 条）"
        let jsNote = jsSites > 0 ? "已识别 \(jsSites) 个声明式站点。" : ""
        let guidance = android > 0 ? " " + JSSpiderEngine.humanJarGuidance() : ""
        return "\(jar)发现 \(lives) 个直播源。\(imported)，另跳过 \(skipped) 项；子源解析 \(fetched) 个，读取失败 \(unreadable) 个，格式错误 \(malformed) 个。\(jsNote)未探测各条链接，未验证播放。支持苹果 CMS、T4 HTTP、JS、M3U 与 JSON。\(guidance)"
    }
    var compactNotice: String? {
        let live = Set(videos.filter(\.live).map { LiveChannelGuide.canonicalName($0.name) }).count
        let onDemand = Set(videos.filter { !$0.live }.map { $0.seriesID ?? $0.url.absoluteString }).count
        if onDemand > 0 {
            return "已导入 \(onDemand) 部点播"
                + (live > 0 ? " · \(live) 个直播频道" : "")
                + (android > 0 ? "（另跳过 \(android) 个安卓 JAR 站点）" : "")
        }
        if android > 0 {
            let prefix = live > 0 ? "已整理 \(live) 个直播频道。" : ""
            return prefix + JSSpiderEngine.humanJarGuidance()
        }
        if videos.isEmpty { return nil }
        return "已整理 \(live) 个直播频道"
    }
}

struct BuiltInTVBoxImporter {
    var http = EngineHTTP()
    var require4K = false
    static let cap = 8 * 1024 * 1024
    // Also used by subtitle and comment engines. Keep their policy unchanged.
    static func webURL(_ string: String) -> URL? {
        guard let u = URL(string:string), Endpoint.valid(u),
              u.scheme == "https" || Endpoint.isLocal(u) else { return nil }
        return u
    }
    private struct Feed {
        var url: URL
        var live: Bool
        var script = false
        var repository = false
        var depth = 0
        var lane: Int { repository ? 0 : (live ? 2:1) }
    }
    private struct Page {
        var report = TVBoxReport()
        var feeds = [Feed]()
    }
    private enum Child {
        case parsed(Page), unreadable, malformed, network(SubscriptionNetworkIssue)
    }
    private func jsPage(_ result: JSSpiderResult, base: URL) -> Page {
        var page = Page()
        if let endpoint = result.catalog, let first = try? Self.catalogURL(endpoint,page:1) {
            page.report.catalogs.append(endpoint)
            page.feeds.append(Feed(url:first,live:false))
        }
        if let data = result.document, let parsed = try? parse(data,base:base), !parsed.report.videos.isEmpty {
            page.report.videos = parsed.report.videos
            page.report.required = parsed.report.required
            return page
        }
        for row in result.videos {
            guard page.report.videos.count < 2000, let raw = row.playURL, !raw.isEmpty,
                  let url = SubscriptionHTTP.resolve(raw,from:base,allowScript:false) else {
                page.report.skipped += 1; continue
            }
            let hint = [row.title,row.remarks ?? "",url.lastPathComponent].joined(separator:" ")
            if require4K && hint.capture(#"(?<![0-9])(?:4k|2160p?|uhd|3840x2160)(?![0-9])"#) == nil {
                page.report.skipped += 1; continue
            }
            let drive = DriveShelf.provider(url).flatMap { (try? DriveShare($0,url:url,password:""))?.drive }
            let hls = url.pathExtension.lowercased() == "m3u8"
            guard drive != nil || hls || VideoChoice.supports(url.lastPathComponent) else {
                page.report.skipped += 1; continue
            }
            if let drive { page.report.required.insert(drive) }
            let logo = row.poster.flatMap { $0.isEmpty ? nil : SubscriptionHTTP.resolve($0,from:base,allowScript:false) }
            page.report.videos.append(TVBoxVideo(name:String(row.title.prefix(180)),url:url,drive:drive,
                                                 live:false,logo:logo,playlist:hls))
        }
        return page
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
        let raw = try SubscriptionDocument.text(bytes)
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}")))
        var page = Page(), seen = Set<URL>()
        var counts = [0,0,0]
        func feed(_ address: String,live: Bool,cms: Bool = false,script: Bool = false,repository: Bool = false) {
            let slot = repository ? 0:(live ? 2:1)
            guard counts[slot] < 96, var url = SubscriptionHTTP.resolve(address,from:base,allowScript:script) else {
                page.report.skipped += 1; return
            }
            counts[slot] += 1
            if live { page.report.liveFeeds.append(url) }
            if cms { page.report.catalogs.append(url) }
            if cms {
                guard let first = try? Self.catalogURL(url,page:1) else { return }
                url = first
            }
            page.feeds.append(Feed(url:url,live:live,script:script,repository:repository))
        }
        func add(_ link: String,_ title: String,_ label: String,_ meta: String,_ logo: String,_ channel: Bool,
                 playlist: Bool = false, series: String = "", ordinal: Int? = nil) {
            let provided = link.capture(#"(?:提取码|密码|访问码)[：:\s]+([A-Za-z0-9]{4,12})"#,1)
            let link = link.replacingPattern(#"\s*(?:提取码|密码|访问码)[：:\s]+[A-Za-z0-9]{4,12}.*$"#,with:"")
            if let linkURL = URL(string:link), let hint = DriveShelf.provider(linkURL) {
                page.report.required.insert(hint)
            }
            guard page.report.videos.count < 2000, let url = SubscriptionHTTP.resolve(link,from:base), !seen.contains(url) else {
                page.report.skipped += 1; return
            }
            let provider = DriveShelf.provider(url)
            let pass = provided ?? Self.passcode(url)
            let drive = provider.flatMap { (try? DriveShare($0,url:url,password:pass ?? ""))?.drive }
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
                                                live:channel,logo:art,playlist:hls,passcode:drive == nil ? nil : pass))
            let index = page.report.videos.count - 1
            if !channel {
                if !meta.isEmpty { page.report.videos[index].remarks = String(meta.prefix(128)) }
                if let number = ep.flatMap(Int.init) ?? ordinal, number > 0, !title.isEmpty {
                    page.report.videos[index].seriesTitle = String(title.prefix(180))
                    page.report.videos[index].seriesID = [base?.host ?? "",base?.path ?? "",series,title].joined(separator:"|").fingerprint
                    page.report.videos[index].episode = number
                    if !label.isEmpty { page.report.videos[index].episodeTitle = String(label.prefix(96)) }
                }
            }
            seen.insert(url)
        }
        if text.hasPrefix("#EXT") {
            let lines = text.split(whereSeparator:\.isNewline).map { $0.trimmingCharacters(in:.whitespaces) }
            if lines.contains(where:{ $0.hasPrefix("#EXT-X-TARGETDURATION") || $0.hasPrefix("#EXT-X-STREAM-INF") ||
                $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE") || $0.hasPrefix("#EXT-X-ENDLIST") || $0.hasPrefix("#EXT-X-MAP") }) {
                // A media/master playlist is ONE item. Never import segments.
                if let base { add(base.absoluteString, text.contains("#EXT-X-ENDLIST") ? "订阅影片":"直播流","","","",!text.contains("#EXT-X-ENDLIST"),playlist:true) }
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
        if !["{","[","<","/"].contains(String(text.prefix(1))) && text.contains(",") {
            var group: String?
            for line in text.split(whereSeparator:\.isNewline) {
                let fields = line.split(separator:",",maxSplits:1)
                guard fields.count == 2 else { continue }
                let name = fields[0].trimmingCharacters(in:.whitespaces)
                let value = fields[1].trimmingCharacters(in:.whitespaces)
                guard !name.isEmpty else { continue }
                if value.lowercased() == "#genre#" { group = String(name.prefix(50)); continue }
                for part in value.split(separator:"#").prefix(32) {
                    let route = String(part.prefix(while:{ $0 != "$" }))
                    let old = page.report.videos.count
                    add(route,name,"","","",true)
                    if old < page.report.videos.count { page.report.videos[old].group = group }
                }
            }
            guard !page.report.videos.isEmpty else { throw PrismError.malformed }
            return page
        }
        let object: Any
        if text.hasPrefix("<") { object = try CMSXML.read(text) }
        else {
            do { object = try SubscriptionDocument.json(text) }
            catch { throw PrismError.malformed }
        }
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
            let api = row.str("api")
            if type == "3" && (kind == "sites" || row["api"] != nil) {
                if JSSpiderEngine.isJSSite(api: api) {
                    page.report.jsSites += 1
                    feed(api,live:false,script:true)
                } else {
                    page.report.android += 1
                }
                return
            }
            if kind == "sites" || !api.isEmpty {
                if api.lowercased().hasPrefix("csp_") { page.report.android += 1; return }
                if ["0","1","4"].contains(type), !api.isEmpty {
                    feed(api,live:false,cms:true); return
                }
                if kind == "sites" { page.report.skipped += 1; return }
            }
            for repo in row["urls"] as? [ObjectMap] ?? [] {
                feed(repo.str("url"),live:false,repository:true)
            }
            if let sites = row["sites"] { walk(sites,depth:depth+1,kind:"sites",channel:false) }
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
                    let groups = value.components(separatedBy:"$$$")
                    for group in groups {
                        let parts = group.split(separator:"#")
                        for (index,part) in parts.enumerated() {
                            // Named chapters, specials and dated variety shows
                            // still belong to this record. Number within a line,
                            // so alternative encodes do not add extra episodes.
                            let ordinal = parts.count > 1 || groups.count > 1 ? index+1:nil
                            let fields = part.split(separator:"$",maxSplits:1,omittingEmptySubsequences:false)
                            add(String(fields.last ?? ""),title,fields.count > 1 ? String(fields[0]):"",meta,logo,channel,
                                series:row.str("vod_id","id"),ordinal:ordinal)
                        }
                    }
                }
            }
            for link in row["urls"] as? [String] ?? [] { add(link,title,"",meta,logo,channel) }
            for key in ["vod_list","list","data","videos","groups","channels","lives"] {
                if let child = row[key] { walk(child,depth:depth+1,kind:key,channel:channel || key == "lives" || key == "channels") }
            }
        }
        walk(object,depth:0,kind:"root",channel:live)
        return page
    }

    func parseSummary(_ data: Data,base: URL? = nil) throws -> TVBoxReport { try parse(data,base:base).report }
    func extract(_ data: Data,base: URL? = nil) throws -> [TVBoxVideo] { try parse(data,base:base).report.videos }
    func load(_ input: String) async throws -> [TVBoxVideo] { try await report(input).videos }

    static func passcode(_ url: URL) -> String? {
        let keys = ["pwd","password","passcode","accesscode","receive_code","access_code"]
        return URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?
            .first(where:{ keys.contains($0.name.lowercased()) })?.value?.capture(#"^[a-zA-Z0-9]{4,12}$"#)
    }

    static func identity(_ value: String) -> String {
        let input = value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let url = SubscriptionHTTP.resolve(input,from:nil),
              var parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return input.fingerprint }
        parts.host = parts.host?.lowercased()
        if parts.port == (parts.scheme == "https" ? 443:80) { parts.port = nil }
        if parts.path.isEmpty { parts.path = "/" }
        return (parts.string ?? input).fingerprint
    }

    static func catalogURL(_ root: URL, page: Int, query: String = "", ids: [String] = []) throws -> URL {
        guard SubscriptionHTTP.allowed(root), (1...1000).contains(page),
              var parts = URLComponents(url:root,resolvingAgainstBaseURL:false) else { throw PrismError.denied }
        let keep = (parts.percentEncodedQuery ?? "").split(separator:"&").filter {
            !["ac","pg","wd","ids"].contains(String($0.split(separator:"=").first ?? "").lowercased())
        }
        var items = [URLQueryItem(name:"ac",value:"detail"),URLQueryItem(name:"pg",value:String(page))]
        if !query.isEmpty { items.append(.init(name:"wd",value:String(query.prefix(120)))) }
        if !ids.isEmpty { items.append(.init(name:"ids",value:ids.joined(separator:","))) }
        parts.queryItems = items
        let encoded = (parts.percentEncodedQuery ?? "").replacingOccurrences(of:"+",with:"%2B")
        parts.percentEncodedQuery = (keep.map(String.init)+[encoded]).joined(separator:"&")
        guard let url = parts.url, SubscriptionHTTP.allowed(url) else { throw PrismError.denied }
        return url
    }
    func catalog(_ endpoint: URL, page: Int, query: String) async throws -> [TVBoxVideo] {
        let url = try Self.catalogURL(endpoint,page:page,query:query)
        let client = SubscriptionHTTP(transport:http.transport)
        let response = try await client.get(url)
        let parsed = try parse(response.data,base:response.response.url ?? url)
        if !parsed.report.videos.isEmpty { return parsed.report.videos }
        // Search responses may omit the play field until a detail lookup.
        guard let obj = try? SubscriptionDocument.json(SubscriptionDocument.text(response.data)) as? ObjectMap else { return [] }
        let ids = obj.rows("list").map { $0.str("vod_id","id") }.filter(Endpoint.safeID)
        guard !ids.isEmpty else { return [] }
        let detail = try Self.catalogURL(endpoint,page:1,ids:Array(ids.prefix(20)))
        let reply = try await client.get(detail)
        return try extract(reply.data,base:reply.response.url ?? detail)
    }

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
        result.catalogs = []
        var endpoints = Set<URL>()
        func remember(_ urls: [URL]) {
            for url in urls where endpoints.count < 192 && endpoints.insert(url).inserted { result.catalogs.append(url) }
        }
        remember(root.report.catalogs)
        // Resolve repositories first. Only useful results consume the lane's
        // success budget. Independent attempt/depth caps bound dead feeds.
        var liveCount = result.videos.filter(\.live).count
        var vodCount = result.videos.count-liveCount
        for lane in 0...2 {
            let budget = [3,16,8][lane]
            var used = 0, attempts = 0
            while used < budget && attempts < budget*3 {
                try Task.checkCancellation()
                var batch = [Feed]()
                while batch.count < min(4,budget-used,budget*3-attempts),
                      let i = feeds.firstIndex(where:{ $0.lane == lane }) {
                    let feed = feeds.remove(at:i)
                    guard feed.depth < 4, visited.insert(feed.url).inserted else { result.skipped += 1; continue }
                    batch.append(feed)
                }
                if batch.isEmpty { break }
                attempts += batch.count
                let pages = await withTaskGroup(of:(Int,Child).self) { group in
                    for (i,source) in batch.enumerated() {
                        group.addTask {
                            if source.script {
                                let engine = JSSpiderEngine(http:EngineHTTP(transport:http.transport))
                                guard let found = try? await engine.discover(scriptURL:source.url)
                                else { return (i,.unreadable) }
                                return (i,.parsed(jsPage(found,base:source.url)))
                            }
                            let reply: Transport.Reply
                            do { reply = try await client.get(source.url) }
                            catch let issue as SubscriptionNetworkIssue { return (i,.network(issue)) }
                            catch { return (i,.unreadable) }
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
                for (index,child) in pages {
                    let page: Page
                    switch child {
                    case .network(let issue): result.issue = issue; result.unreadable += 1; continue
                    case .unreadable: result.unreadable += 1; continue
                    case .malformed: result.malformed += 1; continue
                    case .parsed(let value): page = value
                    }
                    result.fetched += 1
                    result.required.formUnion(page.report.required)
                    remember(page.report.catalogs)
                    result.liveFeeds += page.report.liveFeeds.filter { !result.liveFeeds.contains($0) }
                    result.android += page.report.android
                    result.jsSites += page.report.jsSites
                    result.lives += page.report.lives
                    result.skipped += page.report.skipped
                    let depth = batch[index].depth
                    for var feed in page.feeds where feed.lane >= lane {
                        guard feeds.count < 768 else { result.skipped += 1; break }
                        feed.depth = depth+1
                        feeds.append(feed)
                    }
                    let playable = page.report.videos.contains { lane == 0 || $0.live == (lane == 2) }
                    if playable || (lane == 0 && !page.feeds.isEmpty) { used += 1 }
                    for video in page.report.videos {
                        guard (video.live ? liveCount : vodCount) < 4000, seen.insert(video.url).inserted else { result.skipped += 1; continue }
                        if video.live { liveCount += 1 } else { vodCount += 1 }
                        result.videos.append(video)
                    }
                }
            }
        }
        result.skipped += feeds.count
        return result
    }
}
