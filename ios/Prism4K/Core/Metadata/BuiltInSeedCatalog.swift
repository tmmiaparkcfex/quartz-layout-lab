import Foundation

// Original illustrated edition. Only exact, known filenames are resolved in
// Bundle.main. No file URLs or paths supplied by the backend are ever opened.
enum BuiltInSeedCatalog {
    private static let rows: [(Int,String,String,String,Int,Double,[String])] = [
        (157336,"movie","星际穿越","Interstellar",2014,8.5,["科幻","冒险"]),
        (438631,"movie","沙丘","Dune",2021,7.8,["科幻","冒险"]),
        (27205,"movie","盗梦空间","Inception",2010,8.4,["科幻","动作","悬疑"]),
        (286217,"movie","火星救援","The Martian",2015,7.7,["科幻","冒险"]),
        (354912,"movie","寻梦环游记","Coco",2017,8.2,["动画","家庭"]),
        (129,"movie","千与千寻","Spirited Away",2001,8.5,["动画","奇幻"]),
        (515042,"movie","徒手攀岩","Free Solo",2018,7.9,["纪录片","冒险"]),
        (68595,"tv","地球脉动 第二季","Planet Earth II",2016,8.7,["纪录片","自然"]),
        (1396,"tv","绝命毒师","Breaking Bad",2008,9.0,["剧情","犯罪"]),
        (19885,"tv","神探夏洛克","Sherlock",2010,8.5,["悬疑","犯罪"]),
        (87108,"tv","切尔诺贝利","Chernobyl",2019,8.7,["剧情","历史"]),
        (70523,"tv","暗黑","Dark",2017,8.4,["科幻","悬疑"])
    ]
    static let films: [Movie] = rows.enumerated().map { index, row in
        var item = Movie(tmdb_id:row.0,media_type:row.1,title:row.2,original_title:row.3)
        item.poster_url = "prism-art-\(index)"
        item.year = row.4
        item.rating = row.5
        item.genres = row.6
        item.catalogSource = "seed"
        return item
    }
    static let names = Set(films.compactMap(\.poster_url))
    static let home = Home(hero_banners:Array(films.prefix(4)),shelves:[
        Shelf(id:"seed-films",title:"电影精选",items:Array(films.prefix(7))),
        Shelf(id:"seed-series",title:"剧集精选",items:Array(films.dropFirst(7)))
    ])
}

extension Movie {
    var referenceOnly: Bool { localID == nil && (catalogSource == "seed" || doubanID != nil) }
    var displaySource: String? {
        if doubanID != nil { return "豆瓣 · 资料" }
        if catalogSource == "seed" { return "精选 · TMDB 评分" }
        if catalogSource == "tmdb" { return "TMDB 资料" }
        return nil
    }
}

struct PublicDiscovery {
    var http = EngineHTTP()
    static func cover(_ url: URL) -> Bool {
        guard url.scheme == "https", Endpoint.valid(url), url.port == nil,
              url.query == nil, let host = url.host?.lowercased() else { return false }
        return host.capture(#"^img[0-9]*\.doubanio\.com$"#) != nil && url.path.hasPrefix("/view/photo/")
    }
    func hot(_ type: String) async -> Shelf? {
        let series = type == "tv"
        let query = ["type":type,"tag":"热门","sort":"recommend","page_limit":"20","page_start":"0"]
        guard let page = try? await http.json("https://movie.douban.com/j/search_subjects",query,
            headers:["User-Agent":"Prism4K/3.3 (iPhone; iOS) URLSession"]) else { return nil }
        var seen = Set<Int>()
        var items = [Movie]()
        for row in page.rows("subjects").prefix(20) {
            let name = row.str("title").trimmingCharacters(in:.whitespacesAndNewlines)
            guard !name.isEmpty, let id = Int(row.str("id")), id > 0,
                  let url = URL(string:row.str("cover")), Self.cover(url), seen.insert(id).inserted else { continue }
            // Never use a Douban subject number as a TMDB lookup or playback ID.
            var movie = Movie(tmdb_id:0,media_type:type,title:String(name.prefix(160)))
            movie.doubanID = id
            movie.poster_url = url.absoluteString
            movie.year = Int(row.str("year"))
            if let rating = Double(row.str("rate")), (0.1...10).contains(rating) { movie.rating = rating }
            items.append(movie)
        }
        return items.isEmpty ? nil : Shelf(id:"douban-"+type,title:series ? "热门剧集":"热门电影",items:items)
    }
}
