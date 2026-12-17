import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct QuarkFamilyEndpoints: Sendable {
    let apiBase: String
    let loginBase: String
    let referer: String
    let casBase: String
    let bizHost: String
    let scanPage: String
    let clientID: String

    static let quark = QuarkFamilyEndpoints(apiBase: "https://drive-pc.quark.cn/1/clouddrive",
                                            loginBase: "https://uop.quark.cn",
                                            referer: "https://pan.quark.cn/",
                                            casBase: "https://uop.quark.cn",
                                            bizHost: "https://pan.quark.cn",
                                            scanPage: "https://su.quark.cn/4_eMHBJ",
                                            clientID: "532")
    static let uc = QuarkFamilyEndpoints(apiBase: "https://pc-api.uc.cn/1/clouddrive",
                                         loginBase: "https://api.open.uc.cn",
                                         referer: "https://drive.uc.cn/",
                                         casBase: "https://api.open.uc.cn",
                                         bizHost: "https://drive.uc.cn",
                                         scanPage: "https://su.uc.cn/4_eMHBJ",
                                         clientID: "381")
}
struct QuarkFailure: Error {
    let code: Int
}

/// 夸克 / UC 同源云盘网关（网页会话 Cookie 仅存本机 Keychain）。
struct QuarkFamilyClient: @unchecked Sendable {
    static let userAgent = "Prism4K/3.3 (iPhone; iOS 17) PrismCloudDriveKit"
    let drive: Drive
    let endpoints: QuarkFamilyEndpoints
    let environment: DriveEnvironment
    let config: DriveConfiguration
    let http: HTTPClient
    let session: CredentialSession

    init(drive: Drive, endpoints: QuarkFamilyEndpoints, environment: DriveEnvironment, configuration: DriveConfiguration) {
        self.drive = drive
        self.endpoints = endpoints
        self.environment = environment
        self.config = configuration
        self.http = HTTPClient(transport: environment.transport)
        let http = self.http
        let endpoints = endpoints
        self.session = CredentialSession(vault: environment.vault, key: CredentialSession.key(for: drive), clock: environment.clock) { credential in
            try await QuarkFamilyClient.refresh(credential, endpoints: endpoints, http: http)
        }
    }

    var isBound: Bool {
        guard let data = try? environment.vault.read(CredentialSession.key(for: drive)) else { return false }
        return (try? JSONDecoder().decode(DriveCredential.self, from: data)) != nil
    }

    // MARK: Login

    struct QRCreated {
        let ticket: String
        let text: String
        let actionURL: String?
        let expiresIn: TimeInterval
        let interval: TimeInterval
    }

    struct QRStatus {
        let confirmed: Bool
        let expired: Bool
        let cookie: String?
        let account: String?
    }

