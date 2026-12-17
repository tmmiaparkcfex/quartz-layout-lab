import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 百度网盘开放平台：OAuth 设备码 + xpan 文件/分享/转存接口。
public struct BaiduDrive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    public let drive = Drive.baidu
    static let userAgent = "Prism4K/3.3 (iPhone; iOS 17) PrismCloudDriveKit"
    static let oauthBase = "https://openapi.baidu.com/oauth/2.0/"
    static let apiBase = "https://pan.baidu.com/rest/2.0/xpan/"
    static let scope = "basic,netdisk"
    static let downloadAgent = "pan.baidu.com"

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
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: .baidu), clock: clock) { credential in
            try await BaiduDrive.refresh(credential, config: config, http: http, clock: clock)
        }
    }

    public var isBound: Bool {
        guard let data = try? environment.vault.read(CredentialSession.key(for: .baidu)) else { return false }
        return (try? JSONDecoder().decode(DriveCredential.self, from: data)) != nil
    }
    public var bound: Bool { isBound }

    // MARK: Login

    private struct DeviceCode: Decodable {
        let device_code: String
        let user_code: String
        let verification_url: String?
        let qrcode_url: String?
        let expires_in: Int
        let interval: Int?
    }
    private struct Token: Decodable {
        let access_token: String?
        let refresh_token: String?
        let expires_in: Int?
        let error: String?
    }

    public func login() -> AsyncStream<QRLoginState> {
        let config = self.config
        let http = self.http
        let session = self.session
        let clock = environment.clock
        if let client = try? config.requireClient() {
            return oauthLogin(client: client, http: http, session: session, clock: clock)
        }
        return webQRLogin(http: http, session: session, clock: clock)
    }

    private func oauthLogin(client: (id: String, secret: String), http: HTTPClient,
                            session: CredentialSession,
                            clock: @escaping @Sendable () -> Date) -> AsyncStream<QRLoginState> {
        AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let device = try await BaiduDrive.deviceCode(client: client, http: http)
                    let action = URL(string: device.verification_url ?? device.qrcode_url ?? "")
                    stream.yield(.code(device.user_code, action))
                    let deadline = clock().addingTimeInterval(TimeInterval(device.expires_in))
                    let interval = max(device.interval ?? 5, 1)
                    while clock() < deadline {
                        try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                        try Task.checkCancellation()
                        guard let token = try await BaiduDrive.pollToken(device.device_code, client: client, http: http) else { continue }
                        let user = try await BaiduDrive.userInfo(token: token.access_token ?? "", http: http)
                        let credential = DriveCredential(
                            account: WireCheck.account(user),
                            accessToken: token.access_token ?? "",
                            refreshToken: token.refresh_token,
                            expiresAt: clock().addingTimeInterval(TimeInterval(token.expires_in ?? 0)),
                            extras: ["uk": user]
                        )
                        try await session.save(credential)
                        stream.yield(.success)
                        return
                    }
                    stream.yield(.unavailable("百度网盘授权已过期，请重新获取"))
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("百度网盘授权未完成：\(BaiduDrive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Free web Passport QR login

    static let webUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Prism4K/4.5"
    static let webQRBase = "https://passport.baidu.com/v2/api/getqrcode"
    static let webChannelURL = "https://passport.baidu.com/channel/unicast"

    struct WebQR: Sendable {
        let sign: String
        let imageURL: URL
        let contentURL: URL
    }

    static func stripJSONP(_ data: Data) -> Data {
        guard let text = String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines) else { return data }
        if text.hasPrefix("{") || text.hasPrefix("[") { return data }
        if let start = text.firstIndex(of:"("), let end = text.lastIndex(of:")"), start < end {
            let inner = text[text.index(after:start)..<end]
            return Data(inner.utf8)
        }
        return data
    }

    static func webQRCode(_ data: Data) throws -> WebQR {
        guard let object = try? JSONSerialization.jsonObject(with:stripJSONP(data)) as? [String:Any] else {
            throw PrismError.malformed
        }
        if let errno = JSONAny.int(object,"errno"), errno != 0 { throw PrismError.denied }
        guard let sign = JSONAny.string(object,"sign"), !sign.isEmpty,
              let rawImage = JSONAny.string(object,"imgurl"), !rawImage.isEmpty,
              let imageURL = URL(string: rawImage.hasPrefix("http") ? rawImage : "https://" + rawImage.trimmingCharacters(in:CharacterSet(charactersIn:"/"))),
              EndpointPolicy.valid(imageURL), imageURL.scheme?.lowercased() == "https",
              let host = imageURL.host?.lowercased(), host == "passport.baidu.com" || host.hasSuffix(".baidu.com") else {
            throw PrismError.malformed
        }
        let content = "https://passport.baidu.com/v2/api/qrcode?sign=\(sign)&lp=pc&qrloginfrom=pc"
        guard let contentURL = URL(string:content), EndpointPolicy.valid(contentURL) else { throw PrismError.malformed }
        return WebQR(sign:sign,imageURL:imageURL,contentURL:contentURL)
    }

    static func webQRBegin(http: HTTPClient) async throws -> WebQR {
        var components = URLComponents(string:webQRBase)!
        components.queryItems = [URLQueryItem(name:"lp",value:"pc"),URLQueryItem(name:"qrloginfrom",value:"pc")]
        guard let url = components.url else { throw PrismError.configuration }
        let request = try HTTPBuild.request(url, method:"GET", headers: [
            "User-Agent": webUserAgent, "Accept": "application/json", "Referer": "https://pan.baidu.com/"
        ])
        let response = try await http.send(request)
        guard response.status == 200 else { throw PrismError.denied }
        return try webQRCode(response.data)
    }

    static func webQRPollStatus(_ sign: String, http: HTTPClient) async throws -> (status: Int, cookie: String?) {
        var components = URLComponents(string:webChannelURL)!
        components.queryItems = [
            URLQueryItem(name:"channel_id",value:sign),
            URLQueryItem(name:"tpl",value:"netdisk")
        ]
        guard let url = components.url else { throw PrismError.configuration }
        let request = try HTTPBuild.request(url, method:"GET", headers: [
            "User-Agent": webUserAgent, "Accept": "application/json", "Referer": "https://pan.baidu.com/"
        ])
        let response = try await http.send(request)
        guard (200..<300).contains(response.status),
              let outer = try? JSONSerialization.jsonObject(with:stripJSONP(response.data)) as? [String:Any] else {
            throw PrismError.malformed
        }
        if let errno = JSONAny.int(outer,"errno"), errno != 0 { return (0,nil) }
        let raw = outer["channel_v"]
        var inner: [String:Any] = [:]
        if let dict = raw as? [String:Any] { inner = dict }
        else if let text = raw as? String, let data = text.data(using:.utf8),
                let parsed = try? JSONSerialization.jsonObject(with:data) as? [String:Any] { inner = parsed }
        else if let text = raw as? String {
            // Query-string style channel_v (status=0&v=...)
            var parsed = [String:Any]()
            for pair in text.split(separator:"&") {
                let parts = pair.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
                if parts.count == 2 {
                    let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
                    let value = String(parts[1]).removingPercentEncoding ?? String(parts[1])
                    parsed[key] = value
                }
            }
            inner = parsed
        }
        let status = JSONAny.int(inner,"status") ?? 0
        let v = JSONAny.string(inner,"v")
        let direct = JSONAny.string(inner,"bduss") ?? JSONAny.string(inner,"BDUSS")
        var cookie: String?
        if let direct, !direct.isEmpty {
            let stoken = JSONAny.string(inner,"stoken") ?? JSONAny.string(inner,"STOKEN")
            cookie = "BDUSS=\(direct)" + (stoken.map { "; STOKEN=\($0)" } ?? "")
        } else if let v, !v.isEmpty, v.contains("=") {
            cookie = v
        } else if let setCookie = HTTPBuild.cookieHeader(from:response), setCookie.lowercased().contains("bduss") {
            cookie = setCookie
        }
        return (status, cookie)
    }

    static func webQRExchange(_ qr: WebQR, http: HTTPClient) async throws -> String {
        var components = URLComponents(string:"https://passport.baidu.com/v2/api/bdusslogin")!
        components.queryItems = [
            URLQueryItem(name:"tpl",value:"netdisk"),
            URLQueryItem(name:"u",value:"https://pan.baidu.com/disk/home"),
            URLQueryItem(name:"channel_id",value:qr.sign)
        ]
        guard let url = components.url else { throw PrismError.configuration }
        let request = try HTTPBuild.request(url, method:"GET", headers: [
            "User-Agent": webUserAgent, "Accept": "application/json", "Referer": "https://pan.baidu.com/"
        ])
        let response = try await http.send(request)
        if (200..<300).contains(response.status), let cookie = HTTPBuild.cookieHeader(from:response),
           cookie.lowercased().contains("bduss") { return cookie }
        throw PrismError.denied
    }

    private func webQRLogin(http: HTTPClient, session: CredentialSession,
                            clock: @escaping @Sendable () -> Date) -> AsyncStream<QRLoginState> {
        AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let qr = try await BaiduDrive.webQRBegin(http: http)
                    stream.yield(.code(qr.sign, qr.imageURL))
                    let deadline = clock().addingTimeInterval(180)
                    while clock() < deadline {
                        try Task.checkCancellation()
                        let poll: (status: Int, cookie: String?)
                        do { poll = try await BaiduDrive.webQRPollStatus(qr.sign, http: http) }
                        catch let error as URLError where error.code == .timedOut { continue }
                        if let cookie = poll.cookie, !cookie.isEmpty {
                            let credential = DriveCredential(
                                account:"baidu-\(qr.sign.prefix(8))",
                                expiresAt:clock().addingTimeInterval(30 * 24 * 3600),
                                cookie:cookie,
                                extras:["web_qr":"1"]
                            )
                            try await session.save(credential)
                            stream.yield(.success)
                            return
                        }
                        if poll.status != 0 {
                            let cookie = try await BaiduDrive.webQRExchange(qr, http: http)
                            let credential = DriveCredential(
                                account:"baidu-\(qr.sign.prefix(8))",
                                expiresAt:clock().addingTimeInterval(30 * 24 * 3600),
                                cookie:cookie,
                                extras:["web_qr":"1"]
                            )
                            try await session.save(credential)
                            stream.yield(.success)
                            return
                        }
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                    stream.yield(.unavailable("二维码已过期，请重新获取"))
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("百度网盘扫码未完成：\(BaiduDrive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    public func renew() async throws { _ = try await session.refreshNow() }
    public func logout() async { await session.clear() }

    private static func deviceCode(client: (id: String, secret: String), http: HTTPClient) async throws -> DeviceCode {
        let url = try HTTPBuild.url(oauthBase, path: "device/code", query: [
            "response_type": "device_code", "client_id": client.id, "scope": scope
        ])
        let request = try HTTPBuild.request(url, method: "GET", headers: ["User-Agent": userAgent, "Accept": "application/json"])
        let response = try await http.send(request)
        guard response.status == 200,
              let device = try? JSONDecoder().decode(DeviceCode.self, from: response.data),
              !device.device_code.isEmpty, !device.user_code.isEmpty else { throw PrismError.denied }
        return device
    }

    private static func pollToken(_ deviceCode: String, client: (id: String, secret: String), http: HTTPClient) async throws -> Token? {
        let url = try HTTPBuild.url(oauthBase, path: "token", query: [
            "grant_type": "device_token", "code": deviceCode,
            "client_id": client.id, "client_secret": client.secret
        ])
        let request = try HTTPBuild.request(url, method: "GET", headers: ["User-Agent": userAgent, "Accept": "application/json"])
        let response = try await http.send(request)
        guard let token = try? JSONDecoder().decode(Token.self, from: response.data) else { throw PrismError.malformed }
        if let access = token.access_token, !access.isEmpty { return token }
        if ["authorization_pending", "slow_down"].contains(token.error ?? "") { return nil }
        throw PrismError.reauthorize
    }

    private static func refresh(_ credential: DriveCredential, config: DriveConfiguration, http: HTTPClient,
                        clock: @escaping @Sendable () -> Date) async throws -> DriveCredential {
        guard let refreshToken = credential.refreshToken, !refreshToken.isEmpty else { throw PrismError.reauthorize }
        let client = try config.requireClient()
        let url = try HTTPBuild.url(oauthBase, path: "token", query: [
            "grant_type": "refresh_token", "refresh_token": refreshToken,
            "client_id": client.id, "client_secret": client.secret
        ])
        let request = try HTTPBuild.request(url, method: "GET", headers: ["User-Agent": userAgent, "Accept": "application/json"])
        let response = try await http.send(request)
        guard response.status == 200,
              let token = try? JSONDecoder().decode(Token.self, from: response.data),
              let access = token.access_token, !access.isEmpty else { throw PrismError.reauthorize }
        var updated = credential
        updated.accessToken = access
        if let next = token.refresh_token, !next.isEmpty { updated.refreshToken = next }
        updated.expiresAt = clock().addingTimeInterval(TimeInterval(token.expires_in ?? 0))
        return updated
    }

    private static func userInfo(token: String, http: HTTPClient) async throws -> String {
        let url = try HTTPBuild.url(apiBase, path: "nas", query: ["method": "uinfo", "access_token": token])
        let request = try HTTPBuild.request(url, method: "GET", headers: ["User-Agent": userAgent, "Accept": "application/json"])
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard response.status == 200, let object = JSONAny.object(response.data),
              let uk = JSONAny.string(object, "uk"), !uk.isEmpty else { throw PrismError.malformed }
        return uk
    }

    // MARK: Personal directory

    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let directory = BaiduDrive.directory(folderID)
            let start = max(Int(cursor ?? "0") ?? 0, 0)
            let object = try await self.get("file", query: [
                "method": "list", "access_token": credential.accessToken, "dir": directory,
                "start": String(start), "limit": "1000", "order": "time", "desc": "1"
            ])
            let rows = (JSONAny.array(object, "list") ?? []).compactMap { $0 as? [String: Any] }
            let items = rows.compactMap(BaiduDrive.fileItem)
            let next = rows.count >= 1000 ? String(start + rows.count) : nil
            return (items, next)
        }
    }

    public func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        let id = try WireCheck.id(fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fsID: id, expectedSize: nil)
        }
    }

    // MARK: Share

    public func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        guard share.drive == .baidu else { return .revoked }
        return try await session.run { credential in
            let context = try await self.shareContext(share, credential: credential)
            let pageNumber = max(Int(page ?? "1") ?? 1, 1)
            let object = try await self.get("share", query: [
                "method": "list", "access_token": credential.accessToken,
                "shareid": context.shareID, "uk": context.uk, "sekey": context.sekey,
                "dir": folder ?? "/", "page": String(pageNumber), "num": "100",
                "order": "time", "desc": "1"
            ])
            let rows = (JSONAny.array(object, "list") ?? []).compactMap { $0 as? [String: Any] }
            let entries = rows.compactMap(BaiduDrive.shareEntry)
            let next = rows.count >= 100 ? String(pageNumber + 1) : nil
            return .available(SharePage(entries: entries, nextPage: next))
        }
    }

    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            let path = "/" + name
            let existing = try await self.metaByPath(path: path, credential: credential)
            if let existing, existing.folder {
                return CacheRoot(account: credential.account, folder: path)
            }
            guard create else { throw PrismError.denied }
            let object = try await self.form("file", query: [
                "method": "create", "access_token": credential.accessToken
            ], fields: ["path": path, "isdir": "1", "rtype": "1"])
            if let errno = JSONAny.int(object, "errno"), errno != 0, errno != -8 { throw PrismError.denied }
            return CacheRoot(account: credential.account, folder: path)
        }
    }

    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        guard share.drive == .baidu, root.valid, !file.folder, file.bytes >= 0,
              ShareIdentifier.valid(file.id) else { throw PrismError.malformed }
        return try await session.run { credential in
            guard root.account == credential.account else { throw PrismError.denied }
            let context = try await self.shareContext(share, credential: credential)
            let object = try await self.form("share", query: [
                "method": "transfer", "access_token": credential.accessToken
            ], fields: [
                "shareid": context.shareID, "from": context.uk, "sekey": context.sekey,
                "fsidlist": "[\(file.id)]", "path": root.folder
            ])
            if let errno = JSONAny.int(object, "errno"), errno != 0 { throw PrismError.denied }
            guard let created = try await self.findCreatedFile(name: file.name, size: file.bytes, directory: root.folder,
                                                               credential: credential) else { throw PrismError.denied }
            let meta = try await self.metaByFsID(created, credential: credential)
            guard meta.parent == root.folder, meta.size == file.bytes else { throw PrismError.denied }
            return Receipts.make(drive: .baidu, account: root.account, folder: root.folder, file: created,
                                 bytes: meta.size, remoteRevision: meta.revision, nonce: nonce)
        }
    }

    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == .baidu else { throw PrismError.denied }
        return try await session.run { credential in
            let meta = try await self.metaByFsID(file.fileID, credential: credential)
            guard meta.parent == file.folderID, meta.size == file.bytes else { throw PrismError.denied }
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: file.fileID, bytes: meta.size, remoteRevision: meta.revision)
        }
    }

    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == .baidu else { throw PrismError.denied }
        let id = try WireCheck.id(file.fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fsID: id, expectedSize: file.bytes)
        }
    }

    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == .baidu, ShareIdentifier.valid(receipt.fileID) else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        try await session.run { credential in
            let meta = try await self.metaByFsID(receipt.fileID, credential: credential)
            guard meta.parent == receipt.folderID else { throw PrismError.denied }
            let pathJSON = "[\"\(meta.path.replacingOccurrences(of: "\"", with: ""))\"]"
            let object = try await self.form("file", query: [
                "method": "delete", "access_token": credential.accessToken
            ], fields: ["path": pathJSON, "async": "0"])
            if let errno = JSONAny.int(object, "errno"), errno != 0 { throw PrismError.denied }
            _ = purgeOnlyThisEntry
            return ()
        }
        return true
    }

    // MARK: Wire

    struct ShareContext {
        let shareID: String
        let uk: String
        let sekey: String
    }

    struct FileMeta {
        let fsID: String
        let parent: String
        let size: Int64
        let revision: String
        let path: String
        let folder: Bool
    }

    static func directory(_ folderID: String?) -> String {
        guard let folderID, folderID.hasPrefix("/") else { return "/" }
        return folderID
    }

    static func fileItem(_ raw: [String: Any]) -> DriveFileItem? {
        let isFolder = JSONAny.bool(raw, "isdir") ?? (JSONAny.int(raw, "isdir") == 1)
        if isFolder {
            guard let path = JSONAny.string(raw, "path"), !path.isEmpty else { return nil }
            return DriveFileItem(id: path, name: JSONAny.string(raw, "server_filename") ?? path,
                                 isFolder: true, sizeBytes: 0,
                                 modifiedAt: JSONAny.date(raw, "server_mtime"))
        }
        guard let fsID = JSONAny.string(raw, "fs_id"), !fsID.isEmpty else { return nil }
        let size = JSONAny.int64(raw, "size") ?? 0
        let name = JSONAny.string(raw, "server_filename") ?? fsID
        return DriveFileItem(id: fsID, name: name, isFolder: false, sizeBytes: size,
                             modifiedAt: JSONAny.date(raw, "server_mtime"))
    }

    static func shareEntry(_ raw: [String: Any]) -> ShareEntry? {
        guard let fsID = JSONAny.string(raw, "fs_id"), !fsID.isEmpty else { return nil }
        let isFolder = JSONAny.bool(raw, "isdir") ?? (JSONAny.int(raw, "isdir") == 1)
        let name = JSONAny.string(raw, "server_filename") ?? fsID
        let size = JSONAny.int64(raw, "size") ?? 0
        return ShareEntry(id: fsID, name: name, bytes: size, folder: isFolder)
    }

    func get(_ resource: String, query: [String: String]) async throws -> [String: Any] {
        let url = try HTTPBuild.url(BaiduDrive.apiBase, path: resource, query: query)
        let request = try HTTPBuild.request(url, method: "GET", headers: ["User-Agent": BaiduDrive.userAgent, "Accept": "application/json"])
        return try await send(request)
    }

    func form(_ resource: String, query: [String: String], fields: [String: String]) async throws -> [String: Any] {
        let url = try HTTPBuild.url(BaiduDrive.apiBase, path: resource, query: query)
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": BaiduDrive.userAgent, "Accept": "application/json",
            "Content-Type": "application/x-www-form-urlencoded"
        ], body: HTTPBuild.formBody(fields))
        return try await send(request)
    }

    func send(_ request: URLRequest) async throws -> [String: Any] {
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let errno = JSONAny.int(object, "errno"), [-6, 31064, 31066, 111].contains(errno) { throw AuthExpired() }
        if let errno = JSONAny.int(object, "errno"), errno != 0 { throw PrismError.denied }
        return object
    }

    func shareContext(_ share: DriveShare, credential: DriveCredential) async throws -> ShareContext {
        let object = try await get("share", query: [
            "method": "resolve", "access_token": credential.accessToken,
            "surl": share.code, "pwd": share.password
        ])
        guard let shareID = JSONAny.string(object, "shareid") ?? JSONAny.string(object, "share_id"),
              let uk = JSONAny.string(object, "uk"),
              let sekey = JSONAny.string(object, "sekey") ?? JSONAny.string(object, "randsk") else {
            throw PrismError.denied
        }
        return ShareContext(shareID: shareID, uk: uk, sekey: sekey)
    }

    func metaByFsID(_ fsID: String, credential: DriveCredential) async throws -> FileMeta {
        let object = try await get("multimedia", query: [
            "method": "filemetas", "access_token": credential.accessToken,
            "fsids": "[\(fsID)]", "dlink": "0"
        ])
        guard let rows = JSONAny.array(object, "list"), let raw = rows.compactMap({ $0 as? [String: Any] }).first else {
            throw PrismError.malformed
        }
        return try BaiduDrive.meta(from: raw)
    }

    func metaByPath(path: String, credential: DriveCredential) async throws -> FileMeta? {
        let object = try await get("file", query: [
            "method": "search", "access_token": credential.accessToken, "key": path, "recursion": "0", "dir": "/"
        ])
        let rows = (JSONAny.array(object, "list") ?? []).compactMap { $0 as? [String: Any] }
        guard let raw = rows.first(where: { JSONAny.string($0, "path") == path }) else { return nil }
        return try BaiduDrive.meta(from: raw)
    }

    static func meta(from raw: [String: Any]) throws -> FileMeta {
        guard let fsID = JSONAny.string(raw, "fs_id"), !fsID.isEmpty else { throw PrismError.malformed }
        let path = JSONAny.string(raw, "path") ?? ""
        let parent = (path as NSString).deletingLastPathComponent.isEmpty ? "/" : (path as NSString).deletingLastPathComponent
        let size = JSONAny.int64(raw, "size") ?? 0
        let folder = JSONAny.bool(raw, "isdir") ?? (JSONAny.int(raw, "isdir") == 1)
        let revision = JSONAny.string(raw, "md5") ?? "\(size)-\(JSONAny.string(raw, "server_mtime") ?? "")"
        return FileMeta(fsID: fsID, parent: parent, size: size, revision: revision, path: path, folder: folder)
    }

    func findCreatedFile(name: String, size: Int64, directory: String, credential: DriveCredential) async throws -> String? {
        var start = 0
        while start <= 10_000 {
            let object = try await get("file", query: [
                "method": "list", "access_token": credential.accessToken, "dir": directory,
                "start": String(start), "limit": "1000", "order": "time", "desc": "1"
            ])
            let rows = (JSONAny.array(object, "list") ?? []).compactMap { $0 as? [String: Any] }
            for raw in rows {
                let isFolder = JSONAny.bool(raw, "isdir") ?? (JSONAny.int(raw, "isdir") == 1)
                guard !isFolder, JSONAny.string(raw, "server_filename") == name else { continue }
                let itemSize = JSONAny.int64(raw, "size") ?? 0
                if size == 0 || itemSize == size, let fsID = JSONAny.string(raw, "fs_id") { return fsID }
            }
            if rows.count < 1000 { break }
            start += rows.count
        }
        return nil
    }

    func ticket(credential: DriveCredential, fsID: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let object = try await get("multimedia", query: [
            "method": "filemetas", "access_token": credential.accessToken,
            "fsids": "[\(fsID)]", "dlink": "1"
        ])
        guard let rows = JSONAny.array(object, "list"),
              let raw = rows.compactMap({ $0 as? [String: Any] }).first,
              let dlink = JSONAny.string(raw, "dlink"), !dlink.isEmpty,
              let base = URL(string: dlink), EndpointPolicy.valid(base), base.scheme?.lowercased() == "https",
              base.port == nil || base.port == 443, let host = base.host?.lowercased(),
              ["d.pcs.baidu.com","pcs.baidu.com","dl.baidu.com","pan.baidu.com"].contains(host) ||
              host.hasSuffix(".pcs.baidu.com") || host.hasSuffix(".baidupcs.com") else {
            throw PrismError.denied
        }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        guard !items.contains(where: { $0.name.lowercased() == "access_token" }) else { throw PrismError.denied }
        items.append(URLQueryItem(name: "access_token", value: credential.accessToken))
        components?.queryItems = items
        guard let url = components?.url else { throw PrismError.denied }
        let size = JSONAny.int64(raw, "size") ?? expectedSize ?? 0
        if let expected = expectedSize, let actual = JSONAny.int64(raw, "size"), actual != expected {
            throw PrismError.denied
        }
        let expires = environment.clock().addingTimeInterval(3600)
        return DirectStreamTicket(url: url, headers: ["User-Agent": BaiduDrive.downloadAgent],
                                  expiresAt: expires, sizeBytes: size)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case PrismError.configuration: "缺少百度开放平台 AppKey/SecretKey"
        case PrismError.reauthorize: "授权已失效，请重新授权"
        case PrismError.denied: "服务端拒绝请求"
        case PrismError.malformed: "响应格式异常"
        default: "请求失败"
        }
    }
}
