import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PrismCloudDriveKit

final class MockTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> HTTPResponse
    private let lock = NSLock()
    private var handler: Handler
    private var recorded: [URLRequest] = []

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    func update(_ handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func count(pathContains fragment: String) -> Int {
        requests.filter { $0.url?.path.contains(fragment) == true }.count
    }

    private func begin(_ request: URLRequest) -> Handler {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(request)
        return handler
    }

    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResponse {
        let current = begin(request)
        return try await current(request)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Int] = [:]

    func hit(_ key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let next = (values[key] ?? 0) + 1
        values[key] = next
        return next
    }

    func value(_ key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return values[key] ?? 0
    }
}

func jsonReply(_ request: URLRequest, _ status: Int = 200, _ json: String, headers: [String: String] = [:]) -> HTTPResponse {
    let url = request.url ?? URL(string: "https://mock.invalid/")!
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    return HTTPResponse(data: Data(json.utf8), response: response)
}

func bodyText(_ request: URLRequest) -> String {
    guard let body = request.httpBody else { return "" }
    return String(decoding: body, as: UTF8.self)
}

func queryValue(_ request: URLRequest, _ name: String) -> String? {
    guard let url = request.url else { return nil }
    return URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == name })?.value
}

func headerValue(_ request: URLRequest, _ name: String) -> String? {
    request.value(forHTTPHeaderField: name)
}

func seedCredential(_ vault: MemoryCredentialVault, _ drive: Drive, _ credential: DriveCredential) throws {
    let data = try JSONEncoder().encode(credential)
    try vault.write(data, key: CredentialSession.key(for: drive))
}

func readCredential(_ vault: MemoryCredentialVault, _ drive: Drive) -> DriveCredential? {
    guard let data = try? vault.read(CredentialSession.key(for: drive)) else { return nil }
    return try? JSONDecoder().decode(DriveCredential.self, from: data)
}

func collectStates(_ stream: AsyncStream<QRLoginState>) async -> [QRLoginState] {
    var states: [QRLoginState] = []
    for await state in stream { states.append(state) }
    return states
}

let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
let futureExpiry = Date(timeIntervalSince1970: 4_000_000_000)
