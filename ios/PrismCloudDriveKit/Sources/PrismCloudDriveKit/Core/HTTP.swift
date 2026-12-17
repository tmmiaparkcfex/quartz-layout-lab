import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPResponse: @unchecked Sendable {
    public let data: Data
    public let response: HTTPURLResponse

    public init(data: Data, response: HTTPURLResponse) {
        self.data = data
        self.response = response
    }

    public var status: Int { response.statusCode }
    public func header(_ name: String) -> String? { response.value(forHTTPHeaderField: name) }
}

public protocol HTTPTransport: Sendable {
    /// One logical request. Redirects are never followed implicitly.
    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResponse
}

public struct HTTPFailure: Error, Equatable {
    public let status: Int
    public init(status: Int) { self.status = status }
}

public struct HTTPClient: Sendable {
    public let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    public func send(_ request: URLRequest, limit: Int = 4 * 1024 * 1024) async throws -> HTTPResponse {
        guard let scheme = request.url?.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw PrismError.configuration
        }
        return try await transport.send(request, limit: limit)
    }

    public func data(_ request: URLRequest, limit: Int = 4 * 1024 * 1024) async throws -> Data {
        let response = try await send(request, limit: limit)
        guard (200..<300).contains(response.status) else { throw HTTPFailure(status: response.status) }
        return response.data
    }

    public func decode<T: Decodable>(_ type: T.Type, _ request: URLRequest, limit: Int = 4 * 1024 * 1024) async throws -> T {
        let body = try await data(request, limit: limit)
        do {
            return try JSONDecoder().decode(type, from: body)
        } catch {
            throw PrismError.malformed
        }
    }
}

/// Single-hop URLSession transport: no shared cookie store, no URL cache,
/// no implicit redirects, strict per-request body cap and cancellation.
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    public let protocolClasses: [AnyClass]?
    public let timeout: TimeInterval

    public init(protocolClasses: [AnyClass]? = nil, timeout: TimeInterval = 30) {
        self.protocolClasses = protocolClasses
        self.timeout = timeout
    }

    public func send(_ request: URLRequest, limit: Int) async throws -> HTTPResponse {
        let operation = Transfer(limit: max(limit, 1))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 15
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let session = URLSession(configuration: configuration, delegate: operation, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = request
        if request.timeoutInterval <= 0 { request.timeoutInterval = timeout }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                operation.start(task, continuation)
            }
        } onCancel: {
            operation.cancel()
        }
    }

    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let limit: Int
        private var body = Data()
        private var header: HTTPURLResponse?
        private var rejected = false
        private let lock = NSLock()
        private var task: URLSessionDataTask?
        private var cancelled = false
        private var callback: CheckedContinuation<HTTPResponse, Error>?

        init(limit: Int) { self.limit = limit }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = task
            lock.unlock()
            current?.cancel()
        }

        func start(_ task: URLSessionDataTask, _ completion: CheckedContinuation<HTTPResponse, Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else {
                completion.resume(throwing: CancellationError())
                return
            }
            self.task = task
            callback = completion
            task.resume()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            header = response
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse else {
                rejected = true
                completionHandler(.cancel)
                return
            }
            header = http
            if response.expectedContentLength > Int64(limit) {
                rejected = true
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard data.count <= limit - body.count else {
                rejected = true
                dataTask.cancel()
                return
            }
            body.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            self.task = nil
            let stopped = cancelled
            lock.unlock()
            defer { callback = nil }
            if stopped {
                callback?.resume(throwing: CancellationError())
                return
            }
            if rejected {
                callback?.resume(throwing: PrismError.malformed)
                return
            }
            if let error {
                callback?.resume(throwing: error)
                return
            }
            guard let header else {
                callback?.resume(throwing: PrismError.malformed)
                return
            }
            callback?.resume(returning: HTTPResponse(data: body, response: header))
        }
    }
}

