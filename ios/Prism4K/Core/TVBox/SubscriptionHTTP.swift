import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
import Security
import Darwin
#endif

// Only the explicit TVBox path may use public HTTP. This is not a switch in
// EngineHTTP, the media server, the keychain, the WebView, or the app's ATS.
struct SubscriptionHTTP {
    var transport = Transport()
    static let agent = "okhttp/3.15"

    static func publicIPv4(_ host: String) -> Bool {
        let q = host.components(separatedBy:".").compactMap { UInt8($0) }
        guard q.count == 4, q.map(String.init).joined(separator:".") == host else { return false }
        let a = q[0], b = q[1]
        return a > 0 && a < 224 && a != 10 && a != 127 &&
            !(a == 100 && (64...127).contains(b)) && !(a == 169 && b == 254) &&
            !(a == 172 && (16...31).contains(b)) && !(a == 192 && [0,88,168].contains(b)) &&
            !(a == 198 && [18,19,51].contains(b)) && !(a == 203 && b == 0 && q[2] == 113)
    }

    static func allowed(_ url: URL) -> Bool {
        // The wire client selects TLS and its port by exact scheme.
        guard url.scheme == "https" || url.scheme == "http",
              Endpoint.valid(url), let host = url.host?.lowercased(), !Endpoint.isLocal(url),
              url.absoluteString.utf8.count <= 4096, host.utf8.count <= 253,
              !url.absoluteString.contains("\\"), !url.absoluteString.lowercased().contains("%5c") else { return false }
        if publicIPv4(host) { return true }
        let labels = host.split(separator:".",omittingEmptySubsequences:false)
        guard labels.count > 1, let suffix = labels.last, suffix.first?.isLetter == true,
              !["localhost","local","internal","home","lan","arpa","onion"].contains(String(suffix)) else { return false }
        return labels.allSatisfy { s in
            (1...63).contains(s.count) && s.first != "-" && s.last != "-" &&
                s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    static func resolve(_ string: String, from base: URL?, allowScript: Bool = false) -> URL? {
        let raw = string.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !raw.isEmpty, raw.utf8.count <= 4096, !raw.contains("\\"),
              !raw.hasPrefix("?"), !raw.hasPrefix("#"), !raw.contains("|"),
              let resolved = URL(string:raw,relativeTo:base)?.absoluteURL,
              var parts = URLComponents(url:resolved,resolvingAgainstBaseURL:false) else { return nil }
        parts.scheme = resolved.scheme?.lowercased()
        let scriptLike = ["js","mjs"].contains(resolved.pathExtension.lowercased())
        let blocked = ["jar","dex","class","py","lua","exe","dylib","apk","so"] + (allowScript ? []:["js","mjs"])
        guard let url = parts.url, allowed(url), !blocked.contains(url.pathExtension.lowercased()),
              !scriptLike || allowScript else { return nil }
        return url
    }

    func get(_ url: URL, limit: Int = BuiltInTVBoxImporter.cap, range: Range<Int64>? = nil) async throws -> Transport.Reply {
        var current = url
        for hop in 0...3 {
            try Task.checkCancellation()
            guard Self.allowed(current) else { throw PrismError.denied }
            var req = URLRequest(url:current,timeoutInterval:8)
            req.setValue(Self.agent,forHTTPHeaderField:"User-Agent")
            req.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            if let range { req.setValue("bytes=\(range.lowerBound)-\(range.upperBound-1)",forHTTPHeaderField:"Range") }
            let response: Transport.Reply
            #if canImport(Network)
            if transport.protocols == nil {
                response = try await PublicGET().read(current,limit:limit,range:req.value(forHTTPHeaderField:"Range"))
            } else { response = try await transport.send(req,limit:limit) }
            #else
            response = try await transport.send(req,limit:limit)
            #endif
            if response.code == (range == nil ? 200:206) { return response }
            guard hop < 3, [301,302,303,307,308].contains(response.code),
                  let location = response.response.value(forHTTPHeaderField:"Location"),
                  let next = Self.resolve(location,from:current),
                  next.scheme == "https" || (current.scheme == "http" && Endpoint.sameOrigin(current,next)),
                  Endpoint.sameOrigin(current,next) || (current.query == nil && next.query == nil)
            else { throw PrismError.denied }
            current = next
        }
        throw PrismError.denied
    }
}

// One response per connection, identity only. Reject conflicting framing,
// truncated messages and over-limit data including chunk framing overhead.
enum SubscriptionWire {
    static func decode(_ wire: Data,url: URL,limit: Int) throws -> Transport.Reply {
        let crlf = Data("\r\n".utf8)
        guard let split = wire.range(of:Data("\r\n\r\n".utf8)), split.lowerBound <= 32768,
              let head = String(data:wire.prefix(split.lowerBound),encoding:.utf8) else { throw PrismError.malformed }
        let lines = head.components(separatedBy:"\r\n")
        let start = lines[0].split(separator:" ")
        guard start.count >= 2, ["HTTP/1.1","HTTP/1.0"].contains(String(start[0])), let code = Int(start[1]) else { throw PrismError.malformed }
        var fields = [String:String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of:":") else { throw PrismError.malformed }
            let key = line[..<colon].lowercased()
            guard ["transfer-encoding","content-length","content-range","location","content-encoding"].contains(key) else { continue }
            guard fields[key] == nil else { throw PrismError.malformed }
            fields[key] = line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces)
        }
        guard (fields["content-encoding"] ?? "identity").lowercased() == "identity",
              let response = HTTPURLResponse(url:url,statusCode:code,httpVersion:"HTTP/1.1",headerFields:fields) else { throw PrismError.malformed }
        var bytes = Data()
        var pos = split.upperBound
        if let encoding = fields["transfer-encoding"] {
            guard encoding.lowercased() == "chunked", fields["content-length"] == nil else { throw PrismError.malformed }
            while true {
                guard let end = wire.range(of:crlf,in:pos..<wire.count), end.lowerBound-pos < 128,
                      let text = String(data:wire[pos..<end.lowerBound],encoding:.ascii),
                      let length = text.split(separator:";").first.flatMap({ Int($0,radix:16) }),
                      length >= 0, length <= limit-bytes.count else { throw PrismError.malformed }
                pos = end.upperBound
                guard wire.count-pos >= length+2, wire[(pos+length)..<(pos+length+2)] == crlf else { throw PrismError.malformed }
                if length == 0 { break }
                bytes.append(wire[pos..<(pos+length)])
                pos += length+2
            }
        } else {
            guard wire.count-pos <= limit else { throw PrismError.malformed }
            if let size = fields["content-length"], Int(size) != wire.count-pos { throw PrismError.malformed }
            bytes = Data(wire.dropFirst(pos))
        }
        return .init(data:bytes,response:response)
    }
}

