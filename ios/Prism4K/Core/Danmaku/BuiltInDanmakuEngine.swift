import Foundation

struct BuiltInDanmakuEngine {
    var api: PrismAPI?
    var custom: String = ""
    var http = EngineHTTP()
    var cache = EngineCache()

    func load(_ media: MediaKey,refresh: Bool = false) async -> [Comment] {
        let path = "Danmaku/"+media.slot+".json"
        if !refresh, let items: [Comment] = cache.load(path), !items.isEmpty { return items }
        if let api, let req = try? api.request("danmaku/comments",query:media.query.map { URLQueryItem(name:$0.key,value:$0.value) } +
            [URLQueryItem(name:"refresh",value:refresh ? "true":"false")]),
           let bytes = try? await http.transport.data(req,limit:12_582_912),
           let obj = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap, obj["is_live"] as? Bool == true {
            let rows = sorted(Comment.aggregated(obj))
            if !rows.isEmpty { cache.save(rows,path); return rows }
        }
        async let b = try? bilibili(media)
        async let q = try? tencent(media)
        async let i = try? iqiyi(media)
        async let d = try? aggregate(media)
        let groups = await [b,q,i,d]
        let rows = sorted(groups.compactMap { $0 }.flatMap { $0 })
        if !rows.isEmpty && !Task.isCancelled { cache.save(rows,path) }
        return rows
    }
    func sorted(_ items: [Comment]) -> [Comment] {
        var seen = Set<Comment>()
        return Array(items.filter { seen.insert($0).inserted }.sorted { $0.timeSec < $1.timeSec }.prefix(60000))
    }

