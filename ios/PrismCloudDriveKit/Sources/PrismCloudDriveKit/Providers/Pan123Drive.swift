import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 123 云盘开放平台：clientID/clientSecret 换 token、目录浏览、原画直链。
public struct Pan123Drive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    public let drive = Drive.pan123
    static let userAgent = "Prism4K/3.3 (iPhone; iOS 17) PrismCloudDriveKit"
    public static let defaultBase = "https://open-api.123pan.com"

    private let config: DriveConfiguration
    private let environment: DriveEnvironment
    private let base: String
    private let http: HTTPClient
    private let session: CredentialSession

    public init(environment: DriveEnvironment = .live(), configuration: DriveConfiguration = .init()) {
        self.environment = environment
        self.config = configuration
        let base = (configuration.baseURL?.isEmpty == false ? configuration.baseURL! : Pan123Drive.defaultBase)
        self.base = base
        self.http = HTTPClient(transport: environment.transport)
        let http = self.http
        let baseURL = base
        let config = configuration
        let clock = environment.clock
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: .pan123), clock: clock) { credential in
            try await Pan123Drive.refresh(credential, base: baseURL, config: config, http: http, clock: clock)
        }
    }

    public var isBound: Bool {
        guard let data = try? environment.vault.read(CredentialSession.key(for: .pan123)) else { return false }
        return (try? JSONDecoder().decode(DriveCredential.self, from: data)) != nil
    }
    public var bound: Bool { isBound }

    // MARK: Login (OpenAPI credential verification)

    public func login() -> AsyncStream<QRLoginState> {
        let config = self.config
        let base = self.base
        let http = self.http
        let session = self.session
        let clock = environment.clock
        if let client = try? config.requireClient() {
            return openAPILogin(client: client, base: base, http: http, session: session, clock: clock)
        }
        return webQRLogin(http: http, session: session, clock: clock)
    }

    private func openAPILogin(client: (id: String, secret: String), base: String, http: HTTPClient,
                              session: CredentialSession,
                              clock: @escaping @Sendable () -> Date) -> AsyncStream<QRLoginState> {
        AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let token = try await Pan123Drive.fetchToken(client: client, base: base, http: http)
                    let account = (try? await Pan123Drive.userID(token: token.accessToken, base: base, http: http))
                        ?? "123-\(client.id.prefix(8))"
                    let credential = DriveCredential(
                        account: WireCheck.account(account),
                        accessToken: token.accessToken,
                        expiresAt: clock().addingTimeInterval(TimeInterval(token.expiresIn))
                    )
                    try await session.save(credential)
                    stream.yield(.success)
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("123 云盘 OpenAPI 授权未完成：\(Pan123Drive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Free web QR login (no developer key required)

    static let webBase = "https://login.123pan.com/api/user/qr-code"
    static let webUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Prism4K/4.5"

    struct WebQR: Sendable {
        let uniID: String
        let content: String
    }

    private static func webHeaders(loginUUID: String = "") -> [String:String] {
        var headers = [
            "User-Agent": webUserAgent,
            "Accept": "application/json",
            "Origin": "https://login.123pan.com",
            "Referer": "https://login.123pan.com/",
            "app-version": "3",
            "platform": "web"
        ]
        if !loginUUID.isEmpty { headers["loginuuid"] = loginUUID }
        return headers
    }

    static func webQRBegin(http: HTTPClient) async throws -> WebQR {
        let url = try HTTPBuild.url(webBase, path:"generate")
        let request = try HTTPBuild.request(url, method:"GET", headers:webHeaders(loginUUID:UUID().uuidString))
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let code = JSONAny.int(object,"code"), code != 200, code != 0 { throw PrismError.denied }
        let data = JSONAny.payload(object)
        guard let uniID = JSONAny.string(data,"uniID"), !uniID.isEmpty,
              let rawURL = JSONAny.string(data,"url"), !rawURL.isEmpty,
              let parsed = URL(string:rawURL), EndpointPolicy.valid(parsed),
              parsed.scheme?.lowercased() == "https" else { throw PrismError.malformed }
        let content = rawURL + (rawURL.contains("?") ? "&" : "?") + "env=production&uniID=\(uniID)&source=123pan&type=login"
        guard let contentURL = URL(string:content), EndpointPolicy.valid(contentURL) else { throw PrismError.malformed }
        return WebQR(uniID:uniID,content:contentURL.absoluteString)
    }

    static func webQRResult(_ uniID: String, http: HTTPClient) async throws -> (status: Int, token: String?) {
        let url = try HTTPBuild.url(webBase, path:"result", query:["uniID":uniID])
        let request = try HTTPBuild.request(url, method:"GET", headers:webHeaders())
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        let code = JSONAny.int(object,"code")
        let data = JSONAny.payload(object)
        let status = JSONAny.int(data,"loginStatus") ?? 0
        let token = JSONAny.string(data,"token") ?? JSONAny.string(data,"accessToken") ?? JSONAny.string(data,"access_token")
        if code == 200, let token, !token.isEmpty { return (3,token) }
        return (status,token?.isEmpty == false ? token : nil)
    }

    private func webQRLogin(http: HTTPClient, session: CredentialSession,
                            clock: @escaping @Sendable () -> Date) -> AsyncStream<QRLoginState> {
        AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let qr = try await Pan123Drive.webQRBegin(http: http)
                    stream.yield(.code(qr.content, URL(string:qr.content)))
                    let deadline = clock().addingTimeInterval(180)
                    while clock() < deadline {
                        try Task.checkCancellation()
                        let result = try await Pan123Drive.webQRResult(qr.uniID, http: http)
                        if result.status == 3, let token = result.token, !token.isEmpty {
                            let credential = DriveCredential(
                                account:"123-\(qr.uniID.prefix(8))",
                                accessToken:token,
                                expiresAt:clock().addingTimeInterval(90 * 24 * 3600),
                                extras:["web_qr":"1"]
                            )
                            try await session.save(credential)
                            stream.yield(.success)
                            return
                        }
                        if result.status == 2 {
                            stream.yield(.unavailable("已取消登录，请重新扫码"))
                            return
                        }
                        if result.status == 4 {
                            stream.yield(.unavailable("二维码已过期，请重新获取"))
                            return
                        }
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                    stream.yield(.unavailable("二维码已过期，请重新获取"))
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("123 云盘扫码未完成：\(Pan123Drive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    public func renew() async throws { _ = try await session.refreshNow() }
    public func logout() async { await session.clear() }

    struct Token {
        let accessToken: String
        let expiresIn: Int
    }

    static func fetchToken(client: (id: String, secret: String), base: String, http: HTTPClient) async throws -> Token {
        let url = try HTTPBuild.url(base, path: "/api/v1/access_token")
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": userAgent, "Accept": "application/json", "Content-Type": "application/json"
        ], body: try HTTPBuild.jsonBody(["clientID": client.id, "clientSecret": client.secret]))
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let code = JSONAny.int(object, "code"), code != 0 { throw PrismError.denied }
        let data = JSONAny.payload(object)
        guard let token = JSONAny.string(data, "accessToken"), !token.isEmpty else { throw PrismError.malformed }
        return Token(accessToken: token, expiresIn: JSONAny.int(data, "expiresIn") ?? 3600)
    }

    static func refresh(_ credential: DriveCredential, base: String, config: DriveConfiguration,
                        http: HTTPClient, clock: @escaping @Sendable () -> Date) async throws -> DriveCredential {
        let client = try config.requireClient()
        let token = try await fetchToken(client: client, base: base, http: http)
        var updated = credential
        updated.accessToken = token.accessToken
        updated.expiresAt = clock().addingTimeInterval(TimeInterval(token.expiresIn))
        return updated
    }

    static func userID(token: String, base: String, http: HTTPClient) async throws -> String {
        let url = try HTTPBuild.url(base, path: "/api/v1/user/info")
        let request = try HTTPBuild.request(url, method: "GET", headers: [
            "User-Agent": userAgent, "Accept": "application/json", "Authorization": "Bearer " + token
        ])
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.malformed
        }
        let data = JSONAny.payload(object)
        guard let uid = JSONAny.string(data, "uid") ?? JSONAny.string(data, "userId"), !uid.isEmpty else {
            throw PrismError.malformed
        }
        return uid
    }

    // MARK: Personal directory

    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let parent = Int(folderID ?? "0") ?? 0
            let next = Int(cursor ?? "0") ?? 0
            let object = try await self.post("/api/v1/file/list", body: [
                "parentFileId": parent, "limit": 100, "next": next,
                "orderBy": "file_name", "orderDirection": "asc", "trashed": false
            ], credential: credential)
            let data = JSONAny.payload(object)
            let rows = (JSONAny.array(data, "fileList") ?? []).compactMap { $0 as? [String: Any] }
            let items = rows.compactMap(Pan123Drive.fileItem)
            let nextCursor = JSONAny.int(data, "next") ?? 0
            return (items, nextCursor > 0 ? String(nextCursor) : nil)
        }
    }

    public func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        let id = try WireCheck.id(fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: nil)
        }
    }

    // MARK: Share is not offered by the 123 OpenAPI tier used here

    public func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        throw PrismError.unsupported
    }

    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            var cursor = 0
            while cursor >= 0 {
                let object = try await self.post("/api/v1/file/list", body: [
                    "parentFileId": 0, "limit": 100, "next": cursor,
                    "orderBy": "file_name", "orderDirection": "asc", "trashed": false
                ], credential: credential)
                let data = JSONAny.payload(object)
                let rows = (JSONAny.array(data, "fileList") ?? []).compactMap { $0 as? [String: Any] }
                if let hit = rows.first(where: { JSONAny.string($0, "fileName") == name && JSONAny.int($0, "type") == 1 }),
                   let fid = JSONAny.string(hit, "fileId") {
                    return CacheRoot(account: credential.account, folder: fid)
                }
                let next = JSONAny.int(data, "next") ?? 0
                if next <= 0 || next == cursor { break }
                cursor = next
            }
            guard create else { throw PrismError.denied }
            let object = try await self.post("/api/v1/file/mkdir", body: ["parentId": 0, "name": name], credential: credential)
            let data = JSONAny.payload(object)
            guard let fid = JSONAny.string(data, "dirId"), ShareIdentifier.valid(fid) else { throw PrismError.denied }
            return CacheRoot(account: credential.account, folder: fid)
        }
    }

    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        throw PrismError.unsupported
    }

    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == .pan123 else { throw PrismError.denied }
        return try await session.run { credential in
            let meta = try await self.meta(credential: credential, fileID: file.fileID)
            guard meta.parent == file.folderID, meta.size == file.bytes else { throw PrismError.denied }
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: file.fileID, bytes: meta.size, remoteRevision: meta.revision)
        }
    }

    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == .pan123 else { throw PrismError.denied }
        let id = try WireCheck.id(file.fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: file.bytes)
        }
    }

    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == .pan123, ShareIdentifier.valid(receipt.fileID) else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        try await session.run { credential in
            _ = try await self.post("/api/v1/file/delete", body: ["fileId": receipt.fileID], credential: credential)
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
        guard !credential.accessToken.isEmpty, HTTPBuild.isHeaderSafe(credential.accessToken) else {
            throw PrismError.reauthorize
        }
        let url = try HTTPBuild.url(base, path: path)
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": Pan123Drive.userAgent, "Accept": "application/json",
            "Content-Type": "application/json", "Authorization": "Bearer " + credential.accessToken
        ], body: try HTTPBuild.jsonBody(body))
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let code = JSONAny.int(object, "code") {
            if code == 401 { throw AuthExpired() }
            if code != 0 { throw PrismError.denied }
        }
        return object
    }

    static func fileItem(_ raw: [String: Any]) -> DriveFileItem? {
        guard let id = JSONAny.string(raw, "fileId"), !id.isEmpty else { return nil }
        let name = JSONAny.string(raw, "fileName") ?? id
        let folder = JSONAny.int(raw, "type") == 1
        let size = JSONAny.int64(raw, "size") ?? 0
        return DriveFileItem(id: id, name: name, isFolder: folder, sizeBytes: size,
                             modifiedAt: JSONAny.date(raw, "updatedAt"))
    }

    func meta(credential: DriveCredential, fileID: String) async throws -> FileMeta {
        let object = try await post("/api/v1/file/detail", body: ["fileId": fileID], credential: credential)
        let data = JSONAny.payload(object)
        guard let id = JSONAny.string(data, "fileId"), !id.isEmpty else { throw PrismError.malformed }
        let parent = JSONAny.string(data, "parentFileId") ?? ""
        let size = JSONAny.int64(data, "size") ?? 0
        let revision = JSONAny.string(data, "etag") ?? "\(size)-\(JSONAny.string(data, "updatedAt") ?? "")"
        return FileMeta(id: id, parent: parent, size: size, revision: revision)
    }

    func ticket(credential: DriveCredential, fileID: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let object = try await post("/api/v1/file/download_info", body: ["fileId": fileID], credential: credential)
        let data = JSONAny.payload(object)
        guard let linkText = JSONAny.string(data, "downloadUrl") ?? JSONAny.string(data, "url"),
              let link = URL(string: linkText), EndpointPolicy.valid(link), link.scheme?.lowercased() == "https" else {
            throw PrismError.denied
        }
        if let expected = expectedSize, let actual = JSONAny.int64(data, "size"), actual != expected {
            throw PrismError.denied
        }
        let expires = HTTPBuild.iso8601(JSONAny.string(data, "expiresAt"))
            ?? environment.clock().addingTimeInterval(600)
        return DirectStreamTicket(
            url: link,
            headers: ["User-Agent": Pan123Drive.userAgent],
            expiresAt: expires,
            sizeBytes: JSONAny.int64(data, "size") ?? expectedSize
        )
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case PrismError.configuration: "请在设置中填写 123 云盘 clientID/clientSecret"
        case PrismError.reauthorize: "授权已失效"
        case PrismError.denied: "服务端拒绝请求"
        case PrismError.malformed: "响应格式异常"
        default: "请求失败"
        }
    }
}
