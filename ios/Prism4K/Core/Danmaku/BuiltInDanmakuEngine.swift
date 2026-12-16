import Foundation

struct BuiltInDanmakuEngine {
    var api: PrismAPI?
    var custom: String = ""
    var http = EngineHTTP()
    var cache = EngineCache()

    func load(_ media: MediaKey,refresh: Bool = false) async -> [Comment] {
        await prepare(media,refresh:refresh).rows
    }
    func prepare(_ media: MediaKey,refresh: Bool = false,
                 opening: (([Comment]) async -> Void)? = nil) async -> CommentTimeline {
        let path = "Danmaku/v2-"+media.slot+".json"
        if !refresh, let saved: CommentTimeline = cache.load(path), !saved.rows.isEmpty { return saved }
        guard !Task.isCancelled else { return CommentTimeline() }
        if let api, let req = try? api.request("danmaku/comments",query:media.query.map { URLQueryItem(name:$0.key,value:$0.value) } +
            [URLQueryItem(name:"refresh",value:refresh ? "true":"false")]),
           let bytes = try? await http.transport.data(req,limit:12_582_912),
           let obj = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap, obj["is_live"] as? Bool == true {
            let result = CommentTimeline(rows:CommentTimeline.balanced(Comment.aggregated(obj)))
            if !result.rows.isEmpty && !Task.isCancelled { cache.save(result,path); return result }
        }
        async let b = try? bilibili(media)
        async let q = try? tencent(media)
        async let i = try? iqiyi(media)
        async let d = try? aggregate(media)
        let feeds = await [q,i].compactMap { $0 }
        var result = await CommentTimeline(feeds:feeds).fill(.opening,http:http)
        if !result.rows.isEmpty && !Task.isCancelled { await opening?(result.rows) }
        result = await result.fill(.spread,http:http)
        let others = await [b,d].compactMap { $0 }.flatMap { $0 }
        guard !Task.isCancelled else { return CommentTimeline() }
        if !others.isEmpty { result.rows = CommentTimeline.balanced(result.rows+others) }
        if !result.rows.isEmpty { cache.save(result,path) }
        return result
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
        let site = Transport.AnonymousPGC(http.transport)
        defer { site.close() }
        try await site.visit()
        for channel in ["media_ft","media_bangumi"] {
            let data = try await site.json(base+"/x/web-interface/search/type",
                ["search_type":channel,"keyword":m.title,"page":"1"])
            for row in data.mapAt("data").rows("result") {
                var year: Int?
                if let t = Double(row.str("pubtime")), (1...4102444800).contains(t) {
                    year = Calendar(identifier:.gregorian).component(.year,from:Date(timeIntervalSince1970:t))
                }
                guard Self.matches(row.str("title"),m,year:year), category(row.str("season_type_name"),m),
                      let id = Int(row.str("season_id")), id > 0 else { continue }
                let detail = try await site.json(base+"/pgc/view/web/season",["season_id":String(id)])
                for ep in detail.mapAt("result").rows("episodes") {
                    guard episode(ep.str("title"),m), !Self.extra(ep.str("long_title")+ep.str("badge")),
                          full((Double(ep.str("duration")) ?? 0)/1000,m), let cid = Int(ep.str("cid")), cid > 0 else { continue }
                    return CommentXML.read(try await site.xml(cid))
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
    func tencent(_ m: MediaKey) async throws -> SegmentFeed? {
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
        guard let vid = match else { return nil }
        let base = "https://dm.video.qq.com/barrage/"
        let index = try await http.json(base+"base/"+vid,headers:h)
        let rows = index.rows("segment_index") + index.mapAt("segment_index").values.compactMap { $0 as? ObjectMap }
        var seen = Set<String>()
        var parts = [SegmentFeed.Segment]()
        for row in rows {
            let name = row.str("segment_name")
            guard let start = Double(row.str("segment_start")), (0...86400000).contains(start),
                  SegmentFeed.validName(name), seen.insert(name).inserted else { continue }
            parts.append(.init(start:start/1000,name:name))
        }
        if parts.isEmpty, let names = index["segment_index"] as? [String] {
            for (n,name) in names.enumerated() where SegmentFeed.validName(name) && seen.insert(name).inserted {
                parts.append(.init(start:Double(n)*30,name:name))
            }
        }
        guard !parts.isEmpty, parts.count <= 2880 else { return nil }
        return SegmentFeed(platform:.tencent,id:vid,parts:parts.sorted { $0.start < $1.start })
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
    func iqiyi(_ m: MediaKey) async throws -> SegmentFeed? {
        let h = ["Referer":"https://www.iqiyi.com/"]
        let data = try await http.json("https://mesh.if.iqiyi.com/portal/lw/search/homePageV3",["key":m.title],headers:h)
        guard let (id,count) = iqiyiID(data,m) else { return nil }
        let parts = (0..<count).map { SegmentFeed.Segment(start:Double($0)*300,name:String($0+1)) }
        return SegmentFeed(platform:.iqiyi,id:id,parts:parts)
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
