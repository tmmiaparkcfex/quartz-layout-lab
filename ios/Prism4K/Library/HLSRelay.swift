import Foundation
import Network

/// A per-playback, loopback-only capability map. There is no arbitrary URL or header parameter.
actor HLSRelay {
    private struct Resource {
        let url: URL
        let kind: HLSManifest.Kind
        let depth: Int
    }
    private let queue = DispatchQueue(label:"layout.media.local")
    private var listener: NWListener?
    private var routes = [String:Resource]()
    private var names = [String:String]()
    private var port: NWEndpoint.Port?
    private var inFlight = 0
    private var closed = false
    private var encrypted = false
    private(set) var live: Bool?

    func open(_ source: URL) async throws -> URL {
        guard SubscriptionHTTP.allowed(source) else { throw PrismError.denied }
        let config = NWParameters.tcp
        config.requiredLocalEndpoint = .hostPort(host:.ipv4(.loopback),port:.any)
        let server = try NWListener(using:config)
        server.newConnectionHandler = { [weak self] client in
            guard let self else { client.cancel(); return }
            Task { await self.accept(client) }
        }
        listener = server
        server.start(queue:queue)
        for _ in 0..<100 {
            try Task.checkCancellation()
            if let ready = server.port { port = ready; break }
            try await Task.sleep(for:.milliseconds(25))
        }
        guard port != nil else { throw PrismError.unsupported }
        return try register(source,.playlist,0)
    }
    func close() {
        closed = true
        listener?.cancel()
        listener = nil
        routes.removeAll()
        names.removeAll()
    }
    private func register(_ target: URL,_ kind: HLSManifest.Kind,_ depth: Int) throws -> URL {
        guard !closed, let port, depth <= 6, routes.count < 20000 else { throw PrismError.denied }
        let ext: String
        switch kind {
        case .playlist: ext = "m3u8"
        case .map: ext = "mp4"
        case .key: ext = "key"; encrypted = true
        case .segment: ext = ["m4s","mp4","aac","vtt"].contains(target.pathExtension) ? target.pathExtension : "ts"
        }
        let key = "\(kind.rawValue):\(target.absoluteString)"
        let path = names[key] ?? "/\(UUID().uuidString).\(ext)"
        routes[path] = Resource(url:target,kind:kind,depth:depth)
        names[key] = path
        var components = URLComponents()
        components.scheme = "http"; components.host = IPv4Address.loopback.debugDescription
        components.port = Int(port.rawValue); components.path = path
        guard let url = components.url else { throw PrismError.malformed }
        return url
    }
    private func accept(_ client: NWConnection) {
        guard !closed, inFlight < 8, case .hostPort(.ipv4(let address),_) = client.endpoint,
              address == .loopback else { client.cancel(); return }
        inFlight += 1
        client.start(queue:queue)
        queue.asyncAfter(deadline:.now()+25) { client.cancel() }
        readHeader(client,Data())
    }
    private func readHeader(_ client: NWConnection,_ prefix: Data) {
        client.receive(minimumIncompleteLength:1,maximumLength:8192-prefix.count) { [weak self] data,_,done,error in
            guard let self else { client.cancel(); return }
            let bytes = prefix + (data ?? Data())
            Task {
                if bytes.contains(Data("\r\n\r\n".utf8)) { await self.respond(client,bytes) }
                else if error == nil && !done && !bytes.isEmpty && bytes.count < 8192 { await self.readHeader(client,bytes) }
                else { await self.respond(client,nil) }
            }
        }
    }
    private func respond(_ client: NWConnection,_ request: Data?) async {
        defer { inFlight -= 1 }
        var output = Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        do {
            guard !closed, let request, let raw = String(data:request,encoding:.utf8), raw.contains("\r\n\r\n"),
                  let line = raw.components(separatedBy:"\r\n").first else { throw PrismError.denied }
            let parts = line.split(separator:" ")
            guard parts.count == 3, parts[0] == "GET" || parts[0] == "HEAD", let resource = routes[String(parts[1])]
            else { throw PrismError.denied }
            let playlist = resource.kind == .playlist
            let maxBytes = playlist ? BuiltInTVBoxImporter.cap : (resource.kind == .key ? 16:16*1024*1024)
            var range: Range<Int64>?
            if !playlist, let field = raw.components(separatedBy:"\r\n").first(where:{ $0.lowercased().hasPrefix("range:") }) {
                let values = field.components(separatedBy:"=").last?.components(separatedBy:"-") ?? []
                if values.count == 2, let low = Int64(values[0]), let high = Int64(values[1]),
                   low >= 0, high >= low, high < Int64.max, high-low < Int64(maxBytes) {
                    range = low..<(high+1)
                }
            }
            let result = try await SubscriptionHTTP().get(resource.url,limit:maxBytes,range:range)
            var data = result.data
            var mime = "application/octet-stream"
            switch resource.kind {
            case .playlist:
                data = try HLSManifest.rewrite(data,base:result.response.url ?? resource.url) { target,kind in
                    try register(target,kind,resource.depth+1).absoluteString
                }
                if data.contains(Data("#EXT-X-TARGETDURATION:".utf8)) {
                    live = !data.contains(Data("#EXT-X-ENDLIST".utf8))
                }
                mime = "application/vnd.apple.mpegurl"
            case .key: guard data.count == 16 else { throw PrismError.denied }
            case .segment,.map:
                guard !data.isEmpty, !data.contains(Data("#EXTM3U".utf8)) else { throw PrismError.denied }
                let ext = resource.url.pathExtension.lowercased()
                if !encrypted && range == nil {
                    let marker = String(decoding:data.dropFirst(4).prefix(4),as:UTF8.self)
                    guard data.first == 0x47 || data.first == 0xff || data.starts(with:"ID3".utf8) ||
                          data.starts(with:"WEBVTT".utf8) || ["ftyp","moof","styp","sidx","emsg"].contains(marker)
                    else { throw PrismError.denied }
                }
                switch ext {
                case "mp4","m4s": mime = "video/mp4"
                case "aac": mime = "audio/aac"
                case "vtt": mime = "text/vtt"
                default: mime = "video/mp2t"
                }
            }
            var status = "200 OK", extra = ""
            if let range, result.code == 206 {
                let expected = "bytes \(range.lowerBound)-\(range.upperBound-1)/"
                guard let value = result.response.value(forHTTPHeaderField:"Content-Range"),
                      value.hasPrefix(expected), let size = Int64(value.dropFirst(expected.count)), size >= range.upperBound,
                      range.count == data.count else { throw PrismError.malformed }
                status = "206 Partial Content"; extra = "Content-Range: \(expected)\(size)\r\n"
            }
            guard !closed else { throw PrismError.denied }
            output = Data("HTTP/1.1 \(status)\r\n\(extra)Content-Type: \(mime)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
            if parts[0] == "GET" { output.append(data) }
        } catch { /* Never report network values. */ }
        client.send(content:output,completion:.contentProcessed { _ in client.cancel() })
    }
}
