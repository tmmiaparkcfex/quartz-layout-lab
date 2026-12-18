import Foundation
import enum PrismCloudDriveKit.SHA256

/// The public bundle deliberately has no service address.
struct BuiltInDanmakuEngine {
    static let maxBytes = 16 * 1024 * 1024
    static let cacheHours = 24

    let http: EngineHTTP
    let cache: EngineCache
    private let base: String?
    var available: Bool { base != nil }

    init(http: EngineHTTP = EngineHTTP(), cache: EngineCache = EngineCache(),
         base: String? = Bundle.main.object(forInfoDictionaryKey:"PrismDanmakuBaseURL") as? String) {
        self.http = http
        self.cache = cache
        self.base = Self.validated(base,fixture:http.transport.protocols != nil)
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(Data(value.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    private static func validated(_ value: String?,fixture: Bool) -> String? {
        guard let value, let parts = URLComponents(string:value), let url = parts.url, Endpoint.valid(url),
              let scheme = parts.scheme, let host = parts.host, parts.query == nil,
              !value.contains("\\"), !value.contains("%") else { return nil }
        let origin = scheme+"://"+host+(parts.port.map { ":\($0)" } ?? "")
        let mock = fixture && origin == "https://danmu.test"
        guard mock || digest(origin) == "94b7e2d9f129155a96c0496f1d9e71a147ad01afd124044e8123dc06f01a2039" else { return nil }
        let clean = value.hasSuffix("/") ? String(value.dropLast()):value
        if mock && clean == origin { return origin }
        let prefix = String(clean.dropFirst(origin.count+1))
        guard Endpoint.safeID(prefix), clean == origin+"/"+prefix else { return nil }
        return clean
    }

    struct Pick: Codable, Hashable {
        let id: String
        let title: String
        let platform: String
    }

    private struct Index: Codable {
        let picks: [Pick]
        let date: Date
    }

    private func request(_ path: String,query: String? = nil) async throws -> ObjectMap {
        try Task.checkCancellation()
        guard let base, var parts = URLComponents(string:base+path) else { throw PrismError.denied }
        if let query {
            parts.queryItems = [URLQueryItem(name:"anime",value:query)]
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        }
        guard let url = parts.url else { throw PrismError.denied }
        #if canImport(Network)
        // One bounded hop with public-address validation, no redirect, retries,
        // cookie store or ATS policy change. Never forward this URL to other sources.
        if http.transport.protocols == nil {
            let reply = try await PublicGET().read(url,limit:Self.maxBytes,range:nil)
            try Task.checkCancellation()
            if reply.code == 429 { throw PrismError.busy }
            guard reply.code == 200,
                  let json = try JSONSerialization.jsonObject(with:reply.data) as? ObjectMap
            else { throw PrismError.denied }
            return json
        }
        #endif
        return try await http.json(url.absoluteString,limit:Self.maxBytes,allowPlainHTTP:true)
    }

    func load(_ media: MediaKey,refresh: Bool = false) async -> [Comment] {
        await prepare(media,refresh:refresh).rows
    }

    private func search(_ media: MediaKey,manual: Bool) async throws -> [Pick] {
        let query = manual ? media.title : Self.cleanTitle(media.title)
        guard let title = query.nonEmpty, title.count <= 180 else { return [] }
        let result = try await request("/api/v2/search/episodes",query:title)
        try Task.checkCancellation()
        return Self.candidates(result.rows("animes")+result.mapAt("data").rows("animes"),media,manual:manual)
    }

    func searchCandidates(_ query: String,season: Int?,episode: Int?) async throws -> [Pick] {
        try await search(MediaKey(title:query,season:season,episode:episode),manual:true)
    }

    func prepare(_ media: MediaKey,refresh: Bool = false,
                 opening: (([Comment]) async -> Void)? = nil) async -> CommentTimeline {
        guard available, !Task.isCancelled else { return CommentTimeline() }
        // v4 timelines have neither per-platform IDs nor windowed sampling.
        let path = "Danmaku/v5-\(media.slot)-index.json"
        do {
            let picks: [Pick]
            if !refresh, let index: Index = cache.load(path), !index.picks.isEmpty,
               (0..<Double(Self.cacheHours*3600)).contains(Date().timeIntervalSince(index.date)),
               index.picks.allSatisfy({ Endpoint.safeID($0.id) }) {
                picks = index.picks
            } else {
                picks = try await search(media,manual:false)
                try Task.checkCancellation()
                if !picks.isEmpty { cache.save(Index(picks:picks,date:Date()),path) }
            }
            guard let pick = picks.first else { return CommentTimeline() }
            var result = await detail(pick,media:media,refresh:refresh)
            try Task.checkCancellation()
            result.picks = picks
            if !result.rows.isEmpty { await opening?(result.rows) }
            try Task.checkCancellation()
            return result
        } catch PrismError.busy {
            return CommentTimeline(busy:true)
        } catch { return CommentTimeline() }
    }

    func loadCandidate(_ pick: Pick,media: MediaKey) async -> CommentTimeline {
        await detail(pick,media:media,refresh:false)
    }

    private func detail(_ pick: Pick,media: MediaKey,refresh: Bool) async -> CommentTimeline {
        guard available, Endpoint.safeID(pick.id), !Task.isCancelled else { return CommentTimeline() }
        let key = Self.digest(pick.id+"|"+pick.platform+"|"+pick.title)
        let path = "Danmaku/v5-\(media.slot)-\(key).json"
        if !refresh, let saved: CommentTimeline = cache.load(path), saved.selected == pick,
           !saved.rows.isEmpty, saved.feeds.isEmpty, saved.isFresh(hours:Self.cacheHours) { return saved }
        do {
            let data = try await request("/api/v2/comment/"+pick.id)
            try Task.checkCancellation()
            let parsed = Comment.danmuAPI(data,platform:pick.platform)
            let rows = Self.sample(parsed)
            try Task.checkCancellation()
            guard !rows.isEmpty else { return CommentTimeline() }
            let result = CommentTimeline(rows:rows,source:pick.platform,picks:[pick],selected:pick,inputCount:parsed.count)
            cache.save(result,path)
            return result
        } catch PrismError.busy {
            return CommentTimeline(busy:true)
        } catch { return CommentTimeline() }
    }

    // MARK: - 标题清洗 / 平台后缀剥离 / 精准匹配

    /// 从 ReleaseName 去掉画质、季集、字幕组与编码噪声后再发搜索。
    static func cleanTitle(_ title: String) -> String {
        var s = title.replacingPattern(#"<[^>]+>"#,with:" ")
        s = s.replacingPattern(
            #"(?i)\b(2160p|1080p|4k|uhd|hdr10?\+?|dv|dolby.?vision|remux|bluray|web-?dl|x265|h265|hevc|h264|10bit|atmos|truehd|dts|aac)\b"#,
            with:" ")
        s = s.replacingPattern(#"(?i)\b(s\d{1,2}(?:e\d{1,2})?|第\s*\d+\s*[集季]|season\s*\d+)\b"#,with:" ")
        s = s.replacingPattern(#"[\[\(【][^\]\)】]{0,24}[\]\)】]"#,with:" ")
        s = s.replacingPattern(#"[—–\-_|]+"#,with:" ")
        return s.replacingPattern(#"\s+"#,with:" ").trimmingCharacters(in:.whitespacesAndNewlines)
    }

    /// 剥离 danmu_api 返回的 `(年份)` / `【...】` / `from xxx` / `[平台]` 后缀。
    static func normalize(_ name: String) -> String {
        var s = name.replacingPattern("<[^>]+>",with:" ")
        s = s.replacingPattern(#"(?i)\bfrom\s+[a-z0-9_]+"#,with:" ")
        s = s.replacingPattern(#"^\s*\[[^\]]+\]\s*|\s*\[[^\]]+\]\s*$"#,with:"")
        s = s.replacingPattern(#"【[^】]*】"#,with:" ")
        s = s.replacingPattern(#"\s*\(\d{4}\)\s*"#,with:" ")
        s = s.replacingPattern(#"^\s*第\s*\d+\s*集\s*(正片|完整版)?\s*"#,with:" ")
        return s.replacingPattern(#"\s+"#,with:" ").trimmingCharacters(in:.whitespacesAndNewlines).normalizedTitle
    }

    static func extra(_ value: String) -> Bool {
        value.capture(#"解说|速看|影评|剪辑|混剪|预告|花絮|盘点|反应|reaction|幕后|番外|彩蛋|精编|特别篇|trailer|短视频|\b(PV\d*|OP|ED)\b"#) != nil
    }

    static func matches(_ name: String,_ media: MediaKey,year: Int? = nil) -> Bool {
        let clean = normalize(name)
        guard !extra(clean), !media.title.normalizedTitle.isEmpty else { return false }
        if let year, year > 0, let y = media.year, abs(year-y) > 1 { return false }
        if BuiltInTMDBScraper.titleKey(clean) == BuiltInTMDBScraper.titleKey(media.title) {
            return (media.season ?? 1) <= 1
        }
        let n = media.season ?? 1
        guard media.series else { return false }
        var labels = ["第\(n)季","season\(n)","s\(n)"]
        if (1...10).contains(n) { labels.append("第"+String(Array("一二三四五六七八九十")[n-1])+"季") }
        return labels.contains { BuiltInTMDBScraper.titleKey(clean) == BuiltInTMDBScraper.titleKey(media.title+$0) }
    }

    private static func episode(_ label: String,_ m: MediaKey) -> Bool {
        guard !Self.extra(label) else { return false }
        if !m.series { return true }
        let number = label.capture(#"(?:^0*|第\s*|EP?\s*)(\d+)(?:$|[集话\s])"#,1).flatMap(Int.init)
        return number == (m.episode ?? 1)
    }

    static func best(_ animes: [ObjectMap],_ media: MediaKey) -> Pick? {
        candidates(animes,media,manual:false).first
    }

    static func siblings(of pick: Pick,in results: [Pick]) -> [Pick] {
        let name = normalize(pick.title)
        let year = pick.title.capture(#"\((\d{4})\)"#,1)
        return results.filter {
            normalize($0.title) == name && $0.title.capture(#"\((\d{4})\)"#,1) == year
        }
    }

    static func candidates(_ animes: [ObjectMap],_ media: MediaKey,manual: Bool) -> [Pick] {
        var picks = [Pick]()
        var seen = Set<String>()
        for anime in animes {
            let title = anime.str("animeTitle","title").replacingPattern("<[^>]+>")
            guard !title.isEmpty, title.count <= 256, !extra(title), !title.contains("://") else { continue }
            let year = Int(title.capture(#"\((\d{4})\)"#,1) ?? "")
            if !manual && !matches(title,media,year:year) { continue }
            if manual, let n = media.season {
                let name = normalize(title)
                let season = name.capture(#"(?:season|s)(\d+)$"#,1) ?? name.capture(#"第(\d+)季$"#,1)
                if let season, Int(season) != n { continue }
                if let numeral = name.capture(#"第([一二三四五六七八九十])季$"#,1),
                   let i = Array("一二三四五六七八九十").firstIndex(of:Character(numeral)), i+1 != n { continue }
            }
            let raw = title.capture(#"from\s+([a-z0-9_]+)"#,1)
                ?? title.capture(#"\[([^\]]+)\]"#,1) ?? anime.str("platform","source")
            let platform = DanmuPlatform.name(raw).nonEmpty ?? "聚合"
            guard platform.count <= 32, platform.capture(#"^[\p{L}\p{N}_. -]+$"#) != nil else { continue }
            let key = manual ? "\(normalize(title))|\(year ?? 0)|\(platform)" : platform
            guard !seen.contains(key) else { continue }
            for ep in anime.rows("episodes") {
                let id = ep.str("episodeId","episode_id")
                guard Endpoint.safeID(id), !extra(ep.str("episodeTitle")),
                      episode(ep.str("episodeNumber","episodeTitle"),media) else { continue }
                seen.insert(key)
                picks.append(Pick(id:id,title:title,platform:platform))
                break
            }
        }
        return picks.sorted { DanmuPlatform.rank($0.platform) < DanmuPlatform.rank($1.platform) }
    }

    /// Prefer color within a 10s repeat window and each 1s budget, then restore
    /// chronological order (the renderer seeks using a binary search).
    static func sample(_ values: [Comment],perSecond: Int = 14,cap: Int = 10_000) -> [Comment] {
        guard perSecond > 0, cap > 0 else { return [] }
        let ordered = values.sorted { $0.timeSec < $1.timeSec }
        var result = [Comment]()
        var start = 0
        while start < ordered.count {
            if Task.isCancelled { return [] }
            let window = Int(ordered[start].timeSec/10)
            var seen = Set<String>()
            var counts = [Int:Int]()
            var end = start
            while end < ordered.count && Int(ordered[end].timeSec/10) == window { end += 1 }
            for colored in [true,false] {
                for row in ordered[start..<end] where (row.colorRGB != 0xffffff) == colored {
                    let second = Int(row.timeSec)
                    guard counts[second,default:0] < min(perSecond,14) else { continue }
                    let key = row.text.filter { !$0.isWhitespace }.lowercased()
                    guard !key.isEmpty, seen.insert(key).inserted else { continue }
                    counts[second,default:0] += 1
                    result.append(row)
                }
            }
            start = end
        }
        let limit = min(cap,10_000)
        if result.count > limit {
            let colors = CommentTimeline.sample(result.filter { $0.colorRGB != 0xffffff },limit:limit)
            result = colors + CommentTimeline.sample(result.filter { $0.colorRGB == 0xffffff },limit:limit-colors.count)
        }
        return result.sorted { $0.timeSec < $1.timeSec }
    }

    // MARK: - 旧协议解析器（仅保留给历史 schema 单测，生产加载路径已不再调用）

    func vid(_ data: ObjectMap,_ m: MediaKey) -> String? {
        for row in data.mapAt("data").mapAt("normalList").rows("itemList") {
            let video = row.mapAt("videoInfo")
            guard row.mapAt("doc").str("dataType") == "2",
                  Self.matches(video.str("title"),m,year:Int(video.str("year"))) else { continue }
            for site in video.rows("episodeSites")+video.rows("playSites")
                where site.str("enName") == "qq" || site.str("showName").contains("腾讯视频") {
                for ep in site.rows("episodeInfoList") {
                    let duration = ep.str("duration").split(separator:":").reduce(0.0) { $0*60+(Double($1) ?? 0) }
                    guard duration >= (m.series ? 900:3600), Self.episode(ep.str("title"),m),
                          let id = ep.str("id").capture("^[a-z0-9]{11}$") else { continue }
                    return id
                }
            }
        }
        return nil
    }

    func iqiyiID(_ data: ObjectMap,_ m: MediaKey) -> (String,Int)? {
        for row in data.mapAt("data").rows("templates") {
            let album = row["albumInfo"] as? ObjectMap ?? row.mapAt("videoInfo")
            let year = album.str("year")+album.mapAt("year").str("value")
            guard Self.matches(album.str("title","name"),m,year:Int(year.prefix(4))) else { continue }
            for ep in m.series ? album.rows("videos") : [album] {
                let no = ep.str("number","episodeNum","order")
                guard Self.episode(no.isEmpty ? ep.str("title"):no,m),
                      let id = ep.str("tvId","qipuId","id").capture("^[0-9]{4,20}$") else { continue }
                var duration = Double(ep.str("duration")) ?? 0
                if duration > 100000 { duration /= 1000 }
                guard duration >= (m.series ? 900:3600) else { continue }
                return (id,Int(ceil(duration/300)))
            }
        }
        return nil
    }
}
