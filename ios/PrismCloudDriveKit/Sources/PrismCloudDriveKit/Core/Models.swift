import Foundation

/// Drive identifiers required by the Prism 4K cloud-drive contract.
public enum Drive: String, Codable, CaseIterable, Sendable {
    case aliyun
    case quark
    case pan115
    case baidu
    case mobile_cloud
    case tianyi_cloud
    case pan123
    case uc
    case xunlei
    case pikpak
    case openlist

    public var displayName: String {
        switch self {
        case .aliyun: "阿里云盘"
        case .quark: "夸克网盘"
        case .pan115: "115 网盘"
        case .baidu: "百度网盘"
        case .mobile_cloud: "移动云盘"
        case .tianyi_cloud: "天翼云盘"
        case .pan123: "123 云盘"
        case .uc: "UC 网盘"
        case .xunlei: "迅雷云盘"
        case .pikpak: "PikPak"
        case .openlist: "OpenList 聚合网关"
        }
    }

    /// P0 core / P1 expansion, matching the outsourcing tiers.
    public var isCore: Bool {
        switch self {
        case .aliyun, .quark, .pan115, .baidu, .mobile_cloud, .tianyi_cloud: true
        case .pan123, .uc, .xunlei, .pikpak, .openlist: false
        }
    }
}

/// Directly drives the main App's 3D flip card UI.
public enum QRLoginState: Sendable, Equatable {
    case code(String, URL?)
    case success
    case unavailable(String)
}

public struct DirectStreamTicket: Sendable, Equatable {
    public let url: URL
    public let headers: [String: String]
    public let expiresAt: Date
    public let sizeBytes: Int64?

    public init(url: URL, headers: [String: String] = [:], expiresAt: Date, sizeBytes: Int64? = nil) {
        self.url = url
        self.headers = headers
        self.expiresAt = expiresAt
        self.sizeBytes = sizeBytes
    }
}

public struct DriveFileItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let isFolder: Bool
    public let sizeBytes: Int64
    public let modifiedAt: Date?

    public init(id: String, name: String, isFolder: Bool, sizeBytes: Int64, modifiedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.isFolder = isFolder
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
    }
}

public struct ShareEntry: Sendable, Equatable {
    public let id: String
    public let name: String
    public let bytes: Int64
    public let folder: Bool

    public init(id: String, name: String, bytes: Int64, folder: Bool) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.folder = folder
    }
}

public struct SharePage: Sendable, Equatable {
    public var entries: [ShareEntry]
    public var nextPage: String?

    public init(entries: [ShareEntry], nextPage: String? = nil) {
        self.entries = entries
        self.nextPage = nextPage
    }
}

public enum ShareResult: Sendable, Equatable {
    case available(SharePage)
    case revoked
    case expired
}

public struct CacheRoot: Sendable, Equatable {
    public let account: String
    public let folder: String

    public init(account: String, folder: String) {
        self.account = account
        self.folder = folder
    }

    public var valid: Bool {
        !account.isEmpty && !folder.isEmpty && folder != "0" && folder != "/"
    }
}

/// Receipt for a single file created by this App inside `/.Prism4K_AutoCache`.
/// `revision` is `v1.<base64url(remote revision)>.<creationNonce>`.
public struct CloudFileHandle: Codable, Equatable, Sendable {
    public let drive: Drive
    public let account: String
    public let folderID: String
    public let fileID: String
    public let bytes: Int64
    public let revision: String
    public let creationNonce: UUID

    public init(drive: Drive, account: String, folderID: String, fileID: String, bytes: Int64, revision: String, creationNonce: UUID) {
        self.drive = drive
        self.account = account
        self.folderID = folderID
        self.fileID = fileID
        self.bytes = bytes
        self.revision = revision
        self.creationNonce = creationNonce
    }
}

public enum PrismError: Error, Equatable, Sendable {
    case configuration
    case denied
    case malformed
    case unsupported
    case empty
    case shareDead
    case interrupted
    case quota
    case reauthorize
    case engineUnavailable
}

/// Parsed public share identifier + optional extraction code.
public struct DriveShare: Sendable, Equatable {
    public let drive: Drive
    public let code: String
    public let password: String

