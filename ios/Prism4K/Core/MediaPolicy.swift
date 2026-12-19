import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MediaServerError: Error {
    case address, insecure, credentials, refused, unavailable, malformed
    var reason: String {
        switch self {
        case .address: "请检查服务器地址、协议与路径"
        case .insecure: "HTTP 会明文传输登录信息，请确认风险或使用 HTTPS"
        case .credentials: "登录被拒绝（401），请核对用户名、密码或重新授权"
        case .refused: "服务器拒绝访问，请核对权限或服务路径"
        case .unavailable: "无法连接服务器，请检查网络、端口或证书"
        case .malformed: "服务器未返回有效媒体库数据"
        }
    }
}

struct MediaServer {
    var transport = Transport()
    struct Session {
        let base: URL
        let userID, token: String
        var status = 0
    }
    // Only literal trailing separators belong to the join. In particular,
    // decoding .path before trimming would turn an escaped %2F into a slash.
    static func encodedPrefix(_ parts: URLComponents) -> String {
        var path = parts.percentEncodedPath
        while path.last == "/" { path.removeLast() }
        return path
    }
    static func base(_ value: String, smb: Bool = false, confirmed: Bool = false) throws -> URL {
        let raw = value.trimmingCharacters(in:.whitespacesAndNewlines)
        let address = raw.contains("://") ? raw : (smb ? "smb://" : "https://") + raw
        guard !raw.isEmpty, raw.utf8.count < 4096, !raw.contains("\\"),
              !raw.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
              var parts = URLComponents(string:address), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 1) else { throw MediaServerError.address }
        parts.scheme = parts.scheme?.lowercased()
        parts.percentEncodedPath = encodedPrefix(parts)
        guard let u = parts.url, smb ? u.scheme == "smb" : Endpoint.valid(u) else { throw MediaServerError.address }
        if u.scheme == "http" && !confirmed { throw MediaServerError.insecure }
        return u
    }
    static func roots(_ base: URL) -> [URL] {
        if base.lastPathComponent.lowercased() == "emby" {
            return [base,base.deletingLastPathComponent()]
        }
        return [base,base.appendingPathComponent("emby")]
    }
    // Discovery never sends a login, device identifier, token or cookie.
    // A plaintext result is a suggestion, never permission to send credentials.
    func discover(_ input: String) async throws -> URL {
        let secure = try Self.base(input,confirmed:true)
        if input.contains("://") { return secure }
        func probe(_ base: URL) async throws -> Int {
            let request = URLRequest(url:base.appendingPathComponent("System/Info/Public"),timeoutInterval:4)
            return try await transport.media(request,limit:128*1024).code
        }
        do {
            _ = try await probe(secure)
            return secure
        } catch let failure as URLError {
            guard [.secureConnectionFailed,.cannotConnectToHost,.networkConnectionLost,.timedOut].contains(failure.code)
            else { throw MediaServerError.unavailable }
        }
        try Task.checkCancellation()
        var parts = URLComponents(url:secure,resolvingAgainstBaseURL:false)
        parts?.scheme = "http"
        guard let plain = parts?.url else { throw MediaServerError.address }
        let status = try await probe(plain)
        guard [200,401,403,404,405].contains(status) else { throw MediaServerError.unavailable }
        return plain
    }

    static func headers(device: String, client: String, token: String = "") -> [String:String] {
        func safe(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count <= 80 &&
            value.utf8.allSatisfy { (32...126).contains($0) && $0 != 34 && $0 != 92 }
        }
        let name = safe(client) ? client : "Prism"
        let id = safe(device) ? device : "local"
        var fields = ["Accept":"application/json",
                      "X-Emby-Authorization":"MediaBrowser Client=\"\(name)\", Device=\"iPhone\", DeviceId=\"\(id)\", Version=\"4.6.2\""]
        if !token.isEmpty { fields["X-Emby-Token"] = token }
        return fields
    }
    func login(base: URL, user: String, password: String, device: String, client: String,
               api: Bool = false) async throws -> Session {
        guard !password.isEmpty, password.utf8.count <= 4096, api || !user.isEmpty else { throw MediaServerError.credentials }
        if api && password.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) { throw MediaServerError.credentials }
        for root in Self.roots(base) {
            try Task.checkCancellation()
            let endpoint = api ? "System/Info" : "Users/AuthenticateByName"
            var request = URLRequest(url:root.appendingPathComponent(endpoint),timeoutInterval:12)
            request.allHTTPHeaderFields = Self.headers(device:device,client:client,token:api ? password:"")
            if !api {
                request.httpMethod = "POST"
                request.setValue("application/json",forHTTPHeaderField:"Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject:["Username":user,"Pw":password])
            }
            let result: Transport.Reply
            do { result = try await transport.media(request,limit:524288) }
            catch is CancellationError { throw CancellationError() }
            catch { throw MediaServerError.unavailable }
            switch result.code {
            case 401: throw MediaServerError.credentials
            case 404,405: continue
            case 200...299: break
            default: throw MediaServerError.refused
            }
            guard let obj = try? JSONSerialization.jsonObject(with:result.data) as? ObjectMap else { continue }
            if api {
                guard !obj.str("Id","ServerName","Version").isEmpty else { continue }
                return Session(base:root,userID:"",token:password,status:result.code)
            }
            let token = obj.str("AccessToken"), id = obj.mapAt("User").str("Id")
            guard Endpoint.safeID(id), !token.isEmpty, token.utf8.count < 4096,
                  token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw MediaServerError.malformed }
            return Session(base:root,userID:id,token:token,status:result.code)
        }
        throw MediaServerError.malformed
    }
}