#if canImport(Network)
// Resolve once per hop, pin to the validated numeric endpoint (no second DNS
// lookup). TLS uses the original hostname as SNI and verification identity.
// IPv6-only / private results fail closed. No URLSession credential handling.
private final class PublicGET: @unchecked Sendable {
    private let queue = DispatchQueue(label:"prism.subscription")
    private var connection: NWConnection?
    private var callback: CheckedContinuation<Transport.Reply,Error>?
    private var buffer = Data()
    private var stopped = false

    func read(_ url: URL,limit: Int,range: String?) async throws -> Transport.Reply {
        guard let host = url.host, let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { throw PrismError.denied }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                queue.async { [self] in
                    guard !stopped else { completion.resume(throwing:CancellationError()); return }
                    callback = completion
                    queue.asyncAfter(deadline:.now()+8) { [self] in finish(.failure(URLError(.timedOut))) }
                    DispatchQueue.global(qos:.utility).async { [self] in
                        var list: UnsafeMutablePointer<addrinfo>?
                        var hints = addrinfo()
                        hints.ai_family = AF_INET
                        hints.ai_socktype = SOCK_STREAM
                        var ip: String?
                        if getaddrinfo(host,nil,&hints,&list) == 0, let list {
                            defer { freeaddrinfo(list) }
                            let a = list.pointee.ai_addr.withMemoryRebound(to:sockaddr_in.self,capacity:1) { $0.pointee.sin_addr }
                            var address = a
                            var name = [CChar](repeating:0,count:Int(INET_ADDRSTRLEN))
                            if inet_ntop(AF_INET,&address,&name,socklen_t(name.count)) != nil { ip = String(cString:name) }
                        }
                        let resolved = ip
                        queue.async { [self] in
                            guard !stopped else { return }
                            guard let resolved, SubscriptionHTTP.publicIPv4(resolved), let ipv4 = IPv4Address(resolved),
                                  let port = NWEndpoint.Port(rawValue:UInt16(url.port ?? (url.scheme == "https" ? 443:80))) else {
                                finish(.failure(PrismError.denied)); return
                            }
                            let tls = NWProtocolTLS.Options()
                            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions,host)
                            let params = NWParameters(tls:url.scheme == "https" ? tls:nil,tcp:NWProtocolTCP.Options())
                            let stream = NWConnection(host:.ipv4(ipv4),port:port,using:params)
                            connection = stream
                            let target = (parts.percentEncodedPath.isEmpty ? "/":parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?"+$0 } ?? "")
                            let authority = host + (url.port.map { ":\($0)" } ?? "")
                            let headers = "GET \(target) HTTP/1.1\r\nHost: \(authority)\r\nUser-Agent: \(SubscriptionHTTP.agent)\r\nAccept-Encoding: identity\r\nConnection: close\r\n"
                            let message = headers + (range.map { "Range: \($0)\r\n" } ?? "") + "\r\n"
                            stream.stateUpdateHandler = { [weak self] state in
                                if case .failed(let error) = state { self?.finish(.failure(error)) }
                            }
                            stream.start(queue:queue)
                            stream.send(content:Data(message.utf8),completion:.contentProcessed { [weak self] error in
                                if let error { self?.finish(.failure(error)) }
                                else { self?.receive(url,limit) }
                            })
                        }
                    }
                }
            }
        } onCancel: { self.queue.async { self.finish(.failure(CancellationError())) } }
    }

    private func receive(_ url: URL,_ limit: Int) {
        connection?.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] data,_,done,error in
            guard let self, !self.stopped else { return }
            if let data { self.buffer.append(data) }
            if self.buffer.count > limit+65536 { self.finish(.failure(PrismError.malformed)) }
            else if let error { self.finish(.failure(error)) }
            else if done { self.finish(Result { try SubscriptionWire.decode(self.buffer,url:url,limit:limit) }) }
            else { self.receive(url,limit) }
        }
    }

    private func finish(_ result: Result<Transport.Reply,Error>) {
        stopped = true
        connection?.cancel()
        connection = nil
        callback?.resume(with:result)
        callback = nil
        buffer = Data()
    }
}
#endif
