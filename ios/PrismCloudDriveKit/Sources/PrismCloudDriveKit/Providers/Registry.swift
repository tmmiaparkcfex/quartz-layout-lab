import Foundation

/// Entry point used by the host App. Each drive is constructed with its own
/// injected configuration; no AppID/AppSecret lives in source.
public enum DriveRegistry {
    public static func browser(for drive: Drive,
                               environment: DriveEnvironment = .live(),
                               configuration: DriveConfiguration = .init()) -> any PersonalDriveBrowser {
        switch drive {
        case .aliyun: AliyunDrive(environment: environment, configuration: configuration)
        case .pan115: Pan115Drive(environment: environment, configuration: configuration)
        case .baidu: BaiduDrive(environment: environment, configuration: configuration)
        case .pan123: Pan123Drive(environment: environment, configuration: configuration)
        case .quark, .uc, .mobile_cloud, .tianyi_cloud, .xunlei, .pikpak: RestrictedDrive(drive: drive)
        case .openlist: OpenListDrive(environment: environment, configuration: configuration)
        }
    }

    public static func authorized(for drive: Drive,
                                  environment: DriveEnvironment = .live(),
                                  configuration: DriveConfiguration = .init()) -> any AuthorizedDrive {
        switch drive {
        case .aliyun: AliyunDrive(environment: environment, configuration: configuration)
        case .pan115: Pan115Drive(environment: environment, configuration: configuration)
        case .baidu: BaiduDrive(environment: environment, configuration: configuration)
        case .pan123: Pan123Drive(environment: environment, configuration: configuration)
        case .quark, .uc, .mobile_cloud, .tianyi_cloud, .xunlei, .pikpak: RestrictedDrive(drive: drive)
        case .openlist: OpenListDrive(environment: environment, configuration: configuration)
        }
    }

    /// All 11 providers, each as a browser + authorized pair sharing one store.
    public static func all(environment: DriveEnvironment = .live(),
                           configurations: [Drive: DriveConfiguration] = [:]) -> [any AuthorizedDrive] {
        Drive.allCases.map { drive in
            authorized(for: drive, environment: environment, configuration: configurations[drive] ?? .init())
        }
    }

    /// True when the drive's share link can be parsed without touching the network.
    public static func supportsShareLinks(_ drive: Drive) -> Bool {
        drive != .openlist
    }
}

/// No authorized native integration for these providers. The network-free
/// contract replays live exclusively in the test target.
private struct RestrictedDrive: AuthorizedDrive, PersonalDriveBrowser {
    let drive: Drive
    let isBound = false
    let bound = false
    func login() -> AsyncStream<QRLoginState> {
        AsyncStream { $0.yield(.unavailable("未获官方应用授权")); $0.finish() }
    }
    func logout() async {}
    func renew() async throws { throw PrismError.unsupported }
    func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?) { throw PrismError.unsupported }
    func directStreamURL(fileID: String) async throws -> DirectStreamTicket { throw PrismError.unsupported }
    func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult { throw PrismError.unsupported }
    func folder(named: String, create: Bool) async throws -> CacheRoot { throw PrismError.unsupported }
    func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle { throw PrismError.unsupported }
    func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle { throw PrismError.unsupported }
    func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket { throw PrismError.unsupported }
    func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool { false }
}
