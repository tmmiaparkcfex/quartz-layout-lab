import Foundation
import AMSMB2
import CryptoKit

struct Connection: Codable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case emby = "Emby", jellyfin = "Jellyfin", plex = "Plex", smb = "SMB / NAS", dav = "WebDAV", local = "本地 / 个人网盘", tvbox = "订阅源（TVBox）"
        var icon: String {
            switch self {
            case .emby: "play.diamond.fill"
            case .jellyfin: "triangle.inset.filled"
            case .plex: "chevron.right.2"
            case .smb: "externaldrive.connected.to.line.below"
            case .dav: "network"
            case .local: "folder.fill"
            case .tvbox: "dot.radiowaves.left.and.right"
            }
        }
    }
    var id = UUID().uuidString
    var kind: Kind
    var address = ""
    var username = ""
    var secret = ""
    var bookmark: Data?
    var pan = false
    var personal: Drive?
    var accountGeneration: UUID?
    var requiredDrives: [Drive]?
    var require4K: Bool?
    var enrich: Bool?
    var nickname, userID, clientName: String?
    var confirmedHTTP: Bool?
    var catalogs: [URL]?
    mutating func authorize(api: Bool) async throws {
        guard kind == .emby || kind == .jellyfin else { return }
        let origin = try MediaServer.base(address,confirmed:confirmedHTTP == true)
        let session = try await MediaServer().login(base:origin,user:username,password:secret,device:id,client:clientName ?? "Prism",api:api)
        username = ""
        secret = session.token
        address = session.base.absoluteString
        userID = session.userID
    }
    var label: String { nickname ?? personal?.name ?? (pan ? "115 网盘" : kind.rawValue) }
    var headers: [String:String] {
        switch kind {
        case .emby, .jellyfin: MediaServer.headers(device:id,client:clientName ?? "Prism",token:secret)
        case .plex: ["X-Plex-Token":secret, "Accept":"application/json", "X-Plex-Client-Identifier":id, "X-Plex-Product":"Prism4K"]
        case .dav: username.isEmpty ? [:] : ["Authorization":"Basic " + Data("\(username):\(secret)".utf8).base64EncodedString()]
        default: [:]
        }
    }
    func subscriptionResult() async throws -> (TVBoxReport,[LibraryEntry]) {
        let importer = BuiltInTVBoxImporter(require4K:require4K ?? false)
        let report = try await importer.report(address)
        return (report,subscriptionEntries(report.videos))
    }
    func subscriptionEntries(_ videos: [TVBoxVideo]) -> [LibraryEntry] {
        videos.map { video -> LibraryEntry in
            let input: LibraryInput
            if let drive = video.drive { input = .share(drive,video.url) }
            else if video.playlist || (video.live && !VideoChoice.supports(video.url.lastPathComponent)) { input = .hls(video.url) }
            else { input = .subscription(video.url) }
            var item = entry(video.url.absoluteString,video.name,input,poster:video.logo)
            item.subscription = video
            if let overview = video.remarks { item.movie.overview = overview }
            if let key = video.seriesID, let title = video.seriesTitle, let ep = video.episode {
                setSeries(&item,key:key,title:title,season:1,number:ep,episode:video.episodeTitle ?? "第\(ep)集",chapters:[])
            }
            return item
        }
    }
    func fetch() async throws -> [LibraryEntry] {
        if kind == .tvbox {
            let (_,entries) = try await subscriptionResult()
            guard !entries.isEmpty else { throw PrismError.empty }
            return entries
        }
        if let personal, let generation = accountGeneration {
            let client = try AccountStore.device.session(personal,generation:generation)
            let items = try await client.directory(address.isEmpty ? nil : address)
            return items.filter { !$0.folder }.map {
                entry($0.id,$0.name,.personal(personal,generation,$0.id))
            }
        }
        if pan {
            let folder = address.isEmpty ? "0" : address
            return try await Pan115Provider().list(folder: folder).compactMap { row in
                guard row.fc == "1", let code = row.pc, Self.supports(row.fn) else { return nil }
                return entry(row.fid, row.fn, .pan(row.fid,code))
            }
        }
        if let bookmark {
            let lease = try AccessLease(bookmark)
            return try withExtendedLifetime(lease) {
                let url = lease.url
                if !url.hasDirectoryPath {
                    guard Self.supports(url.lastPathComponent) else { throw PrismError.unsupported }
                    return [entry(url.lastPathComponent,url.deletingPathExtension().lastPathComponent,.local(bookmark,url.lastPathComponent))]
                }
                var queue = DirectoryWalk<URL>(), results = [LibraryEntry]()
                queue.add(url,depth:0)
                while let (dir,depth) = queue.take(), results.count < 20000 {
                    try Task.checkCancellation()
                    let children = try? FileManager.default.contentsOfDirectory(at:dir,
                        includingPropertiesForKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles,.skipsPackageDescendants])
                    for child in children ?? [] {
                        guard let info = try? child.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey]),
                              info.isSymbolicLink != true, child.path.hasPrefix(url.path + "/") else { continue }
                        if info.isDirectory == true { queue.add(child,depth:depth+1); continue }
                        guard info.isRegularFile == true, Self.supports(child.lastPathComponent) else { continue }
                        let relative = String(child.path.dropFirst(url.path.count+1))
                        results.append(entry(relative,child.deletingPathExtension().lastPathComponent,.local(bookmark,relative)))
                    }
                }
                return results
            }
        }
        let base = try MediaServer.base(address,smb:kind == .smb,confirmed:confirmedHTTP == true)
        guard !secret.contains("\r"), !secret.contains("\n") else { throw PrismError.configuration }
        switch kind {
        case .smb:
            guard let share = base.pathComponents.dropFirst().first,
                  var parts = URLComponents(url:base,resolvingAgainstBaseURL:false) else { throw PrismError.configuration }
            parts.path = ""
            let path = "/" + base.pathComponents.dropFirst(2).joined(separator:"/")
            let login = URLCredential(user:username,password:secret,persistence:.none)
            guard let server = parts.url, let smb = SMB2Manager(url:server,credential:login) else { throw PrismError.configuration }
            try await smb.connectShare(name:share)
            var queue = DirectoryWalk<String>(), results = [LibraryEntry]()
            queue.add(path,depth:0)
            while let (dir,depth) = queue.take(), results.count < 20000 {
                try Task.checkCancellation()
                let children: [[URLResourceKey:Any]]
                do { children = try await smb.contentsOfDirectory(atPath:dir) }
                catch { if depth == 0 { throw error }; continue }
                for node in children {
                    guard let name = node[.nameKey] as? String, DirectoryWalk<String>.childName(name),
                          node[.isSymbolicLinkKey] as? Bool != true else { continue }
                    let file = (dir as NSString).appendingPathComponent(name)
                    if node[.isDirectoryKey] as? Bool == true { queue.add(file,depth:depth+1) }
                    else if Self.supports(name) { results.append(entry(file,name,.smb(smb,file))) }
                }
            }
            return results
        case .dav:
            var queue = DirectoryWalk<URL>(), results = [LibraryEntry]()
            queue.add(base.appendingPathComponent("",isDirectory:true),depth:0)
            while let (dir,depth) = queue.take(), results.count < 20000 {
                try Task.checkCancellation()
                var request = URLRequest(url:dir)
                request.httpMethod = "PROPFIND"
                request.allHTTPHeaderFields = headers
                request.setValue("1", forHTTPHeaderField:"Depth")
                request.setValue("application/xml", forHTTPHeaderField:"Content-Type")
                request.httpBody = Data(#"<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>"#.utf8)
                let links: [(String,Bool)]
                do { links = try DAVLinks.parse(try await Self.bytes(request)) }
                catch { if depth == 0 { throw error }; continue }
                for (link,folder) in links {
                    guard let u = URL(string:link,relativeTo:dir)?.absoluteURL.standardized,
                          base.sameOrigin(u), u.query == nil, u.fragment == nil,
                          u.deletingLastPathComponent().path == dir.path, u.path != dir.path,
                          DirectoryWalk<String>.childName(u.lastPathComponent) else { continue }
                    if folder || u.hasDirectoryPath { queue.add(u.hasDirectoryPath ? u:u.appendingPathComponent("",isDirectory:true),depth:depth+1) }
                    else if Self.supports(u.lastPathComponent) {
                        results.append(entry(u.path,u.lastPathComponent,.http(DirectStreamTicket(url:u,headers:headers,privateOrigin:base))))
                    }
                }
            }
            return results
        case .plex: return try await plex(base)
        case .emby, .jellyfin: return try await emby(base)
        case .local, .tvbox: throw PrismError.configuration
        }
    }
    func entry(_ key: String,_ title: String,_ input: LibraryInput, poster: URL? = nil) -> LibraryEntry {
        let hash = SHA256.hash(data:Data((id+":"+key).utf8)).map { String(format:"%02x",$0) }.joined()
        var m = Movie(tmdb_id:0,media_type:"movie",title:title)
        m.localID = hash
        m.poster_url = poster?.absoluteString
        return LibraryEntry(movie:m, source:id, input:input, artHeaders:headers)
    }
    private static func supports(_ name: String) -> Bool {
        ["mkv","mp4","ts","mov","m2ts","webm","m4v","avi"].contains((name as NSString).pathExtension.lowercased())
    }
    private static func bytes(_ request: URLRequest) async throws -> Data {
        let response = try await Transport().media(request,limit:16_777_216)
        if response.code == 401 { throw MediaServerError.credentials }
        guard (200...299).contains(response.code) else { throw MediaServerError.refused }
        return response.data
    }
    private func json<T:Decodable>(_ url: URL) async throws -> T {
        var r = URLRequest(url:url)
        r.allHTTPHeaderFields = headers
        let data = try await Self.bytes(r)
        return try JSONDecoder().decode(T.self,from:data)
    }
    var isMediaServer: Bool { kind == .emby || kind == .jellyfin }
    func server() throws -> MediaCatalog {
        guard isMediaServer else { throw PrismError.configuration }
        return MediaCatalog(root:try MediaServer.base(address,confirmed:confirmedHTTP == true),userID:userID ?? "",headers:headers)
    }
    private func emby(_ root: URL) async throws -> [LibraryEntry] {
        let first = try await server().initial()
        return first.sections.flatMap { section in
            serverEntries(section.titles,page:1,view:section.view,available:first.views)
        }
    }
    func serverPage(_ page: Int, view: MediaCatalog.ViewRef? = nil, search: String = "") async throws -> [LibraryEntry] {
        let items = try await server().page(page,view:view?.id,search:search)
        return serverEntries(items,page:page,view:view,available:[])
    }
    private func serverEntries(_ items: [MediaCatalog.Title],page: Int,view: MediaCatalog.ViewRef?,
                               available: [MediaCatalog.ViewRef]) -> [LibraryEntry] {
        items.enumerated().map { index,item in
            var row = entry(item.id,item.name,.server(item.id),poster:item.poster)
            row.serverView = view
            row.availableViews = available
            row.serverOrder = (page-1)*60 + index
            row.movie.year = item.year
            row.movie.overview = item.overview
            if item.isSeries {
                row.movie.media_type = "tv"
                row.movie.seriesKey = row.movie.id
            }
            return row
        }
    }
    private func setSeries(_ row: inout LibraryEntry,key: String,title: String,season: Int,number: Int,episode: String,chapters: [ObjectMap]) {
        row.movie.seriesKey = (id + ":" + key).fingerprint
        row.movie.title = title
        row.movie.media_type = "tv"
        row.movie.fileSeason = season
        row.movie.fileEpisode = number
        row.movie.seasons = [Season(season_number:season,episodes:[EpisodeIndex.episode(number:number,title:episode,chapters:chapters)])]
    }
    private func plex(_ root: URL) async throws -> [LibraryEntry] {
        struct Part: Decodable { let key:String }
        struct Media: Decodable {
            let Part:[Part]?
            let width, height, bitrate: Int?
            var uhd: Bool { (width ?? 0) >= 3800 || (height ?? 0) >= 2100 }
        }
        struct Meta: Decodable { let title:String; let thumb:String?; let Media:[Media]?; let grandparentTitle,grandparentRatingKey:String?; let parentIndex,index,year:Int? }
        struct Section: Decodable { let key:String; let type:String }
        struct Container: Decodable { let Directory:[Section]?; let Metadata:[Meta]? }
        struct Response: Decodable { let MediaContainer:Container }
        let list:Response = try await json(root.appendingPathComponent("library/sections"))
        var rows = [LibraryEntry]()
        func checked(_ path: String) -> URL? {
            guard let u = URL(string:path,relativeTo:root)?.absoluteURL, root.sameOrigin(u) else { return nil }
            return u
        }
        for dir in list.MediaContainer.Directory ?? [] where dir.type == "movie" || dir.type == "show" {
            var url = root.appendingPathComponent("library/sections/\(dir.key)/all")
            url.append(queryItems:[.init(name:"type",value:dir.type == "movie" ? "1" : "4")])
            let contents: Response = try await json(url)
            for item in contents.MediaContainer.Metadata ?? [] {
                let versions = item.Media ?? []
                let uhd = versions.filter(\.uhd).sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
                // Alternate encodes of the SAME Plex item, not consecutive parts of a split film.
                let inputs: [LibraryInput] = (uhd.isEmpty ? Array(versions.prefix(1)):uhd).compactMap { version in
                    guard let part = version.Part?.first, let u = checked(part.key) else { return nil }
                    return .http(DirectStreamTicket(url:u,headers:headers,privateOrigin:root))
                }
                guard let first = inputs.first, let key = versions.first?.Part?.first?.key else { continue }
                let name = item.grandparentTitle.map { "\($0) S\(item.parentIndex ?? 1)E\(item.index ?? 1)" }
                    ?? item.title + (item.year.map { " (\($0))" } ?? "")
                var movie = entry(key,name,first,poster:item.thumb.flatMap(checked))
                if let series = item.grandparentTitle {
                    setSeries(&movie,key:item.grandparentRatingKey ?? series,title:series,season:item.parentIndex ?? 1,
                              number:item.index ?? 1,episode:item.title,chapters:[])
                }
                movie.backups = Array(inputs.dropFirst())
                rows.append(movie)
            }
        }
        return rows
    }
}
extension URL {
    func sameOrigin(_ other: URL) -> Bool {
        scheme == other.scheme && host == other.host && port == other.port && other.user == nil && other.password == nil
    }
}
private final class DAVLinks: NSObject, XMLParserDelegate {
    var links = [(String,Bool)]()
    var href: String?, folder = false
    var current: String?
    static func parse(_ data: Data) throws -> [(String,Bool)] {
        let p = XMLParser(data:data), delegate = DAVLinks()
        p.shouldProcessNamespaces = true
        p.shouldResolveExternalEntities = false
        p.delegate = delegate
        guard p.parse() else { throw PrismError.malformed }
        return delegate.links
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String:String]) { if name == "href" { current = "" }; if name == "collection" { folder = true } }
    func parser(_ parser: XMLParser, foundCharacters string: String) { current?.append(string) }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "href", let current {
            href = current.trimmingCharacters(in:.whitespacesAndNewlines)
            self.current = nil
        }
        if name == "response" {
            if let href { links.append((href,folder)) }
            href = nil; folder = false
        }
    }
}