    func login() -> AsyncStream<QRLoginState> {
        let endpoints = self.endpoints
        let http = self.http
        let session = self.session
        let drive = self.drive
        let clock = environment.clock
        return AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                do {
                    let token = try await QuarkFamilyClient.qrToken(endpoints: endpoints, http: http)
                    let qr = "\(endpoints.scanPage)?token=\(token)&client_id=\(endpoints.clientID)&ssb=weblogin&uc_param_str=&uc_biz_str=S:custom|OPT:SAREA@0|OPT:IMMERSIVE@1|OPT:BACK_BTN_STYLE@0"
                    stream.yield(.code(qr, URL(string: qr)))
                    let deadline = clock().addingTimeInterval(300)
                    while clock() < deadline {
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        try Task.checkCancellation()
                        guard let ticket = try await QuarkFamilyClient.qrTicket(token: token, endpoints: endpoints, http: http) else { continue }
                        let exchanged = try await QuarkFamilyClient.exchange(ticket: ticket, endpoints: endpoints, http: http)
                        guard let cookie = exchanged.cookie, !cookie.isEmpty else {
                            stream.yield(.unavailable("扫码成功但未返回会话 Cookie"))
                            return
                        }
                        let credential = DriveCredential(
                            account: WireCheck.account(exchanged.account ?? "\(drive.rawValue)-account"),
                            expiresAt: clock().addingTimeInterval(30 * 24 * 3600),
                            cookie: cookie)
                        try await session.save(credential)
                        stream.yield(.success)
                        return
                    }
                    stream.yield(.unavailable("二维码已过期，请重新获取"))
                } catch is CancellationError {
                } catch {
                    stream.yield(.unavailable("\(drive.displayName)授权未完成：\(QuarkFamilyClient.describe(error))"))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    static func qrToken(endpoints: QuarkFamilyEndpoints, http: HTTPClient) async throws -> String {
        let url = try HTTPBuild.url(endpoints.casBase, path: "/cas/ajax/getTokenForQrcodeLogin")
        let request = try HTTPBuild.request(url, method: "GET", headers: ["User-Agent": userAgent, "Accept": "application/json"])
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else { throw PrismError.denied }
        let members = JSONAny.dict(JSONAny.payload(object), "members") ?? [:]
        guard let token = JSONAny.string(members, "token"), !token.isEmpty else { throw PrismError.malformed }
        return token
    }

    static func qrTicket(token: String, endpoints: QuarkFamilyEndpoints, http: HTTPClient) async throws -> String? {
        let url = try HTTPBuild.url(endpoints.casBase, path: "/cas/ajax/getServiceTicketByQrcodeToken", query: ["token": token])
        let request = try HTTPBuild.request(url, method: "GET", headers: ["User-Agent": userAgent, "Accept": "application/json"])
        let response = try await http.send(request)
        guard (200..<300).contains(response.status), let object = JSONAny.object(response.data) else { throw PrismError.denied }
        if JSONAny.int(object, "status") == 2_000_000 {
            let members = JSONAny.dict(JSONAny.payload(object), "members") ?? [:]
            if let ticket = JSONAny.string(members, "service_ticket"), !ticket.isEmpty { return ticket }
        }
        return nil
    }

    struct SessionTicket {
        let cookie: String?
        let account: String?
    }

    static func exchange(ticket: String, endpoints: QuarkFamilyEndpoints, http: HTTPClient) async throws -> SessionTicket {
        let url = try HTTPBuild.url(endpoints.bizHost, path: "/account/info", query: ["st": ticket])
        let request = try HTTPBuild.request(url, method: "GET", headers: [
            "User-Agent": userAgent, "Accept": "application/json", "Referer": endpoints.referer
        ])
        let response = try await http.send(request)
        guard (200..<300).contains(response.status) else { throw PrismError.denied }
        let object = JSONAny.object(response.data)
        let payload = object.map { JSONAny.payload($0) } ?? [:]
        let account = JSONAny.string(payload, "nickname") ?? JSONAny.string(payload, "user_id") ?? JSONAny.string(payload, "account")
        let cookie = HTTPBuild.cookieHeader(from: response) ?? JSONAny.string(payload, "cookie")
        return SessionTicket(cookie: cookie, account: account)
    }
    static func refresh(_ credential: DriveCredential, endpoints: QuarkFamilyEndpoints, http: HTTPClient) async throws -> DriveCredential {
        guard let cookie = credential.cookie, !cookie.isEmpty, HTTPBuild.isHeaderSafe(cookie) else { throw PrismError.reauthorize }
        let url = try HTTPBuild.url(endpoints.apiBase, path: "/file/sort", query: [
            "pr": "ucpro", "fr": "pc", "pdir_fid": "0", "_page": "1", "_size": "1",
            "_fetch_total": "0", "_fetch_sub_dirs": "0"
        ])
        let request = try HTTPBuild.request(url, method: "GET", headers: headers(endpoints: endpoints, cookie: cookie))
        let response = try await http.send(request)
        if response.status == 401 { throw PrismError.reauthorize }
        guard (200..<300).contains(response.status) else { throw PrismError.denied }
        if let object = JSONAny.object(response.data),
           let code = JSONAny.int(object, "code"), code == 401 { throw PrismError.reauthorize }
        return credential
    }

    // MARK: Personal directory

    func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await session.run { credential in
            let parent = folderID ?? "0"
            guard parent == "0" || ShareIdentifier.valid(parent) else { throw PrismError.malformed }
            let pageNumber = max(Int(cursor ?? "1") ?? 1, 1)
            let object = try await self.sendAPI("/file/sort", method: "GET", query: [
                "pdir_fid": parent, "_page": String(pageNumber), "_size": "100",
                "_fetch_total": "1", "_fetch_sub_dirs": "0", "_sort": "file_type:asc,updated_at:desc"
            ], credential: credential)
            let data = JSONAny.payload(object)
            let list = (JSONAny.array(data, "list") ?? []).compactMap { $0 as? [String: Any] }
            let items = list.compactMap(QuarkFamilyClient.fileItem)
            let total = JSONAny.int(data, "total") ?? items.count
            let next = pageNumber * 100 < total ? String(pageNumber + 1) : nil
            return (items, next)
        }
    }

    func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        let id = try WireCheck.id(fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: nil)
        }
    }

    // MARK: Share

    func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        guard share.drive == drive else { return .revoked }
        return try await session.run { credential in
            do {
                var stoken: String
                var pageNumber = 1
                if let page, let parts = CursorCodec.decode(page), parts.count == 2, let number = Int(parts[1]) {
                    stoken = parts[0]
                    pageNumber = max(number, 1)
                } else {
                    stoken = try await self.shareToken(share, credential: credential)
                }
                let result = try await self.shareListPage(share: share, stoken: stoken, folder: folder ?? "0",
                                                          page: pageNumber, credential: credential)
                let next = pageNumber * 100 < result.total ? CursorCodec.encode([stoken, String(pageNumber + 1)]) : nil
                return .available(SharePage(entries: result.entries, nextPage: next))
            } catch let failure as QuarkFailure where [41001, 41002, 41003, 41004, 41005, 41006, 41007, 41008, 41009, 41010].contains(failure.code) {
                return .revoked
            } catch PrismError.shareDead {
                return .revoked
            }
        }
    }

    func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCacheFolder.name else { throw PrismError.denied }
        return try await session.run { credential in
            var page = 1
            while page <= 128 {
                let object = try await self.sendAPI("/file/sort", method: "GET", query: [
                    "pdir_fid": "0", "_page": String(page), "_size": "100",
                    "_fetch_total": "1", "_fetch_sub_dirs": "0", "_sort": "file_type:asc,updated_at:desc"
                ], credential: credential)
                let data = JSONAny.payload(object)
                let list = (JSONAny.array(data, "list") ?? []).compactMap { $0 as? [String: Any] }
                for raw in list {
                    let isFolder = JSONAny.bool(raw, "dir") ?? (JSONAny.int(raw, "file_type") == 1)
                    if isFolder, JSONAny.string(raw, "file_name") == name,
                       let fid = JSONAny.string(raw, "fid"), ShareIdentifier.valid(fid) {
                        return CacheRoot(account: credential.account, folder: fid)
                    }
                }
                let total = JSONAny.int(data, "total") ?? list.count
                if page * 100 >= total { break }
                page += 1
            }
            guard create else { throw PrismError.denied }
            let created = try await self.sendAPI("/file", method: "POST", body: [
                "pdir_fid": "0", "file_name": name, "dir_path": "", "dir_init_lock": false
            ], credential: credential)
            let data = JSONAny.payload(created)
            guard let fid = JSONAny.string(data, "fid"), ShareIdentifier.valid(fid) else { throw PrismError.denied }
            return CacheRoot(account: credential.account, folder: fid)
        }
    }

    func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        guard share.drive == drive, root.valid, !file.folder, file.bytes >= 0,
              ShareIdentifier.valid(file.id) else { throw PrismError.malformed }
        return try await session.run { credential in
            guard root.account == credential.account else { throw PrismError.denied }
            let stoken = try await self.shareToken(share, credential: credential)
            let located = try await self.locateShareEntry(share: share, stoken: stoken, fileID: file.id, credential: credential)
            let save = try await self.sendAPI("/share/sharepage/save", method: "POST", body: [
                "fid_list": [file.id],
                "fid_token_list": [located.token],
                "to_pdir_fid": root.folder,
                "pwd_id": share.code,
                "stoken": stoken,
                "pdir_fid": located.parent,
                "scene": "link"
            ], credential: credential)
            let saveData = JSONAny.payload(save)
            if let taskID = JSONAny.string(saveData, "task_id"), !taskID.isEmpty {
                try await self.waitTask(taskID: taskID, credential: credential)
            }
            let createdID = try await self.findCreatedFile(name: file.name, size: file.bytes, folder: root.folder, credential: credential)
            let meta = try await self.meta(fid: createdID, credential: credential)
            guard meta.parent == root.folder, meta.size == file.bytes else { throw PrismError.denied }
            return Receipts.make(drive: self.drive, account: root.account, folder: root.folder, file: createdID,
                                 bytes: meta.size, remoteRevision: meta.revision, nonce: nonce)
        }
    }

    func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        guard file.drive == drive else { throw PrismError.denied }
        return try await session.run { credential in
            let meta = try await self.meta(fid: file.fileID, credential: credential)
            guard meta.parent == file.folderID, meta.size == file.bytes else { throw PrismError.denied }
            return try Receipts.verify(file, account: credential.account, folder: file.folderID,
                                       file: file.fileID, bytes: meta.size, remoteRevision: meta.revision)
        }
    }

    func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == drive else { throw PrismError.denied }
        let id = try WireCheck.id(file.fileID)
        return try await session.run { credential in
            try await self.ticket(credential: credential, fileID: id, expectedSize: file.bytes)
        }
    }

    func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        guard receipt.drive == drive, ShareIdentifier.valid(receipt.fileID) else { return false }
        let fresh: CloudFileHandle
        do { fresh = try await self.receipt(receipt) } catch { return false }
        guard fresh == receipt else { return false }
        try await session.run { credential in
            let object = try await self.sendAPI("/file/delete", method: "POST", body: [
                "fid_list": [receipt.fileID], "exclude_fids": [], "scene": "file"
            ], credential: credential)
            let data = JSONAny.payload(object)
            if let taskID = JSONAny.string(data, "task_id"), !taskID.isEmpty {
                try await self.waitTask(taskID: taskID, credential: credential)
            }
            _ = purgeOnlyThisEntry
            return ()
        }
        return true
    }

    // MARK: Wire

    struct FileMeta {
        let fid: String
        let parent: String
        let revision: String
        let size: Int64
        let name: String
    }

    struct SharePageResult {
        let entries: [ShareEntry]
        let raw: [[String: Any]]
        let total: Int
    }

    struct Located {
        let token: String
        let parent: String
    }

    static func headers(endpoints: QuarkFamilyEndpoints, cookie: String?) -> [String: String] {
        var headers = ["User-Agent": userAgent, "Referer": endpoints.referer,
                       "Accept": "application/json", "Content-Type": "application/json"]
        if let cookie, !cookie.isEmpty { headers["Cookie"] = cookie }
        return headers
    }

    func sendAPI(_ path: String, method: String, query: [String: String] = [:], body: Any? = nil,
                 credential: DriveCredential) async throws -> [String: Any] {
        guard let cookie = credential.cookie, !cookie.isEmpty, HTTPBuild.isHeaderSafe(cookie) else {
            throw PrismError.reauthorize
        }
        var parameters = query
        if parameters["pr"] == nil { parameters["pr"] = "ucpro" }
        if parameters["fr"] == nil { parameters["fr"] = "pc" }
        let url = try HTTPBuild.url(endpoints.apiBase, path: path, query: parameters)
        let bodyData = try body.map { try HTTPBuild.jsonBody($0) }
        let request = try HTTPBuild.request(url, method: method,
                                            headers: QuarkFamilyClient.headers(endpoints: endpoints, cookie: cookie),
                                            body: bodyData)
        let response = try await http.send(request)
        if response.status == 401 { throw AuthExpired() }
        if response.status == 404 || response.status == 410 { throw PrismError.shareDead }
        guard (200..<300).contains(response.status) else { throw PrismError.denied }
        guard let object = JSONAny.object(response.data) else { throw PrismError.malformed }
        if let code = JSONAny.int(object, "code"), code == 401 { throw AuthExpired() }
        if let status = JSONAny.int(object, "status"), status == 401 { throw AuthExpired() }
        if let code = JSONAny.int(object, "code"), ![0, 200].contains(code) { throw QuarkFailure(code: code) }
        if let status = JSONAny.int(object, "status"), ![0, 200].contains(status) { throw QuarkFailure(code: status) }
        return object
    }

    static func fileItem(_ raw: [String: Any]) -> DriveFileItem? {
        guard let fid = JSONAny.string(raw, "fid"), !fid.isEmpty else { return nil }
        let folder = JSONAny.bool(raw, "dir") ?? (JSONAny.int(raw, "file_type") == 1)
        let size = JSONAny.int64(raw, "size") ?? 0
        let modified = JSONAny.date(raw, "updated_at") ?? JSONAny.date(raw, "last_update_at")
        let name = JSONAny.string(raw, "file_name") ?? fid
        return DriveFileItem(id: fid, name: name, isFolder: folder, sizeBytes: size, modifiedAt: modified)
    }

    static func shareEntry(_ raw: [String: Any]) -> ShareEntry? {
        guard let fid = JSONAny.string(raw, "fid"), !fid.isEmpty else { return nil }
        let folder = JSONAny.bool(raw, "dir") ?? (JSONAny.int(raw, "file_type") == 1)
        let name = JSONAny.string(raw, "file_name") ?? fid
        let size = JSONAny.int64(raw, "size") ?? 0
        return ShareEntry(id: fid, name: name, bytes: size, folder: folder)
    }

    func shareToken(_ share: DriveShare, credential: DriveCredential) async throws -> String {
        let object = try await sendAPI("/share/sharepage/token", method: "POST", body: [
            "pwd_id": share.code, "passcode": share.password
        ], credential: credential)
        let data = JSONAny.payload(object)
        guard let stoken = JSONAny.string(data, "stoken"), !stoken.isEmpty else { throw PrismError.denied }
        return stoken
    }

    func shareListPage(share: DriveShare, stoken: String, folder: String, page: Int,
                       credential: DriveCredential) async throws -> SharePageResult {
        let object = try await sendAPI("/share/sharepage/detail", method: "GET", query: [
            "pwd_id": share.code, "stoken": stoken, "pdir_fid": folder, "force": "0",
            "_page": String(page), "_size": "100", "_fetch_banner": "0", "_fetch_share": "0",
            "_fetch_total": "1", "_sort": "file_type:asc,file_name:asc"
        ], credential: credential)
        let data = JSONAny.payload(object)
        let raw = (JSONAny.array(data, "list") ?? []).compactMap { $0 as? [String: Any] }
        let entries = raw.compactMap(QuarkFamilyClient.shareEntry)
        let total = JSONAny.int(data, "total") ?? raw.count
        return SharePageResult(entries: entries, raw: raw, total: total)
    }

    func locateShareEntry(share: DriveShare, stoken: String, fileID: String,
                          credential: DriveCredential) async throws -> Located {
        var queue = ["0"]
        var seen = Set<String>()
        var visits = 0
        while let parent = queue.popLast() {
            var page = 1
            while true {
                visits += 1
                if visits > 128 { throw PrismError.malformed }
                let result = try await shareListPage(share: share, stoken: stoken, folder: parent, page: page, credential: credential)
                for raw in result.raw {
                    let fid = JSONAny.string(raw, "fid") ?? ""
                    if fid == fileID {
                        guard let token = JSONAny.string(raw, "share_fid_token"), !token.isEmpty else {
                            throw PrismError.denied
                        }
                        return Located(token: token, parent: parent)
                    }
                    let folder = JSONAny.bool(raw, "dir") ?? (JSONAny.int(raw, "file_type") == 1)
                    if folder, !fid.isEmpty, seen.insert(fid).inserted { queue.append(fid) }
                }
                if page * 100 >= result.total { break }
                page += 1
            }
        }
        throw PrismError.denied
    }

    func waitTask(taskID: String, credential: DriveCredential) async throws {
        let nanos = UInt64(config.extra["taskPollNanos"] ?? "") ?? 500_000_000
        for _ in 0..<60 {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: nanos)
            let object = try await sendAPI("/task", method: "GET", query: [
                "task_id": taskID, "retry_index": "0"
            ], credential: credential)
            let data = JSONAny.payload(object)
            if let status = JSONAny.int(data, "status") {
                if status == 2 { return }
                if status < 0 { throw PrismError.denied }
            }
        }
        throw PrismError.denied
    }

    func findCreatedFile(name: String, size: Int64, folder: String, credential: DriveCredential) async throws -> String {
        var page = 1
        while page <= 32 {
            let object = try await sendAPI("/file/sort", method: "GET", query: [
                "pdir_fid": folder, "_page": String(page), "_size": "100",
                "_fetch_total": "1", "_fetch_sub_dirs": "0", "_sort": "file_type:asc,updated_at:desc"
            ], credential: credential)
            let data = JSONAny.payload(object)
            let list = (JSONAny.array(data, "list") ?? []).compactMap { $0 as? [String: Any] }
            for raw in list {
                let fileName = JSONAny.string(raw, "file_name") ?? ""
                let itemSize = JSONAny.int64(raw, "size") ?? 0
                let isFolder = JSONAny.bool(raw, "dir") ?? (JSONAny.int(raw, "file_type") == 1)
                if !isFolder, fileName == name, size == 0 || itemSize == size,
                   let fid = JSONAny.string(raw, "fid"), !fid.isEmpty {
                    return fid
                }
            }
            let total = JSONAny.int(data, "total") ?? list.count
            if page * 100 >= total { break }
            page += 1
        }
        throw PrismError.denied
    }

    func meta(fid: String, credential: DriveCredential) async throws -> FileMeta {
        let object = try await sendAPI("/file/info", method: "GET", query: ["fid": fid], credential: credential)
        let data = JSONAny.payload(object)
        guard let fid = JSONAny.string(data, "fid"), !fid.isEmpty else { throw PrismError.malformed }
        let parent = JSONAny.string(data, "pdir_fid") ?? ""
        let size = JSONAny.int64(data, "size") ?? 0
        let name = JSONAny.string(data, "file_name") ?? fid
        let revision = JSONAny.string(data, "md5") ?? "\(size)-\(JSONAny.string(data, "updated_at") ?? "")"
        return FileMeta(fid: fid, parent: parent, revision: revision, size: size, name: name)
    }

    func ticket(credential: DriveCredential, fileID: String, expectedSize: Int64?) async throws -> DirectStreamTicket {
        let object = try await sendAPI("/file/download", method: "POST", body: ["fids": [fileID]], credential: credential)
        let data = JSONAny.payload(object)
        var candidates = [[String: Any]]()
        if let array = JSONAny.array(object, "data") {
            candidates = array.compactMap { $0 as? [String: Any] }
        } else if let array = JSONAny.array(data, "list") {
            candidates = array.compactMap { $0 as? [String: Any] }
        } else {
            candidates = [data]
        }
        guard let entry = candidates.first(where: { (JSONAny.string($0, "fid") ?? fileID) == fileID }) ?? candidates.first,
              let linkText = JSONAny.string(entry, "download_url") ?? JSONAny.string(entry, "url"),
              let url = URL(string: linkText), EndpointPolicy.valid(url), url.scheme?.lowercased() == "https"
        else { throw PrismError.denied }
        if let expected = expectedSize, let actual = JSONAny.int64(entry, "size"), actual != expected {
            throw PrismError.denied
        }
        var headers = ["User-Agent": QuarkFamilyClient.userAgent, "Referer": endpoints.referer]
        if let cookie = credential.cookie, !cookie.isEmpty { headers["Cookie"] = cookie }
        let expires = environment.clock().addingTimeInterval(600)
        return DirectStreamTicket(url: url, headers: headers, expiresAt: expires,
                                  sizeBytes: JSONAny.int64(entry, "size") ?? expectedSize)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case PrismError.reauthorize: "会话已失效，请重新扫码"
        case PrismError.denied: "服务端拒绝请求"
        case PrismError.malformed: "响应格式异常"
        case is URLError: "网络连接失败"
        default: "请求失败"
        }
    }
}

