import Foundation
#if canImport(Security) && !SWIFT_PACKAGE
import Security

enum Vault {
    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "studio.prism.device",
         kSecAttrAccount as String: id,
         kSecAttrSynchronizable as String: false]
    }
    static func read<T: Decodable>(_ type: T.Type, _ id: String) -> T? {
        var item: CFTypeRef?
        var q = query(id)
        q[kSecReturnData as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    static func store<T: Encodable>(_ value: T, _ id: String) throws {
        let fields: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(value),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let q = query(id)
        let rc = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if rc == errSecItemNotFound {
            guard SecItemAdd(q.merging(fields) { $1 } as CFDictionary, nil) == errSecSuccess else { throw PrismError.denied }
        } else if rc != errSecSuccess { throw PrismError.denied }
    }
    static func forget(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}

#endif

enum QRLoginState { case code(String, URL?), success, unavailable(String) }

actor AutoCache {
    #if canImport(Security) && !SWIFT_PACKAGE
    static let shared = AutoCache(ledger:Vault.read(Ledger.self,"created") ?? Ledger()) { try Vault.store($0,"created") }
    #endif
    static let folderName = ".Prism4K_AutoCache"
    static let transferBudget: TimeInterval = 0.3
    private var ledger: Ledger
    private let persist: (Ledger) throws -> Void
    private var pending = Set<UUID>()
    private var pinned = Set<UUID>()
    private var deleting = Set<UUID>()
    private(set) var lastTransferSeconds: TimeInterval?
    var lastTransferOnTarget: Bool? { lastTransferSeconds.map { $0 <= Self.transferBudget } }
    var stats: (Int64,Int64) { (ledger.reclaimed, ledger.occupied) }

    init(ledger: Ledger, persist: @escaping (Ledger) throws -> Void) {
        self.ledger = ledger
        self.persist = persist
    }

    func open(_ sdk: any DriveSDK, candidate: Candidate,
              reportDead: () async -> Void) async throws -> DirectStreamTicket {
        let file = try await create(sdk,candidate:candidate,reportDead:reportDead)
        return try await ticket(sdk,file)
    }
    func create(_ sdk: any DriveSDK, candidate: Candidate, reportDead: () async -> Void) async throws -> CloudFileHandle {
        guard sdk.drive == candidate.provider, let url = candidate.share_url.flatMap(URL.init(string:))
        else { throw PrismError.malformed }
        let share = try sdk.parse(url,password:candidate.share_pwd ?? "")
        let service = try sdk.approved()
        guard service.bound else { throw PrismError.reauthorize }
        try await service.renew()
        let target: ShareEntry
        do { target = try await sdk.select(share,hint:candidate.file_hint ?? "") }
        catch ConfirmedShareLoss.unavailable {
            try Task.checkCancellation()
            await reportDead()
            throw PrismError.shareDead
        }
        try Task.checkCancellation()
        let root = try await service.folder(named:Self.folderName,create:true)
        guard root.valid else { throw PrismError.denied }
        let nonce = UUID()
        let start = ProcessInfo.processInfo.systemUptime
        let file: CloudFileHandle
        do {
            try Task.checkCancellation()
            file = try await service.receive(share,file:target,root:root,nonce:nonce)
        } catch PrismError.quota {
            // Only a definitive failed receive is retryable, never a timeout
            // with unknown write status. Preserve the nonce across the retry.
            await evict(service,root:root,keep:0,goal:target.bytes)
            try Task.checkCancellation()
            guard try await service.folder(named:Self.folderName,create:false) == root else { throw PrismError.denied }
            file = try await service.receive(share,file:target,root:root,nonce:nonce)
        }
        lastTransferSeconds = ProcessInfo.processInfo.systemUptime - start
        guard file.drive == sdk.drive, file.folderID == root.folder, file.account == root.account,
              file.bytes == target.bytes, file.creationNonce == nonce else { throw PrismError.denied }
        var next = ledger
        next.noteCreation(file,at:Date())
        guard next.records.count > ledger.records.count else { throw PrismError.denied }
        try persist(next)
        ledger = next
        pinned.insert(nonce)
        pending.insert(nonce)
        return file
    }

    func ticket(_ sdk: any DriveSDK, _ file: CloudFileHandle) async throws -> DirectStreamTicket {
        guard file.drive == sdk.drive, ledger.records.contains(where: { $0.file == file }),
              pinned.contains(file.creationNonce), pending.remove(file.creationNonce) != nil else { throw PrismError.denied }
        do {
            let service = try sdk.approved()
            try Task.checkCancellation()
            guard try await service.receipt(file) == file else { throw PrismError.denied }
            var ticket = try await service.original(file)
            try Task.checkCancellation()
            guard Endpoint.valid(ticket.url), ticket.url.scheme == "https", ticket.trustedBridge == nil else { throw PrismError.denied }
            ticket.ownedFile = file
            return ticket
        } catch {
            release(file)
            throw error
        }
    }

    func release(_ file: CloudFileHandle) {
        pending.remove(file.creationNonce)
        guard pinned.remove(file.creationNonce) != nil else { return }
        ledger.touch(file,at:Date())
        try? persist(ledger)
    }
    func clean(_ sdk: any DriveSDK, keep: Int, purge: Bool = true) async {
        guard let access = try? sdk.approved(), access.bound,
              ledger.records.contains(where:{ $0.file.drive == sdk.drive }),
              let root = try? await access.folder(named:Self.folderName,create:false), root.valid else { return }
        await evict(access,root:root,keep:keep,goal:nil,purge:purge)
    }
    private func evict(_ access: any AuthorizedDrive, root: CacheRoot, keep: Int, goal: Int64?, purge: Bool = true) async {
        guard !Task.isCancelled, root.valid,
              (try? await access.folder(named:Self.folderName,create:false)) == root else { return }
        let old = ledger.evictions(drive:access.drive,account:root.account,folder:root.folder,keep:keep,pinned:pinned)
        var remaining = goal
        for file in old {
            if Task.isCancelled || remaining == 0 { break }
            guard !pinned.contains(file.creationNonce), ledger.records.contains(where:{ $0.file == file }),
                  deleting.insert(file.creationNonce).inserted else { continue }
            defer { deleting.remove(file.creationNonce) }
            guard (try? await access.receipt(file)) == file, !Task.isCancelled,
                  !pinned.contains(file.creationNonce),
                  (try? await access.removeIfUnchanged(file,purgeOnlyThisEntry:purge)) == true else { continue }
            ledger.confirmedRemoval(file)
            remaining = remaining.map { max(0,$0-file.bytes) }
            try? persist(ledger)
        }
    }
}

#if canImport(Security) && !SWIFT_PACKAGE
protocol CloudDriveProvider {
    var sdk: any DriveSDK { get }
    var bound: Bool { get }
    func startQRLogin() -> AsyncStream<QRLoginState>
    func renew() async throws
    func ensureHiddenCacheFolder() async throws -> String
    func instantSaveToCache(shareURL: URL, pwd: String, fileHint: String) async throws -> CloudFileHandle
    func resolveDirectStreamURL(file: CloudFileHandle) async throws -> DirectStreamTicket
    func autoCleanupCache(keepRecentCount: Int, emptyRecycleBin: Bool) async
}
extension CloudDriveProvider {
    var drive: Drive { sdk.drive }
    func renew() async throws { try await sdk.approved().renew() }
    func ensureHiddenCacheFolder() async throws -> String {
        try await sdk.approved().folder(named:AutoCache.folderName,create:true).folder
    }
    func instantSaveToCache(shareURL: URL, pwd: String, fileHint: String) async throws -> CloudFileHandle {
        let c = Candidate(source_id:"",provider:drive,share_url:shareURL.absoluteString,share_pwd:pwd,file_hint:fileHint)
        return try await AutoCache.shared.create(sdk,candidate:c,reportDead:{})
    }
    func resolveDirectStreamURL(file: CloudFileHandle) async throws -> DirectStreamTicket {
        try await AutoCache.shared.ticket(sdk,file)
    }
    func autoCleanupCache(keepRecentCount: Int, emptyRecycleBin: Bool) async {
        await AutoCache.shared.clean(sdk,keep:keepRecentCount,purge:emptyRecycleBin)
    }
    var bound: Bool { (try? sdk.approved().bound) == true }
    func startQRLogin() -> AsyncStream<QRLoginState> {
        if let client = try? sdk.approved() { return client.login() }
        return AsyncStream { stream in
            stream.yield(.unavailable(sdk.unavailable))
            stream.finish()
        }
    }
}
struct MobileCloudProvider: CloudDriveProvider { var sdk: any DriveSDK = MobileCloudSDK() }
struct TianyiCloudProvider: CloudDriveProvider { var sdk: any DriveSDK = TianyiCloudSDK() }
struct QuarkDriveProvider: CloudDriveProvider { var sdk: any DriveSDK = QuarkDriveSDK() }

enum Drives {
    static let all: [any CloudDriveProvider] = [MobileCloudProvider(), TianyiCloudProvider(), QuarkDriveProvider(), Pan115Provider()]
    static var bound: [Drive] { all.filter(\.bound).map(\.drive) }
    static func ticket(_ c: Candidate, reportDead: () async -> Void) async throws -> DirectStreamTicket {
        guard let provider = all.first(where:{ $0.drive == c.provider && $0.bound }) else { throw PrismError.unsupported }
        return try await AutoCache.shared.open(provider.sdk,candidate:c,reportDead:reportDead)
    }
    static func clean(keep: Int) async {
        for p in all where p.bound { await AutoCache.shared.clean(p.sdk,keep:keep) }
    }
}
#endif