    public init(_ drive: Drive, url: URL, password supplied: String = "") throws {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased(),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !components.percentEncodedPath.contains("%"),
              !components.path.contains("//") else { throw PrismError.malformed }
        let path = components.path.split(separator: "/").map(String.init)
        let fields = components.queryItems ?? []
        func field(_ names: [String]) throws -> String? {
            let values = fields.filter { names.contains($0.name.lowercased()) }
            guard values.count <= 1 else { throw PrismError.malformed }
            return values.first?.value
        }
        var id: String?
        switch drive {
        case .aliyun:
            if ["www.alipan.com", "alipan.com", "www.aliyundrive.com", "aliyundrive.com"].contains(host),
               path.count == 2, path[0] == "s" {
                id = path[1]
            }
        case .quark:
            if host == "pan.quark.cn", path.count == 2, path[0] == "s" { id = path[1] }
        case .pan115:
            if ["115.com", "115cdn.com", "anxia.com"].contains(host), path.count == 2, path[0] == "s" {
                id = path[1]
            }
        case .baidu:
            if host == "pan.baidu.com" {
                if path.count == 2, path[0] == "s" { id = path[1] }
                if path == ["share", "init"] { id = try field(["surl"]) }
            }
        case .mobile_cloud:
            if ["caiyun.139.com", "yun.139.com"].contains(host) {
                if path == ["m", "i"] {
                    let first = components.percentEncodedQuery?.components(separatedBy: "&").first
                    id = first?.split(separator: "=", maxSplits: 1).last.map(String.init) ?? first
                }
                if path == ["shareweb"], let fragment = components.fragment, fragment.hasPrefix("/w/i/") {
                    id = String(fragment.dropFirst(5).prefix { $0 != "?" })
                }
                if path.count == 3, path.prefix(2) == ["w", "i"] { id = path[2] }
            }
        case .tianyi_cloud:
            if host == "cloud.189.cn" {
                if path.count == 2, path[0] == "t" { id = path[1] }
                if path == ["web", "share"] { id = try field(["code"]) }
            }
        case .pan123:
            if ["www.123pan.com", "123pan.com", "www.123865.com", "www.123684.com", "www.123912.com"].contains(host),
               path.count == 2, path[0] == "s" {
                id = path[1].hasSuffix(".html") ? String(path[1].dropLast(5)) : path[1]
            }
        case .uc:
            if ["drive.uc.cn", "fast.uc.cn"].contains(host), path.count == 2, path[0] == "s" { id = path[1] }
        case .xunlei:
            if host == "pan.xunlei.com", path.count == 2, path[0] == "s" { id = path[1] }
        case .pikpak:
            if ["mypikpak.com", "www.mypikpak.com"].contains(host), path.count == 2, path[0] == "s" { id = path[1] }
        case .openlist:
            throw PrismError.unsupported
        }
        guard let id, ShareIdentifier.valid(id) else { throw PrismError.malformed }
        let embedded = try field(["pwd", "password", "accesscode", "receive_code"])
        let password = supplied.isEmpty ? (embedded ?? "") : supplied
        guard password.isEmpty || (ShareIdentifier.valid(password) && password.count <= 32) else {
            throw PrismError.malformed
        }
        self.drive = drive
        self.code = id
        self.password = password
    }

    public init(drive: Drive, code: String, password: String = "") throws {
        guard ShareIdentifier.valid(code) else { throw PrismError.malformed }
        guard password.isEmpty || (ShareIdentifier.valid(password) && password.count <= 32) else {
            throw PrismError.malformed
        }
        self.drive = drive
        self.code = code
        self.password = password
    }
}

public enum ShareIdentifier {
    public static func valid(_ value: String) -> Bool {
        (1...160).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) ||
                byte == 45 || byte == 95
        }
    }
}

public enum VideoChoice {
    public static func supports(_ name: String) -> Bool {
        ["mkv", "mp4", "mov", "webm", "avi", "ts", "m2ts", "m4v"].contains((name as NSString).pathExtension.lowercased())
    }

    public static func best<T>(_ files: [T], hint: String, name: KeyPath<T, String>, size: KeyPath<T, Int64>) -> T? {
        let needle = (hint as NSString).lastPathComponent.lowercased()
        func score(_ item: T) -> Int {
            let value = (item[keyPath: name] as NSString).lastPathComponent.lowercased()
            if !needle.isEmpty && value == needle { return 4 }
            if !needle.isEmpty && value.contains(needle) { return 3 }
            if value.contains("sample") || value.contains("trailer") { return 0 }
            return value.contains("2160") || value.contains("4k") || value.contains("uhd") ? 2 : 1
        }
        return files.max {
            (score($0), $0[keyPath: size]) < (score($1), $1[keyPath: size])
        }
    }
}

/// Appends the device-side creation nonce to a remote revision so a receipt
/// cannot be reused for another creation or another account.
public enum ReceiptCodec {
    public static func revision(remote: String, nonce: UUID) -> String {
        let encoded = base64URL(Data(remote.utf8))
        return "v1.\(encoded).\(nonce.uuidString)"
    }

    public static func remote(_ revision: String) -> String? {
        let parts = revision.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "v1", UUID(uuidString: parts[2]) != nil,
              let data = base64URLDecode(parts[1]), let value = String(data: data, encoding: .utf8), !value.isEmpty
        else { return nil }
        return value
    }

    public static func nonce(_ revision: String) -> UUID? {
        let parts = revision.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "v1" else { return nil }
        return UUID(uuidString: parts[2])
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ value: String) -> Data? {
        var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text)
    }
}

public enum Receipts {
    public static func make(drive: Drive, account: String, folder: String, file: String,
                            bytes: Int64, remoteRevision: String, nonce: UUID) -> CloudFileHandle {
        CloudFileHandle(drive: drive, account: account, folderID: folder, fileID: file, bytes: bytes,
                        revision: ReceiptCodec.revision(remote: remoteRevision, nonce: nonce),
                        creationNonce: nonce)
    }

    /// Rebuilds a receipt from freshly observed remote metadata. Any mismatch
    /// against the original receipt throws; the caller never guesses.
    public static func verify(_ handle: CloudFileHandle, account: String, folder: String,
                              file: String, bytes: Int64, remoteRevision: String) throws -> CloudFileHandle {
        guard handle.account == account, handle.folderID == folder, handle.fileID == file,
              handle.bytes == bytes, ReceiptCodec.remote(handle.revision) == remoteRevision,
              ReceiptCodec.nonce(handle.revision) == handle.creationNonce else {
            throw PrismError.denied
        }
        return handle
    }
}