public struct QuarkDrive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    private let client: QuarkFamilyClient
    public let drive = Drive.quark

    public init(environment: DriveEnvironment = .live(), configuration: DriveConfiguration = .init()) {
        client = QuarkFamilyClient(drive: .quark, endpoints: .quark, environment: environment, configuration: configuration)
    }

    public var isBound: Bool { client.isBound }
    public var bound: Bool { client.isBound }
    public func login() -> AsyncStream<QRLoginState> { client.login() }
    public func renew() async throws { _ = try await client.session.refreshNow() }
    public func logout() async { await client.session.clear() }
    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await client.listDirectory(folderID: folderID, cursor: cursor)
    }
    public func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        try await client.directStreamURL(fileID: fileID)
    }
    public func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        try await client.list(share, folder: folder, page: page)
    }
    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        try await client.folder(named: name, create: create)
    }
    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        try await client.receive(share, file: file, root: root, nonce: nonce)
    }
    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        try await client.receipt(file)
    }
    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        try await client.original(file)
    }
    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        try await client.removeIfUnchanged(receipt, purgeOnlyThisEntry: purgeOnlyThisEntry)
    }
}

public struct UCDrive: PersonalDriveBrowser, AuthorizedDrive, @unchecked Sendable {
    private let client: QuarkFamilyClient
    public let drive = Drive.uc

    public init(environment: DriveEnvironment = .live(), configuration: DriveConfiguration = .init()) {
        client = QuarkFamilyClient(drive: .uc, endpoints: .uc, environment: environment, configuration: configuration)
    }

    public var isBound: Bool { client.isBound }
    public var bound: Bool { client.isBound }
    public func login() -> AsyncStream<QRLoginState> { client.login() }
    public func renew() async throws { _ = try await client.session.refreshNow() }
    public func logout() async { await client.session.clear() }
    public func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) {
        try await client.listDirectory(folderID: folderID, cursor: cursor)
    }
    public func directStreamURL(fileID: String) async throws -> DirectStreamTicket {
        try await client.directStreamURL(fileID: fileID)
    }
    public func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        try await client.list(share, folder: folder, page: page)
    }
    public func folder(named name: String, create: Bool) async throws -> CacheRoot {
        try await client.folder(named: name, create: create)
    }
    public func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        try await client.receive(share, file: file, root: root, nonce: nonce)
    }
    public func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        try await client.receipt(file)
    }
    public func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        try await client.original(file)
    }
    public func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        try await client.removeIfUnchanged(receipt, purgeOnlyThisEntry: purgeOnlyThisEntry)
    }
}
