import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The caller supplies one authenticated origin. Browsing never constructs
/// stream URLs or requests PlaybackInfo; search does not enumerate episodes.
struct MediaCatalog {
    let root: URL
    let userID: String
    let headers: [String:String]
    var transport = Transport()
    struct ViewRef: Hashable, Identifiable {
        let id, name: String
    }
    struct Title {
        let id, name: String
        let isSeries: Bool
        let poster: URL
        let overview: String
        let year: Int?
    }
    struct Stream {
        let ticket: DirectStreamTicket
        let subtitles: [ServerSubtitle]
        var sourceCount = 0
    }

    private func request(_ path: String, _ query: [String:String] = [:], post: Bool = false) async throws -> ObjectMap {
        try Task.checkCancellation()
        guard userID.isEmpty || Endpoint.safeID(userID) else { throw MediaServerError.credentials }
        var url = root.appendingPathComponent(path)
        if !query.isEmpty {
            url.append(queryItems:query.keys.sorted().map { URLQueryItem(name:$0,value:query[$0]) })
        }
        guard root.sameServer(url) else { throw MediaServerError.address }
        var r = URLRequest(url:url)
        r.allHTTPHeaderFields = headers
        if post {
            r.httpMethod = "POST"
            r.setValue("application/json",forHTTPHeaderField:"Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject:[
                "DeviceProfile":["DirectPlayProfiles":[["Type":"Video"]]]
            ])
        }
        let reply = try await transport.media(r,limit:8*1024*1024)
        switch reply.code {
        case 401: throw MediaServerError.credentials
        case 404,405: throw PrismError.unsupported
        case 200...299: break
        default: throw MediaServerError.refused
        }
        guard let value = try? JSONSerialization.jsonObject(with:reply.data) as? ObjectMap else {
            throw MediaServerError.malformed
        }
        return value
    }
    private func items(_ path: String,_ query: [String:String] = [:]) async throws -> [ObjectMap] {
        let result = try await request(path,query)
        guard let rows = result["Items"] as? [ObjectMap] else { throw MediaServerError.malformed }
        return rows
    }
    private var userQuery: [String:String] { userID.isEmpty ? [:] : ["UserId":userID] }
    func views() async throws -> [ViewRef] {
        guard !userID.isEmpty else { return [] }
        var seen = Set<String>()
        do {
            return try await items("Users/\(userID)/Views").compactMap { row -> ViewRef? in
                let id = row.str("Id")
                guard Endpoint.safeID(id), seen.insert(id).inserted,
                      !["music","books","photos","livetv","playlists"].contains(row.str("CollectionType").lowercased()) else { return nil }
                return ViewRef(id:id,name:row.str("Name"))
            }
        } catch PrismError.unsupported { return [] }
    }
    func page(_ number: Int, view: String? = nil, search: String = "") async throws -> [Title] {
        guard (1...10000).contains(number) else { throw MediaServerError.address }
        var q = ["Recursive":"true","IncludeItemTypes":"Movie,Series","Fields":"Overview,ProductionYear",
                 "SortBy":"DateCreated","SortOrder":"Descending","StartIndex":String((number-1)*60),"Limit":"60"]
        if let view {
            guard Endpoint.safeID(view) else { throw MediaServerError.address }
            q["ParentId"] = view
        }
        if !search.isEmpty { q["SearchTerm"] = String(search.prefix(160)) }
        let path = userID.isEmpty ? "Items":"Users/\(userID)/Items"
        let list = try await items(path,q)
        var seen = Set<String>()
        return list.prefix(60).compactMap { item in
            let key = item.str("Id"), name = item.str("Name"), type = item.str("Type")
            guard ["Movie","Series"].contains(type), Endpoint.safeID(key), !name.isEmpty, seen.insert(key).inserted else { return nil }
            return Title(id:key,name:name,isSeries:type == "Series",poster:root.appendingPathComponent("Items/\(key)/Images/Primary"),
                         overview:item.str("Overview"),year:Int(item.str("ProductionYear")))
        }
    }
    struct Section {
        let view: ViewRef?
        let titles: [Title]
    }

    /// Load at most three non-empty views. Unloaded view names remain available
    /// for selection, without fetching every library on the first connection.
    func initial() async throws -> (views:[ViewRef], sections:[Section]) {
        let all = try await views()
        if all.isEmpty { return ([],[Section(view:nil,titles:try await page(1))]) }
        // Two bounded waves, one shared deadline. A slow fourth library
        // must not hold the first two hostage or trigger a serial tail scan.
        let ready = try await withThrowingTaskGroup(of:(Int,Section?).self) { group in
            group.addTask {
                try await Task.sleep(nanoseconds:1_500_000_000)
                return (-1,nil)
            }
            defer { group.cancelAll() }
            var result = [(Int,Section)]()
            outer: for start in stride(from:0,to:min(6,all.count),by:3) {
                let end = min(start+3,all.count)
                for index in start..<end {
                    let view = all[index]
                    group.addTask {
                        do {
                            let titles = try await page(1,view:view.id)
                            return (index,titles.isEmpty ? nil:Section(view:view,titles:titles))
                        } catch MediaServerError.credentials { throw MediaServerError.credentials }
                        catch { try Task.checkCancellation(); return (index,nil) }
                    }
                }
                for _ in start..<end {
                    guard let (index,section) = try await group.next(), index >= 0 else { break outer }
                    if let section { result.append((index,section)) }
                }
                if result.count >= 3 { break }
            }
            return result.sorted { $0.0 < $1.0 }.prefix(3).map { $0.1 }
        }
        try Task.checkCancellation()
        if ready.isEmpty { return (all,[Section(view:nil,titles:try await page(1))]) }
        return (all,ready)
    }

    func seasons(_ series: String) async throws -> [Season] {
        guard Endpoint.safeID(series) else { throw MediaServerError.address }
        let rows = try await items("Shows/\(series)/Seasons",userQuery)
        var seen = Set<Int>()
        return rows.compactMap { row -> Season? in
            let id = row.str("Id")
            guard Endpoint.safeID(id), let n = Int(row.str("IndexNumber")), n >= 0, seen.insert(n).inserted else { return nil }
            return Season(season_number:n,episodes:[],serverID:id)
        }.sorted { $0.number < $1.number }
    }
    func episodes(_ series: String, season: Season) async throws -> [Episode] {
        guard Endpoint.safeID(series), let id = season.serverID, Endpoint.safeID(id) else { throw MediaServerError.address }
        var query = userQuery
        query["SeasonId"] = id
        query["Fields"] = "Chapters,Overview"
        var seen = Set<Int>()
        let rows = try await items("Shows/\(series)/Episodes",query)
        return rows.compactMap { row -> Episode? in
            let key = row.str("Id")
            guard Endpoint.safeID(key), let n = Int(row.str("IndexNumber")), n >= 0, seen.insert(n).inserted else { return nil }
            var episode = EpisodeIndex.episode(number:n,title:row.str("Name"),chapters:row.rows("Chapters"))
            episode.serverID = key
            episode.overview = row.str("Overview")
            return episode
        }.sorted { $0.number < $1.number }
    }

    private func directStreamURL(_ direct: String) -> URL? {
        guard !direct.isEmpty, !direct.contains("\\"), let raw = SubscriptionHTTP.encoded(direct),
              var base = URLComponents(url:root,resolvingAgainstBaseURL:true) else { return nil }
        // An empty directory component can append two slashes on Darwin.
        // Specify the directory boundary explicitly, without touching the
        // server's escaped path segments or parsing/rebuilding signed queries.
        let prefix = MediaServer.encodedPrefix(base)
        base.percentEncodedPath = prefix + "/"
        guard let directory = base.url, let link = URL(string:raw,relativeTo:directory)?.absoluteURL,
              Endpoint.valid(link), link.pathExtension.lowercased() != "m3u8" else { return nil }
        guard root.sameServer(link) else {
            return RangedHTTP.publicDestination(link,from:root,fields:headers) ? link:nil
        }
        guard !prefix.isEmpty, var parts = URLComponents(url:link,resolvingAgainstBaseURL:false),
              parts.percentEncodedPath.lowercased().hasPrefix("/videos/"),
              !parts.percentEncodedPath.hasPrefix(base.percentEncodedPath) else { return link }
        parts.percentEncodedPath = prefix + parts.percentEncodedPath
        guard let prefixed = parts.url, root.sameServer(prefixed) else { return nil }
        return prefixed
    }

    func playback(_ id: String) async throws -> Stream {
        guard Endpoint.safeID(id) else { throw MediaServerError.address }
        let info: ObjectMap
        var query = userQuery
        query["IsPlayback"] = "true"
        query["AutoOpenLiveStream"] = "true"
        do { info = try await request("Items/\(id)/PlaybackInfo",query,post:true) }
        catch PrismError.unsupported { info = try await request("Items/\(id)/PlaybackInfo",query) }
        guard let source = info.rows("MediaSources").first(where:{ !$0.isEmpty }), info.str("ErrorCode").isEmpty else { throw MediaServerError.refused }
        let sourceID = source.str("Id")
        var fallback = root.appendingPathComponent("Videos/\(id)/stream")
        if let ext = source.str("Container").capture("^[a-z0-9]{1,10}$"), ext.lowercased() != "m3u8" {
            fallback.appendPathExtension(ext)
        }
        fallback.append(queryItems:[.init(name:"Static",value:"true")])
        if Endpoint.safeID(sourceID) { fallback.append(queryItems:[.init(name:"MediaSourceId",value:sourceID)]) }
        let url = directStreamURL(source.str("DirectStreamUrl")) ?? fallback
        let alternate = root.sameServer(url) && url != fallback ? fallback:nil
        let subtitles = source.rows("MediaStreams").compactMap { track -> ServerSubtitle? in
            guard Endpoint.safeID(sourceID), track.str("Type") == "Subtitle", track["IsExternal"] as? Bool == true,
                  let index = Int(track.str("Index")), index >= 0 else { return nil }
            let ext = ["ass","ssa"].contains(track.str("Codec").lowercased()) ? "ass":"srt"
            return ServerSubtitle(url:root.appendingPathComponent("Videos/\(id)/\(sourceID)/Subtitles/\(index)/Stream.\(ext)"),
                                  label:track.str("DisplayTitle","Language"),headers:headers)
        }
        return Stream(ticket:DirectStreamTicket(url:url,headers:headers,privateOrigin:root,fallbackURL:alternate),subtitles:subtitles,sourceCount:info.rows("MediaSources").count)
    }
}

struct ServerSubtitle {
    let url: URL
    let label: String
    let headers: [String:String]
}