// Only explicit user-selected origins use this entry point. Never follow Location.
extension Transport {
    func media(_ request: URLRequest,limit: Int) async throws -> Reply {
        guard let url = request.url, Endpoint.valid(url) else { throw PrismError.denied }
        #if canImport(Network)
        if url.scheme == "http", protocols == nil {
            return try await PublicGET().read(url,limit:limit,range:nil,privateRequest:request)
        }
        #endif
        return try await send(request,limit:limit)
    }
}

struct DirectoryWalk<Key: Hashable> {
    private var seen = Set<Key>()
    private var pending = [(Key,Int)]()
    private var index = 0
    mutating func add(_ key: Key,depth: Int) {
        if depth <= 4 && pending.count < 1024 && seen.insert(key).inserted { pending.append((key,depth)) }
    }
    mutating func take() -> (Key,Int)? {
        guard index < pending.count else { return nil }
        defer { index += 1 }
        return pending[index]
    }
    static func childName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }
}

struct EpisodeIndex {
    static func seasons(_ rows: [Movie]) -> [Season] {
        var table = [Int:[Int:Episode]]()
        for m in rows {
            guard let season = m.fileSeason, let n = m.fileEpisode else { continue }
            let episode = m.seasons?.first(where:{ $0.number == season })?.episodes.first(where:{ $0.number == n })
            table[season,default:[:]][n] = episode ?? Episode(episode_number:n)
        }
        return table.keys.sorted().map { s in
            Season(season_number:s,episodes:(table[s] ?? [:]).values.sorted { $0.number < $1.number })
        }
    }
    static func episode(number: Int, title: String, chapters: [ObjectMap]) -> Episode {
        var ep = Episode(episode_number:number,title:title)
        for chapter in chapters {
            guard let ticks = Double(chapter.str("StartPositionTicks")), ticks.isFinite, ticks >= 0 else { continue }
            let t = ticks / 10_000_000
            switch chapter.str("MarkerType","Name").lowercased() {
            case "introstart","intro start","片头": ep.intro_start_sec = t
            case "introend","intro end","正片": ep.intro_end_sec = t
            case "creditsstart","credits","片尾": ep.creditsStart = t
            default: break
            }
        }
        if ep.intro_end_sec != nil && ep.intro_start_sec == nil { ep.intro_start_sec = 0 }
        return ep
    }
}

enum ViewerSettings {
    static func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(T.self,from:$0) }
    }
    static func write<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data,forKey:key) }
    }
    static func dismissal(x: Double,y: Double,dx: Double,dy: Double) -> Bool {
        (x <= 36 && dx > abs(dy)*1.2) || (y <= 100 && dy > abs(dx)*1.2)
    }
    static func counts(_ films: Int, _ live: Int, _ sources: Int) -> String {
        var parts = [String]()
        if films > 0 { parts.append("\(films) 部影片") }
        if live > 0 { parts.append("\(live) 个直播频道") }
        if sources > 0 { parts.append("\(sources) 个来源") }
        return parts.isEmpty ? "添加来源开始观看" : parts.joined(separator:" · ")
    }
}

extension URL {
    func sameServer(_ url: URL) -> Bool { Endpoint.sameOrigin(self,url) }
}
