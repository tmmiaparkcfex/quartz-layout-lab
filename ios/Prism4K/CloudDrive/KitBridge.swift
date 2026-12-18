import Foundation
import PrismCloudDriveKit

/// The configuration and credential form one atomic device-only item.
/// A fresh UUID fences old connections and late refreshes after logout.
struct DriveAccount: Codable {
    let generation: UUID
    let configuration: DriveConfiguration
    var credential: Data
}

final class AccountStore: @unchecked Sendable {
    static let device = AccountStore(vault:DriveEnvironment.defaultVault())
    private let vault: any CredentialVault
    private let lock = NSLock()
    private var sessions = [Drive:KitBridge]()
    private let transport: any HTTPTransport
    init(vault: any CredentialVault, transport: any HTTPTransport = URLSessionTransport()) {
        self.vault = vault
        self.transport = transport
    }

    private func key(_ drive: Drive) -> String { "prism.personal.v1."+drive.rawValue }
    private func read(_ drive: Drive) throws -> DriveAccount? {
        guard let data = try vault.read(key(drive)) else { return nil }
        let record = try JSONDecoder().decode(DriveAccount.self,from:data)
        if drive.accessMode == .device || drive.accessMode == .client {
            guard record.configuration.clientID?.isEmpty == false,
                  let saved = try? JSONDecoder().decode(DriveCredential.self,from:record.credential),
                  saved.canUseOpenAPI else { return nil }
        }
        return record
    }
    func account(_ drive: Drive) -> DriveAccount? {
        lock.lock(); defer { lock.unlock() }
        return try? read(drive)
    }
    func commit(_ draft: KitBridge) throws {
        lock.lock(); defer { lock.unlock() }
        try Task.checkCancellation()
        guard let staged = draft.staged, try read(draft.drive) == nil,
              let data = try staged.read(draft.key),
              let credential = try? JSONDecoder().decode(DriveCredential.self,from:data),
              !credential.account.isEmpty, credential.extras["web_qr"] == nil,
              (draft.drive.accessMode != .device && draft.drive.accessMode != .client) || credential.canUseOpenAPI,
              !credential.accessToken.isEmpty || !(credential.cookie ?? "").isEmpty,
              (credential.expiresAt ?? Date.distantFuture) > Date() else { throw PrismError.denied }
        var config = draft.config
        config.password = nil
        config.token = nil
        config.username = nil
        let record = DriveAccount(generation:UUID(),configuration:config,credential:data)
        try vault.write(JSONEncoder().encode(record),key:key(draft.drive))
        sessions[draft.drive] = nil
    }
    func session(_ drive: Drive, generation: UUID? = nil) throws -> KitBridge {
        lock.lock(); defer { lock.unlock() }
        guard let record = try read(drive), generation == nil || generation == record.generation else {
            throw PrismError.reauthorize
        }
        if let current = sessions[drive], current.generation == record.generation { return current }
        let scoped = ScopedVault(store:self, drive:drive, generation:record.generation)
        let session = try KitBridge(drive,configuration:record.configuration,scope:scoped,transport:transport)
        sessions[drive] = session
        return session
    }
    fileprivate func replace(_ data: Data?, drive: Drive, generation: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        guard var record = try read(drive), record.generation == generation else { throw PrismError.reauthorize }
        if let data {
            record.credential = data
            try vault.write(JSONEncoder().encode(record),key:key(drive))
        } else {
            sessions[drive] = nil
            vault.delete(key(drive))
            guard try read(drive) == nil else { throw PrismError.denied }
        }
    }
    func unbind(_ drive: Drive) throws {
        if let current = account(drive) { try replace(nil,drive:drive,generation:current.generation) }
    }
}

final class ScopedVault: CredentialVault, @unchecked Sendable {
    weak var store: AccountStore?
    let drive: Drive
    let generation: UUID
    init(store: AccountStore, drive: Drive, generation: UUID) {
        self.store = store; self.drive = drive; self.generation = generation
    }
    func read(_ key: String) throws -> Data? {
        guard let current = store?.account(drive), current.generation == generation else { return nil }
        return current.credential
    }
    func write(_ data: Data, key: String) throws {
        guard let store else { throw PrismError.reauthorize }
        try store.replace(data,drive:drive,generation:generation)
    }
    func delete(_ key: String) { try? store?.replace(nil,drive:drive,generation:generation) }
}

