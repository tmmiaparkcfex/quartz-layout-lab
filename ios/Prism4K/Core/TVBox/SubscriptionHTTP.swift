import Foundation
#if canImport(zlib)
import zlib
#endif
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
enum SubscriptionNetworkIssue: Error, Equatable {
    case resolution, redirect, response, timeout, status(Int)
    var message: String {
        switch self {
        case .resolution: "未解析到允许访问的公网地址，请检查 DNS、代理或网络后重试"
        case .redirect: "来源跳转至受限地址或不安全协议，请核对订阅或联系提供方"
        case .timeout: "订阅请求超时，请稍后重试"
        case .status(let code): "站点返回 HTTP \(code)，请核对地址及访问权限"
        case .response: "来源未返回可用内容，请检查服务状态、访问权限和网络"
        }
    }
}
struct SubscriptionHTTP {
    var transport = Transport()
    var pool: Transport.Pool?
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

    // Only global unicast. Reject mapped/compatible IPv4, documentation,
    // transition mechanisms, local addresses and zone identifiers.
    static func publicIPv6(_ input: String) -> Bool {
        let ip = input.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:"[]"))
        let halves = ip.components(separatedBy:"::")
        guard halves.count <= 2, !ip.contains(":::") else { return false }
        let groups = ip.split(separator:":")
        guard groups.count <= 8, halves.count == 2 ? groups.count < 8 : groups.count == 8,
              groups.allSatisfy({ $0.count <= 4 && $0.allSatisfy(\.isHexDigit) }),
              let first = groups.first.flatMap({ UInt16($0,radix:16) }),
              !ip.hasPrefix(":"), (0x2000...0x3fff).contains(first), first != 0x2002,
              !(0x3fff == first) else { return false }
        if first == 0x2001 {
            guard groups.count > 1, !halves[0].hasSuffix("2001"),
                  let second = UInt16(groups[1],radix:16), second >= 0x200, second != 0xdb8 else { return false }
        }
        return true
    }
    static func validateResolution(_ ip: String) throws {
        guard publicIPv4(ip) || publicIPv6(ip) else { throw SubscriptionNetworkIssue.resolution }
    }
    static func encoded(_ raw: String) -> String? {
        guard !raw.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
              raw.range(of:#"%(?![0-9a-fA-F]{2})"#,options:.regularExpression) == nil else { return nil }
        let safe = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
        return raw.addingPercentEncoding(withAllowedCharacters:safe)
    }
    static func allowed(_ url: URL) -> Bool {
        // The wire client selects TLS and its port by exact scheme.
        guard url.scheme == "https" || url.scheme == "http",
              Endpoint.valid(url), let host = url.host?.lowercased(), !Endpoint.isLocal(url),
              url.absoluteString.utf8.count <= 4096, host.utf8.count <= 253,
              !url.absoluteString.contains("\\"), !url.absoluteString.lowercased().contains("%5c") else { return false }
        if host.contains(":") { return publicIPv6(host) }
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
              let encoded = encoded(raw), let resolved = URL(string:encoded,relativeTo:base)?.absoluteURL,
              var parts = URLComponents(url:resolved,resolvingAgainstBaseURL:false) else { return nil }
        parts.scheme = resolved.scheme?.lowercased()
        let scriptLike = ["js","mjs"].contains(resolved.pathExtension.lowercased())
        let blocked = ["jar","dex","class","py","lua","exe","dylib","apk","so"] + (allowScript ? []:["js","mjs"])
        guard let url = parts.url, allowed(url), !blocked.contains(url.pathExtension.lowercased()),
              !scriptLike || allowScript else { return nil }
        return url
    }

    private static func anonymousCatalog(_ url: URL) -> Bool {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return false }
        if parts.query == nil { return true }
        return (parts.queryItems ?? []).allSatisfy { field in
            switch field.name {
            case "ac": return field.value == "detail"
            case "pg": return field.value.flatMap(Int.init).map { (1...1000).contains($0) } ?? false
            default: return false
            }
        }
    }

    func get(_ url: URL, limit: Int = BuiltInTVBoxImporter.cap, range: Range<Int64>? = nil, timeout: TimeInterval = 15, observe: ((Int,Bool) -> Void)? = nil) async throws -> Transport.Reply {
        var current = url
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        for hop in 0...5 {
            try Task.checkCancellation()
            guard Self.allowed(current) else { throw PrismError.denied }
            if transport.protocols == nil { try await AddressLookup.preflight(current) }
            let remaining = deadline-ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw SubscriptionNetworkIssue.timeout }
            var req = URLRequest(url:current,timeoutInterval:hop == 0 ? timeout:remaining)
            req.setValue(Self.agent,forHTTPHeaderField:"User-Agent")
            req.setValue(range == nil ? "gzip, deflate":"identity",forHTTPHeaderField:"Accept-Encoding")
            if let range { req.setValue("bytes=\(range.lowerBound)-\(range.upperBound-1)",forHTTPHeaderField:"Range") }
            // Preserve original authority for system proxies, SNI and TLS trust.
            // Each redirect starts with a clean request and a new preflight.
            let response: Transport.Reply
            do {
                if let pool { response = try await pool.send(req,limit:limit) }
                else { response = try await transport.send(req,limit:limit) }
            } catch URLError.timedOut { throw SubscriptionNetworkIssue.timeout }
            catch {
                #if canImport(Network)
                if current.scheme == "http", let failure = error as? URLError,
                   failure.code == .appTransportSecurityRequiresSecureConnection {
                    do {
                        response = try await PublicGET().read(current,limit:limit,range:req.value(forHTTPHeaderField:"Range"),timeout:remaining)
                    } catch URLError.timedOut { throw SubscriptionNetworkIssue.timeout }
                } else { throw error }
                #else
                throw error
                #endif
            }
            if response.code == 200 || (range != nil && response.code == 206) { return response }
            guard [301,302,303,307,308].contains(response.code) else {
                observe?(response.code,false)
                throw SubscriptionNetworkIssue.status(response.code)
            }
            guard hop < 5,
                  let location = response.response.value(forHTTPHeaderField:"Location"),
                  let next = Self.resolve(location,from:current),
                  next.scheme == "https" || current.scheme == "http" ||
                    (Self.anonymousCatalog(current) && Self.anonymousCatalog(next) && pool == nil && range == nil)
            else { throw SubscriptionNetworkIssue.redirect }
            observe?(response.code,!Endpoint.sameOrigin(current,next))
            current = next
        }
        throw PrismError.denied
    }
}

