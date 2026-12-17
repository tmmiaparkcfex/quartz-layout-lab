import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 115 开放平台：设备码 SHA-256 PKCE、个人目录、原画 downurl。
/// 分享接收走 `config.shareReceiveEnabled` 显式开关（需开放平台单独授权）。
public struct Pan115Drive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    public let drive = Drive.pan115
    static let userAgent = "Prism4K/3.3 (iOS) PrismCloudDriveKit"
    static let authBase = "https://passportapi.115.com/open/"
    static let statusURL = "https://qrcodeapi.115.com/get/status/"
    static let apiBase = "https://proapi.115.com/open/"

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
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: .pan115), clock: clock) { credential in
            try await Pan115Drive.refresh(credential, config: config, http: http, clock: clock)
        }
    }

    public var isBound: Bool {
        guard let data = try? environment.vault.read(CredentialSession.key(for: .pan115)) else { return false }
        return (try? JSONDecoder().decode(DriveCredential.self, from: data)) != nil
    }
    public var bound: Bool { isBound }

    // MARK: Login

    static func validApp(_ id: String) -> Bool {
        (1...24).contains(id.count) && id.allSatisfy { $0.isASCII && $0.isNumber } && id.contains(where: { $0 != "0" })
    }

    public func login() -> AsyncStream<QRLoginState> {
        let config = self.config
        let http = self.http
        let session = self.session
        let clock = environment.clock
        if let app = config.clientID, Pan115Drive.validApp(app) {
            return openPlatformLogin(app: app, http: http, session: session, clock: clock)
        }
        return webQRLogin(http: http, session: session, clock: clock)
    }

    private func openPlatformLogin(app: String, http: HTTPClient, session: CredentialSession,
                                   clock: @escaping @Sendable () -> Date) -> AsyncStream<QRLoginState> {
        AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let verifier = SecureRandom.base64URL(SecureRandom.bytes(48))
                    let challenge = SecureRandom.base64URL(SHA256.hash(Data(verifier.utf8)))
                    let device = try await Pan115Drive.begin(app: app, challenge: challenge, http: http)
                    stream.yield(.code(device.qrcode, device.officialLink))
                    let deadline = clock().addingTimeInterval(180)
                    while clock() < deadline {
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        try Task.checkCancellation()
                        let status: Int
                        do {
                            status = try await Pan115Drive.status(device, http: http)
                        } catch let error as URLError where error.code == .timedOut {
                            continue
                        }
                        if status == 2 {
                            let token = try await Pan115Drive.exchange(uid: device.uid, verifier: verifier, http: http)
                            let user = try? await Pan115Drive.userInfo(token: token.access_token, http: http)
                            let credential = DriveCredential(
                                account: WireCheck.account(user?.userID ?? "115-\(device.uid)"),
                                accessToken: token.access_token,
                                refreshToken: token.refresh_token,
                                expiresAt: clock().addingTimeInterval(TimeInterval(token.expires_in))
                            )
                            try await session.save(credential)
                            stream.yield(.success)
                            return
                        }
                        if status < 0 { break }
                    }
                    stream.yield(.unavailable("授权已取消或过期，请重新扫码"))
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("115 授权未完成：\(Pan115Drive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Free web QR login (no developer AppID required)

    struct WebQRDevice: Sendable {
        let uid: String
        let time: String
        let sign: String
        let qrcode: String
    }

    static func webQRBegin(http: HTTPClient) async throws -> WebQRDevice {
        let url = try HTTPBuild.url("https://qrcodeapi.115.com/api/1.0/web/1.0/token")
        let request = try HTTPBuild.request(url, method:"GET", headers: [
            "User-Agent": webUserAgent, "Accept": "application/json", "Referer": "https://115.com/"
        ])
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data),
              JSONAny.int(object, "state") != 0 else { throw PrismError.denied }
        let data = JSONAny.dict(object, "data") ?? JSONAny.payload(object)
        guard let uid = JSONAny.string(data, "uid"), !uid.isEmpty,
              let sign = JSONAny.string(data, "sign"), !sign.isEmpty,
              let qrcode = JSONAny.string(data, "qrcode"), !qrcode.isEmpty,
              qrcode.lowercased().hasPrefix("https://115.com/") || qrcode.lowercased().hasPrefix("https://qrcodeapi.115.com/") else {
            throw PrismError.malformed
        }
        let time = JSONAny.string(data, "time") ?? ""
        return WebQRDevice(uid:uid,time:time,sign:sign,qrcode:qrcode)
    }

    static func webQRStatus(_ device: WebQRDevice, http: HTTPClient) async throws -> Int {
        let url = try HTTPBuild.url("https://qrcodeapi.115.com/get/status/",
                                    query:["uid":device.uid,"time":device.time,"sign":device.sign])
        let request = try HTTPBuild.request(url, method:"GET", headers: [
            "User-Agent": webUserAgent, "Accept": "application/json", "Referer": "https://115.com/"
        ])
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let status = JSONAny.int(JSONAny.dict(object, "data") ?? [:], "status") { return status }
        if let status = JSONAny.int(object, "status") { return status }
        throw PrismError.malformed
    }

    static func webQRExchange(_ device: WebQRDevice, http: HTTPClient) async throws -> (cookie: String, account: String) {
        let url = try HTTPBuild.url("https://passportapi.115.com/app/1.0/web/1.0/login/qrcode")
        let request = try HTTPBuild.request(url, method:"POST", headers: [
            "User-Agent": webUserAgent, "Accept": "application/json", "Referer": "https://115.com/",
            "Origin": "https://115.com", "Content-Type": "application/x-www-form-urlencoded"
        ], body: HTTPBuild.formBody(["uid":device.uid,"time":device.time,"sign":device.sign]))
        let response = try await http.send(request)
        guard (200..<300).contains(response.status) else { throw PrismError.denied }
        let object = JSONAny.object(response.data)
        let payload = object.map { (JSONAny.dict($0, "data") ?? JSONAny.payload($0)) } ?? [:]
        let cookie = HTTPBuild.cookieHeader(from:response)
            ?? JSONAny.string(payload, "cookie")
            ?? (object.map { JSONAny.string($0, "cookie") } ?? nil)
        guard let cookie, !cookie.isEmpty, HTTPBuild.isHeaderSafe(cookie) else {
            throw PrismError.denied
        }
        let account = JSONAny.string(payload, "user_id")
            ?? JSONAny.string(payload, "user_name")
            ?? JSONAny.string(payload, "nickname")
            ?? "115-\(device.uid.prefix(8))"
        return (cookie, WireCheck.account(account).isEmpty ? "115-\(device.uid.prefix(8))" : account)
    }

    private func webQRLogin(http: HTTPClient, session: CredentialSession,
                            clock: @escaping @Sendable () -> Date) -> AsyncStream<QRLoginState> {
        AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let device = try await Pan115Drive.webQRBegin(http: http)
                    stream.yield(.code(device.qrcode, URL(string:device.qrcode)))
                    let deadline = clock().addingTimeInterval(180)
                    while clock() < deadline {
                        try Task.checkCancellation()
                        let status: Int
                        do { status = try await Pan115Drive.webQRStatus(device, http: http) }
                        catch let error as URLError where error.code == .timedOut { continue }
                        if status == 2 {
                            let result = try await Pan115Drive.webQRExchange(device, http: http)
                            let credential = DriveCredential(
                                account: WireCheck.account(result.account),
                                expiresAt: clock().addingTimeInterval(30 * 24 * 3600),
                                cookie: result.cookie,
                                extras: ["web_qr":"1"]
                            )
                            try await session.save(credential)
                            stream.yield(.success)
                            return
                        }
                        if status < 0 { break }
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                    stream.yield(.unavailable("二维码已取消或过期，请重新扫描"))
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("115 云盘扫码未完成：\(Pan115Drive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    static let webUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Prism4K/4.5"

    public func renew() async throws { _ = try await session.refreshNow() }
    public func logout() async { await session.clear() }

    struct Device: Sendable {
        let qrcode: String
        let uid: String
        let sign: String
        let time: String
        var officialLink: URL? {
            guard let url = URL(string: qrcode), EndpointPolicy.valid(url), url.scheme?.lowercased() == "https",
                  url.port == nil || url.port == 443, let host = url.host?.lowercased(),
                  host == "115.com" || host.hasSuffix(".115.com") else { return nil }
            return url
        }
    }
    struct Token: Decodable {
        let access_token: String
        let refresh_token: String
        let expires_in: Double
    }
    struct UserInfoResult {
        let userID: String
    }

    static func sendEnvelope(_ request: URLRequest, http: HTTPClient) async throws -> [String: Any] {
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        let state = JSONAny.int(object, "state") ?? 1
        let code = JSONAny.int(object, "code") ?? 0
        if [40140125, 40140126].contains(code) { throw AuthExpired() }
        if [40140114, 40140115, 40140116, 40140119, 40140120, 40140123, 40140124, 40140137].contains(code) {
            throw PrismError.reauthorize
        }
        guard state == 1, code == 0 else { throw PrismError.denied }
        return object
    }

    static func authForm(_ step: String, _ fields: [String: String], http: HTTPClient) async throws -> [String: Any] {
        let url = try HTTPBuild.url(authBase, path: step)
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "Content-Type": "application/x-www-form-urlencoded", "User-Agent": userAgent, "Accept": "application/json"
        ], body: HTTPBuild.formBody(fields))
        return try await sendEnvelope(request, http: http)
    }

    static func begin(app: String, challenge: String, http: HTTPClient) async throws -> Device {
        guard ShareIdentifier.valid(challenge), challenge.count == 43 else { throw PrismError.configuration }
        let object = try await authForm("authDeviceCode", [
            "client_id": app, "code_challenge": challenge, "code_challenge_method": "sha256"
        ], http: http)
        guard let data = JSONAny.dict(object, "data"),
              let qrcode = JSONAny.string(data, "qrcode"), let uid = JSONAny.string(data, "uid"),
              let sign = JSONAny.string(data, "sign"), !qrcode.isEmpty, !uid.isEmpty, !sign.isEmpty else {
            throw PrismError.malformed
        }
        let time = JSONAny.string(data, "time") ?? ""
        return Device(qrcode: qrcode, uid: uid, sign: sign, time: time)
    }

    static func status(_ device: Device, http: HTTPClient) async throws -> Int {
        guard let url = URL(string: "https://qrcodeapi.115.com/get/status/") else { throw PrismError.configuration }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "uid", value: device.uid),
            URLQueryItem(name: "time", value: device.time),
            URLQueryItem(name: "sign", value: device.sign)
        ]
        guard let requestURL = components.url else { throw PrismError.configuration }
        let request = try HTTPBuild.request(requestURL, method: "GET", headers: ["User-Agent": userAgent, "Accept": "application/json"])
        let object = try await sendEnvelope(request, http: http)
        guard let data = JSONAny.dict(object, "data"), let status = JSONAny.int(data, "status") else {
            throw PrismError.malformed
        }
        return status
    }

    static func exchange(uid: String, verifier: String, http: HTTPClient) async throws -> Token {
        let object = try await authForm("deviceCodeToToken", ["uid": uid, "code_verifier": verifier], http: http)
        guard let data = JSONAny.dict(object, "data") else { throw PrismError.malformed }
        return try decodeToken(data)
    }

    static func refresh(_ credential: DriveCredential, config: DriveConfiguration, http: HTTPClient,
                        clock: @escaping @Sendable () -> Date) async throws -> DriveCredential {
        guard let refresh = credential.refreshToken, !refresh.isEmpty else { throw PrismError.reauthorize }
        let object = try await authForm("refreshToken", ["refresh_token": refresh], http: http)
        guard let data = JSONAny.dict(object, "data") else { throw PrismError.reauthorize }
        let token = try decodeToken(data)
        var updated = credential
        updated.accessToken = token.access_token
        updated.refreshToken = token.refresh_token
        updated.expiresAt = clock().addingTimeInterval(TimeInterval(token.expires_in))
        return updated
    }

    static func decodeToken(_ data: [String: Any]) throws -> Token {
        guard let access = JSONAny.string(data, "access_token"), !access.isEmpty,
              let refresh = JSONAny.string(data, "refresh_token"), !refresh.isEmpty,
              let expires = JSONAny.int(data, "expires_in") ?? JSONAny.int(data, "expires") else {
            throw PrismError.malformed
        }
        return Token(access_token: access, refresh_token: refresh, expires_in: Double(expires))
    }

    static func userInfo(token: String, http: HTTPClient) async throws -> UserInfoResult {
        let url = try HTTPBuild.url(apiBase, path: "user/info")
        let request = try apiRequest(url, method: "GET", token: token, query: [:], form: nil)
        let object = try await sendEnvelope(request, http: http)
        guard let data = JSONAny.dict(object, "data"), let id = JSONAny.string(data, "user_id"), !id.isEmpty else {
            throw PrismError.malformed
        }
        return UserInfoResult(userID: id)
    }

    // MARK: Personal directory

    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let parent = folderID ?? "0"
            guard parent == "0" || ShareIdentifier.valid(parent) else { throw PrismError.malformed }
            let offset = max(Int(cursor ?? "0") ?? 0, 0)
            let url = try HTTPBuild.url(Pan115Drive.apiBase, path: "ufile/files")
            let request = try Pan115Drive.apiRequest(url, method: "GET", token: credential.accessToken, query: [
                "cid": parent, "limit": "500", "offset": String(offset), "show_dir": "1"
            ], form: nil)
            let object = try await Pan115Drive.sendEnvelope(request, http: self.http)
            let rows = (JSONAny.array(object, "data") ?? []).compactMap { $0 as? [String: Any] }
            let items = rows.compactMap(Pan115Drive.fileItem)
            let next = rows.count >= 500 ? String(offset + rows.count) : nil
            return (items, next)
        }
    }

    public func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        let id = try WireCheck.id(fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: nil)
        }
    }

    // MARK: Share (requires explicit grant)

    public func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        guard share.drive == .pan115 else { return .revoked }
        guard config.shareReceiveEnabled else { throw PrismError.unsupported }
        return try await session.run { credential in
            let offset = max(Int(page ?? "0") ?? 0, 0)
            let url = try HTTPBuild.url(Pan115Drive.apiBase, path: "share/list")
            let request = try Pan115Drive.apiRequest(url, method: "GET", token: credential.accessToken, query: [
                "share_code": share.code, "receive_code": share.password,
                "cid": folder ?? "0", "offset": String(offset), "limit": "100"
            ], form: nil)
            let object = try await Pan115Drive.sendEnvelope(request, http: self.http)
            let rows = (JSONAny.array(object, "data") ?? []).compactMap { $0 as? [String: Any] }
            let entries = rows.compactMap { raw -> ShareEntry? in
                guard let fid = JSONAny.string(raw, "fid") ?? JSONAny.string(raw, "file_id"), !fid.isEmpty else { return nil }
                let name = JSONAny.string(raw, "fn") ?? JSONAny.string(raw, "file_name") ?? fid
                let size = JSONAny.int64(raw, "fs") ?? JSONAny.int64(raw, "size") ?? 0
                let folder = (JSONAny.string(raw, "fc") ?? "1") == "0"
                return ShareEntry(id: fid, name: name, bytes: size, folder: folder)
            }
            let next = rows.count >= 100 ? String(offset + rows.count) : nil
            return .available(SharePage(entries: entries, nextPage: next))
        }
    }

    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            var offset = 0
            while offset <= 20_000 {
                let url = try HTTPBuild.url(Pan115Drive.apiBase, path: "ufile/files")
                let request = try Pan115Drive.apiRequest(url, method: "GET", token: credential.accessToken, query: [
                    "cid": "0", "limit": "500", "offset": String(offset), "show_dir": "1"
                ], form: nil)
                let object = try await Pan115Drive.sendEnvelope(request, http: self.http)
                let rows = (JSONAny.array(object, "data") ?? []).compactMap { $0 as? [String: Any] }
                for raw in rows where JSONAny.string(raw, "fn") == name && (JSONAny.string(raw, "fc") ?? "") == "0" {
                    if let fid = JSONAny.string(raw, "fid"), ShareIdentifier.valid(fid) {
                        return CacheRoot(account: credential.account, folder: fid)
                    }
                }
                if rows.count < 500 { break }
                offset += rows.count
            }
            guard create else { throw PrismError.denied }
            let url = try HTTPBuild.url(Pan115Drive.apiBase, path: "folder/add")
            let request = try Pan115Drive.apiRequest(url, method: "POST", token: credential.accessToken, query: [:], form: [
                "pid": "0", "file_name": name
            ])
            let object = try await Pan115Drive.sendEnvelope(request, http: self.http)
            guard let data = JSONAny.dict(object, "data"),
                  let fid = JSONAny.string(data, "file_id"), ShareIdentifier.valid(fid) else {
                throw PrismError.denied
            }
            return CacheRoot(account: credential.account, folder: fid)
        }
    }

    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        guard share.drive == .pan115, root.valid, !file.folder, file.bytes >= 0,
              ShareIdentifier.valid(file.id) else { throw PrismError.malformed }
        guard config.shareReceiveEnabled else { throw PrismError.unsupported }
        return try await session.run { credential in
            guard root.account == credential.account else { throw PrismError.denied }
            let url = try HTTPBuild.url(Pan115Drive.apiBase, path: "share/receive")
            let request = try Pan115Drive.apiRequest(url, method: "POST", token: credential.accessToken, query: [:], form: [
                "share_code": share.code, "receive_code": share.password,
                "file_id": file.id, "pid": root.folder
            ])
            let object = try await Pan115Drive.sendEnvelope(request, http: self.http)
            guard let data = JSONAny.dict(object, "data"),
                  let newID = JSONAny.string(data, "file_id") ?? JSONAny.string(data, "fid"), !newID.isEmpty else {
                throw PrismError.denied
            }
            let meta = try await self.meta(credential: credential, fileID: newID)
            guard meta.parent == root.folder, meta.size == file.bytes else { throw PrismError.denied }
            return Receipts.make(drive: .pan115, account: root.account, folder: root.folder, file: newID,
                                 bytes: meta.size, remoteRevision: meta.revision, nonce: nonce)
        }
    }

    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == .pan115 else { throw PrismError.denied }
        return try await session.run { credential in
            let meta = try await self.meta(credential: credential, fileID: file.fileID)
            guard meta.parent == file.folderID, meta.size == file.bytes else { throw PrismError.denied }
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: file.fileID, bytes: meta.size, remoteRevision: meta.revision)
        }
    }

    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == .pan115 else { throw PrismError.denied }
        let id = try WireCheck.id(file.fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: file.bytes)
        }
    }

    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == .pan115, ShareIdentifier.valid(receipt.fileID) else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        try await session.run { credential in
            let url = try HTTPBuild.url(Pan115Drive.apiBase, path: "ufile/delete")
            let request = try Pan115Drive.apiRequest(url, method: "POST", token: credential.accessToken, query: [:], form: [
                "file_ids": receipt.fileID
            ])
            _ = try await Pan115Drive.sendEnvelope(request, http: self.http)
            _ = purgeOnlyThisEntry
            return ()
        }
        return true
    }

    // MARK: Wire

    struct FileMeta {
        let fid: String
        let parent: String
        let size: Int64
        let revision: String
        let pickCode: String
    }

    static func apiRequest(_ url: URL, method: String, token: String, query: [String: String],
                           form: [String: String]?) throws -> URLRequest {
        guard !token.isEmpty, HTTPBuild.isHeaderSafe(token) else { throw PrismError.reauthorize }
        var headers = ["Authorization": "Bearer " + token, "User-Agent": userAgent, "Accept": "application/json"]
        var body: Data?
        if let form {
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            body = HTTPBuild.formBody(form)
        }
        return try HTTPBuild.request(url, method: method, headers: headers, query: query, body: body)
    }

    static func fileItem(_ raw: [String: Any]) -> DriveFileItem? {
        guard let fid = JSONAny.string(raw, "fid"), !fid.isEmpty else { return nil }
        let folder = (JSONAny.string(raw, "fc") ?? "1") == "0"
        let name = JSONAny.string(raw, "fn") ?? JSONAny.string(raw, "file_name") ?? fid
        let size = JSONAny.int64(raw, "fs") ?? JSONAny.int64(raw, "size") ?? 0
        let modified = JSONAny.date(raw, "te") ?? JSONAny.date(raw, "updated_at")
        return DriveFileItem(id: fid, name: name, isFolder: folder, sizeBytes: size, modifiedAt: modified)
    }

    func meta(credential: DriveCredential, fileID: String) async throws -> FileMeta {
        let url = try HTTPBuild.url(Pan115Drive.apiBase, path: "ufile/info")
        let request = try Pan115Drive.apiRequest(url, method: "GET", token: credential.accessToken,
                                                 query: ["fid": fileID], form: nil)
        let object = try await Pan115Drive.sendEnvelope(request, http: http)
        guard let data = JSONAny.dict(object, "data") else { throw PrismError.malformed }
        guard let fid = JSONAny.string(data, "fid") ?? JSONAny.string(data, "file_id"), !fid.isEmpty else {
            throw PrismError.malformed
        }
        let parent = JSONAny.string(data, "pid") ?? JSONAny.string(data, "cid") ?? ""
        let size = JSONAny.int64(data, "fs") ?? JSONAny.int64(data, "size") ?? 0
        let pick = JSONAny.string(data, "pc") ?? JSONAny.string(data, "pick_code") ?? ""
        let revision = JSONAny.string(data, "sha1") ?? JSONAny.string(data, "etag")
            ?? "\(size)-\(JSONAny.string(data, "te") ?? JSONAny.string(data, "updated_at") ?? "")"
        return FileMeta(fid: fid, parent: parent, size: size, revision: revision, pickCode: pick)
    }

    func ticket(credential: DriveCredential, fileID: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let meta = try await self.meta(credential: credential, fileID: fileID)
        guard !meta.pickCode.isEmpty, ShareIdentifier.valid(meta.pickCode) else { throw PrismError.denied }
        if let expected = expectedSize, meta.size != expected { throw PrismError.denied }
        let url = try HTTPBuild.url(Pan115Drive.apiBase, path: "ufile/downurl")
        let request = try Pan115Drive.apiRequest(url, method: "POST", token: credential.accessToken,
                                                 query: [:], form: ["pick_code": meta.pickCode])
        let object = try await Pan115Drive.sendEnvelope(request, http: http)
        guard let data = JSONAny.dict(object, "data") else { throw PrismError.malformed }
        var entry: [String: Any]?
        if let direct = data[fileID] as? [String: Any] {
            entry = direct
        } else {
            entry = data.values.compactMap { $0 as? [String: Any] }.first(where: {
                (JSONAny.string($0, "pick_code") ?? meta.pickCode) == meta.pickCode
            })
        }
        guard let entry else { throw PrismError.denied }
        var linkText = JSONAny.string(entry, "url")
        if linkText == nil, let nested = entry["url"] as? [String: Any] {
            linkText = JSONAny.string(nested, "url")
        }
        guard let linkText, let link = URL(string: linkText), EndpointPolicy.valid(link),
              link.scheme?.lowercased() == "https" else { throw PrismError.denied }
        let expires = environment.clock().addingTimeInterval(900)
        return DirectStreamTicket(url: link, headers: ["User-Agent": Pan115Drive.userAgent],
                                  expiresAt: expires, sizeBytes: meta.size)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case PrismError.configuration: "缺少 115 AppID"
        case PrismError.reauthorize: "授权已失效"
        case PrismError.denied: "服务端拒绝请求"
        case PrismError.malformed: "响应格式异常"
        default: "请求失败"
        }
    }
}
