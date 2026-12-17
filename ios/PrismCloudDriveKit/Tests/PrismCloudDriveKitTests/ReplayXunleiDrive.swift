// Offline protocol replay only. Never link to the app or use a network transport.
@testable import PrismCloudDriveKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 迅雷云盘：扫码登录、个人目录、原画直链。
public struct XunleiDrive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    public let drive = Drive.xunlei
    static let userAgent = "Prism4K/3.3 (iPhone; iOS 17) PrismCloudDriveKit"
    public static let defaultBase = "https://api-pan.xunlei.com"

    private let config: DriveConfiguration
    private let environment: DriveEnvironment
    private let base: String
    private let http: HTTPClient
    private let session: CredentialSession

    public init(environment: DriveEnvironment, configuration: DriveConfiguration = .init()) {
        precondition(environment.transport is MockTransport && environment.vault is MemoryCredentialVault)
        self.environment = environment
        self.config = configuration
        let base = (configuration.baseURL?.isEmpty == false ? configuration.baseURL! : XunleiDrive.defaultBase)
        self.base = base
        self.http = HTTPClient(transport: environment.transport)
        let http = self.http
        let baseURL = base
        let clock = environment.clock
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: .xunlei), clock: clock) { credential in
            try await XunleiDrive.refresh(credential, base: baseURL, http: http, clock: clock)
        }
    }

    public var isBound: Bool {
        guard let data = try? environment.vault.read(CredentialSession.key(for: .xunlei)) else { return false }
        return (try? JSONDecoder().decode(DriveCredential.self, from: data)) != nil
    }
    public var bound: Bool { isBound }

    // MARK: Login

    struct QRCreated {
        let id: String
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

    static let loginBase = "https://xluser-ssl.xunlei.com"
    static let loginClientID = "fixture-Xunlei"
    static let loginScope = "profile offline pan sso user"

    public func login() -> AsyncStream<QRLoginState> {
        let http = self.http
        let session = self.session
        let clock = environment.clock
        return AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let created = try await XunleiDrive.createQR(http: http)
                    stream.yield(.code(created.content, created.action))
                    let deadline = clock().addingTimeInterval(created.expiresIn)
                    while clock() < deadline {
                        try await Task.sleep(nanoseconds: UInt64(max(created.interval, 1)) * 1_000_000_000)
                        try Task.checkCancellation()
                        let status = try await XunleiDrive.pollQR(id: created.id, http: http)
                        if status.confirmed {
                            guard let token = status.token ?? status.cookie, !token.isEmpty else {
                                stream.yield(.unavailable("登录成功但未返回会话"))
                                return
                            }
                            let credential = DriveCredential(
                                account: WireCheck.account(status.account ?? "xunlei-account"),
                                accessToken: token,
                                refreshToken: status.refreshToken,
                                expiresAt: clock().addingTimeInterval(TimeInterval(status.expiresIn ?? 7 * 24 * 3600)),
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
                    stream.yield(.unavailable("迅雷云盘授权未完成：\(XunleiDrive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    public func renew() async throws { _ = try await session.refreshNow() }
    public func logout() async { await session.clear() }

    static func createQR(http: HTTPClient) async throws -> QRCreated {
        let url = try HTTPBuild.url(loginBase, path: "/v1/auth/device/code")
        let body = HTTPBuild.formBody(["client_id": loginClientID, "scope": loginScope])
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": userAgent, "Accept": "application/json",
            "Content-Type": "application/x-www-form-urlencoded",
            "Origin": "https://pan.xunlei.com", "Referer": "https://pan.xunlei.com/"
        ], body: body)
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        guard let deviceCode = nonEmpty(object, "device_code"),
              let content = nonEmpty(object, "short_uri_complete")
                ?? nonEmpty(object, "verification_uri_complete")
                ?? nonEmpty(object, "verification_url") else {
            throw PrismError.malformed
        }
        let expires = TimeInterval(JSONAny.int(object, "expires_in") ?? 120)
        let interval = TimeInterval(JSONAny.int(object, "interval") ?? 2)
        return QRCreated(id: deviceCode, content: content, action: URL(string: content),
                         expiresIn: expires, interval: interval)
    }

    static func pollQR(id: String, http: HTTPClient) async throws -> QRStatus {
        let url = try HTTPBuild.url(loginBase, path: "/v1/auth/token")
        let body = HTTPBuild.formBody([
            "client_id": loginClientID,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "device_code": id
        ])
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": userAgent, "Accept": "application/json",
            "Content-Type": "application/x-www-form-urlencoded",
            "Origin": "https://pan.xunlei.com", "Referer": "https://pan.xunlei.com/"
        ], body: body)
        let response = try await http.send(request)
        guard let object = JSONAny.object(response.data) else { throw PrismError.denied }
        if let access = JSONAny.string(object, "access_token"), !access.isEmpty {
            return QRStatus(confirmed: true, expired: false,
                            token: access,
                            refreshToken: JSONAny.string(object, "refresh_token"),
                            expiresIn: JSONAny.int(object, "expires_in"),
                            account: JSONAny.string(object, "sub") ?? JSONAny.string(object, "user_id"),
                            cookie: nil)
        }
        let error = (JSONAny.string(object, "error") ?? "").lowercased()
        if ["authorization_pending", "slow_down"].contains(error) {
            return QRStatus(confirmed: false, expired: false, token: nil, refreshToken: nil,
                            expiresIn: nil, account: nil, cookie: nil)
        }
        if ["expired_token", "access_denied", "invalid_grant"].contains(error) {
            return QRStatus(confirmed: false, expired: true, token: nil, refreshToken: nil,
                            expiresIn: nil, account: nil, cookie: nil)
        }
        throw PrismError.denied
    }

    static func nonEmpty(_ object: [String: Any], _ key: String) -> String? {
        guard let value = JSONAny.string(object, key), !value.isEmpty else { return nil }
        return value
    }

    static func refresh(_ credential: DriveCredential, base: String, http: HTTPClient,
                        clock: @escaping @Sendable () -> Date) async throws -> DriveCredential {
        guard let refresh = credential.refreshToken, !refresh.isEmpty else { throw PrismError.reauthorize }
        let url = try HTTPBuild.url(loginBase, path: "/v1/auth/token")
        let body = HTTPBuild.formBody([
            "client_id": loginClientID,
            "grant_type": "refresh_token",
            "refresh_token": refresh
        ])
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": userAgent, "Accept": "application/json",
            "Content-Type": "application/x-www-form-urlencoded",
            "Origin": "https://pan.xunlei.com", "Referer": "https://pan.xunlei.com/"
        ], body: body)
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data),
              let token = JSONAny.string(object, "access_token"), !token.isEmpty else {
            throw PrismError.reauthorize
        }
        var updated = credential
        updated.accessToken = token
        if let next = JSONAny.string(object, "refresh_token"), !next.isEmpty { updated.refreshToken = next }
        if let expires = JSONAny.int(object, "expires_in") {
            updated.expiresAt = clock().addingTimeInterval(TimeInterval(expires))
        }
        _ = base
        return updated
    }

    // MARK: Personal directory

    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let object = try await self.get("drive/v1/files", query: [
                "parent_id": folderID ?? "", "page_token": cursor ?? "", "limit": "100",
                "with_audit": "true", "filters": "trashed:false"
            ], credential: credential)
            let rows = (JSONAny.array(object, "files") ?? []).compactMap { $0 as? [String: Any] }
            let items = rows.compactMap(XunleiDrive.fileItem)
            let next = JSONAny.string(object, "next_page_token")
            return (items, next?.isEmpty == false ? next : nil)
        }
    }

    public func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        let id = try WireCheck.id(fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: nil)
        }
    }

    // MARK: Share is not part of the xunlei OpenAPI tier used here

    public func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        throw PrismError.unsupported
    }

    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            var token: String? = nil
            var visits = 0
            repeat {
                visits += 1
                if visits > 64 { throw PrismError.malformed }
                let object = try await self.get("drive/v1/files", query: [
                    "parent_id": "", "page_token": token ?? "", "limit": "100",
                    "with_audit": "true", "filters": "trashed:false"
                ], credential: credential)
                let rows = (JSONAny.array(object, "files") ?? []).compactMap { $0 as? [String: Any] }
                if let hit = rows.first(where: {
                    JSONAny.string($0, "name") == name && JSONAny.string($0, "kind") == "drive#folder"
                }), let fid = JSONAny.string(hit, "id"), ShareIdentifier.valid(fid) {
                    return CacheRoot(account: credential.account, folder: fid)
                }
                let next = JSONAny.string(object, "next_page_token")
                token = (next?.isEmpty == false) ? next : nil
            } while token != nil
            guard create else { throw PrismError.denied }
            let object = try await self.post("drive/v1/files", body: [
                "name": name, "parent_id": "", "kind": "drive#folder"
            ], credential: credential)
            let data = JSONAny.payload(object)
            guard let fid = JSONAny.string(data, "id")
                ?? JSONAny.string(JSONAny.dict(data, "file") ?? [:], "id"),
                  ShareIdentifier.valid(fid) else { throw PrismError.denied }
            return CacheRoot(account: credential.account, folder: fid)
        }
    }

    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        throw PrismError.unsupported
    }

    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == .xunlei else { throw PrismError.denied }
        return try await session.run { credential in
            let meta = try await self.meta(credential: credential, fileID: file.fileID)
            guard meta.parent == file.folderID, meta.size == file.bytes else { throw PrismError.denied }
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: file.fileID, bytes: meta.size, remoteRevision: meta.revision)
        }
    }

    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == .xunlei else { throw PrismError.denied }
        let id = try WireCheck.id(file.fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: file.bytes)
        }
    }

    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == .xunlei, ShareIdentifier.valid(receipt.fileID) else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        try await session.run { credential in
            let url = try HTTPBuild.url(self.base, path: "/drive/v1/files/\(receipt.fileID)")
            let request = try self.request(url: url, method: "DELETE", credential: credential, body: nil)
            let response = try await self.http.send(request)
            if response.status == 401 { throw AuthExpired() }
            guard (200..<300).contains(response.status) || response.status == 204 else { throw PrismError.denied }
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

    func request(url: URL, method: String, credential: DriveCredential, body: Data?) throws -> URLRequest {
        guard !credential.accessToken.isEmpty, HTTPBuild.isHeaderSafe(credential.accessToken) else {
            throw PrismError.reauthorize
        }
        var headers = ["User-Agent": XunleiDrive.userAgent, "Accept": "application/json",
                       "Authorization": "Bearer " + credential.accessToken]
        if body != nil { headers["Content-Type"] = "application/json" }
        return try HTTPBuild.request(url, method: method, headers: headers, body: body)
    }

    func get(_ path: String, query: [String: String], credential: DriveCredential) async throws -> [String: Any] {
        let url = try HTTPBuild.url(base, path: path, query: query)
        let request = try request(url: url, method: "GET", credential: credential, body: nil)
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        return object
    }

    func post(_ path: String, body: [String: Any], credential: DriveCredential) async throws -> [String: Any] {
        let url = try HTTPBuild.url(base, path: path)
        let request = try request(url: url, method: "POST", credential: credential, body: try HTTPBuild.jsonBody(body))
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        return object
    }

    static func fileItem(_ raw: [String: Any]) -> DriveFileItem? {
        guard let id = JSONAny.string(raw, "id"), !id.isEmpty else { return nil }
        let name = JSONAny.string(raw, "name") ?? id
        let folder = JSONAny.string(raw, "kind") == "drive#folder"
        let size = JSONAny.int64(raw, "size") ?? 0
        return DriveFileItem(id: id, name: name, isFolder: folder, sizeBytes: size,
                             modifiedAt: JSONAny.date(raw, "modified_time"))
    }

    func meta(credential: DriveCredential, fileID: String) async throws -> FileMeta {
        let url = try HTTPBuild.url(base, path: "/drive/v1/files/\(fileID)")
        let request = try request(url: url, method: "GET", credential: credential, body: nil)
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        let data = JSONAny.dict(object, "file") ?? JSONAny.payload(object)
        guard let id = JSONAny.string(data, "id"), !id.isEmpty else { throw PrismError.malformed }
        let parent = JSONAny.string(data, "parent_id") ?? ""
        let size = JSONAny.int64(data, "size") ?? 0
        let revision = JSONAny.string(data, "etag") ?? JSONAny.string(data, "sha1")
            ?? "\(size)-\(JSONAny.string(data, "modified_time") ?? "")"
        return FileMeta(id: id, parent: parent, size: size, revision: revision)
    }

    func ticket(credential: DriveCredential, fileID: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let url = try HTTPBuild.url(base, path: "/drive/v1/files/\(fileID)/download_url")
        let request = try request(url: url, method: "GET", credential: credential, body: nil)
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        var linkText: String?
        if [301, 302, 303, 307, 308].contains(response.status) {
            linkText = response.header("Location")
        } else if (200..<300).contains(response.status), let object = JSONAny.object(response.data) {
            let data = JSONAny.payload(object)
            linkText = JSONAny.string(data, "download_url") ?? JSONAny.string(data, "url")
                ?? JSONAny.string(data, "web_content_link")
        }
        guard let linkText, let link = URL(string: linkText), EndpointPolicy.valid(link),
              link.scheme?.lowercased() == "https" else { throw PrismError.denied }
        let expires = environment.clock().addingTimeInterval(600)
        return DirectStreamTicket(
            url: link,
            headers: ["User-Agent": XunleiDrive.userAgent],
            expiresAt: expires,
            sizeBytes: expectedSize
        )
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
