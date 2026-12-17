// Offline protocol replay only. Never link to the app or use a network transport.
@testable import PrismCloudDriveKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 天翼云盘：扫码登录、个人目录、原画直链、分享转存与单条清理。
public struct TianyiCloudDrive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    public let drive = Drive.tianyi_cloud
    static let userAgent = "Prism4K/3.3 (iPhone; iOS 17) PrismCloudDriveKit"
    public static let defaultBase = "https://cloud.189.cn"

    private let config: DriveConfiguration
    private let environment: DriveEnvironment
    private let base: String
    private let http: HTTPClient
    private let session: CredentialSession

    public init(environment: DriveEnvironment, configuration: DriveConfiguration = .init()) {
        precondition(environment.transport is MockTransport && environment.vault is MemoryCredentialVault)
        self.environment = environment
        self.config = configuration
        let base = (configuration.baseURL?.isEmpty == false ? configuration.baseURL! : TianyiCloudDrive.defaultBase)
        self.base = base
        self.http = HTTPClient(transport: environment.transport)
        let http = self.http
        let baseURL = base
        let clock = environment.clock
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: .tianyi_cloud), clock: clock) { credential in
            try await TianyiCloudDrive.refresh(credential, base: baseURL, http: http, clock: clock)
        }
    }

    public var isBound: Bool {
        guard let data = try? environment.vault.read(CredentialSession.key(for: .tianyi_cloud)) else { return false }
        return (try? JSONDecoder().decode(DriveCredential.self, from: data)) != nil
    }
    public var bound: Bool { isBound }

    // MARK: Login

    struct QRCreated {
        let context: QRContext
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

    struct QRContext {
        let lt: String
        let reqId: String
        let referer: String
        let userFinger: String
        let paramId: String
        let uuid: String
        let encryuuid: String
    }

    static let authBase = "https://open.e.189.cn"
    static let apiBase = "https://api.cloud.189.cn"
    static let appID = "0000000000"
    static let clientType = "10020"
    static let qrReturnURL = "https://m.cloud.189.cn/zhuanti/2020/loginErrorPc/index.html"

    public func login() -> AsyncStream<QRLoginState> {
        let base = self.base
        let http = self.http
        let session = self.session
        let clock = environment.clock
        return AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let created = try await TianyiCloudDrive.createQR(base: base, http: http)
                    stream.yield(.code(created.content, created.action))
                    let deadline = clock().addingTimeInterval(created.expiresIn)
                    while clock() < deadline {
                        try await Task.sleep(nanoseconds: UInt64(max(created.interval, 1)) * 1_000_000_000)
                        try Task.checkCancellation()
                        let status = try await TianyiCloudDrive.pollQR(context: created.context, http: http, clock: clock)
                        if status.confirmed {
                            guard let token = status.token, !token.isEmpty else {
                                stream.yield(.unavailable("登录成功但未返回会话"))
                                return
                            }
                            var account = status.account
                            if account == nil || account?.isEmpty == true {
                                account = try? await TianyiCloudDrive.userID(token: token, base: base, http: http)
                            }
                            let expires = TimeInterval(status.expiresIn ?? 7 * 24 * 3600)
                            let credential = DriveCredential(
                                account: WireCheck.account(account ?? "tianyi-account"),
                                accessToken: token,
                                refreshToken: status.refreshToken,
                                expiresAt: clock().addingTimeInterval(expires),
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
                    stream.yield(.unavailable("天翼云盘授权未完成：\(TianyiCloudDrive.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    public func renew() async throws { _ = try await session.refreshNow() }
    public func logout() async { await session.clear() }

    static func createQR(base: String, http: HTTPClient) async throws -> QRCreated {
        let stamp = String(Int64(Date().timeIntervalSince1970 * 1000))
        let loginURL = try HTTPBuild.url(base, path: "/api/portal/unifyLoginForPC.action", query: [
            "appId": appID,
            "clientType": clientType,
            "returnURL": qrReturnURL,
            "timeStamp": stamp
        ])
        let (response, finalURL) = try await followRedirects(loginURL, http: http)
        var lt = queryValue(finalURL, "lt")
        var reqId = queryValue(finalURL, "reqId")
        if lt == nil || reqId == nil, let body = String(data: response.data, encoding: .utf8) {
            lt = lt ?? firstCapture(#"lt\s*=\s*"([^"]+)""#, in: body)
            reqId = reqId ?? firstCapture(#"reqId\s*=\s*"([^"]+)""#, in: body)
        }
        guard let lt, !lt.isEmpty, let reqId, !reqId.isEmpty else { throw PrismError.malformed }
        let finger = String(Int64.random(in: 1_000_000_000...9_999_999_999))
        let headers = loginHeaders(lt: lt, reqId: reqId, referer: finalURL.absoluteString, finger: finger)
        let appConf = try await postForm(path: "/api/logbox/oauth2/appConf.do",
                                         fields: ["version": "2.0", "appKey": appID],
                                         headers: headers, http: http)
        guard resultOK(appConf),
              let data = JSONAny.dict(appConf, "data"),
              let paramId = JSONAny.string(data, "paramId"), !paramId.isEmpty else {
            throw PrismError.denied
        }
        var uuidObject: [String: Any]
        do {
            uuidObject = try await postForm(path: "/api/logbox/oauth2/getUUID.do",
                                            fields: ["appId": appID], headers: headers, http: http)
        } catch {
            uuidObject = try await postForm(path: "/api/logbox/oauth2/qrcode.do",
                                            fields: ["appId": appID], headers: headers, http: http)
        }
        guard resultOK(uuidObject),
              let uuid = JSONAny.string(uuidObject, "uuid"), !uuid.isEmpty,
              let encryuuid = JSONAny.string(uuidObject, "encryuuid"), !encryuuid.isEmpty else {
            throw PrismError.malformed
        }
        let context = QRContext(lt: lt, reqId: reqId, referer: finalURL.absoluteString,
                                userFinger: finger, paramId: paramId, uuid: uuid, encryuuid: encryuuid)
        return QRCreated(context: context, content: uuid, action: URL(string: uuid),
                         expiresIn: 300, interval: 2)
    }

    static func pollQR(context: QRContext, http: HTTPClient,
                       clock: @escaping @Sendable () -> Date) async throws -> QRStatus {
        let now = clock()
        let stamp = String(Int64(now.timeIntervalSince1970 * 1000))
        let headers = loginHeaders(lt: context.lt, reqId: context.reqId,
                                   referer: context.referer, finger: context.userFinger)
        let object = try await postForm(path: "/api/logbox/oauth2/qrcodeLoginState.do", fields: [
            "appId": appID,
            "clientType": "1",
            "returnUrl": qrReturnURL,
            "paramId": context.paramId,
            "uuid": context.uuid,
            "encryuuid": context.encryuuid,
            "cb_SaveName": "3",
            "isOauth2": "false",
            "state": "",
            "date": loginDateFormatter().string(from: now),
            "timeStamp": stamp
        ], headers: headers, http: http)
        let status = JSONAny.int(object, "status") ?? -1
        switch status {
        case 0:
            let redirect = JSONAny.string(object, "redirectUrl") ?? ""
            guard !redirect.isEmpty else { throw PrismError.malformed }
            let session = try await fetchSession(redirectURL: redirect, http: http)
            return QRStatus(confirmed: true, expired: false, token: session.token,
                            refreshToken: session.refreshToken, expiresIn: session.expiresIn,
                            account: nil, cookie: session.cookie)
        case -11001:
            return QRStatus(confirmed: false, expired: true, token: nil, refreshToken: nil,
                            expiresIn: nil, account: nil, cookie: nil)
        case -106, -11002:
            return QRStatus(confirmed: false, expired: false, token: nil, refreshToken: nil,
                            expiresIn: nil, account: nil, cookie: nil)
        default:
            throw PrismError.denied
        }
    }

    static func fetchSession(redirectURL: String, http: HTTPClient) async throws -> (token: String, refreshToken: String?, expiresIn: Int?, cookie: String?) {
        let url = try HTTPBuild.url(apiBase, path: "/getSessionForPC.action", query: [
            "redirectURL": redirectURL,
            "returnType": "JSON"
        ])
        let request = try HTTPBuild.request(url, method: "POST", headers: [
            "User-Agent": userAgent,
            "Accept": "application/json",
            "X-Request-ID": UUID().uuidString
        ])
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let code = JSONAny.string(object, "res_code") ?? JSONAny.string(object, "resCode"), code != "0" {
            throw PrismError.denied
        }
        guard let token = JSONAny.string(object, "accessToken") ?? JSONAny.string(object, "access_token"),
              !token.isEmpty else { throw PrismError.denied }
        return (token,
                JSONAny.string(object, "refreshToken") ?? JSONAny.string(object, "refresh_token"),
                JSONAny.int(object, "expiresIn") ?? JSONAny.int(object, "expires_in"),
                nil)
    }

    static func followRedirects(_ initial: URL, http: HTTPClient) async throws -> (HTTPResponse, URL) {
        var current = initial
        for _ in 0..<5 {
            let request = try HTTPBuild.request(current, method: "GET", headers: [
                "User-Agent": userAgent,
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
            ])
            let response = try await http.send(request)
            if [301, 302, 303, 307, 308].contains(response.status),
               let location = response.header("Location"),
               let next = URL(string: location, relativeTo: current)?.absoluteURL {
                current = next
                continue
            }
            return (response, current)
        }
        throw PrismError.denied
    }

    static func postForm(path: String, fields: [String: String], headers: [String: String],
                         http: HTTPClient) async throws -> [String: Any] {
        let url = try HTTPBuild.url(authBase, path: path)
        var finalHeaders = headers
        finalHeaders["Content-Type"] = "application/x-www-form-urlencoded"
        let request = try HTTPBuild.request(url, method: "POST", headers: finalHeaders,
                                            body: HTTPBuild.formBody(fields))
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        return object
    }

    static func loginHeaders(lt: String, reqId: String, referer: String, finger: String) -> [String: String] {
        ["REQID": reqId, "lt": lt, "user-finger": finger, "Referer": referer,
         "User-Agent": userAgent, "Accept": "application/json"]
    }

    static func resultOK(_ object: [String: Any]) -> Bool {
        guard let value = object["result"] else { return true }
        if let number = value as? NSNumber { return number.intValue == 0 }
        if let text = value as? String { return text == "0" || text.isEmpty }
        return true
    }

    static func queryValue(_ url: URL, _ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == name })?.value
    }

    static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let captured = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[captured])
    }

    static func loginDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    static func refresh(_ credential: DriveCredential, base: String, http: HTTPClient,
                        clock: @escaping @Sendable () -> Date) async throws -> DriveCredential {
        guard let refresh = credential.refreshToken, !refresh.isEmpty else { throw PrismError.reauthorize }
        let url = try HTTPBuild.url(base, path: "/api/portal/login/token/refresh")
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

    static func userID(token: String, base: String, http: HTTPClient) async throws -> String {
        let url = try HTTPBuild.url(base, path: "/api/open/user/getUserInfo.action")
        let request = try HTTPBuild.request(url, method: "GET", headers: authHeaders(token: token, cookie: nil))
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.malformed
        }
        let data = JSONAny.payload(object)
        guard let id = JSONAny.string(data, "userId") ?? JSONAny.string(data, "id"), !id.isEmpty else {
            throw PrismError.malformed
        }
        return id
    }

    // MARK: Personal directory

    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let page = max(Int(cursor ?? "1") ?? 1, 1)
            let object = try await self.form("/api/open/file/listFiles.action", fields: [
                "folderId": folderID ?? "-1", "pageNum": String(page), "pageSize": "100",
                "orderBy": "name", "desc": "false"
            ], credential: credential)
            let list = JSONAny.dict(JSONAny.payload(object), "fileListAO") ?? JSONAny.payload(object)
            let folders = (JSONAny.array(list, "folderList") ?? []).compactMap { $0 as? [String: Any] }
            let files = (JSONAny.array(list, "fileList") ?? []).compactMap { $0 as? [String: Any] }
            let items = folders.compactMap(TianyiCloudDrive.folderItem) + files.compactMap(TianyiCloudDrive.fileItem)
            let next = (folders.count + files.count) >= 100 ? String(page + 1) : nil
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
        guard share.drive == .tianyi_cloud else { return .revoked }
        return try await session.run { credential in
            let info = try await self.shareInfo(share, credential: credential)
            let pageNumber = max(Int(page ?? "1") ?? 1, 1)
            let object = try await self.get("/api/open/share/listShareDir.action", query: [
                "shareId": info, "shareCode": share.code,
                "folderId": folder ?? "-1", "pageNum": String(pageNumber), "pageSize": "100"
            ], credential: credential)
            let list = JSONAny.dict(JSONAny.payload(object), "fileListAO") ?? JSONAny.payload(object)
            let folders = (JSONAny.array(list, "folderList") ?? []).compactMap { $0 as? [String: Any] }
            let files = (JSONAny.array(list, "fileList") ?? []).compactMap { $0 as? [String: Any] }
            let entries = folders.compactMap(TianyiCloudDrive.shareEntry).map {
                ShareEntry(id: $0.id, name: $0.name, bytes: $0.bytes, folder: true)
            } + files.compactMap(TianyiCloudDrive.shareEntry)
            let next = (folders.count + files.count) >= 100 ? String(pageNumber + 1) : nil
            return .available(SharePage(entries: entries, nextPage: next))
        }
    }

    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            var page = 1
            while page <= 64 {
                let object = try await self.form("/api/open/file/listFiles.action", fields: [
                    "folderId": "-1", "pageNum": String(page), "pageSize": "100"
                ], credential: credential)
                let list = JSONAny.dict(JSONAny.payload(object), "fileListAO") ?? JSONAny.payload(object)
                let folders = (JSONAny.array(list, "folderList") ?? []).compactMap { $0 as? [String: Any] }
                if let hit = folders.first(where: { JSONAny.string($0, "name") == name }),
                   let fid = JSONAny.string(hit, "id"), ShareIdentifier.valid(fid) {
                    return CacheRoot(account: credential.account, folder: fid)
                }
                if folders.count < 100 { break }
                page += 1
            }
            guard create else { throw PrismError.denied }
            let object = try await self.form("/api/open/file/createFolder.action", fields: [
                "parentId": "-1", "folderName": name
            ], credential: credential)
            let data = JSONAny.payload(object)
            guard let fid = JSONAny.string(data, "id") ?? JSONAny.string(data, "fileId"),
                  ShareIdentifier.valid(fid) else { throw PrismError.denied }
            return CacheRoot(account: credential.account, folder: fid)
        }
    }

    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        guard share.drive == .tianyi_cloud, root.valid, !file.folder, file.bytes >= 0,
              ShareIdentifier.valid(file.id) else { throw PrismError.malformed }
        return try await session.run { credential in
            guard root.account == credential.account else { throw PrismError.denied }
            let shareID = try await self.shareInfo(share, credential: credential)
            let object = try await self.form("/api/open/share/saveFile.action", fields: [
                "shareId": shareID, "shareCode": share.code,
                "fileId": file.id, "folderId": root.folder
            ], credential: credential)
            let data = JSONAny.payload(object)
            guard let newID = JSONAny.string(data, "fileId") ?? JSONAny.string(data, "id"),
                  ShareIdentifier.valid(newID) else { throw PrismError.denied }
            let meta = try await self.meta(credential: credential, fileID: newID)
            guard meta.parent == root.folder, meta.size == file.bytes else { throw PrismError.denied }
            return Receipts.make(drive: .tianyi_cloud, account: root.account, folder: root.folder, file: newID,
                                 bytes: meta.size, remoteRevision: meta.revision, nonce: nonce)
        }
    }

    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == .tianyi_cloud else { throw PrismError.denied }
        return try await session.run { credential in
            let meta = try await self.meta(credential: credential, fileID: file.fileID)
            guard meta.parent == file.folderID, meta.size == file.bytes else { throw PrismError.denied }
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: file.fileID, bytes: meta.size, remoteRevision: meta.revision)
        }
    }

    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == .tianyi_cloud else { throw PrismError.denied }
        let id = try WireCheck.id(file.fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: file.bytes)
        }
    }

    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == .tianyi_cloud, ShareIdentifier.valid(receipt.fileID) else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        try await session.run { credential in
            _ = try await self.form("/api/open/file/deleteFile.action", fields: ["fileId": receipt.fileID], credential: credential)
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

    static func authHeaders(token: String, cookie: String?) -> [String: String] {
        var headers = ["User-Agent": userAgent, "Accept": "application/json"]
        if !token.isEmpty { headers["Authorization"] = "Bearer " + token }
        if let cookie, !cookie.isEmpty { headers["Cookie"] = cookie }
        return headers
    }

    func get(_ path: String, query: [String: String], credential: DriveCredential) async throws -> [String: Any] {
        let url = try HTTPBuild.url(base, path: path, query: query)
        let request = try HTTPBuild.request(url, method: "GET", headers: TianyiCloudDrive.authHeaders(token: credential.accessToken, cookie: credential.cookie))
        return try await send(request)
    }

    func form(_ path: String, fields: [String: String], credential: DriveCredential) async throws -> [String: Any] {
        let url = try HTTPBuild.url(base, path: path)
        var headers = TianyiCloudDrive.authHeaders(token: credential.accessToken, cookie: credential.cookie)
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        let request = try HTTPBuild.request(url, method: "POST", headers: headers, body: HTTPBuild.formBody(fields))
        return try await send(request)
    }

    func send(_ request: URLRequest) async throws -> [String: Any] {
        let response = try await http.send(request)
        if response.status == 401 || response.status == 403 { throw AuthExpired() }
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else {
            throw PrismError.denied
        }
        if let code = JSONAny.int(object, "errorCode") ?? JSONAny.int(object, "code"),
           [401, 403].contains(code) { throw AuthExpired() }
        if let code = JSONAny.int(object, "errorCode"), code != 0 { throw PrismError.denied }
        return object
    }

    static func folderItem(_ raw: [String: Any]) -> DriveFileItem? {
        guard let id = JSONAny.string(raw, "id"), !id.isEmpty else { return nil }
        let name = JSONAny.string(raw, "name") ?? id
        return DriveFileItem(id: id, name: name, isFolder: true, sizeBytes: 0,
                             modifiedAt: JSONAny.date(raw, "createDate"))
    }

    static func fileItem(_ raw: [String: Any]) -> DriveFileItem? {
        guard let id = JSONAny.string(raw, "id"), !id.isEmpty else { return nil }
        let name = JSONAny.string(raw, "name") ?? id
        let size = JSONAny.int64(raw, "size") ?? 0
        return DriveFileItem(id: id, name: name, isFolder: false, sizeBytes: size,
                             modifiedAt: JSONAny.date(raw, "lastOpTime"))
    }

    static func shareEntry(_ raw: [String: Any]) -> ShareEntry? {
        guard let id = JSONAny.string(raw, "id"), !id.isEmpty else { return nil }
        let name = JSONAny.string(raw, "name") ?? id
        let size = JSONAny.int64(raw, "size") ?? 0
        return ShareEntry(id: id, name: name, bytes: size, folder: false)
    }

    func shareInfo(_ share: DriveShare, credential: DriveCredential) async throws -> String {
        let object: [String: Any]
        do {
            object = try await get("/api/open/share/getShareInfoByCodeV2.action", query: [
                "shareCode": share.code, "accessCode": share.password
            ], credential: credential)
        } catch let failure as HTTPFailure where failure.status == 404 || failure.status == 410 {
            throw PrismError.shareDead
        }
        let data = JSONAny.payload(object)
        let state = (JSONAny.string(data, "state") ?? "").lowercased()
        if state == "revoked" || state == "deleted" { throw PrismError.shareDead }
        guard let shareID = JSONAny.string(data, "shareId") ?? JSONAny.string(data, "id"), !shareID.isEmpty else {
            throw PrismError.denied
        }
        return shareID
    }

    func meta(credential: DriveCredential, fileID: String) async throws -> FileMeta {
        let object = try await get("/api/open/file/getFileInfo.action", query: ["fileId": fileID], credential: credential)
        let data = JSONAny.payload(object)
        guard let id = JSONAny.string(data, "id") ?? JSONAny.string(data, "fileId"), !id.isEmpty else {
            throw PrismError.malformed
        }
        let parent = JSONAny.string(data, "parentId") ?? ""
        let size = JSONAny.int64(data, "size") ?? 0
        let revision = JSONAny.string(data, "md5") ?? JSONAny.string(data, "etag")
            ?? "\(size)-\(JSONAny.string(data, "lastOpTime") ?? "")"
        return FileMeta(id: id, parent: parent, size: size, revision: revision)
    }

    func ticket(credential: DriveCredential, fileID: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let object = try await get("/api/open/file/getFileDownloadUrl.action", query: ["fileId": fileID], credential: credential)
        let data = JSONAny.payload(object)
        guard let linkText = JSONAny.string(data, "fileDownloadUrl") ?? JSONAny.string(data, "url"),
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
            headers: ["User-Agent": TianyiCloudDrive.userAgent, "Referer": "https://cloud.189.cn/"],
            expiresAt: expires,
            sizeBytes: JSONAny.int64(data, "size") ?? expectedSize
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
