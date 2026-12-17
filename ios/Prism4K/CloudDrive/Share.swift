import Foundation

/// Only the public share identifier and extraction code reach the signed SDK.
/// Do not forward arbitrary URLs, cookies, fragments, tracker fields or server-provided hosts.
struct DriveShare {
    let drive: Drive
    let code, password: String
    init(_ drive: Drive, url: URL, password supplied: String) throws {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased(),
              let u = URLComponents(url:url,resolvingAgainstBaseURL:false),
              !u.percentEncodedPath.contains("%"), !u.path.contains("//") else { throw PrismError.denied }
        let path = u.path.split(separator:"/").map(String.init)
        let fields = u.queryItems ?? []
        func field(_ names: [String]) throws -> String? {
            let values = fields.filter { names.contains($0.name.lowercased()) }
            guard values.count <= 1 else { throw PrismError.malformed }
            return values.first?.value
        }
        var id: String?
        switch drive {
        case .quark where host == "pan.quark.cn":
            if path.count == 2 && path[0] == "s" { id = path[1] }
        case .pan115 where ["115.com","115cdn.com","anxia.com"].contains(host):
            if path.count == 2 && path[0] == "s" { id = path[1] }
        case .tianyi_cloud where host == "cloud.189.cn":
            if path.count == 2 && path[0] == "t" { id = path[1] }
            if path == ["web","share"] { id = try field(["code"]) }
        case .mobile_cloud where ["caiyun.139.com","yun.139.com"].contains(host):
            if path == ["m","i"] { id = u.percentEncodedQuery?.components(separatedBy:"&").first }
            if path == ["shareweb"], let fragment = u.fragment, fragment.hasPrefix("/w/i/") {
                id = String(fragment.dropFirst(5).prefix { $0 != "?" })
            }
            if path.count == 3 && path.prefix(2) == ["w","i"] { id = path[2] }
        case .aliyun, .baidu, .pan123, .uc, .xunlei, .pikpak:
            let parsed = try KitBridge.parse(drive, url, supplied)
            self.drive = drive
            self.code = parsed.code
            self.password = parsed.password
            return
        default: throw PrismError.denied
        }
        guard let id, Endpoint.safeID(id) else { throw PrismError.malformed }
        let embedded = try field(["pwd","password","accesscode","receive_code"])
        let password = supplied.isEmpty ? (embedded ?? "") : supplied
        guard password.isEmpty || (Endpoint.safeID(password) && password.count <= 32) else { throw PrismError.malformed }
        self.drive = drive
        code = id
        self.password = password
    }
}

struct ShareEntry {
    let id, name: String
    let bytes: Int64
    let folder: Bool
}
struct SharePage {
    var entries: [ShareEntry]
    var nextPage: String?
}
enum ConfirmedShareLoss: Error { case unavailable }
enum ShareResult { case available(SharePage), revoked, expired }
struct CacheRoot: Equatable {
    let account, folder: String
    var valid: Bool { !account.isEmpty && !folder.isEmpty && folder != "0" && folder != "/" }
}

/// In-process domain operations, NOT a guessed vendor wire protocol. A partner
/// must have explicit grant, newly-created receipts and conditional single-item
/// removal support. There is intentionally no general delete or trash-empty call.
protocol AuthorizedDrive {
    var drive: Drive { get }
    var bound: Bool { get }
    func login() -> AsyncStream<QRLoginState>
    func renew() async throws
    func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult
    func folder(named: String, create: Bool) async throws -> CacheRoot
    func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle
    func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle
    func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket
    func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool
}

protocol DriveSDK {
    var drive: Drive { get }
    var access: (any AuthorizedDrive)? { get }
    var unavailable: String { get }
}
extension DriveSDK {
    func approved() throws -> any AuthorizedDrive {
        guard let access, access.drive == drive else { throw PrismError.unsupported }
        return access
    }
    func parse(_ url: URL, password: String) throws -> DriveShare {
        try DriveShare(drive,url:url,password:password)
    }
    func select(_ share: DriveShare, hint: String) async throws -> ShareEntry {
        guard drive == share.drive else { throw PrismError.denied }
        let service = try approved()
        var seen = Set<String>(), videos = [ShareEntry]()
        var folders: [String?] = [nil]
        var pageCount = 0
        while let parent = folders.popLast() {
            var page: String?
            var cursors = Set<String>()
            repeat {
                try Task.checkCancellation()
                pageCount += 1
                guard pageCount <= 128 else { throw PrismError.malformed }
                switch try await service.list(share,folder:parent,page:page) {
                case .revoked, .expired: throw ConfirmedShareLoss.unavailable
                case .available(let batch):
                    for entry in batch.entries where !entry.id.isEmpty && seen.insert(entry.id).inserted {
                        guard seen.count <= 10000 else { throw PrismError.malformed }
                        if entry.folder { folders.append(entry.id) }
                        else if entry.bytes > 0 && VideoChoice.supports(entry.name) { videos.append(entry) }
                    }
                    page = batch.nextPage
                    if let page, page.isEmpty || !cursors.insert(page).inserted { throw PrismError.malformed }
                }
            } while page != nil
        }
        guard let file = VideoChoice.best(videos,hint:hint,name:\.name,size:\.bytes) else { throw PrismError.empty }
        return file
    }
}

struct QuarkDriveSDK: DriveSDK {
    let drive = Drive.quark
    var access: (any AuthorizedDrive)?
    let unavailable = "夸克 · 未获 iOS 网盘授权及分享转存权限。网页版登录不能授权本应用。"
}
struct MobileCloudSDK: DriveSDK {
    let drive = Drive.mobile_cloud
    var access: (any AuthorizedDrive)?
    let unavailable = "移动云盘 · 缺少个人云合作 SDK、扫码与网页授权回调及文件权限。"
}
struct TianyiCloudSDK: DriveSDK {
    let drive = Drive.tianyi_cloud
    var access: (any AuthorizedDrive)?
    let unavailable = "天翼云盘 · 未配置能力开放合作授权，无法扫码、网页绑定或转存。"
}
struct Pan115ShareSDK: DriveSDK {
    let drive = Drive.pan115
    var access: (any AuthorizedDrive)?
    let unavailable = "115 个人文件授权不包含接收第三方分享权限。"
}
