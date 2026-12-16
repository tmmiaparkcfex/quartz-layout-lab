import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An opaque per-POST lease, never a torrent hash. Multiple stop/error paths can
/// converge here; DELETE runs outside the already-cancelled playback task.
actor MagnetSession {
    nonisolated let ticket: DirectStreamTicket
    private let transport: Transport
    private var releaseURL: URL?
    init(ticket: DirectStreamTicket, release: URL?, transport: Transport) {
        self.ticket = ticket
        releaseURL = release
        self.transport = transport
    }
    func close() async {
        guard let url = releaseURL else { return }
        releaseURL = nil
        await Task.detached { [transport] in
            var request = URLRequest(url:url,timeoutInterval:5)
            request.httpMethod = "DELETE"
            _ = try? await transport.data(request)
        }.value
    }
}

struct MagnetBridge {
    let api: PrismAPI
    var torrServer: String = ""
    var transport = Transport()

    static func localRoot(_ text: String) throws -> URL {
        guard let root = URL(string:text), Endpoint.isLocal(root), root.query == nil,
              ["","/"].contains(root.path) else { throw PrismError.configuration }
        return root
    }

    func health() async throws -> String {
        if !torrServer.isEmpty {
            let root = try Self.localRoot(torrServer)
            let data = try await transport.data(URLRequest(url:root.appendingPathComponent("echo")),limit:2048)
            guard String(decoding:data,as:UTF8.self).lowercased().contains("matri") else { throw PrismError.engineUnavailable }
            return "局域网 TorrServer · 可达"
        }
        struct Health: Decodable { let ready: Bool; let engine: String; let hint: String? }
        let data = try await transport.data(api.request("magnet/health"))
        let result = try JSONDecoder().decode(Health.self,from:data)
        guard result.ready else { throw PrismError.engineUnavailable }
        if result.hint?.contains("模拟") == true || result.hint?.lowercased().contains("mock") == true {
            return "中控测试引擎 · 非真实磁力"
        }
        switch result.engine.lowercased() {
        case "torrserver": return "中控 TorrServer · 就绪"
        case "libtorrent": return "中控 libtorrent · 就绪"
        case "mock": return "中控测试引擎 · 非真实磁力"
        default: throw PrismError.engineUnavailable
        }
    }

    static func hash(_ uri: String) throws -> String {
        guard uri.utf8.count <= 4096, uri.lowercased().hasPrefix("magnet:?"),
              let fields = URLComponents(string:uri)?.queryItems else { throw PrismError.malformed }
        let xs = fields.filter { $0.name.lowercased() == "xt" }
        guard xs.count == 1, let xt = xs.first?.value?.lowercased(), xt.hasPrefix("urn:btih:") else { throw PrismError.malformed }
        let hash = String(xt.dropFirst(9))
        guard (hash.count == 40 && hash.allSatisfy({ $0.isASCII && $0.isHexDigit })) ||
              (hash.count == 32 && hash.allSatisfy({ "abcdefghijklmnopqrstuvwxyz234567".contains($0) }))
        else { throw PrismError.malformed }
        return hash
    }

    func open(_ candidate: Candidate) async throws -> MagnetSession {
        try Task.checkCancellation()
        guard candidate.provider == .magnet, let uri = candidate.magnet_uri else { throw PrismError.malformed }
        let hash = try Self.hash(uri)
        let hint = String((candidate.file_hint ?? "").prefix(1024))
        if !torrServer.isEmpty {
            // Only the configured LAN endpoint. Never silently send this URI to a
            // second service after a failed direct connection.
            return try await direct(hash:hash,hint:hint)
        }
        let body = try JSONSerialization.data(withJSONObject:[
            "magnet_uri":uri, "file_hint":hint, "preferred_index":NSNull()
        ])
        let req = try api.request("magnet/sessions",body:body)
        // If cancellation races with POST, finish receiving the allocated ID so
        // we can release it. The transport has a finite resource timeout.
        let reply = try await Task.detached { [transport] in try await transport.send(req) }.value
        if reply.code == 503 { throw PrismError.engineUnavailable }
        guard (200..<300).contains(reply.code),
              let json = try JSONSerialization.jsonObject(with:reply.data) as? [String:Any],
              let id = json["session_id"] as? String, id.hasPrefix("mag_"), Endpoint.safeID(id),
              let delete = try api.request("magnet/sessions/"+id).url else { throw PrismError.malformed }
        let stream = delete.appendingPathComponent("stream")
        let session = MagnetSession(ticket:DirectStreamTicket(url:stream,trustedBridge:req.url),
                                    release:delete,transport:transport)
        do {
            try Task.checkCancellation()
            struct Response: Decodable { let stream_url: String; let ready: Bool; let file_size_bytes: Int64 }
            let response = try JSONDecoder().decode(Response.self,from:reply.data)
            guard response.ready, response.file_size_bytes > 0,
                  ["/api/v1/magnet/sessions/"+id+"/stream",stream.path,stream.absoluteString].contains(response.stream_url)
            else { throw PrismError.malformed }
            return session
        } catch {
            await session.close()
            throw error
        }
    }

    // Native TorrServer has no per-client DELETE. GET stat/play without "save"
    // creates only a transient reader. Never drop/rem a shared torrent by hash.
    private func direct(hash: String, hint: String) async throws -> MagnetSession {
        struct File: Decodable { let id: Int; let path: String; let length: Int64 }
        struct Stat: Decodable { let file_stats: [File] }
        let root = try Self.localRoot(torrServer)
        let endpoint = root.appendingPathComponent("stream/video")
        let link = URLQueryItem(name:"link",value:"magnet:?xt=urn:btih:"+hash)
        var stat = endpoint
        stat.append(queryItems:[link,.init(name:"stat",value:"1")])
        let bytes = try await transport.data(URLRequest(url:stat))
        let files = try JSONDecoder().decode(Stat.self,from:bytes).file_stats
        let videos = files.filter { $0.id > 0 && $0.length > 0 && VideoChoice.supports($0.path) }
        guard let chosen = VideoChoice.best(videos,hint:hint,name:\.path,size:\.length) else { throw PrismError.empty }
        try Task.checkCancellation()
        var url = endpoint
        url.append(queryItems:[link,.init(name:"index",value:String(chosen.id)),.init(name:"play",value:"1")])
        return MagnetSession(ticket:DirectStreamTicket(url:url,trustedBridge:root),release:nil,transport:transport)
    }
}