// One response per connection, bounded identity/gzip. Reject conflicting framing,
// truncated messages and over-limit data including chunk framing overhead.
enum SubscriptionWire {
    private static func inflateBody(_ bytes: Data, limit: Int,bits: Int32) throws -> Data {
        #if canImport(zlib)
        guard !bytes.isEmpty, limit > 0, limit <= 32*1024*1024 else { throw PrismError.malformed }
        var stream = z_stream()
        guard inflateInit2_(&stream,bits,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw PrismError.malformed }
        defer { inflateEnd(&stream) }
        var out = Data(count:limit)
        let status = bytes.withUnsafeBytes { src -> Int32 in
            stream.next_in = UnsafeMutablePointer(mutating:src.bindMemory(to:UInt8.self).baseAddress)
            stream.avail_in = uInt(src.count)
            return out.withUnsafeMutableBytes { dest -> Int32 in
                stream.next_out = dest.bindMemory(to:UInt8.self).baseAddress
                stream.avail_out = uInt(dest.count)
                return inflate(&stream,Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.avail_in == 0 else { throw PrismError.malformed }
        return Data(out.prefix(Int(stream.total_out)))
        #else
        throw PrismError.unsupported
        #endif
    }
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
        let coding = (fields["content-encoding"] ?? "identity").lowercased()
        guard ["identity","gzip","deflate"].contains(coding),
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
        if coding == "gzip" { bytes = try inflateBody(bytes,limit:limit,bits:31) }
        if coding == "deflate" {
            do { bytes = try inflateBody(bytes,limit:limit,bits:15) }
            catch { bytes = try inflateBody(bytes,limit:limit,bits:-15) }
        }
        return .init(data:bytes,response:response)
    }
}

#if canImport(Network)
// Narrow HTTP fallback for explicitly selected services and public media
// if URLSession rejects the request under ATS. Never change the URL scheme.
// The same public IPv4 / IPv6 policy applies at every fallback hop.
final class PublicGET: @unchecked Sendable {
    private let queue = DispatchQueue(label:"prism.subscription")
    private var connection: NWConnection?
    private var callback: CheckedContinuation<Transport.Reply,Error>?
    private var buffer = Data()
    private var stopped = false

    func read(_ url: URL,limit: Int,range: String?,privateRequest: URLRequest? = nil,timeout: TimeInterval = 15) async throws -> Transport.Reply {
        if privateRequest == nil { try await AddressLookup.preflight(url) }
        guard let authorityHost = url.host, let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { throw PrismError.denied }
        let host = authorityHost.trimmingCharacters(in:CharacterSet(charactersIn:"[]"))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                queue.async { [self] in
                    guard !stopped else { completion.resume(throwing:CancellationError()); return }
                    callback = completion
                    queue.asyncAfter(deadline:.now()+timeout) { [self] in finish(.failure(URLError(.timedOut))) }
                    DispatchQueue.global(qos:.utility).async { [self] in
                        let resolved = NWEndpoint.Host(host)
                        queue.async { [self] in
                        guard !stopped else { return }
                        guard let port = NWEndpoint.Port(rawValue:UInt16(url.port ?? (url.scheme == "https" ? 443:80))) else {
                            finish(.failure(SubscriptionNetworkIssue.resolution)); return
                        }
                        let tls = NWProtocolTLS.Options()
                            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions,host)
                            let params = NWParameters(tls:url.scheme == "https" ? tls:nil,tcp:NWProtocolTCP.Options())
                            let stream = NWConnection(host:resolved,port:port,using:params)
                            connection = stream
                            let target = (parts.percentEncodedPath.isEmpty ? "/":parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?"+$0 } ?? "")
                            let authority = authorityHost + (url.port.map { ":\($0)" } ?? "")
                            let method = privateRequest?.httpMethod ?? "GET"
                        guard ["GET","POST","PROPFIND"].contains(method) else { finish(.failure(PrismError.denied)); return }
                        var headers = "\(method) \(target) HTTP/1.1\r\nHost: \(authority)\r\nUser-Agent: \(SubscriptionHTTP.agent)\r\nAccept-Encoding: \(privateRequest == nil && range == nil ? "gzip, deflate":"identity")\r\nConnection: close\r\n"
                        for (k,v) in privateRequest?.allHTTPHeaderFields ?? [:] {
                            if k.lowercased() == "accept-encoding" && v == "identity" { continue }
                            guard !["host","content-length","transfer-encoding","connection","accept-encoding"].contains(k.lowercased()),
                                  !k.contains(":"), !(k+v).unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {
                                finish(.failure(PrismError.denied)); return
                            }
                            headers += "\(k): \(v)\r\n"
                        }
                        if let range { headers += "Range: \(range)\r\n" }
                        let body = privateRequest?.httpBody ?? Data()
                        if !body.isEmpty { headers += "Content-Length: \(body.count)\r\n" }
                        let message = Data((headers+"\r\n").utf8) + body
                        stream.stateUpdateHandler = { [weak self] state in
                                if case .failed(let error) = state { self?.finish(.failure(error)) }
                            }
                            stream.start(queue:queue)
                            stream.send(content:message,completion:.contentProcessed { [weak self] error in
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
