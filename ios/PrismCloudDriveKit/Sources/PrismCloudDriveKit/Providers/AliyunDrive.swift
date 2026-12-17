import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 阿里云盘 OpenAPI（OAuth 设备码 + openFile 系列）。
public struct AliyunDrive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    public let drive = Drive.aliyun
    public static let userAgent = "Prism4K/3.3 (iPhone; iOS 17) PrismCloudDriveKit"
    static let apiBase = "https://openapi.alipan.com"
    static let scope = "user:base,file:all:read,file:all:write"

    private let config: DriveConfiguration
    private let environment: DriveEnvironment
    private let http: HTTPClient
    private let session: CredentialSession

    public init(environment: DriveEnvironment = .live(), configuration: DriveConfiguration = .init()) {
        self.environment = environment
        self.config = configuration
        self.http = HTTPClient(transport: environment.transport)
        let http = self.http
        let config = configuration
        let clock = environment.clock
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: .aliyun), clock: clock) { credential in
            try await AliyunDrive.refresh(credential, config: config, http: http, clock: clock)
        }
    }

    public var isBound: Bool { snapshot() != nil }
    public var bound: Bool { isBound }

    private func snapshot() -> DriveCredential? {
        guard let data = try? environment.vault.read(CredentialSession.key(for: .aliyun)) else { return nil }
        return try? JSONDecoder().decode(DriveCredential.self, from: data)
    }

    // MARK: Login / renew

    public func login() -> AsyncStream<QRLoginState> {
        let config = self.config
        let http = self.http
        let session = self.session
        let clock = environment.clock
        return AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    if let client = try? config.requireClient(),
                       let device = try? await AliyunDrive.deviceCode(client: client, http: http) {
                        stream.yield(.code(device.user_code, URL(string: device.verification_uri_complete ?? device.verification_uri)))
                        let deadline = clock().addingTimeInterval(TimeInterval(device.expires_in))
                        let interval = max(device.interval ?? 5, 1)
                        while clock() < deadline {
                            try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                            try Task.checkCancellation()
                            guard let token = try await AliyunDrive.pollToken(device.device_code, client: client, http: http) else { continue }
                            let info = try await AliyunDrive.userInfo(token: token.access_token, http: http)
                            let credential = DriveCredential(
                                account: WireCheck.account(info.user_id ?? ""),
                                accessToken: token.access_token,
                                refreshToken: token.refresh_token,
                                expiresAt: clock().addingTimeInterval(TimeInterval(token.expires_in)),
                                extras: ["drive_id": info.default_drive_id]
                            )
                            try await session.save(credential)
                            stream.yield(.success)
                            return
                        }
                        stream.yield(.unavailable("阿里云盘二维码已过期，请重新获取"))
                        return
                    }
                    try await AliyunDrive.passportLogin(stream: stream, http: http, session: session, clock: clock)
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("阿里云盘授权未完成：\(AliyunDrive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    private static func passportLogin(stream: AsyncStream<QRLoginState>.Continuation,
                                      http: HTTPClient, session: CredentialSession,
                                      clock: @escaping @Sendable () -> Date) async throws {
        let baseQuery = [
            "appName": "aliyun_drive", "fromSite": "52", "appEntrance": "web",
            "isMobile": "false", "lang": "zh_CN", "returnUrl": "", "bizParams": "", "_bx-v": "2.5.3"
        ]
        let generateURL = try HTTPBuild.url("https://passport.aliyundrive.com/newlogin/qrcode/generate.do",
                                            query: baseQuery)
        let genRequest = try HTTPBuild.request(generateURL, method: "GET", headers: [
            "User-Agent": userAgent, "Accept": "application/json"
        ])
        let genResponse = try await http.send(genRequest)
        guard (200..<300).contains(genResponse.status), let genObject = JSONAny.object(genResponse.data),
              let content = JSONAny.dict(genObject, "content"),
              let data = JSONAny.dict(content, "data"),
              let t = JSONAny.string(data, "t"), let ck = JSONAny.string(data, "ck"),
              let codeContent = JSONAny.string(data, "codeContent"), !codeContent.isEmpty else {
            throw PrismError.denied
        }
        stream.yield(.code(codeContent, URL(string: codeContent)))
        let deadline = clock().addingTimeInterval(300)
        while clock() < deadline {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            try Task.checkCancellation()
            var query = baseQuery
            query["t"] = t
            query["ck"] = ck
            let queryURL = try HTTPBuild.url("https://passport.aliyundrive.com/newlogin/qrcode/query.do",
                                             query: query)
            let request = try HTTPBuild.request(queryURL, method: "GET", headers: [
                "User-Agent": userAgent, "Accept": "application/json"
            ])
            let response = try await http.send(request)
            guard (200..<300).contains(response.status), let object = JSONAny.object(response.data),
                  let content = JSONAny.dict(object, "content"),
                  let data = JSONAny.dict(content, "data") else {
                throw PrismError.denied
            }
            if let bizExt = JSONAny.string(data, "bizExt"), !bizExt.isEmpty,
               let decoded = decodeBizExt(bizExt) {
                let token = JSONAny.string(decoded, "accessToken") ?? JSONAny.string(decoded, "access_token")
                let refresh = JSONAny.string(decoded, "refreshToken") ?? JSONAny.string(decoded, "refresh_token")
                let userId = JSONAny.string(decoded, "userId") ?? JSONAny.string(decoded, "user_id") ?? "aliyun-account"
                let driveId = JSONAny.string(decoded, "defaultDriveId") ?? JSONAny.string(decoded, "default_drive_id") ?? ""
                guard let token, !token.isEmpty else { throw PrismError.malformed }
                let credential = DriveCredential(
                    account: WireCheck.account(userId),
                    accessToken: token,
                    refreshToken: refresh,
                    expiresAt: clock().addingTimeInterval(7200),
                    extras: driveId.isEmpty ? [:] : ["drive_id": driveId]
                )
                try await session.save(credential)
                stream.yield(.success)
                return
            }
            let status = JSONAny.string(data, "qrCodeStatus") ?? ""
            if status == "EXPIRED" || status == "CANCELED" { throw PrismError.reauthorize }
        }
        throw PrismError.reauthorize
    }

    private static func decodeBizExt(_ text: String) -> [String: Any]? {
        guard let data = base64Data(text) else { return nil }
        if let object = JSONAny.object(data) { return object }
        if let nested = String(data: data, encoding: .utf8), let inner = base64Data(nested),
           let object = JSONAny.object(inner) { return object }
        return nil
    }

    private static func base64Data(_ text: String) -> Data? {
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value.append("=") }
        return Data(base64Encoded: value)
    }

    public func renew() async throws { _ = try await session.refreshNow() }
    public func logout() async { await session.clear() }

    private struct DeviceCodeResponse: Decodable {
        let device_code: String
        let user_code: String
        let verification_uri: String
        let verification_uri_complete: String?
        let expires_in: Int
        let interval: Int?
    }
    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
    }
    private struct OAuthErrorBody: Decodable {
        let error: String?
    }
    private struct UserInfo: Decodable {
        let user_id: String?
        let user_name: String?
        let default_drive_id: String
    }

    private static func deviceCode(client: (id: String, secret: String), http: HTTPClient) async throws -> DeviceCodeResponse {
        // 官方开放平台扫码授权：POST /oauth/authorize/qrcode（未注册 AppID 返回 400 AppNotExists）
        let url = try HTTPBuild.url(apiBase, path: "/oauth/authorize/qrcode")
        let body = try HTTPBuild.jsonBody(["client_id": client.id, "scope": scope])
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "Content-Type": "application/json", "Accept": "application/json", "User-Agent": userAgent
        ], body: body)
        let response = try await http.send(request)
        guard response.status == 200, let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        let payload = JSONAny.payload(object)
        let device = JSONAny.string(payload, "device_code") ?? JSONAny.string(payload, "code") ?? ""
        let text = JSONAny.string(payload, "qr_code") ?? JSONAny.string(payload, "qrcode_url")
            ?? JSONAny.string(payload, "qr_url") ?? JSONAny.string(payload, "codeContent")
            ?? JSONAny.string(payload, "verification_uri_complete") ?? JSONAny.string(payload, "verification_uri")
            ?? JSONAny.string(payload, "user_code") ?? ""
        guard !device.isEmpty, !text.isEmpty else { throw PrismError.malformed }
        return DeviceCodeResponse(device_code: device,
                                  user_code: JSONAny.string(payload, "user_code") ?? text,
                                  verification_uri: text,
                                  verification_uri_complete: text,
                                  expires_in: JSONAny.int(payload, "expires_in") ?? 300,
                                  interval: JSONAny.int(payload, "interval") ?? 5)
    }
    private static func pollToken(_ deviceCode: String, client: (id: String, secret: String), http: HTTPClient) async throws -> TokenResponse? {
        let url = try HTTPBuild.url(apiBase, path: "/oauth/token")
        let body = HTTPBuild.formBody([
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "device_code": deviceCode,
            "client_id": client.id,
            "client_secret": client.secret
        ])
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json", "User-Agent": userAgent
        ], body: body)
        let response = try await http.send(request)
        if response.status == 200,
           let token = try? JSONDecoder().decode(TokenResponse.self, from: response.data), !token.access_token.isEmpty {
            return token
        }
        if let error = try? JSONDecoder().decode(OAuthErrorBody.self, from: response.data),
           ["authorization_pending", "slow_down"].contains(error.error ?? "") {
            return nil
        }
        throw PrismError.reauthorize
    }

    private static func refresh(_ credential: DriveCredential, config: DriveConfiguration, http: HTTPClient,
                        clock: @escaping @Sendable () -> Date) async throws -> DriveCredential {
        guard let refreshToken = credential.refreshToken, !refreshToken.isEmpty else { throw PrismError.reauthorize }
        let client = try config.requireClient()
        let url = try HTTPBuild.url(apiBase, path: "/oauth/token")
        let body = HTTPBuild.formBody([
            "grant_type": "refresh_token", "refresh_token": refreshToken,
            "client_id": client.id, "client_secret": client.secret
        ])
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json", "User-Agent": userAgent
        ], body: body)
        let response = try await http.send(request)
        guard response.status == 200,
              let token = try? JSONDecoder().decode(TokenResponse.self, from: response.data),
              !token.access_token.isEmpty else { throw PrismError.reauthorize }
        var updated = credential
        updated.accessToken = token.access_token
        if let next = token.refresh_token, !next.isEmpty { updated.refreshToken = next }
        updated.expiresAt = clock().addingTimeInterval(TimeInterval(token.expires_in))
        return updated
    }

    private static func userInfo(token: String, http: HTTPClient) async throws -> UserInfo {
        let url = try HTTPBuild.url(apiBase, path: "/adrive/v1.0/user/get")
        let request = try request(url: url, method: "POST", token: token, body: Data("{}".utf8))
        let response = try await http.send(request)
        try check(response)
        let info = try decode(UserInfo.self, response.data)
        guard !info.default_drive_id.isEmpty else { throw PrismError.malformed }
        if let id = info.user_id, !id.isEmpty { return info }
        if let name = info.user_name, !name.isEmpty {
            return UserInfo(user_id: name, user_name: name, default_drive_id: info.default_drive_id)
        }
        throw PrismError.malformed
    }

    // MARK: Personal directory

    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let driveID = try AliyunDrive.driveID(credential)
            let parent = folderID ?? "root"
            guard parent == "root" || ShareIdentifier.valid(parent) else { throw PrismError.malformed }
            let page = try await self.listPage(credential: credential, driveID: driveID, parent: parent, marker: cursor)
            let items = page.items.map(AliyunDrive.fileItem)
            let next = page.next_marker.flatMap { $0.isEmpty ? nil : $0 }
            return (items, next)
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
        guard share.drive == .aliyun else { return .revoked }
        return try await session.run { credential in
            var token: String
            var marker = ""
            if let page, let parts = CursorCodec.decode(page), parts.count == 2 {
                token = parts[0]
                marker = parts[1]
            } else {
                token = try await self.shareToken(share, credential: credential)
            }
            let body = try HTTPBuild.jsonBody([
                "share_id": share.code, "share_token": token, "parent_file_id": folder ?? "0",
                "limit": 200, "marker": marker
            ])
            let url = try HTTPBuild.url(AliyunDrive.apiBase, path: "/adrive/v1.0/openFile/shareLink/list")
            let request = try AliyunDrive.request(url: url, method: "POST", token: credential.accessToken, body: body)
            let response = try await self.http.send(request)
            if response.status == 404 || response.status == 410 { return .revoked }
            try AliyunDrive.check(response)
            let pageData = try AliyunDrive.decode(AliyunPage.self, response.data)
            let entries = pageData.items.map {
                ShareEntry(id: $0.file_id, name: $0.name ?? $0.file_id, bytes: $0.size ?? 0,
                           folder: ($0.type ?? "file") == "folder")
            }
            let next = pageData.next_marker.flatMap { $0.isEmpty ? nil : CursorCodec.encode([token, $0]) }
            return .available(SharePage(entries: entries, nextPage: next))
        }
    }

    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            let driveID = try AliyunDrive.driveID(credential)
            var marker: String?
            var guardCount = 0
            repeat {
                guardCount += 1
                if guardCount > 128 { throw PrismError.malformed }
                let page = try await self.listPage(credential: credential, driveID: driveID, parent: "root", marker: marker)
                if let hit = page.items.first(where: { ($0.type ?? "") == "folder" && ($0.name ?? "") == name }) {
                    guard ShareIdentifier.valid(hit.file_id) else { throw PrismError.malformed }
                    return CacheRoot(account: credential.account, folder: hit.file_id)
                }
                marker = page.next_marker.flatMap { $0.isEmpty ? nil : $0 }
            } while marker != nil
            guard create else { throw PrismError.denied }
            let body = try HTTPBuild.jsonBody([
                "drive_id": driveID, "parent_file_id": "root", "name": name,
                "type": "folder", "check_name_mode": "refuse"
            ])
            let url = try HTTPBuild.url(AliyunDrive.apiBase, path: "/adrive/v1.0/openFile/create")
            let request = try AliyunDrive.request(url: url, method: "POST", token: credential.accessToken, body: body)
            let response = try await self.http.send(request)
            try AliyunDrive.check(response)
            let created = try AliyunDrive.decode(Created.self, response.data)
            guard !created.file_id.isEmpty, created.file_id != "0" else { throw PrismError.denied }
            return CacheRoot(account: credential.account, folder: created.file_id)
        }
    }

    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        guard share.drive == .aliyun, root.valid, !file.folder, file.bytes >= 0,
              ShareIdentifier.valid(file.id) else { throw PrismError.malformed }
        return try await session.run { credential in
            guard root.account == credential.account else { throw PrismError.denied }
            let driveID = try AliyunDrive.driveID(credential)
            let token = try await self.shareToken(share, credential: credential)
            let body = try HTTPBuild.jsonBody([
                "share_id": share.code, "share_token": token,
                "file_id": file.id, "parent_file_id": root.folder, "drive_id": driveID
            ])
            let url = try HTTPBuild.url(AliyunDrive.apiBase, path: "/adrive/v1.0/openFile/shareLink/save")
            let request = try AliyunDrive.request(url: url, method: "POST", token: credential.accessToken, body: body)
            let response = try await self.http.send(request)
            try AliyunDrive.check(response)
            let saved = try AliyunDrive.decode(Saved.self, response.data)
            guard !saved.file_id.isEmpty, saved.file_id != "0" else { throw PrismError.malformed }
            let meta = try await self.meta(credential: credential, driveID: driveID, fileID: saved.file_id)
            guard meta.parent_file_id == root.folder, meta.size == file.bytes else { throw PrismError.denied }
            let remote = AliyunDrive.revision(meta)
            return Receipts.make(drive: .aliyun, account: root.account, folder: root.folder, file: saved.file_id,
                                 bytes: file.bytes, remoteRevision: remote, nonce: nonce)
        }
    }

    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == .aliyun else { throw PrismError.denied }
        return try await session.run { credential in
            let driveID = try AliyunDrive.driveID(credential)
            let meta = try await self.meta(credential: credential, driveID: driveID, fileID: file.fileID)
            guard meta.parent_file_id == file.folderID, let size = meta.size, size == file.bytes else { throw PrismError.denied }
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: file.fileID, bytes: size, remoteRevision: AliyunDrive.revision(meta))
        }
    }

    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == .aliyun else { throw PrismError.denied }
        let id = try WireCheck.id(file.fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: file.bytes)
        }
    }

    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == .aliyun, ShareIdentifier.valid(receipt.fileID) else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        try await session.run { credential in
            let driveID = try AliyunDrive.driveID(credential)
            let body = try HTTPBuild.jsonBody(["drive_id": driveID, "file_id": receipt.fileID])
            let url = try HTTPBuild.url(AliyunDrive.apiBase, path: "/adrive/v1.0/openFile/delete")
            let request = try AliyunDrive.request(url: url, method: "POST", token: credential.accessToken, body: body)
            let response = try await self.http.send(request)
            try AliyunDrive.check(response)
            // Single-file delete only. This module exposes no recycle-bin empty call.
            _ = purgeOnlyThisEntry
            return ()
        }
        return true
    }

    // MARK: Wire

    struct AliyunFile: Decodable {
        let file_id: String
        let name: String?
        let type: String?
        let size: Int64?
        let updated_at: String?
        let revision_id: String?
        let parent_file_id: String?
    }
    struct AliyunPage: Decodable {
        let items: [AliyunFile]
        let next_marker: String?
    }
    private struct Created: Decodable {
        let file_id: String
    }
    private struct Saved: Decodable {
        let file_id: String
    }
    private struct Download: Decodable {
        let url: String
        let expiration: String?
        let size: Int64?
    }
    private struct ShareToken: Decodable {
        let share_token: String
    }

    static func driveID(_ credential: DriveCredential) throws -> String {
        guard let value = credential.extras["drive_id"], !value.isEmpty else { throw PrismError.reauthorize }
        return value
    }

    static func revision(_ file: AliyunFile) -> String {
        if let revision = file.revision_id, !revision.isEmpty { return revision }
        return "rev-\(file.size ?? 0)-\(file.updated_at ?? "")"
    }

    static func fileItem(_ file: AliyunFile) -> DriveFileItem {
        DriveFileItem(id: file.file_id, name: file.name ?? file.file_id,
                      isFolder: (file.type ?? "file") == "folder",
                      sizeBytes: file.size ?? 0, modifiedAt: HTTPBuild.iso8601(file.updated_at))
    }

    func listPage(credential: DriveCredential, driveID: String, parent: String, marker: String?) async throws -> AliyunPage {
        let body = try HTTPBuild.jsonBody([
            "drive_id": driveID, "parent_file_id": parent, "limit": 200,
            "marker": marker ?? "", "order_by": "name", "order_direction": "ASC", "fields": "*"
        ])
        let url = try HTTPBuild.url(AliyunDrive.apiBase, path: "/adrive/v1.0/openFile/list")
        let request = try AliyunDrive.request(url: url, method: "POST", token: credential.accessToken, body: body)
        let response = try await http.send(request)
        try AliyunDrive.check(response)
        return try AliyunDrive.decode(AliyunPage.self, response.data)
    }

    func shareToken(_ share: DriveShare, credential: DriveCredential) async throws -> String {
        let body = try HTTPBuild.jsonBody(["share_id": share.code, "share_pwd": share.password])
        let url = try HTTPBuild.url(AliyunDrive.apiBase, path: "/adrive/v1.0/openFile/shareLink/getShareToken")
        let request = try AliyunDrive.request(url: url, method: "POST", token: credential.accessToken, body: body)
        let response = try await http.send(request)
        if response.status == 404 || response.status == 410 { throw PrismError.shareDead }
        try AliyunDrive.check(response)
        let token = try AliyunDrive.decode(ShareToken.self, response.data)
        guard !token.share_token.isEmpty else { throw PrismError.denied }
        return token.share_token
    }

    func meta(credential: DriveCredential, driveID: String, fileID: String) async throws -> AliyunFile {
        let body = try HTTPBuild.jsonBody(["drive_id": driveID, "file_id": fileID])
        let url = try HTTPBuild.url(AliyunDrive.apiBase, path: "/adrive/v1.0/openFile/get")
        let request = try AliyunDrive.request(url: url, method: "POST", token: credential.accessToken, body: body)
        let response = try await http.send(request)
        try AliyunDrive.check(response)
        return try AliyunDrive.decode(AliyunFile.self, response.data)
    }

    func ticket(credential: DriveCredential, fileID: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let driveID = try AliyunDrive.driveID(credential)
        let body = try HTTPBuild.jsonBody(["drive_id": driveID, "file_id": fileID, "expire_sec": 900])
        let url = try HTTPBuild.url(AliyunDrive.apiBase, path: "/adrive/v1.0/openFile/getDownloadUrl")
        let request = try AliyunDrive.request(url: url, method: "POST", token: credential.accessToken, body: body)
        let response = try await http.send(request)
        try AliyunDrive.check(response)
        let download = try AliyunDrive.decode(Download.self, response.data)
        guard let link = URL(string: download.url), EndpointPolicy.valid(link),
              link.scheme?.lowercased() == "https" else { throw PrismError.denied }
        if let expected = expectedSize, let actual = download.size, actual != expected { throw PrismError.denied }
        let expires = HTTPBuild.iso8601(download.expiration) ?? Date().addingTimeInterval(900)
        return DirectStreamTicket(
            url: link,
            headers: ["User-Agent": AliyunDrive.userAgent, "Referer": "https://www.alipan.com/"],
            expiresAt: expires,
            sizeBytes: download.size ?? expectedSize
        )
    }

    static func request(url: URL, method: String, token: String, body: Data?) throws -> URLRequest {
        guard !token.isEmpty, HTTPBuild.isHeaderSafe(token) else { throw PrismError.reauthorize }
        var headers = ["Authorization": "Bearer \(token)", "Accept": "application/json", "User-Agent": userAgent]
        if body != nil { headers["Content-Type"] = "application/json" }
        return try HTTPBuild.request(url, method: method, headers: headers, body: body)
    }

    static func check(_ response: HTTPResponse) throws {
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status) else { throw PrismError.denied }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw PrismError.malformed }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case PrismError.configuration: "缺少 OpenAPI AppID/AppSecret"
        case PrismError.reauthorize: "授权已失效"
        case PrismError.denied: "服务端拒绝请求"
        case PrismError.malformed: "响应格式异常"
        case is URLError: "网络连接失败"
        default: "请求失败"
        }
    }
}