struct DriveNode: Identifiable {
    let id, name: String
    let folder: Bool
}

struct KitSDK: DriveSDK {
    let drive: Drive
    let access: (any AuthorizedDrive)?
    var unavailable: String { drive.name+" · "+drive.caption }
}

final class KitBridge: AuthorizedDrive, @unchecked Sendable {
    let drive: Drive
    let config: DriveConfiguration
    let generation: UUID?
    let key: String
    let staged: MemoryCredentialVault?
    private let client: any PrismCloudDriveKit.AuthorizedDrive
    private let browser: any PersonalDriveBrowser
    var bound: Bool { generation != nil && client.bound }

    static func parse(_ drive: Drive, _ url: URL, _ password: String) throws -> (code:String,password:String) {
        guard let id = PrismCloudDriveKit.Drive(rawValue:drive.rawValue) else { throw PrismError.denied }
        let share = try PrismCloudDriveKit.DriveShare(id,url:url,password:password)
        return (share.code,share.password)
    }

    static func draft(_ drive: Drive, id: String, secret: String, address: String,
                      transport: any HTTPTransport = URLSessionTransport()) throws -> KitBridge {
        let user = id.trimmingCharacters(in:.whitespacesAndNewlines)
        let token = secret.trimmingCharacters(in:.whitespacesAndNewlines)
        var config = DriveConfiguration()
        guard user.utf8.count <= 256, secret.utf8.count <= 2048 else { throw PrismError.configuration }
        switch drive.accessMode {
        case .server:
            guard let url = URL(string:address), Endpoint.valid(url), url.query == nil,
                  url.scheme == "https" || (url.scheme == "http" && Endpoint.isLocal(url)),
                  !user.isEmpty, !token.isEmpty else { throw PrismError.configuration }
            config.baseURL = url.absoluteString
            config.username = user
            config.password = token
        case .qr:
            if !user.isEmpty { config.clientID = user }
            if !token.isEmpty { config.clientSecret = token }
        case .client, .device:
            guard !user.isEmpty else { throw PrismError.configuration }
            config.clientID = user
            if drive == .pan115 {
                guard Pan115Wire.validApp(user) else { throw PrismError.configuration }
            } else {
                config.clientSecret = token
                _ = try config.requireClient()
            }
        }
        config.shareReceiveEnabled = true
        return try KitBridge(drive,configuration:config,transport:transport)
    }

    fileprivate init(_ drive: Drive, configuration: DriveConfiguration, scope: ScopedVault? = nil,
                     transport: any HTTPTransport = URLSessionTransport()) throws {
        guard let id = PrismCloudDriveKit.Drive(rawValue:drive.rawValue) else {
            throw PrismError.configuration
        }
        let vault: any CredentialVault
        if let scope { vault = scope; staged = nil }
        else { let temp = MemoryCredentialVault(); staged = temp; vault = temp }
        self.drive = drive
        generation = scope?.generation
        config = configuration
        key = CredentialSession.key(for:id)
        let env = DriveEnvironment(transport:transport,vault:vault)
        let api = DriveRegistry.authorized(for:id,environment:env,configuration:configuration)
        guard let browser = api as? any PersonalDriveBrowser else { throw PrismError.unsupported }
        self.browser = browser
        client = api
    }

