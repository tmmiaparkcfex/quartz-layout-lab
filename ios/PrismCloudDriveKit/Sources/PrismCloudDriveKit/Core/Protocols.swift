import Foundation

/// Personal cloud-drive directory browsing + direct original-quality stream.
public protocol PersonalDriveBrowser: Sendable {
    var drive: Drive { get }
    var isBound: Bool { get }
    func login() -> AsyncStream<QRLoginState>
    func logout() async
    func renew() async throws
    func listDirectory(folderID: String?, cursor: String?) async throws -> (items: [DriveFileItem], nextCursor: String?)
    func directStreamURL(fileID: String) async throws -> DirectStreamTicket
}

/// Share parsing, isolated transfer into `/.Prism4K_AutoCache`, original
/// stream ticket and conditional single-entry cleanup.
public protocol AuthorizedDrive: Sendable {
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
