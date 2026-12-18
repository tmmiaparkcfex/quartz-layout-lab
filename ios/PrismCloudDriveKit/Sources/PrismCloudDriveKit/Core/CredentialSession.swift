import Foundation

/// Cached account credential. `extras` carries provider-specific server data
/// (drive id, user id, web election) that is never hardcoded.
public struct DriveCredential: Codable, Sendable, Equatable {
    public var account: String
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var cookie: String?
    public var extras: [String: String]

    public init(account: String, accessToken: String = "", refreshToken: String? = nil,
                expiresAt: Date? = nil, cookie: String? = nil, extras: [String: String] = [:]) {
        self.account = account
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.cookie = cookie
        self.extras = extras
    }

    public var canUseOpenAPI: Bool {
        extras["web_qr"] == nil && !(accessToken.isEmpty || account.isEmpty) && (cookie ?? "").isEmpty
    }
    public func needsRefresh(at now: Date, skew: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now.addingTimeInterval(skew)
    }
}

/// Thrown by provider wire code when the server rejects the access token.
public struct AuthExpired: Error {
    public init() {}
}

/// Serializes credential load/save/refresh. One in-flight refresh is shared by
/// all concurrent callers; only a confirmed reauthorization wipes the vault.
public actor CredentialSession {
    public let vault: any CredentialVault
    public let key: String
    private let clock: @Sendable () -> Date
    private let refreshHandler: @Sendable (DriveCredential) async throws -> DriveCredential
    private var cached: DriveCredential?
    private var loaded = false
    private var inflight: Task<DriveCredential, Error>?

    public init(vault: any CredentialVault, key: String,
                clock: @escaping @Sendable () -> Date = { Date() },
                refresh: @escaping @Sendable (DriveCredential) async throws -> DriveCredential) {
        self.vault = vault
        self.key = key
        self.clock = clock
        self.refreshHandler = refresh
    }

    public func load() -> DriveCredential? {
        if loaded { return cached }
        loaded = true
        guard let data = try? vault.read(key) else { return nil }
        cached = try? JSONDecoder().decode(DriveCredential.self, from: data)
        let isolated: [Drive] = [.baidu,.pan115,.pan123,.aliyun]
        if isolated.contains(where:{ key == Self.key(for:$0) }), cached?.canUseOpenAPI != true {
            cached = nil
        }
        return cached
    }

    public func save(_ credential: DriveCredential) throws {
        let data = try JSONEncoder().encode(credential)
        try vault.write(data, key: key)
        cached = credential
        loaded = true
    }

    public func clear() {
        vault.delete(key)
        cached = nil
        loaded = true
    }

    public func valid() async throws -> DriveCredential {
        guard let credential = load() else { throw PrismError.reauthorize }
        if credential.needsRefresh(at: clock()) {
            return try await refreshNow()
        }
        return credential
    }

    public func refreshNow() async throws -> DriveCredential {
        if let inflight { return try await inflight.value }
        guard let current = load() else { throw PrismError.reauthorize }
        let handler = refreshHandler
        let task = Task<DriveCredential, Error> {
            do {
                let next = try await handler(current)
                try self.save(next)
                return next
            } catch PrismError.reauthorize {
                self.clear()
                throw PrismError.reauthorize
            }
        }
        inflight = task
        defer { inflight = nil }
        return try await task.value
    }

    /// Runs an authorized call; a single `AuthExpired` triggers one refresh
    /// and one retry. A second rejection is a confirmed revocation.
    public func run<T: Sendable>(_ body: @Sendable (DriveCredential) async throws -> T) async throws -> T {
        let first = try await valid()
        do {
            return try await body(first)
        } catch is AuthExpired {
            let next = try await refreshNow()
            do {
                return try await body(next)
            } catch is AuthExpired {
                clear()
                throw PrismError.reauthorize
            }
        }
    }

    /// Test hook: synchronous snapshot without triggering refresh.
    public func snapshot() -> DriveCredential? { load() }
}

public extension CredentialSession {
    static func key(for drive: Drive) -> String { "prism.clouddrive.\(drive.rawValue)" }
}

public enum CursorCodec {
    public static func encode(_ parts: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: parts, options: []) else { return "" }
        return SecureRandom.base64URL(data)
    }

    public static func decode(_ cursor: String) -> [String]? {
        var text = cursor.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text),
              let parts = try? JSONSerialization.jsonObject(with: data) as? [String] else { return nil }
        return parts
    }
}

public enum WireCheck {
    public static func id(_ value: String) throws -> String {
        guard ShareIdentifier.valid(value) else { throw PrismError.malformed }
        return value
    }

    public static func account(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 160,
              !trimmed.contains("\n"), !trimmed.contains("\r") else { return "" }
        return trimmed
    }
}