struct LibraryEntry {
    var serverView: MediaCatalog.ViewRef?
    var availableViews = [MediaCatalog.ViewRef]()
    var serverOrder: Int?
    var movie: Movie
    var subscription: TVBoxVideo?
    let source: String
    let input: LibraryInput
    var backups: [LibraryInput] = []
    var artHeaders: [String:String]
}
enum LibraryInput {
    case server(String)
    case local(Data,String), http(DirectStreamTicket), smb(SMB2Manager,String), pan(String,String)
    case personal(Drive,UUID,String)
    case share(Drive,URL), hls(URL), subscription(URL)
    #if DEBUG && targetEnvironment(simulator)
    case fixture(URL)
    #endif
    func prepare() async throws -> MediaInput {
        switch self {
        #if DEBUG && targetEnvironment(simulator)
        case .fixture(let url): return MediaInput(address:url.path)
        #endif
        case .personal(let drive,let generation,let file):
            let client = try AccountStore.device.session(drive,generation:generation)
            return try await PersonalStream(client,file:file).open()
        case .server, .share: throw PrismError.unsupported
        case .subscription(let url): return try await SubscriptionMedia.progressive(url)
        case .hls: throw PrismError.unsupported // Played only through HLSRelay.
        case .local(let data, let name):
            let lease = try AccessLease(data)
            let url = lease.url.hasDirectoryPath ? lease.url.appendingPathComponent(name) : lease.url
            return MediaInput(address:url.path, lease:lease)
        case .smb(let manager,let path):
            let attrs = try await manager.attributesOfItem(atPath:path)
            guard let count = (attrs[.fileSizeKey] as? NSNumber)?.int64Value, count > 0 else { throw PrismError.empty }
            return MediaInput.remote(BlockFile(size:count) { range in
                try await manager.contents(atPath:path,range:range)
            })
        case .pan(let id,let code): return try await MediaInput.open(Pan115Provider().original(id:id,code:code))
        case .http(let ticket): return try await MediaInput.open(ticket)
        }
    }
}
final class AccessLease {
    let url: URL
    private let scoped: Bool
    init(_ data: Data) throws {
        var stale = false
        url = try URL(resolvingBookmarkData:data,options:[],relativeTo:nil,bookmarkDataIsStale:&stale)
        scoped = url.startAccessingSecurityScopedResource()
        guard scoped || (url.isFileURL && url.resolvingSymlinksInPath().path.hasPrefix(NSHomeDirectory()+"/")) else {
            throw PrismError.denied
        }
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

/// Large live guides do not belong in Keychain. Keep only a device-only key
/// there; the encrypted snapshot is atomic, file protected and not backed up.
enum SubscriptionSnapshot {
    private static func file(_ id: String) throws -> URL {
        guard UUID(uuidString:id) != nil else { throw PrismError.configuration }
        var dir = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,
                                              appropriateFor:nil,create:true).appendingPathComponent("Guides",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        var policy = URLResourceValues()
        policy.isExcludedFromBackup = true
        try dir.setResourceValues(policy)
        return dir.appendingPathComponent(id)
    }
    static func write(_ videos: [TVBoxVideo], _ id: String) throws {
        guard !videos.isEmpty else { return }
        let url = try file(id)
        let slot = "guide.key."+id
        let key: SymmetricKey
        if let bytes = Vault.read(Data.self,slot), bytes.count == 32 { key = SymmetricKey(data:bytes) }
        else {
            key = SymmetricKey(size:.bits256)
            try Vault.store(key.withUnsafeBytes { Data($0) },slot)
        }
        let data = try JSONEncoder().encode(videos)
        guard let sealed = try AES.GCM.seal(data,using:key,authenticating:Data(id.utf8)).combined else { throw PrismError.denied }
        try sealed.write(to:url,options:[.atomic,.completeFileProtection])
    }
    static func read(_ id: String) -> [TVBoxVideo]? {
        guard let key = Vault.read(Data.self,"guide.key."+id), key.count == 32,
              let url = try? file(id), let data = try? Data(contentsOf:url), data.count <= 40*1024*1024,
              let box = try? AES.GCM.SealedBox(combined:data),
              let plain = try? AES.GCM.open(box,using:SymmetricKey(data:key),authenticating:Data(id.utf8))
        else { return nil }
        return try? JSONDecoder().decode([TVBoxVideo].self,from:plain)
    }
    static func remove(_ id: String) {
        Vault.forget("guide.key."+id)
        if let url = try? file(id) { try? FileManager.default.removeItem(at:url) }
    }
}
