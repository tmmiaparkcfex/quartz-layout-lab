import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 移动云盘（139）：扫码登录、个人目录、原画直链、分享转存与单条清理。
/// 网关路径集中在 `MobileCloudEndpoints`，获批合作网关后只改这一处。
public struct MobileCloudDrive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    public let drive = Drive.mobile_cloud
    static let userAgent = "Prism4K/3.3 (iPhone; iOS 17) PrismCloudDriveKit"
    public static let defaultBase = "https://yun.139.com"

    private let config: DriveConfiguration
    private let environment: DriveEnvironment
    private let base: String
    private let http: HTTPClient
    private let session: CredentialSession

    public init(environment: DriveEnvironment = .live(), configuration: DriveConfiguration = .init()) {
        self.environment = environment
        self.config = configuration
        let base = (configuration.baseURL?.isEmpty == false ? configuration.baseURL! : MobileCloudDrive.defaultBase)
        self.base = base
        self.http = HTTPClient(transport: environment.transport)
        let http = self.http
        let baseURL = base
        let clock = environment.clock
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: .mobile_cloud), clock: clock) { credential in
            try await MobileCloudDrive.refresh(credential, base: baseURL, http: http, clock: clock)
        }
    }

    public var isBound: Bool {
        guard let data = try? environment.vault.read(CredentialSession.key(for: .mobile_cloud)) else { return false }
        return (try? JSONDecoder().decode(DriveCredential.self, from: data)) != nil
    }
    public var bound: Bool { isBound }

    // MARK: Login

    struct QRCreated {
        let id: String
        let visitorId: String
        let content: String
        let action: URL?
        let expiresIn: TimeInterval
        let interval: TimeInterval
    }
    struct QRStatus {
        let confirmed: Bool
        let expired: Bool
        let token: String?
        let refreshToken: String?
        let expiresIn: Int?
        let account: String?
        let cookie: String?
    }

    static let thirdLoginURL = "https://user-njs.yun.139.com/user/thirdlogin"
    static let mcloudClient = "10701"
    static let mcloudChannel = "1000101"
    static let mcloudVersion = "7.18.3"
    static let mcloudRoute = "001"
    static let mcloudAppChannel = "10000034"
    static let mcloudAESKey = "qPqDw263XgFgL3u8"
    static let alphanumerics = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

    public func login() -> AsyncStream<QRLoginState> {
        let http = self.http
        let session = self.session
        let clock = environment.clock
        let config = self.config
        return AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let created = MobileCloudDrive.createQR(configuration: config)
                    stream.yield(.code(created.content, created.action))
                    let deadline = clock().addingTimeInterval(created.expiresIn)
                    while clock() < deadline {
                        try await Task.sleep(nanoseconds: UInt64(max(created.interval, 1)) * 1_000_000_000)
                        try Task.checkCancellation()
                        let status = try await MobileCloudDrive.pollQR(id: created.id, visitorId: created.visitorId,
                                                                      http: http, clock: clock)
                        if status.confirmed {
                            guard let token = status.token ?? status.cookie, !token.isEmpty else {
                                stream.yield(.unavailable("登录成功但未返回会话"))
                                return
                            }
                            let credential = DriveCredential(
                                account: WireCheck.account(status.account ?? "mobile-cloud-account"),
                                accessToken: status.token ?? "",
                                refreshToken: status.refreshToken,
                                expiresAt: clock().addingTimeInterval(TimeInterval(status.expiresIn ?? 30 * 24 * 3600)),
                                cookie: status.cookie
                            )
                            try await session.save(credential)
                            stream.yield(.success)
                            return
                        }
                        if status.expired { break }
                    }
                    stream.yield(.unavailable("二维码已过期，请重新获取"))
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("移动云盘授权未完成：\(MobileCloudDrive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    public func renew() async throws { _ = try await session.refreshNow() }
    public func logout() async { await session.clear() }

    static func createQR(configuration: DriveConfiguration) -> QRCreated {
        let sid = randomString(16)
        let visitor = configuration.extra["visitorId"].flatMap { $0.isEmpty ? nil : $0 } ?? randomString(32)
        let content = "https://yun.139.com/w/#/qrcLogin?sID=\(sid)&dID=\(visitor)&cType=9"
        return QRCreated(id: sid, visitorId: visitor, content: content, action: URL(string: content),
                         expiresIn: 300, interval: 2)
    }

    static func pollQR(id: String, visitorId: String, http: HTTPClient,
                       clock: @escaping @Sendable () -> Date) async throws -> QRStatus {
        let secinfo = SHA1.hex(SHA1.hash(Data(("fetion.com.cn:" + id).utf8))).uppercased()
        let body = "{\"msisdn\":\"\",\"random\":\"\",\"dycpwd\":\"\(id)\",\"cpid\":292,\"clienttype\":670,\"version\":\"mCloud_4.3.0_536\",\"pintype\":21,\"secinfo\":\"\(secinfo)\",\"verType\":2,\"loginMode\":\"0\",\"extInfo\":{\"ifOpenAccount\":\"0\"}}"
        let timestamp = dateFormatter().string(from: clock())
        let nonce = randomString(16)
        let signature = signature(dataString: body, timestamp: timestamp, nonce: nonce)
        let url = URL(string: thirdLoginURL)!
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": userAgent,
            "Accept": "application/json",
            "Content-Type": "application/json;charset=UTF-8",
            "Origin": "https://yun.139.com",
            "Referer": "https://yun.139.com/w/",
            "X-Deviceinfo": "||9|\(mcloudAppChannel)|Chrome|124.0.0.0|\(visitorId)||windows 10||zh-CN|||",
            "CMS-DEVICE": "default",
            "x-yun-channel-source": mcloudAppChannel,
            "x-huawei-channelSrc": mcloudAppChannel,
            "x-yun-svc-type": "1",
            "x-SvcType": "1",
            "x-m4c-caller": "PC",
            "x-m4c-src": "10002",
            "x-inner-ntwk": "2",
            "mcloud-route": mcloudRoute,
            "mcloud-version": mcloudVersion,
            "mcloud-channel": mcloudChannel,
            "mcloud-client": mcloudClient,
            "mcloud-sign": "\(timestamp),\(nonce),\(signature)",
            "INNER-HCY-ROUTER-HTTPS": "1",
            "caller": "web"
        ], body: Data(body.utf8))
        let response = try await http.send(request)
        guard let object = JSONAny.object(response.data) else { throw PrismError.denied }
        let payload = decodePayload(object)
        if let payload,
           let token = JSONAny.string(payload, "authToken") ?? JSONAny.string(payload, "token"),
           !token.isEmpty {
            let account = JSONAny.string(payload, "simplifyAccount")
                ?? JSONAny.string(payload, "account")
                ?? JSONAny.string(payload, "encryptAccount").flatMap(decodeBase64String)
            return QRStatus(confirmed: true, expired: false, token: token, refreshToken: nil,
                            expiresIn: 30 * 24 * 3600, account: account,
                            cookie: HTTPBuild.cookieHeader(from: response))
        }
        let code = JSONAny.string(object, "code") ?? ""
        if ["200059541", "200059548", ""].contains(code) {
            return QRStatus(confirmed: false, expired: false, token: nil, refreshToken: nil,
                            expiresIn: nil, account: nil, cookie: nil)
        }
        if ["200059542", "200059549"].contains(code) {
            return QRStatus(confirmed: false, expired: true, token: nil, refreshToken: nil,
                            expiresIn: nil, account: nil, cookie: nil)
        }
        throw PrismError.denied
    }

    static func decodePayload(_ object: [String: Any]) -> [String: Any]? {
        if let payload = object["data"] as? [String: Any] { return payload }
        guard let text = object["data"] as? String, !text.isEmpty,
              let encrypted = hexData(text),
              let plain = AES128ECB.decrypt(encrypted, key: Data(mcloudAESKey.utf8)) else { return nil }
        return JSONAny.object(plain)
    }

    static func decodeBase64String(_ value: String) -> String? {
        guard let data = Data(base64Encoded: value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func hexData(_ text: String) -> Data? {
        guard text.count % 2 == 0 else { return nil }
        var data = Data(capacity: text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(String(text[index..<next]), radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    static func signature(dataString: String, timestamp: String, nonce: String) -> String {
        let encoded = percentEncode(dataString)
        let sorted = String(encoded.sorted())
        let base64 = Data(sorted.utf8).base64EncodedString()
        let first = MD5.hex(MD5.hash(Data(base64.utf8)))
        let second = MD5.hex(MD5.hash(Data((timestamp + ":" + nonce).utf8)))
        return MD5.hex(MD5.hash(Data((first + second).utf8))).uppercased()
    }

    static func percentEncode(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func randomString(_ count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<count).map { _ in alphanumerics.randomElement(using: &generator)! })
    }

    static func dateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    static func refresh(_ credential: DriveCredential, base: String, http: HTTPClient,
                        clock: @escaping @Sendable () -> Date) async throws -> DriveCredential {
        guard let refresh = credential.refreshToken, !refresh.isEmpty else { throw PrismError.reauthorize }
        let url = try HTTPBuild.url(base, path: "/api/token/refresh")
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": userAgent, "Accept": "application/json", "Content-Type": "application/json"
        ], body: try HTTPBuild.jsonBody(["refreshToken": refresh]))
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.reauthorize
        }
        let data = JSONAny.payload(object)
        guard let token = JSONAny.string(data, "token") ?? JSONAny.string(data, "accessToken"), !token.isEmpty else {
            throw PrismError.reauthorize
        }
        var updated = credential
        updated.accessToken = token
        if let next = JSONAny.string(data, "refreshToken"), !next.isEmpty { updated.refreshToken = next }
        if let expires = JSONAny.int(data, "expiresIn") {
            updated.expiresAt = clock().addingTimeInterval(TimeInterval(expires))
        }
        return updated
    }

    // MARK: Personal directory

    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let page = max(Int(cursor ?? "1") ?? 1, 1)
            let object = try await self.post("/api/file/list", body: [
                "parentId": folderID ?? "root", "page": page, "pageSize": 100
            ], credential: credential)
            let data = JSONAny.payload(object)
            let rows = (JSONAny.array(data, "items") ?? []).compactMap { $0 as? [String: Any] }
            let items = rows.compactMap(MobileCloudDrive.fileItem)
            let next = JSONAny.int(data, "nextPage") ?? (rows.count >= 100 ? page + 1 : nil)
            return (items, next.map(String.init))
        }
    }

    public func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        let id = try WireCheck.id(fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: nil)
        }
    }

    // MARK: Share

    public func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        guard share.drive == .mobile_cloud else { return .revoked }
        return try await session.run { credential in
            let pageNumber = max(Int(page ?? "1") ?? 1, 1)
            let object = try await self.post("/api/share/list", body: [
                "shareId": share.code, "code": share.password,
                "folderId": folder ?? "root", "page": pageNumber, "pageSize": 100
            ], credential: credential)
            let data = JSONAny.payload(object)
            let state = (JSONAny.string(data, "state") ?? JSONAny.string(data, "status") ?? "").lowercased()
            if state == "revoked" || state == "deleted" { return .revoked }
            if state == "expired" || state == "timeout" { return .expired }
            let rows = (JSONAny.array(data, "items") ?? []).compactMap { $0 as? [String: Any] }
            let entries = rows.compactMap(MobileCloudDrive.shareEntry)
            let next = JSONAny.int(data, "nextPage") ?? (rows.count >= 100 ? pageNumber + 1 : nil)
            return .available(SharePage(entries: entries, nextPage: next.map(String.init)))
        }
    }

    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            var page = 1
            while page <= 64 {
                let object = try await self.post("/api/file/list", body: [
                    "parentId": "root", "page": page, "pageSize": 100
                ], credential: credential)
                let data = JSONAny.payload(object)
                let rows = (JSONAny.array(data, "items") ?? []).compactMap { $0 as? [String: Any] }
                if let hit = rows.first(where: { JSONAny.string($0, "name") == name && (JSONAny.bool($0, "isFolder") ?? false) }),
                   let fid = JSONAny.string(hit, "id"), ShareIdentifier.valid(fid) {
                    return CacheRoot(account: credential.account, folder: fid)
                }
                if rows.count < 100 { break }
                page += 1
            }
            guard create else { throw PrismError.denied }
            let object = try await self.post("/api/folder/create", body: ["parentId": "root", "name": name], credential: credential)
            let data = JSONAny.payload(object)
            guard let fid = JSONAny.string(data, "id"), ShareIdentifier.valid(fid) else { throw PrismError.denied }
            return CacheRoot(account: credential.account, folder: fid)
        }
    }

    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        guard share.drive == .mobile_cloud, root.valid, !file.folder, file.bytes >= 0,
              ShareIdentifier.valid(file.id) else { throw PrismError.malformed }
        return try await session.run { credential in
            guard root.account == credential.account else { throw PrismError.denied }
            let object = try await self.post("/api/share/save", body: [
                "shareId": share.code, "code": share.password,
                "fileId": file.id, "targetFolderId": root.folder
            ], credential: credential)
            let data = JSONAny.payload(object)
            guard let newID = JSONAny.string(data, "fileId"), ShareIdentifier.valid(newID) else {
                throw PrismError.denied
            }
            let meta = try await self.meta(credential: credential, fileID: newID)
            guard meta.parent == root.folder, meta.size == file.bytes else { throw PrismError.denied }
            return Receipts.make(drive: .mobile_cloud, account: root.account, folder: root.folder, file: newID,
                                 bytes: meta.size, remoteRevision: meta.revision, nonce: nonce)
        }
    }

    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == .mobile_cloud else { throw PrismError.denied }
        return try await session.run { credential in
            let meta = try await self.meta(credential: credential, fileID: file.fileID)
            guard meta.parent == file.folderID, meta.size == file.bytes else { throw PrismError.denied }
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: file.fileID, bytes: meta.size, remoteRevision: meta.revision)
        }
    }

    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == .mobile_cloud else { throw PrismError.denied }
        let id = try WireCheck.id(file.fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: file.bytes)
        }
    }

    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == .mobile_cloud, ShareIdentifier.valid(receipt.fileID) else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        try await session.run { credential in
            _ = try await self.post("/api/file/delete", body: ["fileId": receipt.fileID], credential: credential)
            _ = purgeOnlyThisEntry
            return ()
        }
        return true
    }

    // MARK: Wire

    struct FileMeta {
        let id: String
        let parent: String
        let size: Int64
        let revision: String
    }

    func post(_ path: String, body: [String: Any], credential: DriveCredential) async throws -> [String: Any] {
        let url = try HTTPBuild.url(base, path: path)
        var headers = ["User-Agent": MobileCloudDrive.userAgent, "Accept": "application/json",
                       "Content-Type": "application/json"]
        if !credential.accessToken.isEmpty {
            guard HTTPBuild.isHeaderSafe(credential.accessToken) else { throw PrismError.reauthorize }
            headers["Authorization"] = "Token " + credential.accessToken
        }
        if let cookie = credential.cookie, !cookie.isEmpty { headers["Cookie"] = cookie }
        let request = try HTTPBuild.request(url, method: "POST", headers: headers, body: try HTTPBuild.jsonBody(body))
        let response = try await http.send(request)
        if response.status == 401 || response.status == 403 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let code = JSONAny.int(object, "code"), [401, 403].contains(code) { throw AuthExpired() }
        if let code = JSONAny.int(object, "code"), code != 0, code != 200 { throw PrismError.denied }
        return object
    }

    static func fileItem(_ raw: [String: Any]) -> DriveFileItem? {
        guard let id = JSONAny.string(raw, "id"), !id.isEmpty else { return nil }
        let name = JSONAny.string(raw, "name") ?? id
        let folder = JSONAny.bool(raw, "isFolder") ?? false
        let size = JSONAny.int64(raw, "size") ?? 0
        return DriveFileItem(id: id, name: name, isFolder: folder, sizeBytes: size,
                             modifiedAt: JSONAny.date(raw, "updatedAt"))
    }

    static func shareEntry(_ raw: [String: Any]) -> ShareEntry? {
        guard let id = JSONAny.string(raw, "id"), !id.isEmpty else { return nil }
        let name = JSONAny.string(raw, "name") ?? id
        let folder = JSONAny.bool(raw, "isFolder") ?? false
        let size = JSONAny.int64(raw, "size") ?? 0
        return ShareEntry(id: id, name: name, bytes: size, folder: folder)
    }

    func meta(credential: DriveCredential, fileID: String) async throws -> FileMeta {
        let object = try await post("/api/file/info", body: ["fileId": fileID], credential: credential)
        let data = JSONAny.payload(object)
        guard let id = JSONAny.string(data, "id"), !id.isEmpty else { throw PrismError.malformed }
        let parent = JSONAny.string(data, "parentId") ?? ""
        let size = JSONAny.int64(data, "size") ?? 0
        let revision = JSONAny.string(data, "etag") ?? JSONAny.string(data, "revision")
            ?? "\(size)-\(JSONAny.string(data, "updatedAt") ?? "")"
        return FileMeta(id: id, parent: parent, size: size, revision: revision)
    }

    func ticket(credential: DriveCredential, fileID: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let object = try await post("/api/file/download", body: ["fileId": fileID], credential: credential)
        let data = JSONAny.payload(object)
        guard let linkText = JSONAny.string(data, "url") ?? JSONAny.string(data, "downloadUrl"),
              let link = URL(string: linkText), EndpointPolicy.valid(link), link.scheme?.lowercased() == "https" else {
            throw PrismError.denied
        }
        let size = JSONAny.int64(data, "size") ?? expectedSize
        if let expected = expectedSize, let actual = JSONAny.int64(data, "size"), actual != expected {
            throw PrismError.denied
        }
        var headers = ["User-Agent": MobileCloudDrive.userAgent]
        if let cookie = credential.cookie, !cookie.isEmpty { headers["Cookie"] = cookie }
        let expires = HTTPBuild.iso8601(JSONAny.string(data, "expiresAt"))
            ?? environment.clock().addingTimeInterval(600)
        return DirectStreamTicket(url: link, headers: headers, expiresAt: expires, sizeBytes: size)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case PrismError.reauthorize: "授权已失效"
        case PrismError.denied: "服务端拒绝请求"
        case PrismError.malformed: "响应格式异常"
        default: "请求失败"
        }
    }
}