    // Only the foreground UI may commit a successful attempt. Closing or
    // superseding the view discards the entire in-memory staging vault.
    func login() -> AsyncStream<QRLoginState> {
        AsyncStream { stream in
            guard staged != nil else { stream.finish(); return }
            let task = Task {
                defer { stream.finish() }
                for await state in client.login() {
                    guard !Task.isCancelled else { return }
                    switch state {
                    case .code(let text,let url):
                        guard !text.isEmpty, text.utf8.count <= 2048,
                              (url.map(drive.acceptsAuthorization) ?? (drive == .pan115)),
                              drive != .pan115 || url != nil || URL(string:text)?.scheme == nil else {
                            stream.yield(.unavailable("官方授权地址不可验证，已停止登录")); return
                        }
                        stream.yield(.code(text,url))
                    case .success:
                    do {
                        _ = try await browser.listDirectory(folderID:nil,cursor:nil)
                        try Task.checkCancellation()
                        stream.yield(.success)
                    } catch { stream.yield(.unavailable("无法验证目录权限，请重新授权")) }
                    return
                    case .unavailable(let reason): stream.yield(.unavailable(reason))
                    }
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    private func checked<T>(_ work: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard bound else { throw PrismError.reauthorize }
        do {
            let value = try await work()
            try Task.checkCancellation()
            guard bound else { throw PrismError.reauthorize }
            return value
        } catch PrismCloudDriveKit.PrismError.reauthorize {
            await browser.logout()
            throw PrismError.reauthorize
        } catch is AuthExpired {
            throw PrismError.reauthorize
        } catch is PrismCloudDriveKit.PrismError { throw PrismError.denied }
    }

    func directory(_ folder: String?) async throws -> [DriveNode] {
        try await checked {
            var items = [DriveNode](), seen = Set<String>(), cursors = Set<String>()
            var cursor: String?
            repeat {
                try Task.checkCancellation()
                let page = try await self.browser.listDirectory(folderID:folder,cursor:cursor)
                for item in page.items where !item.id.isEmpty && seen.insert(item.id).inserted {
                    guard seen.count <= 20000 else { throw PrismError.malformed }
                    if item.isFolder || VideoChoice.supports(item.name) {
                        items.append(DriveNode(id:item.id,name:item.name,folder:item.isFolder))
                    }
                }
                cursor = page.nextCursor
                if let cursor, cursor.isEmpty || !cursors.insert(cursor).inserted || cursors.count > 200 {
                    throw PrismError.malformed
                }
            } while cursor != nil
            return items
        }
    }

    func stream(_ file: String) async throws -> (DirectStreamTicket,Date) {
        let ticket = try await checked { try await self.browser.directStreamURL(fileID:file) }
        let localOpenList = drive == .openlist && ticket.url.scheme?.lowercased() == "http"
            && Endpoint.isLocal(ticket.url)
        guard Endpoint.valid(ticket.url),
              ticket.url.scheme?.lowercased() == "https" || localOpenList,
              ticket.expiresAt > Date() else {
            throw PrismError.denied
        }
        var fields = ticket.headers
        if drive == .openlist, let base = config.baseURL.flatMap(URL.init(string:)), !Endpoint.sameOrigin(base,ticket.url) {
            guard !Endpoint.isLocal(ticket.url) else { throw PrismError.denied }
            fields = RangedHTTP.publicHeaders(fields)
        }
        return (DirectStreamTicket(url:ticket.url,headers:fields,allowLocalHTTP:localOpenList),ticket.expiresAt)
    }

    /// Share transfer uses the Kit's own receipt/ledger path. Only the
    /// `.Prism4K_AutoCache` folder may be created; deletion stays single-file
    /// and conditional on a fresh receipt match.
    func renew() async throws { try await checked { try await self.client.renew() } }

    func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        let kitShare = try kitShare(share)
        let result = try await checked {
            try await self.client.list(kitShare, folder: folder, page: page)
        }
        switch result {
        case .available(let page):
            return .available(SharePage(entries: page.entries.map {
                ShareEntry(id: $0.id, name: $0.name, bytes: $0.bytes, folder: $0.folder)
            }, nextPage: page.nextPage))
        case .revoked: return .revoked
        case .expired: return .expired
        }
    }

    func folder(named name: String, create: Bool) async throws -> CacheRoot {
        guard name == AutoCache.folderName else { throw PrismError.denied }
        let root = try await checked {
            try await self.client.folder(named: name, create: create)
        }
        return CacheRoot(account: root.account, folder: root.folder)
    }

    func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        guard root.valid, file.bytes > 0, !file.folder else { throw PrismError.denied }
        let kitShare = try kitShare(share)
        let kitFile = PrismCloudDriveKit.ShareEntry(id: file.id, name: file.name, bytes: file.bytes, folder: file.folder)
        let kitRoot = PrismCloudDriveKit.CacheRoot(account: root.account, folder: root.folder)
        let handle = try await checked {
            try await self.client.receive(kitShare, file: kitFile, root: kitRoot, nonce: nonce)
        }
        guard let mapped = KitBridge.map(handle), mapped.drive == drive else { throw PrismError.denied }
        return mapped
    }

    func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        let kitFile = try kitHandle(file)
        let handle = try await checked { try await self.client.receipt(kitFile) }
        guard let mapped = KitBridge.map(handle), mapped.drive == drive else { throw PrismError.denied }
        return mapped
    }

    func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        let kitFile = try kitHandle(file)
        let ticket = try await checked { try await self.client.original(kitFile) }
        let local = drive == .openlist && ticket.url.scheme?.lowercased() == "http"
            && Endpoint.isLocal(ticket.url)
        guard Endpoint.valid(ticket.url),
              ticket.url.scheme?.lowercased() == "https" || local else {
            throw PrismError.denied
        }
        return DirectStreamTicket(url: ticket.url, headers: ticket.headers, allowLocalHTTP: local)
    }

