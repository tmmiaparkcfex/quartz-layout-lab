import Foundation
import CryptoKit
import AuthenticationServices
import UIKit
import Combine

private struct Credentials: Codable {
    let app: String
    let access: String
    let refresh: String
    let expiry: Date
    static let key = "pan115.authorization"
    static var saved: Self? {
        guard let item = Vault.read(Self.self,key), item.app == Pan115Provider.appID else { return nil }
        return item
    }
    init(_ value: Pan115Wire.Access, app: String) throws {
        guard !value.access_token.isEmpty, !value.refresh_token.isEmpty, value.expires_in > 0 else { throw PrismError.denied }
        self.app = app
        access = value.access_token
        refresh = value.refresh_token
        expiry = Date().addingTimeInterval(value.expires_in)
    }
}

private actor Session115 {
    static let shared = Session115()
    static let clientKey = "pan115.clientID"
    private var renewal: Task<Credentials,Error>?
    private var generation = UUID()
    private let wire = Pan115Wire()

    func configure(_ app: String) throws {
        guard app.isEmpty || Pan115Wire.validApp(app) else { throw PrismError.configuration }
        if app != Pan115Provider.appID { logout() }
        try Vault.store(app,Self.clientKey)
    }
    func currentGeneration() -> UUID { generation }
    func login(_ uid: String, _ verifier: String, app: String, generation id: UUID) async throws {
        let value = try await wire.exchange(uid,verifier:verifier)
        try Task.checkCancellation()
        guard generation == id, Pan115Provider.appID == app else { throw PrismError.interrupted }
        let token = try Credentials(value,app:app)
        generation = UUID()
        renewal?.cancel()
        renewal = nil
        try Vault.store(token,Credentials.key)
    }
    func logout() {
        generation = UUID()
        renewal?.cancel()
        renewal = nil
        Vault.forget(Credentials.key)
    }
    func access(replacing rejected: String? = nil) async throws -> String {
        guard let old = Credentials.saved else { throw PrismError.reauthorize }
        if let renewal { return try await renewal.value.access }
        if rejected != old.access && old.expiry.timeIntervalSinceNow > 90 { return old.access }
        let id = generation
        let task = Task {
            let value: Pan115Wire.Access
            do { value = try await wire.refresh(old.refresh) }
            catch Pan115Wire.Failure.expiredAccess { throw PrismError.reauthorize }
            guard id == generation else { throw PrismError.interrupted }
            let token = try Credentials(value,app:old.app)
            try Vault.store(token,Credentials.key)
            return token
        }
        renewal = task
        defer { if id == generation { renewal = nil } }
        do { return try await task.value.access }
        catch PrismError.reauthorize {
            if id == generation { logout() }
            throw PrismError.reauthorize
        }
    }
}

struct Pan115Provider: CloudDriveProvider {
    var sdk: any DriveSDK = Pan115ShareSDK()
    private let wire = Pan115Wire()
    static var appID: String {
        Vault.read(String.self,Session115.clientKey) ?? (Bundle.main.object(forInfoDictionaryKey:"Pan115ClientID") as? String ?? "")
    }
    static func configure(_ app: String) async throws { try await Session115.shared.configure(app) }
    var bound: Bool { Credentials.saved != nil }
    static func logout() async { await Session115.shared.logout() }
    func renew() async throws { _ = try await Session115.shared.access() }

    private static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of:"/",with:"_")
            .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"=",with:"")
    }
    func startQRLogin() -> AsyncStream<QRLoginState> {
        AsyncStream { stream in
            let task = Task {
                defer { stream.finish() }
                let app = Self.appID
                guard Pan115Wire.validApp(app) else {
                    stream.yield(.unavailable("请在上方填写获批的 115 AppID 并保存"))
                    return
                }
                do {
                    let id = await Session115.shared.currentGeneration()
                    let verifier = Self.base64URL(Data((0..<48).map { _ in UInt8.random(in:0...255) }))
                    let hash = Self.base64URL(Data(SHA256.hash(data:Data(verifier.utf8))))
                    let qr = try await wire.begin(app:app,challenge:hash)
                    stream.yield(.code(qr.qrcode,qr.officialLink))
                    let deadline = Date().addingTimeInterval(180)
                    while Date() < deadline {
                        try await Task.sleep(for:.seconds(1))
                        let status: Int
                        do { status = try await wire.status(qr) }
                        catch let error as URLError where error.code == .timedOut { continue }
                        try Task.checkCancellation()
                        if status == 2 {
                            try await Session115.shared.login(qr.uid,verifier,app:app,generation:id)
                            stream.yield(.success)
                            return
                        }
                        if status < 0 { break }
                    }
                    stream.yield(.unavailable("授权已取消或过期，请重新扫码"))
                } catch { if !Task.isCancelled { stream.yield(.unavailable("无法完成 115 授权，请核对 AppID 和应用权限")) } }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    private func authorized<T>(_ work: (String) async throws -> T) async throws -> T {
        let token = try await Session115.shared.access()
        do { return try await work(token) }
        catch Pan115Wire.Failure.expiredAccess {
            let next = try await Session115.shared.access(replacing:token)
            do { return try await work(next) }
            catch Pan115Wire.Failure.expiredAccess { throw PrismError.reauthorize }
        }
    }
    func list(folder: String) async throws -> [Pan115Wire.Node] {
        try await authorized { try await wire.list(folder:folder,access:$0) }
    }
    func ensureHiddenCacheFolder() async throws -> String {
        try await authorized { try await wire.folder(access:$0) }
    }
    func original(id: String, code: String) async throws -> DirectStreamTicket {
        try await authorized { try await wire.original(id:id,code:code,access:$0) }
    }
}

/// Device-flow convenience only: the sole completion authority remains 115's
/// signed status endpoint plus PKCE exchange. No browser data is consumed.
@MainActor final class OfficialAuthorization: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private weak var window: UIWindow?
    func show(_ url: URL) -> Bool {
        guard Endpoint.valid(url), url.scheme == "https", let host = url.host?.lowercased(),
              host == "115.com" || host.hasSuffix(".115.com"),
              let anchor = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where:{ $0.activationState == .foregroundActive })?.keyWindow else { return false }
        close()
        window = anchor
        let auth = ASWebAuthenticationSession(url:url,callbackURLScheme:nil) { _,_ in }
        auth.presentationContextProvider = self
        auth.prefersEphemeralWebBrowserSession = true
        session = auth
        return auth.start()
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }
    func close() { session?.cancel(); session = nil }
}
