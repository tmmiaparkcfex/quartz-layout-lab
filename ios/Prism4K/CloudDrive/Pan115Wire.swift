import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 115 Open Platform only. No web cookies or unofficial receiving endpoints.
struct Pan115Wire {
    var transport = Transport()
    static let agent = "Prism4K/0.3 (iOS)"
    struct Challenge: Decodable {
        let qrcode, uid, sign: String
        let time: Int
        var officialLink: URL? {
            guard let u = URL(string:qrcode), Endpoint.valid(u), u.scheme == "https",
                  u.port == nil || u.port == 443, let host = u.host?.lowercased(),
                  host == "115.com" || host.hasSuffix(".115.com") else { return nil }
            return u
        }
    }
    struct Access: Decodable { let access_token, refresh_token: String; let expires_in: Double }
    struct Node: Decodable {
        let fid, fn, fc: String
        var pc: String?
    }
    private struct Envelope<T:Decodable>: Decodable { let data: T }
    enum Failure: Error { case expiredAccess }
    static func validApp(_ id: String) -> Bool {
        (1...24).contains(id.count) && id.allSatisfy { $0.isASCII && $0.isNumber } && id.contains(where:{ $0 != "0" })
    }

    private func send<T:Decodable>(_ r: URLRequest) async throws -> T {
        let result = try await transport.send(r,limit:4*1024*1024)
        if result.code == 401 { throw Failure.expiredAccess }
        guard result.code == 200, let json = try JSONSerialization.jsonObject(with:result.data) as? [String:Any],
              let state = json["state"] as? NSNumber else { throw PrismError.denied }
        let code = (json["code"] as? NSNumber)?.intValue ?? 0
        guard state.intValue == 1 && code == 0 else {
            switch code {
            case 40140125,40140126: throw Failure.expiredAccess
            case 40140114,40140115,40140116,40140119,40140120,40140123,40140124,40140137: throw PrismError.reauthorize
            default: throw PrismError.denied
            }
        }
        return try JSONDecoder().decode(Envelope<T>.self,from:result.data).data
    }
    private func auth<T:Decodable>(_ step: String, _ fields: [String:String]) async throws -> T {
        let url = URL(string:"https://passportapi.115.com/open/")!.appendingPathComponent(step)
        var r = URLRequest(url:url)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters:.alphanumerics) ?? "" }
        r.httpBody = Data(fields.map { "\(escape($0.key))=\(escape($0.value))" }.joined(separator:"&").utf8)
        return try await send(r)
    }
    func begin(app: String, challenge: String) async throws -> Challenge {
        guard Self.validApp(app), Endpoint.safeID(challenge), challenge.count == 43 else { throw PrismError.configuration }
        let qr: Challenge = try await auth("authDeviceCode",
            ["client_id":app,"code_challenge":challenge,"code_challenge_method":"sha256"])
        guard !qr.uid.isEmpty, !qr.qrcode.isEmpty, !qr.sign.isEmpty else { throw PrismError.malformed }
        return qr
    }
    func status(_ qr: Challenge) async throws -> Int {
        struct Status: Decodable { let status: Int }
        var u = URL(string:"https://qrcodeapi.115.com/get/status/")!
        u.append(queryItems:[.init(name:"uid",value:qr.uid),.init(name:"time",value:String(qr.time)),.init(name:"sign",value:qr.sign)])
        let result: Status = try await send(URLRequest(url:u))
        return result.status
    }
    func exchange(_ uid: String, verifier: String) async throws -> Access {
        try await auth("deviceCodeToToken",["uid":uid,"code_verifier":verifier])
    }
    func refresh(_ token: String) async throws -> Access {
        try await auth("refreshToken",["refresh_token":token])
    }

    private func call<T:Decodable>(_ route: String, fields: [String:String], post: Bool, access: String) async throws -> T {
        guard !access.isEmpty, !access.contains("\r"), !access.contains("\n") else { throw PrismError.reauthorize }
        var url = URL(string:"https://proapi.115.com/open/")!.appendingPathComponent(route)
        if !post { url.append(queryItems:fields.map { .init(name:$0.key,value:$0.value) }) }
        var r = URLRequest(url:url)
        r.setValue("Bearer "+access,forHTTPHeaderField:"Authorization")
        r.setValue(Self.agent,forHTTPHeaderField:"User-Agent")
        if post {
            let boundary = UUID().uuidString
            r.httpMethod = "POST"
            r.setValue("multipart/form-data; boundary=\(boundary)",forHTTPHeaderField:"Content-Type")
            var payload = ""
            for (key,value) in fields {
                payload += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n"
            }
            r.httpBody = Data((payload+"--\(boundary)--\r\n").utf8)
        }
        return try await send(r)
    }
    func list(folder: String, access: String) async throws -> [Node] {
        guard Endpoint.safeID(folder) else { throw PrismError.malformed }
        var rows = [Node]()
        repeat {
            try Task.checkCancellation()
            let batch: [Node] = try await call("ufile/files",fields:["cid":folder,"limit":"500","offset":String(rows.count)],
                                               post:false,access:access)
            rows += batch
            if batch.count < 500 { break }
        } while rows.count < 20000
        return rows
    }
    func folder(access: String) async throws -> String {
        struct Created: Decodable { let file_id, file_name: String }
        let name = AutoCache.folderName
        if let existing = try await list(folder:"0",access:access).first(where:{ $0.fn == name && $0.fc == "0" }) {
            guard !existing.fid.isEmpty && existing.fid != "0" else { throw PrismError.denied }
            return existing.fid
        }
        let created: Created = try await call("folder/add",fields:["pid":"0","file_name":name],post:true,access:access)
        guard created.file_name == name, !created.file_id.isEmpty, created.file_id != "0" else { throw PrismError.denied }
        return created.file_id
    }
    func original(id: String, code: String, access: String) async throws -> DirectStreamTicket {
        struct Address: Decodable { let url: URL }
        struct Item: Decodable { let url: Address; let pick_code: String }
        guard Endpoint.safeID(id), Endpoint.safeID(code) else { throw PrismError.malformed }
        let response: [String:Item] = try await call("ufile/downurl",fields:["pick_code":code],post:true,access:access)
        guard let item = response[id], item.pick_code == code, item.url.url.scheme == "https",
              Endpoint.valid(item.url.url) else { throw PrismError.denied }
        return DirectStreamTicket(url:item.url.url,headers:["User-Agent":Self.agent])
    }
}