public enum HTTPBuild {
    public static func url(_ base: String, path: String = "", query: [String: String] = [:]) throws -> URL {
        guard var components = URLComponents(string: base) else { throw PrismError.configuration }
        if !path.isEmpty {
            if components.path.hasSuffix("/") {
                components.path = String(components.path.dropLast()) + (path.hasPrefix("/") ? path : "/" + path)
            } else {
                components.path += path.hasPrefix("/") ? path : "/" + path
            }
        }
        if !query.isEmpty {
            components.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0] ?? "") }
        }
        guard let url = components.url else { throw PrismError.configuration }
        return url
    }

    public static func request(_ url: URL, method: String = "GET", headers: [String: String] = [:],
                               query: [String: String] = [:], body: Data? = nil) throws -> URLRequest {
        guard EndpointPolicy.valid(url) else { throw PrismError.configuration }
        var final = url
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var items = components.queryItems ?? []
            items.append(contentsOf: query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0] ?? "") })
            components.queryItems = items
            guard let built = components.url else { throw PrismError.configuration }
            final = built
        }
        var request = URLRequest(url: final)
        request.httpMethod = method
        request.httpBody = body
        for (key, value) in headers {
            guard isHeaderSafe(key), isHeaderSafe(value) else { throw PrismError.malformed }
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    public static func jsonBody(_ object: Any) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else { throw PrismError.malformed }
        return try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }

    public static func jsonBody<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder().encode(value)
    }

    public static func formBody(_ fields: [String: String]) -> Data {
        Data(fields.keys.sorted().map { "\(escape($0))=\(escape(fields[$0] ?? ""))" }.joined(separator: "&").utf8)
    }

    public static func queryString(_ fields: [String: String]) -> String {
        fields.keys.sorted().map { "\(escape($0))=\(escape(fields[$0] ?? ""))" }.joined(separator: "&")
    }

    public static func escape(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    public static func isHeaderSafe(_ value: String) -> Bool {
        !value.contains("\r") && !value.contains("\n")
    }

    public static func iso8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: value) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        if let seconds = Double(value) {
            return Date(timeIntervalSince1970: seconds > 10_000_000_000 ? seconds / 1000 : seconds)
        }
        return nil
    }

    /// Returns just the `name=value` pairs from a response's Set-Cookie header.
    public static func cookieHeader(from response: HTTPResponse) -> String? {
        guard let raw = response.header("Set-Cookie"), !raw.isEmpty else { return nil }
        var pairs = [String]()
        for part in splitSetCookie(raw) {
            let first = part.split(separator: ";", maxSplits: 1).first.map(String.init) ?? part
            let pieces = first.split(separator: "=", maxSplits: 1).map(String.init)
            if pieces.count == 2 {
                pairs.append("\(pieces[0].trimmingCharacters(in: .whitespaces))=\(pieces[1])")
            }
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    private static func splitSetCookie(_ header: String) -> [String] {
        var parts = [String]()
        var current = ""
        let attributes: Set<String> = ["expires", "path", "domain", "max-age", "secure", "httponly", "samesite"]
        for character in header {
            if character == "," {
                let preview = current.split(separator: "=", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
                // A comma inside `Expires=Wed, 21 Oct...` is not a cookie separator.
                if attributes.contains(preview.lowercased()) {
                    current.append(character)
                    continue
                }
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append(current.trimmingCharacters(in: .whitespaces))
        }
        return parts
    }
}

public enum EndpointPolicy {
    public static func valid(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, (1...65535).contains(url.port ?? 443),
              !host.contains("%"), !host.contains("\\") else { return false }
        return ["https", "http"].contains(url.scheme?.lowercased() ?? "")
    }

    public static func isLocal(_ url: URL) -> Bool {
        guard valid(url), let host = url.host?.lowercased() else { return false }
        if ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host) { return true }
        if host.hasSuffix(".local") {
            return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { UInt8($0) }
        guard parts.count == 4, bytes.count == 4,
              bytes.map(String.init).joined(separator: ".") == host else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168)
    }

    public static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return valid(a) && valid(b) && a.scheme?.lowercased() == b.scheme?.lowercased() &&
            a.host?.lowercased() == b.host?.lowercased() && port(a) == port(b)
    }

    /// HTTPS only, except an explicitly configured OpenList/LAN address.
    public static func secure(_ url: URL, allowLocalHTTP: Bool = false) -> Bool {
        guard valid(url) else { return false }
        if url.scheme?.lowercased() == "https" { return true }
        return allowLocalHTTP && isLocal(url)
    }
}