    static func extra(_ value: String) -> Bool {
        value.capture(#"解说|速看|影评|剪辑|混剪|预告|花絮|盘点|反应|reaction|幕后|番外|彩蛋|精编|特别篇|trailer|短视频|\b(PV\d*|OP|ED)\b"#) != nil
    }
    static func matches(_ name: String,_ media: MediaKey,year: Int? = nil) -> Bool {
        let clean = name.replacingPattern("<[^>]+>")
        guard !extra(clean), !media.title.normalizedTitle.isEmpty else { return false }
        if let year, year > 0, let y = media.year, Double(year) != Double(y) { return false }
        let stripped = clean.replacingPattern("(普通话版|国语版|原声版|粤语版)$").normalizedTitle
        if stripped == media.title.normalizedTitle { return (media.season ?? 1) <= 1 }
        let n = media.season ?? 1
        guard media.series else { return false }
        var labels = ["第\(n)季","season\(n)","s\(n)"]
        if (1...10).contains(n) { labels.append("第"+String(Array("一二三四五六七八九十")[n-1])+"季") }
        return labels.contains { stripped == media.title.normalizedTitle+$0 }
    }
    private func episode(_ label: String,_ m: MediaKey) -> Bool {
        guard !Self.extra(label) else { return false }
        if !m.series { return true }
        let number = label.capture(#"(?:^0*|第\s*|EP?\s*)(\d+)(?:$|[集话\s])"#,1).flatMap(Int.init)
        return number == (m.episode ?? 1)
    }
    private func category(_ name: String,_ m: MediaKey) -> Bool {
        if !m.series { return name.contains("电影") }
        return ["电视剧","动漫","番剧","国创","纪录片","少儿","综艺"].contains(where:name.contains)
    }
    private func full(_ duration: Double,_ m: MediaKey) -> Bool {
        duration >= (m.series ? 900:3600) && duration <= 86400
    }
    private func bilibili(_ m: MediaKey) async throws -> [Comment] {
        let base = "https://api.bilibili.com"
        let headers = ["Referer":"https://www.bilibili.com/"]
        for channel in ["media_ft","media_bangumi"] {
            guard let data = try? await http.json(base+"/x/web-interface/search/type",
                ["search_type":channel,"keyword":m.title,"page":"1"],headers:headers) else { continue }
            for row in data.mapAt("data").rows("result") {
                var year: Int?
                if let t = Double(row.str("pubtime")), (1...4102444800).contains(t) {
                    year = Calendar(identifier:.gregorian).component(.year,from:Date(timeIntervalSince1970:t))
                }
                guard Self.matches(row.str("title"),m,year:year), category(row.str("season_type_name"),m),
                      let id = Int(row.str("season_id")), id > 0 else { continue }
                let detail = try await http.json(base+"/pgc/view/web/season",["season_id":String(id)],headers:headers)
                for ep in detail.mapAt("result").rows("episodes") {
                    guard episode(ep.str("title"),m), !Self.extra(ep.str("long_title")+ep.str("badge")),
                          full((Double(ep.str("duration")) ?? 0)/1000,m), let cid = Int(ep.str("cid")), cid > 0 else { continue }
                    return CommentXML.read(try await http.bytes("https://comment.bilibili.com/\(cid).xml",headers:headers))
                }
            }
        }
        return []
    }
    func vid(_ data: ObjectMap,_ m: MediaKey) -> String? {
        for row in data.mapAt("data").mapAt("normalList").rows("itemList") {
            let video = row.mapAt("videoInfo")
            guard row.mapAt("doc").str("dataType") == "2", category(video.str("typeName"),m),
                  Self.matches(video.str("title"),m,year:Int(video.str("year"))) else { continue }
            for site in video.rows("episodeSites")+video.rows("playSites")
                where site.str("enName") == "qq" || site.str("showName").contains("腾讯视频") {
                for ep in site.rows("episodeInfoList") {
                    let duration = ep.str("duration").split(separator:":").reduce(0.0) { $0*60+(Double($1) ?? 0) }
                    guard full(duration,m), episode(ep.str("title"),m), !Self.extra(ep.str("rawTags")),
                          let id = ep.str("id").capture("^[a-z0-9]{11}$") else { continue }
                    return id
                }
            }
        }
        return nil
    }
    private func tencent(_ m: MediaKey) async throws -> [Comment] {
        let url = "https://pbaccess.video.qq.com/trpc.videosearch.mobile_search.HttpMobileRecall/MbSearchHttp"
        let h = ["Referer":"https://v.qq.com/"]
        var match: String?
        let queries = m.series ? [m.title,m.title+" 电视剧",m.title+" 动漫"] : [m.title]
        for query in queries {
            try Task.checkCancellation()
            let info = try await http.json(url,["query":query,"pageNo":"1","pageSize":"10"],headers:h)
            match = vid(info,m)
            if match != nil { break }
        }
        guard let vid = match else { return [] }
        let base = "https://dm.video.qq.com/barrage/"
        let index = try await http.json(base+"base/"+vid,headers:h)
        let rows = index.rows("segment_index") + index.mapAt("segment_index").values.compactMap { $0 as? ObjectMap }
        let names = rows.sorted { (Double($0.str("segment_start")) ?? 0) < (Double($1.str("segment_start")) ?? 0) }
            .map { $0.str("segment_name") } + (index["segment_index"] as? [String] ?? [])
        let valid = names.filter { $0.capture(#"^[a-z0-9_.-]{1,128}$"#) != nil && !$0.contains("..") }
        return await sampled(Array(valid.prefix(600))) { name in
            let data = try await http.json(base+"segment/\(vid)/"+name,headers:h)
            return Comment.tencent(data)
        }
    }
    // Bound mobile prefetch cost and sample the whole runtime, as Stage 4.2
    // does. Never present the sampled row count as an entire platform count.
    private func sampled<T>(_ parts: [T],fetch: @escaping (T) async throws -> [Comment]) async -> [Comment] {
        await withTaskGroup(of:[Comment].self) { group in
            let limit = min(6,parts.count)
            for n in 0..<limit {
                let index = n*(parts.count-1)/max(1,limit-1)
                group.addTask { (try? await fetch(parts[index])) ?? [] }
            }
            var result = [Comment]()
            for await rows in group { result += rows.prefix(5000) }
            return result
        }
    }
    func iqiyiID(_ data: ObjectMap,_ m: MediaKey) -> (String,Int)? {
        for row in data.mapAt("data").rows("templates") {
            let album = row["albumInfo"] as? ObjectMap ?? row.mapAt("videoInfo")
            let year = album.str("year")+album.mapAt("year").str("value")
            guard category(album.str("channel"),m), Self.matches(album.str("title","name"),m,year:Int(year.prefix(4))) else { continue }
            for ep in m.series ? album.rows("videos") : [album] {
                let no = ep.str("number","episodeNum","order")
                guard episode(no.isEmpty ? ep.str("title"):no,m), !Self.extra(ep.str("title")),
                      ep.str("playUrl").capture("third_play_url|redirect.html") == nil,
                      let id = ep.str("tvId","qipuId","id").capture("^[0-9]{4,20}$") else { continue }
                var duration = Double(ep.str("duration")) ?? 0
                if duration > 100000 { duration /= 1000 }
                guard full(duration,m) else { continue }
                return (id,Int(ceil(duration/300)))
            }
        }
        return nil
    }
    private func iqiyi(_ m: MediaKey) async throws -> [Comment] {
        let h = ["Referer":"https://www.iqiyi.com/"]
        let data = try await http.json("https://mesh.if.iqiyi.com/portal/lw/search/homePageV3",["key":m.title],headers:h)
        guard let (id,count) = iqiyiID(data,m) else { return [] }
        return await sampled(Array(1...count)) { n in
            let url = "https://cmts.iqiyi.com/bullet/\(id.suffix(4).prefix(2))/\(id.suffix(2))/\(id)_300_\(n).z"
            return CommentXML.read(try await http.bytes(url,headers:h),offset:Double(n-1)*300)
        }
    }
    private func aggregate(_ m: MediaKey) async throws -> [Comment] {
        guard !custom.isEmpty, let base = BuiltInTVBoxImporter.webURL(custom), base.query == nil else { return [] }
        let url = base.appendingPathComponent("api/v2")
        var q = m.query
        q["anime"] = q.removeValue(forKey:"title")
        let data = try await http.json(url.appendingPathComponent("search/episodes").absoluteString,q)
        for anime in data.rows("animes")+data.mapAt("data").rows("animes") {
            guard Self.matches(anime.str("animeTitle","title"),m,year:Int(anime.str("year"))) else { continue }
            for ep in anime.rows("episodes") {
                let id = ep.str("episodeId","episode_id")
                guard Endpoint.safeID(id), episode(ep.str("episodeNumber","episodeTitle"),m),
                      !Self.extra(ep.str("episodeTitle")) else { continue }
                let obj = try await http.json(url.appendingPathComponent("comment/"+id).absoluteString,["withRelated":"true"])
                return Comment.aggregated(obj,custom:true)
            }
        }
        return []
    }
}
