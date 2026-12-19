import Foundation

struct ReleaseName {
    let media: MediaKey
    let tags: [String]
    init(_ filename: String) {
        let leaf = (filename as NSString).lastPathComponent
        let name = VideoChoice.supports(leaf) || leaf.lowercased().hasSuffix(".m3u8") ?
            (leaf as NSString).deletingPathExtension : leaf
        let picks = [#"2160p|1080p|720p|4k|uhd"#,#"HDR10\+?|HDR|Dolby[ .-]?Vision|\bDV\b"#,
                     #"Atmos|DTS(?:-HD)?|TrueHD|AAC"#]
        tags = picks.compactMap { name.capture($0) }
        let season = name.capture(#"S(\d{1,3})[ ._-]*E\d+|第(\d+)季"#,1) ?? name.capture(#"第(\d+)季"#,1)
        let ep = name.capture(#"(?<![A-Za-z])(?:S\d{1,3}[ ._-]*)?E(?:P)?(\d{1,4})(?!\d)"#,1) ?? name.capture(#"第(\d+)集"#,1)
        let year = name.capture(#"(?<=\D)((?:19|20)\d{2})(?!\d)"#,1)
        let markers = [season.map { _ in #"S\d{1,3}[ ._-]*E\d+|第\d+季"# },
                       ep.map { _ in #"E(?:P)?\d{1,4}|第\d+集"# },year].compactMap { $0 } +
                       picks + [#"Blu[ .-]?Ray|WEB[ .-]?DL|Remux|[HX]\.?26[45]"#]
        let title = name.replacingPattern(#"^\[[^\]]+\]\s*"#)
            .replacingPattern("(?:"+markers.joined(separator:"|")+").*$")
            .replacingPattern(#"[._\s]+"#,with:" ").trimmingCharacters(in:CharacterSet(charactersIn:" -([（【"))
        media = MediaKey(title:String((title.isEmpty ? name:title).prefix(150)),year:year.flatMap(Int.init),
                         season:season.flatMap(Int.init) ?? (ep == nil ? nil:1),episode:ep.flatMap(Int.init))
    }
}

struct BuiltInTMDBScraper {
    let key: String
    init(key: String,http: EngineHTTP = EngineHTTP(),cache: EngineCache = EngineCache()) {
        let manual = key.trimmingCharacters(in:.whitespacesAndNewlines)
        let bundled = Bundle.main.object(forInfoDictionaryKey:"PrismTMDBKey") as? String
        self.key = manual.isEmpty ? (bundled ?? "").trimmingCharacters(in:.whitespacesAndNewlines) : manual
        self.http = http
        self.cache = cache
    }
    var http = EngineHTTP()
    var cache = EngineCache()
    private func fetch(_ path: String,_ q: [String:String] = [:],language: String = "zh-CN") async throws -> ObjectMap {
        guard !key.isEmpty else { throw PrismError.configuration }
        return try await http.json("https://api.themoviedb.org/3/"+path,
            q.merging(["api_key":key,"language":language]) { _,v in v })
    }
    private func image(_ path: String,_ size: String) -> String? {
        guard path.capture(#"^/[a-z0-9_-]+\.(?:jpg|png|webp)$"#) != nil else { return nil }
        return "https://image.tmdb.org/t/p/"+size+path
    }
    func card(_ r: ObjectMap,type: String) -> Movie? {
        let title = r.str("title","name")
        guard let id = Int(r.str("id")), id > 0, !title.isEmpty, ["movie","tv"].contains(type) else { return nil }
        var m = Movie(tmdb_id:id,media_type:type,title:title)
        m.catalogSource = "tmdb"
        m.original_title = r.str("original_title","original_name")
        m.year = Int(r.str("release_date","first_air_date").prefix(4))
        m.rating = Double(r.str("vote_average"))
        m.overview = r.str("overview")
        if let runtime = Int(r.str("runtime")), runtime > 0 { m.runtime = runtime }
        if m.runtime == nil, let runs = r["episode_run_time"] as? [Int], let first = runs.first, first > 0 {
            m.runtime = first
        }
        m.genres = r.rows("genres").map { $0.str("name") }
        if m.genres?.isEmpty != false {
            let names = [878:"科幻",10765:"科幻",28:"动作",10759:"动作",9648:"悬疑",16:"动画",99:"纪录片",12:"冒险",18:"剧情",35:"喜剧",80:"犯罪",53:"惊悚",14:"奇幻",10749:"爱情",27:"恐怖"]
            m.genres = (r["genre_ids"] as? [Int])?.compactMap { names[$0] }
        }
        m.poster_url = image(r.str("poster_path"),"w780")
        m.backdrop_url = image(r.str("backdrop_path"),"w1280")
        return m
    }
    func search(_ term: String) async throws -> [Movie] {
        let rows = try await fetch("search/multi",["query":term,"include_adult":"false"]).rows("results")
        return rows.compactMap { card($0,type:$0.str("media_type")) }
    }
    static func titleKey(_ title: String) -> String {
        let folded = String(title.prefix(180)).folding(options:[.widthInsensitive,.diacriticInsensitive],locale:nil)
        #if canImport(Darwin)
        var key = (folded.applyingTransform(StringTransform(rawValue:"Traditional-Simplified"),reverse:false) ?? folded).normalizedTitle
        #else
        var key = folded.normalizedTitle
        #endif
        for (n,value) in ["一","二","三","四","五","六","七","八","九"].enumerated() {
            key = key.replacingOccurrences(of:"第\(value)部",with:String(n+1))
        }
        return key
    }
    static func score(_ title: String, _ target: String) -> Double {
        let a = titleKey(title), b = titleKey(target)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        // Never choose a different sequel merely because the title is long.
        guard a.filter(\.isNumber) == b.filter(\.isNumber) else { return 0 }
        let base = String(title.prefix { !"：:—".contains($0) })
        if base != title && titleKey(base) == b && b.count >= 2 { return 0.96 }
        guard min(a.count,b.count) >= 5 else { return 0 }
        let right = Array(b)
        var row = Array(0...right.count)
        for (i,left) in a.enumerated() {
            var next = [i+1]
            for (j,ch) in right.enumerated() {
                next.append(min(next[j]+1,row[j+1]+1,row[j]+(left == ch ? 0:1)))
            }
            row = next
        }
        return 1 - Double(row[right.count])/Double(max(a.count,b.count))
    }
    static func best(_ matches: [Movie],for media: MediaKey) -> Movie? {
        var best: Movie?, highest = 0.79
        for item in matches.prefix(60) where (!media.series || item.media_type == "tv") &&
            (media.year == nil || item.year == media.year) {
            let score = max(Self.score(item.title,media.title),Self.score(item.original_title ?? "",media.title))
            if score > highest { highest = score; best = item }
            if highest == 1 { break }
        }
        return best
    }
    func quickMatch(_ media: MediaKey) async throws -> Movie {
        try Task.checkCancellation()
        if let hit: Movie = cache.load("MetadataCache/"+media.slot+".json"), hit.eligible { return hit }
        let path = "MetadataCache/quick-"+media.searchSlot+".json"
        if let hit: Movie = cache.load(path), hit.eligible { return hit }
        guard !media.title.isEmpty else { throw PrismError.empty }
        let matches = (try? await search(media.title)) ?? []
        guard let found = Self.best(matches,for:media) ?? Self.best(BuiltInSeedCatalog.films,for:media) else {
            throw PrismError.empty
        }
        try Task.checkCancellation()
        cache.save(found,path)
        return found
    }
    func complete(_ found: Movie, media: MediaKey) async throws -> Movie {
        try Task.checkCancellation()
        let path = "MetadataCache/"+media.slot+".json"
        if let hit: Movie = cache.load(path), hit.id == found.id { return hit }
        var full = try await detail(found,season:media.season ?? 1)
        try Task.checkCancellation()
        full.poster_url = full.poster_url ?? found.poster_url
        full.backdrop_url = full.backdrop_url ?? found.backdrop_url
        full.year = full.year ?? found.year
        full.rating = full.rating ?? found.rating
        cache.save(full,path)
        return full
    }
    func scrape(_ media: MediaKey) async throws -> Movie {
        let found = try await quickMatch(media)
        return try await complete(found,media:media)
    }
    func detail(_ item: Movie,season: Int = 1) async throws -> Movie {
        guard item.doubanID == nil, item.tmdb_id > 0, ["tv","movie"].contains(item.media_type) else { throw PrismError.denied }
        let base = "\(item.media_type)/\(item.tmdb_id)"
        let path = "MetadataCache/\(item.media_type)-\(item.tmdb_id)-\(season).json"
        if let hit: Movie = cache.load(path), hit.id == "\(item.media_type)-\(item.tmdb_id)" { return hit }
        let r = try await fetch(base,["append_to_response":"images,credits,recommendations","include_image_language":"zh,en,null"])
        guard var m = card(r,type:item.media_type), m.tmdb_id == item.tmdb_id else { throw PrismError.malformed }
        if m.overview?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty != false {
            // Chinese overview is required on the flagship stage. If TMDB has
            // no zh-CN translation, fall back to English and then zh-TW.
            for language in ["en-US","zh-TW"] {
                if let fallback = try? await fetch(base,["append_to_response":"credits"],language:language),
                   let text = fallback.str("overview").trimmingCharacters(in:.whitespacesAndNewlines).nonEmpty {
                    m.overview = text
                    break
                }
            }
        }
        let logos = r.mapAt("images").rows("logos")
        for lang in ["zh","en",""] {
            if let logo = logos.first(where:{ $0.str("iso_639_1") == lang }),
               let url = image(logo.str("file_path"),"w500") { m.logo_url = url; break }
        }
        let credits = r.mapAt("credits")
        let directors = credits.rows("crew").filter { $0.str("job") == "Director" }
        let createdBy = r.rows("created_by").filter { !$0.str("name").isEmpty }
        let directorNames = (directors + createdBy).map { $0.str("name") }
        var seenDirectors = Set<String>()
        m.director = directorNames.filter { seenDirectors.insert($0).inserted }.prefix(2).joined(separator:" / ").nonEmpty
        let writerNames = credits.rows("crew").filter { ["Writer","Screenplay","Story","Creator"].contains($0.str("job")) }
            .map { $0.str("name") } + createdBy.map { $0.str("name") }
        var seenWriters = Set<String>()
        let writers = writerNames.filter { !$0.isEmpty && seenWriters.insert($0).inserted }
        if !writers.isEmpty { m.writers = Array(writers.prefix(4)) }
        m.cast = (directors + createdBy + credits.rows("cast")).prefix(24).map {
            ActorCredit(name:$0.str("name"),profile_url:image($0.str("profile_path"),"w185"),character:$0.str("character","job"))
        }
        m.recommendations = r.mapAt("recommendations").rows("results").compactMap { card($0,type:item.media_type) }
        if item.media_type == "tv" {
            let result = try await fetch(base+"/season/\(season)")
            let episodes = result.rows("episodes").compactMap { row -> Episode? in
                guard let n = Int(row.str("episode_number")) else { return nil }
                return Episode(episode_number:n,name:row.str("name"),overview:row.str("overview"),
                               still_url:image(row.str("still_path"),"w780"))
            }
            var numbers = r.rows("seasons").compactMap { Int($0.str("season_number")) }.filter { $0 > 0 }
            if !numbers.contains(season) { numbers.append(season) }
            m.seasons = numbers.sorted().map { Season(season_number:$0,episodes:$0 == season ? episodes:[]) }
        }
        try Task.checkCancellation()
        cache.save(m,path)
        return m
    }

    static let collections = [
        ("正在热映","movie/now_playing",""),("高分经典","movie/top_rated",""),
        ("热门剧集","tv/popular",""),("动画","discover/movie","16"),("纪录片","discover/movie","99")
    ]
    func collection(_ index: Int) async -> Shelf? {
        let (title,path,genre) = Self.collections[index]
        let location = "MetadataCache/shelf-\(index).json"
        let fallback: [Movie]? = cache.load(location)
        let stamp = try? cache.url(location).resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        // A cache hit without artwork must not displace the illustrated
        // offline stage as though it were a successful network refresh.
        if let items = fallback, let first = items.first, first.eligible,
           (stamp?.timeIntervalSinceNow ?? -.infinity) >= -86400,
           let link = first.poster_url ?? first.backdrop_url,
           cache.artwork(link) != nil {
            return Shelf(id:"tmdb-\(index)",title:title,items:items)
        }
        // HomeFeed owns the existing snapshot; nil leaves those rows intact
        // and allows the public fallback to run for the two discovery slots.
        guard let data = try? await fetch(path,genre.isEmpty ? [:] : ["with_genres":genre]) else { return nil }
        let results = data.rows("results").compactMap { card($0,type:path.hasPrefix("tv/") ? "tv":"movie") }
            .filter { $0.poster_url != nil || $0.backdrop_url != nil }
        guard !results.isEmpty, !Task.isCancelled else { return nil }
        cache.save(results,location)
        return Shelf(id:"tmdb-\(index)",title:title,items:results)
    }
}
