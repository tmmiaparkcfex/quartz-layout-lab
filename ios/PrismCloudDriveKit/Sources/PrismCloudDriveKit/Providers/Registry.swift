import Foundation

/// Entry point used by the host App. Each drive is constructed with its own
/// injected configuration; no AppID/AppSecret lives in source.
public enum DriveRegistry {
    public static func browser(for drive: Drive,
                               environment: DriveEnvironment = .live(),
                               configuration: DriveConfiguration = .init()) -> any PersonalDriveBrowser {
        switch drive {
        case .aliyun: AliyunDrive(environment: environment, configuration: configuration)
        case .quark: QuarkDrive(environment: environment, configuration: configuration)
        case .pan115: Pan115Drive(environment: environment, configuration: configuration)
        case .baidu: BaiduDrive(environment: environment, configuration: configuration)
        case .mobile_cloud: MobileCloudDrive(environment: environment, configuration: configuration)
        case .tianyi_cloud: TianyiCloudDrive(environment: environment, configuration: configuration)
        case .pan123: Pan123Drive(environment: environment, configuration: configuration)
        case .uc: UCDrive(environment: environment, configuration: configuration)
        case .xunlei: XunleiDrive(environment: environment, configuration: configuration)
        case .pikpak: PikPakDrive(environment: environment, configuration: configuration)
        case .openlist: OpenListDrive(environment: environment, configuration: configuration)
        }
    }

    public static func authorized(for drive: Drive,
                                  environment: DriveEnvironment = .live(),
                                  configuration: DriveConfiguration = .init()) -> any AuthorizedDrive {
        switch drive {
        case .aliyun: AliyunDrive(environment: environment, configuration: configuration)
        case .quark: QuarkDrive(environment: environment, configuration: configuration)
        case .pan115: Pan115Drive(environment: environment, configuration: configuration)
        case .baidu: BaiduDrive(environment: environment, configuration: configuration)
        case .mobile_cloud: MobileCloudDrive(environment: environment, configuration: configuration)
        case .tianyi_cloud: TianyiCloudDrive(environment: environment, configuration: configuration)
        case .pan123: Pan123Drive(environment: environment, configuration: configuration)
        case .uc: UCDrive(environment: environment, configuration: configuration)
        case .xunlei: XunleiDrive(environment: environment, configuration: configuration)
        case .pikpak: PikPakDrive(environment: environment, configuration: configuration)
        case .openlist: OpenListDrive(environment: environment, configuration: configuration)
        }
    }

    public static func all(environment: DriveEnvironment = .live(),
                           configurations: [Drive: DriveConfiguration] = [:]) -> [any AuthorizedDrive] {
        Drive.allCases.map { drive in
            authorized(for: drive, environment: environment, configuration: configurations[drive] ?? .init())
        }
    }

    public static func supportsShareLinks(_ drive: Drive) -> Bool {
        drive != .openlist
    }
}
