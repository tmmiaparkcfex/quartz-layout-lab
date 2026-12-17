import Foundation

/// A pure projection of committed connections and confirmed credentials.
/// A cancelled editor, draft configuration or stale folder is never a binding.
struct DriveShelf {
    static let catalog = Drive.allCases.filter { $0 != .magnet }
    let required: Set<Drive>
    let visible: Bool
    func displaysReclaimed(_ bytes: Int64) -> Bool { visible && bytes > 0 }
    var ordered: [Drive] {
        Self.catalog.filter(required.contains) + Self.catalog.filter { !required.contains($0) }
    }
    init(subscriptions: [[Drive]], bound: [Drive]) {
        required = Set(subscriptions.joined()).subtracting([.magnet])
        visible = !subscriptions.isEmpty || bound.contains { $0 != .magnet }
    }

    private static let domains: [String:Drive] = [
        "www.aliyundrive.com":.aliyun, "aliyundrive.com":.aliyun, "www.alipan.com":.aliyun, "alipan.com":.aliyun,
        "pan.quark.cn":.quark, "115.com":.pan115, "115cdn.com":.pan115, "anxia.com":.pan115,
        "pan.baidu.com":.baidu, "yun.139.com":.mobile_cloud, "caiyun.139.com":.mobile_cloud,
        "cloud.189.cn":.tianyi_cloud, "123pan.com":.pan123, "www.123pan.com":.pan123,
        "www.123865.com":.pan123, "www.123684.com":.pan123, "www.123912.com":.pan123,
        "drive.uc.cn":.uc, "fast.uc.cn":.uc, "pan.xunlei.com":.xunlei,
        "mypikpak.com":.pikpak, "www.mypikpak.com":.pikpak
    ]
    static func provider(_ url: URL) -> Drive? {
        guard let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme),
              url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return nil }
        return domains[host]
    }
}

extension Drive {
    enum Access: Equatable { case device, client, server, restricted }
    var accessMode: Access {
        switch self {
        case .aliyun, .baidu, .pan115: .device
        case .pan123: .client
        case .openlist: .server
        default: .restricted
        }
    }
    var caption: String {
        switch accessMode {
        case .device: self == .pan115 ? "AppID · 扫码" : "开放平台 · 授权"
        case .client: "OpenAPI 凭证"
        case .server: "地址与账号"
        case .restricted: "待官方授权"
        }
    }
    func acceptsAuthorization(_ url: URL) -> Bool {
        guard Endpoint.valid(url), url.scheme == "https", url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), !url.absoluteString.contains("\\") else { return false }
        switch self {
        case .pan115: return host == "115.com" || host.hasSuffix(".115.com")
        case .aliyun: return ["openapi.alipan.com","www.alipan.com","www.aliyundrive.com","auth.alipan.com"].contains(host)
        case .baidu: return ["openapi.baidu.com","open.baidu.com","pan.baidu.com","wappass.baidu.com"].contains(host)
        default: return false
        }
    }
}
