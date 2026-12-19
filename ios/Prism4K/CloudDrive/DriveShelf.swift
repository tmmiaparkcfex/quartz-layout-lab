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
        "pan.quark.cn":.quark, "www.quark.cn":.quark, "quark.cn":.quark,
        "115.com":.pan115, "115cdn.com":.pan115, "anxia.com":.pan115,
        "pan.baidu.com":.baidu, "yun.baidu.com":.baidu,
        "yun.139.com":.mobile_cloud, "caiyun.139.com":.mobile_cloud,
        "cloud.189.cn":.tianyi_cloud, "m.cloud.189.cn":.tianyi_cloud,
        "123pan.com":.pan123, "www.123pan.com":.pan123,
        "www.123865.com":.pan123, "www.123684.com":.pan123, "www.123912.com":.pan123,
        "123865.com":.pan123, "123684.com":.pan123, "123912.com":.pan123,
        "drive.uc.cn":.uc, "fast.uc.cn":.uc, "pan.uc.cn":.uc,
        "pan.xunlei.com":.xunlei, "www.xunlei.com":.xunlei,
        "mypikpak.com":.pikpak, "www.mypikpak.com":.pikpak
    ]
    static func provider(_ url: URL) -> Drive? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest"), url.host == "drive-demo.invalid" { return .baidu }
        #endif
        guard let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme),
              url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return nil }
        return domains[host]
    }
}

extension Drive {
    enum Access: Equatable { case qr, device, client, server }
    static let primaryChinese: [Drive] = [.quark,.uc,.tianyi_cloud,.mobile_cloud,.xunlei,.pikpak]
    static let secondaryGateways: [Drive] = [.openlist,.aliyun,.baidu,.pan115,.pan123]
    static let moreLabel = "更多国际与自建网关（需开放平台配置或通过 OpenList 挂载）"
    var requiresApp: Bool { accessMode == .device || accessMode == .client }
    func acceptsCallback(_ generation: UUID,current: UUID,selected: Drive?,cancelled: Bool) -> Bool {
        !cancelled && generation == current && self == selected
    }
    var accessMode: Access {
        switch self {
        case .baidu, .aliyun, .pan115: .device
        case .pan123: .client
        case .quark, .mobile_cloud, .tianyi_cloud, .uc, .xunlei, .pikpak: .qr
        case .openlist, .magnet: .server
        }
    }
    var caption: String {
        switch accessMode {
        case .qr: "扫码登录"
        case .device: self == .pan115 ? "AppID · 扫码" : "开放平台 · 授权"
        case .client: "OpenAPI 凭证"
        case .server: "地址与账号"
        }
    }
    func acceptsAuthorization(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !url.absoluteString.contains("\\") else { return false }
        switch self {
        case .pan115: return host == "115.com" || host.hasSuffix(".115.com")
        case .aliyun: return ["openapi.alipan.com","www.alipan.com","www.aliyundrive.com","auth.alipan.com","passport.aliyundrive.com","open.alipan.com"].contains(host)
        case .baidu: return ["openapi.baidu.com","open.baidu.com","pan.baidu.com","wappass.baidu.com","passport.baidu.com"].contains(host)
        case .quark: return ["uop.quark.cn","su.quark.cn","pan.quark.cn"].contains(host)
        case .uc: return ["api.open.uc.cn","su.uc.cn","drive.uc.cn"].contains(host)
        case .mobile_cloud: return ["yun.139.com","caiyun.139.com","user-njs.yun.139.com"].contains(host)
        case .tianyi_cloud: return ["open.e.189.cn","cloud.189.cn","api.cloud.189.cn"].contains(host)
        case .xunlei: return ["xluser-ssl.xunlei.com","i.xunlei.com","pan.xunlei.com"].contains(host)
        case .pikpak: return ["mypikpak.com","www.mypikpak.com","user.mypikpak.com"].contains(host)
        case .pan123: return ["123pan.com","www.123pan.com","yun.123pan.cn","www.123pan.cn","login.123pan.com","123865.com","www.123865.com","123684.com","www.123684.com","123912.com","www.123912.com"].contains(host)
        case .openlist, .magnet: return false
        }
    }
}
