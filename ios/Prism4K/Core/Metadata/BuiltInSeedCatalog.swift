import Foundation

// Original illustrated edition. Only exact, known filenames are resolved in
// Bundle.main. No file URLs or paths supplied by feeds are ever opened.
enum BuiltInSeedCatalog {
    private struct Seed {
        let id: Int
        let type: String
        let title: String
        let original: String
        let year: Int
        let rating: Double
        let genres: [String]
        let overview: String
        let director: String
        let runtime: Int
        let palette: [String]
    }
    private static let rows: [Seed] = [
        Seed(id:157336,type:"movie",title:"星际穿越",original:"Interstellar",year:2014,rating:8.5,
             genres:["科幻","冒险"],
             overview:"近未来的地球黄沙遍野、作物枯萎。前宇航员库珀告别年幼的女儿，与科学家团队穿越土星附近的虫洞，在时间被极度拉伸的陌生星系里寻找人类新的家园。",
             director:"克里斯托弗·诺兰",runtime:169,palette:["#1B2A4A","#5C8DFF","#D9B26F"]),
        Seed(id:438631,type:"movie",title:"沙丘",original:"Dune",year:2021,rating:7.8,
             genres:["科幻","冒险"],
             overview:"厄拉科斯星球盛产宇宙中最珍贵的香料，也埋藏着古老的沙虫与秘密。少年保罗随家族接管这颗沙漠星球，在阴谋与预言之间踏上成为救世主的命运之路。",
             director:"丹尼斯·维伦纽瓦",runtime:155,palette:["#6B4423","#D99A5B","#E8D6B8"]),
        Seed(id:27205,type:"movie",title:"盗梦空间",original:"Inception",year:2010,rating:8.4,
             genres:["科幻","动作","悬疑"],
             overview:"道姆·柯布是潜入他人梦境窃取机密的顶尖盗贼。为了回到孩子身边，他接下最后一单几乎不可能完成的任务：在目标的潜意识深处植入一个念头。",
             director:"克里斯托弗·诺兰",runtime:148,palette:["#1D3140","#4F95B8","#C4D7E0"]),
        Seed(id:286217,type:"movie",title:"火星救援",original:"The Martian",year:2015,rating:7.7,
             genres:["科幻","冒险"],
             overview:"宇航员马克·沃特尼在一场沙尘暴中被同伴误认为遇难，独自遗留在火星。他只能利用有限的补给和植物学知识种土豆求生，并等待地球展开一场跨越星球的营救。",
             director:"雷德利·斯科特",runtime:144,palette:["#8C3B21","#D97C4A","#E7C9A9"]),
        Seed(id:354912,type:"movie",title:"寻梦环游记",original:"Coco",year:2017,rating:8.2,
             genres:["动画","家庭"],
             overview:"热爱音乐的小男孩米格误入亡灵世界，在寻找家族真相的旅途中结识了落魄乐手埃克托。他必须在日出前得到亲人的祝福，才能回到人间继续追逐梦想。",
             director:"李·昂克里奇",runtime:105,palette:["#F28C28","#7A3E9D","#FFD166"]),
        Seed(id:129,type:"movie",title:"千与千寻",original:"Spirited Away",year:2001,rating:8.5,
             genres:["动画","奇幻"],
             overview:"十岁女孩千寻随父母误入一座神灵沐浴的异世界，父母因贪吃变成猪。为了救回家人，她在汤婆婆的汤屋工作，学着勇敢、勤劳并记住自己的名字。",
             director:"宫崎骏",runtime:125,palette:["#2E6F6A","#7BC8B8","#E6C27A"]),
        Seed(id:515042,type:"movie",title:"徒手攀岩",original:"Free Solo",year:2018,rating:7.9,
             genres:["纪录片","冒险"],
             overview:"纪录片镜头跟随攀岩者亚历克斯·霍诺德，记录他历经多年准备、无任何保护绳攀登约九百米高酋长岩的全过程，也呈现极限梦想与亲密关系之间的拉扯。",
             director:"金国威 / 伊丽莎白·柴·瓦沙瑞莉",runtime:100,palette:["#455A64","#E07A3F","#C9D6DC"]),
        Seed(id:68595,type:"tv",title:"地球脉动 第二季",original:"Planet Earth II",year:2016,rating:8.7,
             genres:["纪录片","自然"],
             overview:"从繁华都市到极地冰原，镜头以近距离视角记录岛屿、山脉、丛林、沙漠和城市中动物的生存故事，展现自然世界令人屏息的美与残酷。",
             director:"阿拉斯泰尔·福瑟吉尔",runtime:50,palette:["#1E4D3A","#7FB069","#E6D5A8"]),
        Seed(id:1396,type:"tv",title:"绝命毒师",original:"Breaking Bad",year:2008,rating:9.0,
             genres:["剧情","犯罪"],
             overview:"身患绝症的高中化学老师沃尔特·怀特为给家人留下积蓄，与昔日学生杰西一起制造并贩售高纯度毒品，从此一步步滑向犯罪帝国的深渊。",
             director:"文斯·吉利根",runtime:47,palette:["#2D4A3E","#C8B23A","#8E5B2E"]),
        Seed(id:19885,type:"tv",title:"神探夏洛克",original:"Sherlock",year:2010,rating:8.5,
             genres:["悬疑","犯罪"],
             overview:"在二十一世纪的伦敦，天才咨询侦探夏洛克·福尔摩斯与退伍军医约翰·华生合租贝克街221B。两人凭借敏锐观察与默契搭档，接连破解离奇命案。",
             director:"保罗·麦奎根",runtime:90,palette:["#263238","#C0392B","#D7C9A8"]),
        Seed(id:87108,type:"tv",title:"切尔诺贝利",original:"Chernobyl",year:2019,rating:8.7,
             genres:["剧情","历史"],
             overview:"1986年切尔诺贝利核电站发生灾难性爆炸。科学家、消防员与普通市民在谎言与辐射之间奋力止损，试图揭开事故真相并阻止更大的浩劫。",
             director:"约翰·伦克",runtime:65,palette:["#3B4A4F","#A7B8B5","#B64B3C"]),
        Seed(id:70523,type:"tv",title:"暗黑",original:"Dark",year:2017,rating:8.4,
             genres:["科幻","悬疑"],
             overview:"德国小镇温登接连发生儿童失踪案，四个家庭隐藏的秘密被逐渐揭开。一个神秘洞穴连接着过去与未来，几代人的命运在时间循环中紧紧纠缠。",
             director:"巴兰·博·奥达尔",runtime:60,palette:["#1C2B36","#3C6E71","#D6B36A"])
    ]
    static let films: [Movie] = rows.enumerated().map { index, row in
        var item = Movie(tmdb_id:row.id,media_type:row.type,title:row.title,original_title:row.original)
        item.poster_url = "prism-art-\(index)"
        item.year = row.year
        item.rating = row.rating
        item.genres = row.genres
        item.overview = row.overview
        item.director = row.director
        item.runtime = row.runtime
        item.aura_colors = row.palette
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
            headers:["User-Agent":"Prism4K/4.5 (iPhone; iOS) URLSession"]) else { return nil }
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
