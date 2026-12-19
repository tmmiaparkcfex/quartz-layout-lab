import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Endpoint {
    static func valid(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, (1...65535).contains(url.port ?? 443),
              !host.contains("%"), !host.contains("\\") else { return false }
        return ["https", "http"].contains(url.scheme?.lowercased() ?? "")
    }

    static func isLocal(_ url: URL) -> Bool {
        guard valid(url), let host = url.host?.lowercased() else { return false }
        if ["127.0.0.1","localhost","[::1]","::1"].contains(host) { return true }
        if host.hasSuffix(".local") {
            return host.split(separator:".",omittingEmptySubsequences:false).allSatisfy {
                !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }
        }
        let parts = host.split(separator:".",omittingEmptySubsequences:false)
        let bytes = parts.compactMap { UInt8($0) }
        guard parts.count == 4, bytes.count == 4, bytes.map(String.init).joined(separator:".") == host else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168)
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return valid(a) && valid(b) && a.scheme?.lowercased() == b.scheme?.lowercased() &&
            a.host?.lowercased() == b.host?.lowercased() && port(a) == port(b)
    }

    static func safeID(_ id: String) -> Bool {
        (1...160).contains(id.utf8.count) &&
            id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

// A single hop. No shared cookies, credentials, URL cache or implicit redirects.
// Reject oversize responses before buffering and enforce the same cap on chunked bodies.
struct Transport {
    var protocols: [AnyClass]? = nil
    /// Probe a media prefix even when an origin ignores Range. Never used to decode JSON.
    var prefixOnly = false
    struct Reply {
        let data: Data
        let response: HTTPURLResponse
        var code: Int { response.statusCode }
    }
    func send(_ request: URLRequest, limit: Int = 1_048_576, range: Bool = false) async throws -> Reply {
        #if DEBUG && targetEnvironment(simulator)
        if protocols == nil && ProcessInfo.processInfo.arguments.contains(where:{ ["-PrismColdOffline","-PrismUITest"].contains($0) }) {
            throw URLError(.notConnectedToInternet)
        }
        #endif
        let op = Transfer(limit, range:range, prefixOnly:prefixOnly)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = range ? 15 : 20
        cfg.timeoutIntervalForResource = 35
        if let protocols { cfg.protocolClasses = protocols }
        let session = URLSession(configuration:cfg,delegate:op,delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with:request)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { completion in
                op.start(task, completion)
            }
        } onCancel: { op.cancel() }
    }
    func data(_ request: URLRequest, limit: Int = 1_048_576) async throws -> Data {
        let reply = try await send(request,limit:limit)
        guard (200..<300).contains(reply.code) else { throw PrismError.denied }
        return reply.data
    }

    // Narrow exception to the stateless transport above. A single search owns its
    // own in-memory site session; no browser, keychain or shared cookie store.
    final class AnonymousPGC {
        private let router = Router()
        private let session: URLSession
        init(_ transport: Transport) {
            let c = URLSessionConfiguration.ephemeral
            c.urlCache = nil
            c.urlCredentialStorage = nil
            c.requestCachePolicy = .reloadIgnoringLocalCacheData
            c.httpShouldSetCookies = true
            c.httpCookieAcceptPolicy = .onlyFromMainDocumentDomain
            if c.httpCookieStorage === HTTPCookieStorage.shared { c.httpCookieStorage = nil }
            c.timeoutIntervalForResource = 12
            if let protocols = transport.protocols { c.protocolClasses = protocols }
            session = URLSession(configuration:c,delegate:router,delegateQueue:nil)
        }
        func close() { session.invalidateAndCancel() }

        private func request(_ address: String,_ query: [String:String] = [:]) async throws -> Reply {
            guard var parts = URLComponents(string:address), parts.scheme == "https",
                  let host = parts.host, ["www.bilibili.com","m.bilibili.com","api.bilibili.com","comment.bilibili.com"].contains(host),
                  parts.port == nil, parts.query == nil else { throw PrismError.denied }
            if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name:$0.key,value:$0.value) } }
            guard let url = parts.url, Endpoint.valid(url) else { throw PrismError.denied }
            var req = URLRequest(url:url,timeoutInterval:6)
            req.mainDocumentURL = url
            req.setValue("Prism4K/4.6 (iPhone; iOS) URLSession",forHTTPHeaderField:"User-Agent")
            req.setValue("https://www.bilibili.com/",forHTTPHeaderField:"Referer")
            let op = Transfer(5_242_880,range:false)
            let task = session.dataTask(with:req)
            try Task.checkCancellation()
            router.register(op,for:task)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { op.start(task,$0) }
            } onCancel: { op.cancel() }
        }

        func visit() async throws {
            var reply = try await request("https://www.bilibili.com/")
            // Follow only the official mobile landing page, never a supplied
            // redirect request or its headers. Stop on any challenge/denial.
            if [301,302,307,308].contains(reply.code),
               let target = reply.response.value(forHTTPHeaderField:"Location"),
               ["https://m.bilibili.com/","https://m.bilibili.com"].contains(target) {
                reply = try await request("https://m.bilibili.com/")
            }
            guard reply.code == 200 else { throw PrismError.denied }
        }
        func json(_ address: String,_ query: [String:String]) async throws -> ObjectMap {
            let reply = try await request(address,query)
            guard reply.code == 200,
                  let obj = try JSONSerialization.jsonObject(with:reply.data) as? ObjectMap,
                  (obj["code"] as? Int ?? 0) == 0 else { throw PrismError.denied }
            return obj
        }
        func xml(_ cid: Int) async throws -> Data {
            let reply = try await request("https://comment.bilibili.com/\(cid).xml")
            guard reply.code == 200 else { throw PrismError.denied }
            return reply.data
        }

    }

    /// Anonymous media only. A transfer owns its own bounded body, never
    /// authentication, cookies, shared cache state or implicit redirects.
    final class Pool: @unchecked Sendable {
        private let router = Router()
        private let session: URLSession
        init(protocols: [AnyClass]? = nil) {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.httpMaximumConnectionsPerHost = 16
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 12
            if let protocols { config.protocolClasses = protocols }
            session = URLSession(configuration:config,delegate:router,delegateQueue:nil)
        }
        func close() { session.invalidateAndCancel() }
        deinit { close() }
        func send(_ request: URLRequest,limit: Int) async throws -> Reply {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains(where:{ ["-PrismColdOffline","-PrismUITest"].contains($0) }) {
                throw URLError(.notConnectedToInternet)
            }
            #endif
            try Task.checkCancellation()
            let op = Transfer(limit,range:false)
            let task = session.dataTask(with:request)
            router.register(op,for:task)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { op.start(task,$0) }
            } onCancel: { op.cancel() }
        }
    }

    private final class Router: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var operations = [Int:Transfer]()
        func register(_ op: Transfer,for task: URLSessionTask) {
            lock.lock(); defer { lock.unlock() }
            operations[task.taskIdentifier] = op
        }
        private func get(_ task: URLSessionTask,finish: Bool = false) -> Transfer? {
            lock.lock(); defer { lock.unlock() }
            return finish ? operations.removeValue(forKey:task.taskIdentifier):operations[task.taskIdentifier]
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let op = get(task) else { completionHandler(nil); return }
            op.urlSession(session,task:task,willPerformHTTPRedirection:response,newRequest:request,completionHandler:completionHandler)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let op = get(dataTask) else { completionHandler(.cancel); return }
            op.urlSession(session,dataTask:dataTask,didReceive:response,completionHandler:completionHandler)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            get(dataTask)?.urlSession(session,dataTask:dataTask,didReceive:data)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            get(task,finish:true)?.urlSession(session,task:task,didCompleteWithError:error)
        }
    }

    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let limit: Int
        let range: Bool
        let prefixOnly: Bool
        private var body = Data()
        private var header: HTTPURLResponse?
        private var rejected = false
        private let lock = NSLock()
        private var task: URLSessionDataTask?
        private var cancelled = false
        func cancel() {
            lock.lock()
            cancelled = true
            let current = task
            lock.unlock()
            current?.cancel()
        }
        private var callback: CheckedContinuation<Reply,Error>?
        init(_ cap: Int, range: Bool, prefixOnly: Bool = false) { limit = cap; self.range = range; self.prefixOnly = prefixOnly }
        func start(_ task: URLSessionDataTask, _ completion: CheckedContinuation<Reply,Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else { task.cancel(); completion.resume(throwing:CancellationError()); return }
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
            header = response as? HTTPURLResponse
            let status = header?.statusCode ?? 0
            if [301,302,303,307,308].contains(status) {
                // Location is sufficient; never follow the URLSession-proposed request.
                completionHandler(.cancel)
                return
            }
            rejected = header == nil || (!prefixOnly && response.expectedContentLength > limit) ||
                (range && (status != 206))
            completionHandler(rejected ? .cancel : .allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if prefixOnly && data.count >= limit-body.count {
                body.append(data.prefix(limit-body.count))
                dataTask.cancel()
                return
            }
            guard data.count <= limit-body.count else { rejected = true; dataTask.cancel(); return }
            body.append(data)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            self.task = nil
            let stopped = cancelled
            lock.unlock()
            defer { callback = nil }
            if stopped { callback?.resume(throwing:CancellationError()); return }
            if let header, [301,302,303,307,308].contains(header.statusCode) {
                callback?.resume(returning:Reply(data:Data(),response:header))
            } else if rejected { callback?.resume(throwing:PrismError.malformed) }
            else if prefixOnly && body.count == limit, let header { callback?.resume(returning:Reply(data:body,response:header)) }
            else if let error { callback?.resume(throwing:error) }
            else if let header { callback?.resume(returning:Reply(data:body,response:header)) }
            else { callback?.resume(throwing:PrismError.malformed) }
        }
    }
}
