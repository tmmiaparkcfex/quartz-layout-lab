import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OpenList / AList 聚合网关：地址 + 账号/Token，个人目录与原画直链（含 302 头透传）。
public struct OpenListDrive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    public let drive = Drive.openlist
    static let userAgent = "Prism4K/3.3 (iPhone; iOS 17) PrismCloudDriveKit"

    private let config: DriveConfiguration
    private let environment: DriveEnvironment
    private let base: URL?
    private let http: HTTPClient
    private let session: CredentialSession

    public init(environment: DriveEnvironment = .live(), configuration: DriveConfiguration = .init()) {
        self.environment = environment
        self.config = configuration
        var resolved: URL?
        if let text = configuration.baseURL, let url = URL(string: text),
           EndpointPolicy.secure(url, allowLocalHTTP: true), url.query == nil, url.fragment == nil {
            resolved = url
        }
        self.base = resolved
        self.http = HTTPClient(transport: environment.transport)
        let http = self.http
        let baseURL = resolved
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: .openlist), clock: environment.clock) { credential in
            try await OpenListDrive.refresh(credential, base: baseURL, http: http)
        }
    }

    public var isBound: Bool {
        guard let data = try? environment.vault.read(CredentialSession.key(for: .openlist)) else { return false }
        return (try? JSONDecoder().decode(DriveCredential.self, from: data)) != nil
    }
    public var bound: Bool { isBound }

    private func requireBase() throws -> URL {
        guard let base else { throw PrismError.configuration }
        return base
    }

    // MARK: Login

    public func login() -> AsyncStream<QRLoginState> {
        let config = self.config
        let http = self.http
        let session = self.session
        let base = self.base
        return AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    guard let base else {
                        stream.yield(.unavailable("请先填写 OpenList 地址"))
                        return
                    }
                    if let token = config.token, !token.isEmpty {
                        let credential = DriveCredential(account: WireCheck.account(config.username ?? "openlist"),
                                                         accessToken: token)
                        let name = try await OpenListDrive.me(base: base, credential: credential, http: http)
                        var stored = credential
                        stored.account = WireCheck.account(name.isEmpty ? credential.account : name)
                        try await session.save(stored)
                        stream.yield(.success)
                        return
                    }
                    guard let username = config.username, !username.isEmpty,
                          let password = config.password, !password.isEmpty else {
                        stream.yield(.unavailable("请填写 OpenList 账号密码或 Token"))
                        return
                    }
                    let url = try HTTPBuild.url(base.absoluteString, path: "/api/auth/login")
                    let request = try HTTPBuild.request(url, method: "POST", headers: [
                        "User-Agent": OpenListDrive.userAgent, "Accept": "application/json", "Content-Type": "application/json"
                    ], body: try HTTPBuild.jsonBody(["username": username, "password": password]))
                    let response = try await http.send(request)
                    guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
                        stream.yield(.unavailable("OpenList 账号或密码错误"))
                        return
                    }
                    // AList/OpenList wraps the token in `data.token`.
                    let payload = JSONAny.payload(object)
                    guard let token = JSONAny.string(payload, "token") ?? JSONAny.string(object, "token"), !token.isEmpty else {
                        stream.yield(.unavailable("OpenList 账号或密码错误"))
                        return
                    }
                    try await session.save(DriveCredential(account: WireCheck.account(username), accessToken: token))
                    stream.yield(.success)
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("OpenList 登录未完成：\(OpenListDrive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    public func renew() async throws { _ = try await session.refreshNow() }
    public func logout() async { await session.clear() }

    static func me(base: URL, credential: DriveCredential, http: HTTPClient) async throws -> String {
        guard !credential.accessToken.isEmpty, HTTPBuild.isHeaderSafe(credential.accessToken) else {
            throw AuthExpired()
        }
        let url = try HTTPBuild.url(base.absoluteString, path: "/api/me")
        let request = try HTTPBuild.request(url, method: "GET", headers: [
            "User-Agent": userAgent, "Accept": "application/json", "Authorization": credential.accessToken
        ])
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let code = JSONAny.int(object, "code"), code != 200 { throw PrismError.denied }
        return JSONAny.string(JSONAny.payload(object), "username") ?? ""
    }

    static func refresh(_ credential: DriveCredential, base: URL?, http: HTTPClient) async throws -> DriveCredential {
        guard let base else { throw PrismError.configuration }
        do {
            _ = try await me(base: base, credential: credential, http: http)
        } catch is AuthExpired {
            throw PrismError.reauthorize
        }
        return credential
    }

    // MARK: Personal directory

    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let path = OpenListDrive.normalizedPath(folderID ?? "/")
            let page = max(Int(cursor ?? "1") ?? 1, 1)
            let object = try await self.post("/api/fs/list", body: [
                "path": path, "password": "", "page": page, "per_page": 100, "refresh": false
            ], credential: credential)
            let data = JSONAny.payload(object)
            let rows = (JSONAny.array(data, "content") ?? []).compactMap { $0 as? [String: Any] }
            let items = rows.compactMap { OpenListDrive.fileItem($0, parent: path) }
            let total = JSONAny.int(data, "total") ?? items.count
            let next = page * 100 < total ? String(page + 1) : nil
            return (items, next)
        }
    }

    public func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        let path = OpenListDrive.normalizedPath(fileID)
        guard path != "/" else { throw PrismError.malformed }
        return try await session.run { credential in
            try await self.ticket(credential: credential, path: path, expectedSize: nil)
        }
    }

    // MARK: Share is provided by the upstream drives, not by OpenList itself

    public func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        throw PrismError.unsupported
    }

    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            let path = "/" + name
            var exists = false
            do {
                let object = try await self.post("/api/fs/get", body: ["path": path], credential: credential)
                exists = JSONAny.bool(JSONAny.payload(object), "is_dir") == true
            } catch PrismError.denied {
                exists = false
            }
            if exists { return CacheRoot(account: credential.account, folder: path) }
            guard create else { throw PrismError.denied }
            _ = try await self.post("/api/fs/mkdir", body: ["path": path], credential: credential)
            return CacheRoot(account: credential.account, folder: path)
        }
    }

    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        throw PrismError.unsupported
    }

    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == .openlist else { throw PrismError.denied }
        return try await session.run { credential in
            let path = OpenListDrive.normalizedPath(file.fileID)
            let object = try await self.post("/api/fs/get", body: ["path": path], credential: credential)
            let data = JSONAny.payload(object)
            guard JSONAny.bool(data, "is_dir") != true else { throw PrismError.denied }
            let name = JSONAny.string(data, "name") ?? (path as NSString).lastPathComponent
            guard name == (path as NSString).lastPathComponent else { throw PrismError.denied }
            let parent = (path as NSString).deletingLastPathComponent
            guard parent == file.folderID else { throw PrismError.denied }
            let size = JSONAny.int64(data, "size") ?? 0
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: path, bytes: size, remoteRevision: OpenListDrive.revision(data: data, size: size))
        }
    }

    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == .openlist else { throw PrismError.denied }
        let path = OpenListDrive.normalizedPath(file.fileID)
        guard path != "/" else { throw PrismError.malformed }
        return try await session.run { credential in
            try await self.ticket(credential: credential, path: path, expectedSize: file.bytes)
        }
    }

    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == .openlist else { return false }
        let path = OpenListDrive.normalizedPath(receipt.fileID)
        guard path.hasPrefix("/" + AutoCacheFolder.name + "/") else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        let dir = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        try await session.run { credential in
            _ = try await self.post("/api/fs/remove", body: ["dir": dir, "names": [name]], credential: credential)
            _ = purgeOnlyThisEntry
            return ()
        }
        return true
    }

    // MARK: Wire

    static func normalizedPath(_ raw: String?) -> String {
        guard var path = raw, !path.isEmpty else { return "/" }
        if !path.hasPrefix("/") { path = "/" + path }
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        return path
    }

    static func fileItem(_ raw: [String: Any], parent: String) -> DriveFileItem? {
        guard let name = JSONAny.string(raw, "name"), !name.isEmpty,
              !name.contains("/"), name != ".", name != ".." else { return nil }
        let path = parent == "/" ? "/" + name : parent + "/" + name
        let folder = JSONAny.bool(raw, "is_dir") ?? false
        let size = JSONAny.int64(raw, "size") ?? 0
        return DriveFileItem(id: path, name: name, isFolder: folder, sizeBytes: size,
                             modifiedAt: JSONAny.date(raw, "modified"))
    }

    static func revision(data: [String: Any], size: Int64) -> String {
        let sign = JSONAny.string(data, "sign") ?? ""
        let modified = JSONAny.string(data, "modified") ?? ""
        return "\(sign)|\(size)|\(modified)"
    }

    func post(_ path: String, body: [String: Any], credential: DriveCredential) async throws -> [String: Any] {
        guard !credential.accessToken.isEmpty, HTTPBuild.isHeaderSafe(credential.accessToken) else {
            throw PrismError.reauthorize
        }
        let base = try requireBase()
        let url = try HTTPBuild.url(base.absoluteString, path: path)
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": OpenListDrive.userAgent, "Accept": "application/json",
            "Content-Type": "application/json", "Authorization": credential.accessToken
        ], body: try HTTPBuild.jsonBody(body))
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let code = JSONAny.int(object, "code") {
            if code == 401 { throw AuthExpired() }
            if code != 200 { throw PrismError.denied }
        }
        return object
    }

    func ticket(credential: DriveCredential, path: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let object = try await post("/api/fs/get", body: ["path": path], credential: credential)
        let data = JSONAny.payload(object)
        guard JSONAny.bool(data, "is_dir") != true else { throw PrismError.denied }
        guard let rawText = JSONAny.string(data, "raw_url"), !rawText.isEmpty else { throw PrismError.denied }
        let base = try requireBase()
        guard let resolved = URL(string: rawText, relativeTo: base)?.absoluteURL,
              EndpointPolicy.valid(resolved) else { throw PrismError.denied }
        if resolved.scheme?.lowercased() != "https" {
            guard EndpointPolicy.isLocal(base), EndpointPolicy.sameOrigin(base, resolved) else {
                throw PrismError.denied
            }
        }
        var headers = ["User-Agent": OpenListDrive.userAgent]
        if let provided = JSONAny.dict(data, "header") {
            for (key, value) in provided {
                guard let text = value as? String, HTTPBuild.isHeaderSafe(key), HTTPBuild.isHeaderSafe(text),
                      !["host", "content-length", "transfer-encoding", "connection"].contains(key.lowercased()) else {
                    continue
                }
                headers[key] = text
            }
        }
        if let sign = JSONAny.string(data, "sign"), !sign.isEmpty, HTTPBuild.isHeaderSafe(sign) {
            headers["Sign"] = sign
        }
        if let expected = expectedSize, let actual = JSONAny.int64(data, "size"), actual != expected {
            throw PrismError.denied
        }
        let expires = HTTPBuild.iso8601(JSONAny.string(data, "expiresAt"))
            ?? environment.clock().addingTimeInterval(300)
        return DirectStreamTicket(
            url: resolved,
            headers: headers,
            expiresAt: expires,
            sizeBytes: JSONAny.int64(data, "size") ?? expectedSize
        )
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case PrismError.configuration: "请填写 OpenList 地址"
        case PrismError.reauthorize: "Token 已失效"
        case PrismError.denied: "OpenList 拒绝请求"
        case PrismError.malformed: "响应格式异常"
        default: "请求失败"
        }
    }
}
