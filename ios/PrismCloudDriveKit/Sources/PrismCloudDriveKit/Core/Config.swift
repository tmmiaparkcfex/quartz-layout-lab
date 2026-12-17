import Foundation

/// Runtime-injected open-platform credentials. No AppID/AppSecret is hardcoded.
public struct DriveConfiguration: Sendable, Codable, Equatable {
    public var clientID: String?
    public var clientSecret: String?
    public var redirectURI: String?
    public var baseURL: String?
    public var token: String?
    public var username: String?
    public var password: String?
    public var shareReceiveEnabled: Bool
    public var extra: [String: String]

    public init(clientID: String? = nil, clientSecret: String? = nil, redirectURI: String? = nil,
                baseURL: String? = nil, token: String? = nil, username: String? = nil,
                password: String? = nil, shareReceiveEnabled: Bool = false,
                extra: [String: String] = [:]) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.redirectURI = redirectURI
        self.baseURL = baseURL
        self.token = token
        self.username = username
        self.password = password
        self.shareReceiveEnabled = shareReceiveEnabled
        self.extra = extra
    }

    public static func openList(baseURL: String, token: String? = nil) -> DriveConfiguration {
        DriveConfiguration(baseURL: baseURL, token: token)
    }

    /// Ensures the client id/secret pair is present and free of CR/LF.
    public func requireClient() throws -> (id: String, secret: String) {
        guard let id = clientID, let secret = clientSecret, !id.isEmpty, !secret.isEmpty,
              !id.contains("\r"), !id.contains("\n"), !secret.contains("\r"), !secret.contains("\n")
        else { throw PrismError.configuration }
        return (id, secret)
    }
}

/// Shared dependencies for every provider. Inject a custom transport + vault
/// in tests; production uses URLSession + device-only Keychain.
public struct DriveEnvironment: Sendable {
    public var transport: any HTTPTransport
    public var vault: any CredentialVault
    public var clock: @Sendable () -> Date

    public init(transport: any HTTPTransport = URLSessionTransport(),
                vault: (any CredentialVault)? = nil,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.vault = vault ?? DriveEnvironment.defaultVault()
        self.clock = clock
    }

    public static func live() -> DriveEnvironment { DriveEnvironment() }

    public static func testing(transport: any HTTPTransport,
                               vault: any CredentialVault,
                               clock: @escaping @Sendable () -> Date = { Date() }) -> DriveEnvironment {
        DriveEnvironment(transport: transport, vault: vault, clock: clock)
    }

    public static func defaultVault() -> any CredentialVault {
        #if canImport(Security)
        return KeychainCredentialVault()
        #else
        return MemoryCredentialVault()
        #endif
    }
}

public enum AutoCacheFolder {
    public static let name = ".Prism4K_AutoCache"
}
