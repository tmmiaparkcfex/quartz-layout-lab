import Foundation
import Network
import AVFoundation
import UniformTypeIdentifiers

/// A per-playback, loopback-only capability map. There is no arbitrary URL or header parameter.
actor HLSRelay {
    private struct Resource {
        let url: URL
        let kind: HLSManifest.Kind
        let depth: Int
    }
    private let queue = DispatchQueue(label:"layout.media.local")
    private let upstream = SubscriptionHTTP(pool:Transport.Pool())
    private var direct = false
    private var listener: NWListener?
    private var routes = [String:Resource]()
    private var names = [String:String]()
    private var port: NWEndpoint.Port?
    private var inFlight = 0
    private var closed = false
    private var encrypted = false
    private(set) var live: Bool?

    func open(_ source: URL,direct: Bool = false) async throws -> URL {
        guard SubscriptionHTTP.allowed(source) else { throw PrismError.denied }
        self.direct = direct && HLSPlaybackPolicy.direct(source,live:true)
        if self.direct { return try register(source,.playlist,0) }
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
        upstream.pool?.close()
        listener?.cancel()
        listener = nil
        routes.removeAll()
        names.removeAll()
    }
    private func register(_ target: URL,_ kind: HLSManifest.Kind,_ depth: Int) throws -> URL {
        guard !closed, depth <= 6, routes.count < 20000 else { throw PrismError.denied }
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
        components.path = path
        if direct {
            components.scheme = "prism-hls"; components.host = "asset"
        } else {
            guard let port else { throw PrismError.denied }
            components.scheme = "http"; components.host = IPv4Address.loopback.debugDescription
            components.port = Int(port.rawValue)
        }
        guard let url = components.url else { throw PrismError.malformed }
        return url
    }
    private func accept(_ client: NWConnection) {
        guard !closed, inFlight < HLSPlaybackPolicy.concurrency, case .hostPort(.ipv4(let address),_) = client.endpoint,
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
    private func fetch(_ resource: Resource,range: Range<Int64>?) async throws -> (Transport.Reply,Data,String) {
        let playlist = resource.kind == .playlist
        let maxBytes = playlist ? BuiltInTVBoxImporter.cap : (resource.kind == .key ? 16:16*1024*1024)
        let result = try await upstream.get(resource.url,limit:maxBytes,range:range,timeout:HLSPlaybackPolicy.timeout)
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
                data = try HLSPlaybackPolicy.segment(data)
            }
            switch ext {
            case "mp4","m4s": mime = "video/mp4"
            case "aac": mime = "audio/aac"
            case "vtt": mime = "text/vtt"
            default: mime = "video/mp2t"
            }
        }
        guard !closed else { throw PrismError.denied }
        return (result,data,mime)
    }

    func load(_ url: URL) async throws -> (Data,String) {
        guard !closed, direct, inFlight < HLSPlaybackPolicy.concurrency,
              url.scheme == "prism-hls", url.host == "asset",
              let resource = routes[url.path], resource.url.scheme == "https" else { throw PrismError.denied }
        inFlight += 1
        defer { inFlight -= 1 }
        let (_,data,mime) = try await fetch(resource,range:nil)
        return (data,mime)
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
            let maxBytes = resource.kind == .key ? 16:16*1024*1024
            var range: Range<Int64>?
            if !playlist, let field = raw.components(separatedBy:"\r\n").first(where:{ $0.lowercased().hasPrefix("range:") }) {
                let values = field.components(separatedBy:"=").last?.components(separatedBy:"-") ?? []
                if values.count == 2, let low = Int64(values[0]), let high = Int64(values[1]),
                   low >= 0, high >= low, high < Int64.max, high-low < Int64(maxBytes) {
                    range = low..<(high+1)
                }
            }
            let (result,data,mime) = try await fetch(resource,range:range)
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


/// Native asset-loader path: HTTPS goes straight to the player's data
/// request, without a local listener. Never redirect AVFoundation to an
/// unchecked URL, even when the original playlist was HTTPS.
final class HLSAssetLoader: NSObject, AVAssetResourceLoaderDelegate {
    let queue = DispatchQueue(label:"layout.media.asset")
    private let service: HLSRelay
    private var tasks = [ObjectIdentifier:Task<Void,Never>]()
    init(service: HLSRelay) { self.service = service }

    func resourceLoader(_ loader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = request.request.url, url.scheme == "prism-hls" else { return false }
        let key = ObjectIdentifier(request)
        tasks[key] = Task { [self] in
            defer { queue.async { [weak self] in self?.tasks.removeValue(forKey:key) } }
            do {
                let (bytes,mime) = try await service.load(url)
                try Task.checkCancellation()
                if let info = request.contentInformationRequest {
                    info.contentType = UTType(mimeType:mime)?.identifier
                    info.contentLength = Int64(bytes.count)
                    info.isByteRangeAccessSupported = true
                }
                if let target = request.dataRequest {
                    let offset = max(target.currentOffset,target.requestedOffset)
                    guard offset >= 0, offset <= bytes.count, target.requestedLength >= 0 else { throw PrismError.denied }
                    let remaining = bytes.count-Int(offset)
                    let count = target.requestsAllDataToEndOfResource ? remaining : min(remaining,target.requestedLength)
                    target.respond(with:bytes.subdata(in:Int(offset)..<(Int(offset)+count)))
                }
                request.finishLoading()
            } catch {
                if !Task.isCancelled { request.finishLoading(with:URLError(.cannotDecodeContentData)) }
            }
        }
        return true
    }
    func resourceLoader(_ loader: AVAssetResourceLoader,didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey:ObjectIdentifier(request))?.cancel()
    }
}
