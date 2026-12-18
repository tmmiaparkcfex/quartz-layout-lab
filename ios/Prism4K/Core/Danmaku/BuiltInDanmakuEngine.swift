import Foundation

/// 内置全网聚合弹幕引擎（弹弹play / danmu_api v2）。
///
/// 每次开播严格只发 1 次 search + 1 次 comment（防 429），公网 http/https 均可，
/// 单响应上限 16 MB；结果落盘缓存 24 小时，按时间轴匀流后交给播放器。
/// 旧版 B 站 / 腾讯 / 爱奇艺直连分段爬取不再参与生产加载路径。
struct BuiltInDanmakuEngine {
    static let baseURL = "http://dmapi.aiemby.vip:16661"
    static let maxBytes = 16 * 1024 * 1024
    static let cacheHours = 24

    var http = EngineHTTP()
    var cache = EngineCache()
    var base = baseURL

    struct Pick {
        let id: String
        let title: String
        let platform: String
    }

    func load(_ media: MediaKey,refresh: Bool = false) async -> [Comment] {
        await prepare(media,refresh:refresh).rows
    }

    func prepare(_ media: MediaKey,refresh: Bool = false,
                 opening: (([Comment]) async -> Void)? = nil) async -> CommentTimeline {
        let path = "Danmaku/v4-\(media.slot).json"
        if !refresh, let saved: CommentTimeline = cache.load(path), !saved.rows.isEmpty,
           saved.isFresh(hours:Self.cacheHours) { return saved }
        guard !Task.isCancelled else { return CommentTimeline() }

        do {
            // 1) 搜索（仅一次）
            let search = try await http.json(
                base + "/api/v2/search/episodes",
                ["anime": Self.cleanTitle(media.title)],
                limit:Self.maxBytes, allowPlainHTTP:true)
            guard let pick = Self.best(
                search.rows("animes") + search.mapAt("data").rows("animes"), media) else {
                return CommentTimeline()
            }
            // 2) 弹幕（仅一次）
            let detail = try await http.json(
                base + "/api/v2/comment/" + pick.id,
                limit:Self.maxBytes, allowPlainHTTP:true)
            let rows = Self.sample(Comment.danmuAPI(detail,platform:pick.platform))
            guard !rows.isEmpty else { return CommentTimeline() }
            var result = CommentTimeline(rows:rows)
            result.source = pick.platform
            await opening?(rows)
            cache.save(result,path)
            return result
        } catch PrismError.busy {
            return CommentTimeline(busy:true)
        } catch {
            return CommentTimeline()
        }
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
        s = s.replacingPattern(#"^\s*\[[^\]]+\]\s*"#,with:"")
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

    private func episode(_ label: String,_ m: MediaKey) -> Bool {
        guard !Self.extra(label) else { return false }
        if !m.series { return true }
        let number = label.capture(#"(?:^0*|第\s*|EP?\s*)(\d+)(?:$|[集话\s])"#,1).flatMap(Int.init)
        return number == (m.episode ?? 1)
    }

    static func best(_ animes: [ObjectMap],_ media: MediaKey) -> Pick? {
        var chosen: Pick?
        var chosenRank = Int.max
        for anime in animes {
            let title = anime.str("animeTitle","title")
            let year = Int(title.capture(#"\((\d{4})\)"#,1) ?? "")
            guard matches(title,media,year:year) else { continue }
            let platform = DanmuPlatform.name(
                title.capture(#"\[([^\]]+)\]"#,1) ?? title.capture(#"from\s+([a-z0-9_]+)"#,1) ?? "")
            let rank = DanmuPlatform.rank(platform)
            let engine = BuiltInDanmakuEngine()
            for ep in anime.rows("episodes") {
                let label = ep.str("episodeNumber","episodeTitle")
                let id = ep.str("episodeId","episode_id")
                guard Endpoint.safeID(id), engine.episode(label,media) else { continue }
                if rank < chosenRank {
                    chosenRank = rank
                    chosen = Pick(id:id,title:title,platform:platform)
                }
            }
        }
        return chosen
    }

    /// 超密弹幕匀流：每秒最多 14 条、全片上限 1 万条，优先彩色并去重刷屏文本。
    static func sample(_ values: [Comment],perSecond: Int = 14,cap: Int = 10_000) -> [Comment] {
        let ordered = values.sorted { $0.timeSec < $1.timeSec }
        var seen = Set<String>()
        var buckets: [Int:[Comment]] = [:]
        for c in ordered {
            let key = c.text.replacingPattern(#"\s+"#,with:"")
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            buckets[Int(c.timeSec),default:[]].append(c)
        }
        var result: [Comment] = []
        for second in buckets.keys.sorted() {
            let items = buckets[second]!
            let colored = items.filter { $0.colorRGB != 0xffffff }
            let plain = items.filter { $0.colorRGB == 0xffffff }
            result.append(contentsOf:Array((colored+plain).prefix(max(1,perSecond))))
        }
        return result.count > cap ? CommentTimeline.sample(result,limit:cap) : result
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
                    guard duration >= (m.series ? 900:3600), episode(ep.str("title"),m),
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
                guard episode(no.isEmpty ? ep.str("title"):no,m),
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