    func removeIfUnchanged(_ receipt: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        let kitFile = try kitHandle(receipt)
        guard let root = try? await folder(named: AutoCache.folderName, create: false),
              root.valid, root.account == receipt.account, root.folder == receipt.folderID,
              try await self.receipt(receipt) == receipt else { return false }
        return try await checked {
            try await self.client.removeIfUnchanged(kitFile, purgeOnlyThisEntry: purgeOnlyThisEntry)
        }
    }

    private func kitShare(_ share: DriveShare) throws -> PrismCloudDriveKit.DriveShare {
        guard share.drive == drive, let id = PrismCloudDriveKit.Drive(rawValue: drive.rawValue) else {
            throw PrismError.denied
        }
        return try PrismCloudDriveKit.DriveShare(drive: id, code: share.code, password: share.password)
    }

    private func kitHandle(_ file: CloudFileHandle) throws -> PrismCloudDriveKit.CloudFileHandle {
        guard file.drive == drive, let id = PrismCloudDriveKit.Drive(rawValue: drive.rawValue) else {
            throw PrismError.denied
        }
        return PrismCloudDriveKit.CloudFileHandle(drive: id, account: file.account, folderID: file.folderID,
                                                  fileID: file.fileID, bytes: file.bytes, revision: file.revision,
                                                  creationNonce: file.creationNonce)
    }

    private static func map(_ file: PrismCloudDriveKit.CloudFileHandle) -> CloudFileHandle? {
        guard let id = Drive(rawValue: file.drive.rawValue) else { return nil }
        return CloudFileHandle(drive: id, account: file.account, folderID: file.folderID,
                               fileID: file.fileID, bytes: file.bytes, revision: file.revision,
                               creationNonce: file.creationNonce)
    }
}

/// Never persist a signed URL. Renew before expiration, including long seeks.
actor PersonalStream {
    private let session: KitBridge
    private let file: String
    private var current: (DirectStreamTicket,Date)?
    init(_ session: KitBridge, file: String) { self.session = session; self.file = file }
    private func read(_ range: Range<Int64>) async throws -> (Data,Int64) {
        guard session.bound else { throw PrismError.reauthorize }
        if current == nil || (current?.1.timeIntervalSinceNow ?? 0) <= 30 {
            current = try await session.stream(file)
        }
        guard let ticket = current?.0 else { throw PrismError.denied }
        return try await RangedHTTP.read(ticket,range)
    }
    func open() async throws -> MediaInput {
        let (_,size) = try await read(0..<1)
        return .remote(BlockFile(size:size) { range in
            let (block,total) = try await self.read(range)
            guard total == size else { throw PrismError.malformed }
            return block
        })
    }
}
