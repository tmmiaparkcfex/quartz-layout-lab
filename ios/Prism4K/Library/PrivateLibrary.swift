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
    var sync: Bool?
    var label: String { personal?.name ?? (pan ? "115 网盘" : kind.rawValue) }
    var headers: [String:String] {
        switch kind {
        case .emby, .jellyfin: ["X-Emby-Token":secret]
        case .plex: ["X-Plex-Token":secret, "Accept":"application/json", "X-Plex-Client-Identifier":id, "X-Plex-Product":"Prism4K"]
        case .dav: username.isEmpty ? [:] : ["Authorization":"Basic " + Data("\(username):\(secret)".utf8).base64EncodedString()]
        default: [:]
        }
    }
    func subscriptionResult() async throws -> (TVBoxReport,[LibraryEntry]) {
        let importer = BuiltInTVBoxImporter(require4K:require4K ?? false)
        let report = try await importer.report(address)
        let entries = report.videos.map { video -> LibraryEntry in
            let input: LibraryInput
            if let drive = video.drive { input = .share(drive,video.url) }
            else if video.playlist || (video.live && !VideoChoice.supports(video.url.lastPathComponent)) { input = .hls(video.url) }
            else { input = .subscription(video.url) }
            var item = entry(video.url.absoluteString,video.name,input,poster:video.logo)
            item.subscription = video
            return item
        }
        return (report,entries)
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
                let files = url.hasDirectoryPath ? try FileManager.default.contentsOfDirectory(at: url,
                    includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) : [url]
                return files.filter { Self.supports($0.lastPathComponent) }.map {
                    entry($0.lastPathComponent, $0.deletingPathExtension().lastPathComponent, .local(bookmark, $0.lastPathComponent))
                }
            }
        }
        guard let base = URL(string: address), base.host != nil, base.user == nil, base.password == nil,
              base.query == nil, base.fragment == nil, base.scheme == (kind == .smb ? "smb" : "https"),
              !secret.contains("\r"), !secret.contains("\n") else { throw PrismError.configuration }
        switch kind {
        case .smb:
            guard let share = base.pathComponents.dropFirst().first,
                  var parts = URLComponents(url:base,resolvingAgainstBaseURL:false) else { throw PrismError.configuration }
            parts.path = ""
            let path = "/" + base.pathComponents.dropFirst(2).joined(separator:"/")
            let login = URLCredential(user:username,password:secret,persistence:.none)
            guard let server = parts.url, let smb = SMB2Manager(url:server,credential:login) else { throw PrismError.configuration }
            try await smb.connectShare(name:share)
            let children = try await smb.contentsOfDirectory(atPath:path)
            return children.compactMap { node in
                guard let file = node[.pathKey] as? String, let name = node[.nameKey] as? String,
                      node[.isDirectoryKey] as? Bool != true, Self.supports(name) else { return nil }
                return entry(file,name,.smb(smb,file))
            }
        case .dav:
            var request = URLRequest(url:base)
            request.httpMethod = "PROPFIND"
            request.allHTTPHeaderFields = headers
            request.setValue("1", forHTTPHeaderField:"Depth")
            request.setValue("application/xml", forHTTPHeaderField:"Content-Type")
            request.httpBody = Data(#"<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>"#.utf8)
            let xml = try await PrivateHTTP.fetch(request)
            let links = try DAVLinks.parse(xml)
            return links.compactMap { link in
                guard let u = URL(string:link,relativeTo:base.appendingPathComponent(""))?.absoluteURL,
                      base.sameOrigin(u), !u.hasDirectoryPath, Self.supports(u.lastPathComponent) else { return nil }
                return entry(u.path,u.lastPathComponent,.http(DirectStreamTicket(url:u,headers:headers)))
            }
        case .plex: return try await plex(base)
        case .emby, .jellyfin: return try await emby(base)
        case .local, .tvbox: throw PrismError.configuration
        }
    }
    private func entry(_ key: String,_ title: String,_ input: LibraryInput, poster: URL? = nil) -> LibraryEntry {
        let hash = SHA256.hash(data:Data((id+":"+key).utf8)).map { String(format:"%02x",$0) }.joined()
        var m = Movie(tmdb_id:0,media_type:"movie",title:title)
        m.localID = hash
        m.poster_url = poster?.absoluteString
        return LibraryEntry(movie:m, source:id, input:input, artHeaders:headers)
    }
    private static func supports(_ name: String) -> Bool {
        ["mkv","mp4","ts","mov","m2ts","webm","m4v","avi"].contains((name as NSString).pathExtension.lowercased())
    }
    private func json<T:Decodable>(_ url: URL) async throws -> T {
        var r = URLRequest(url:url)
        r.allHTTPHeaderFields = headers
        let data = try await PrivateHTTP.fetch(r)
        return try JSONDecoder().decode(T.self,from:data)
    }
    private func emby(_ root: URL) async throws -> [LibraryEntry] {
        struct Row: Decodable { let Id, Name: String; let SeriesName: String?; let IndexNumber, ParentIndexNumber, ProductionYear: Int? }
        struct Page: Decodable { let Items: [Row]; let TotalRecordCount: Int? }
        var rows = [Row]()
        repeat {
            var url = root.appendingPathComponent("Items")
            url.append(queryItems:[.init(name:"Recursive",value:"true"),.init(name:"IncludeItemTypes",value:"Movie,Episode"),
                                   .init(name:"StartIndex",value:String(rows.count)),.init(name:"Limit",value:"500")])
            let page: Page = try await json(url)
            rows += page.Items
            if page.Items.isEmpty || rows.count >= (page.TotalRecordCount ?? rows.count) { break }
        } while rows.count < 20000
        return rows.map { item in
            var url = root.appendingPathComponent("Videos/\(item.Id)/stream")
            url.append(queryItems:[.init(name:"static",value:"true")])
            let name = item.SeriesName.map { "\($0) S\(item.ParentIndexNumber ?? 1)E\(item.IndexNumber ?? 1)" }
                ?? item.Name + (item.ProductionYear.map { " (\($0))" } ?? "")
            return entry(item.Id,name,.http(DirectStreamTicket(url:url,headers:headers)),
                         poster:root.appendingPathComponent("Items/\(item.Id)/Images/Primary"))
        }
    }
    private func plex(_ root: URL) async throws -> [LibraryEntry] {
        struct Part: Decodable { let key:String }
        struct Media: Decodable {
            let Part:[Part]?
            let width, height, bitrate: Int?
            var uhd: Bool { (width ?? 0) >= 3800 || (height ?? 0) >= 2100 }
        }
        struct Meta: Decodable { let title:String; let thumb:String?; let Media:[Media]?; let grandparentTitle:String?; let parentIndex,index,year:Int? }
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
                    return .http(DirectStreamTicket(url:u,headers:headers))
                }
                guard let first = inputs.first, let key = versions.first?.Part?.first?.key else { continue }
                let name = item.grandparentTitle.map { "\($0) S\(item.parentIndex ?? 1)E\(item.index ?? 1)" }
                    ?? item.title + (item.year.map { " (\($0))" } ?? "")
                var movie = entry(key,name,first,poster:item.thumb.flatMap(checked))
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
    var links = [String]()
    var current: String?
    static func parse(_ data: Data) throws -> [String] {
        let p = XMLParser(data:data), delegate = DAVLinks()
        p.shouldProcessNamespaces = true
        p.shouldResolveExternalEntities = false
        p.delegate = delegate
        guard p.parse() else { throw PrismError.malformed }
        return delegate.links
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String:String]) { if name == "href" { current = "" } }
    func parser(_ parser: XMLParser, foundCharacters string: String) { current?.append(string) }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "href", let current {
            links.append(current.trimmingCharacters(in:.whitespacesAndNewlines))
            self.current = nil
        }
    }
}

struct LibraryEntry {
    var movie: Movie
    var subscription: TVBoxVideo?
    let source: String
    let input: LibraryInput
    var backups: [LibraryInput] = []
    var artHeaders: [String:String]
}
enum LibraryInput {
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
        case .share: throw PrismError.unsupported
        case .subscription(let url): return try await SubscriptionMedia.progressive(url)
        case .hls(let url):
            let stream = SubscriptionMedia(url)
            let file = BlockFile(size:Int64.max) { _ in try await stream.next() }
            file.sequential = true
            return MediaInput(address:"prism://video",file:file,subscription:true)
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
    init(_ data: Data) throws {
        var stale = false
        url = try URL(resolvingBookmarkData:data,options:[],relativeTo:nil,bookmarkDataIsStale:&stale)
        guard url.startAccessingSecurityScopedResource() else { throw PrismError.denied }
    }
    deinit { url.stopAccessingSecurityScopedResource() }
}
