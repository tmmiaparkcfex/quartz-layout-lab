import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Libmpv)
import Libmpv
#endif

struct DirectStreamTicket {
    let url: URL
    var headers: [String:String] = [:]
    var ownedFile: CloudFileHandle?
    var allowLocalHTTP = false
    var privateOrigin: URL?
    var fallbackURL: URL?
}

enum RangedHTTP {
    /// A redirect can select a CDN, never a new authentication authority.
    static func publicDestination(_ url: URL, from source: URL, fields: [String:String]) -> Bool {
        guard SubscriptionHTTP.allowed(url), source.scheme == "http" || url.scheme == "https",
              let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return false }
        let restricted = Set(["api_key","apikey","x-emby-token","x-plex-token","access_token","authorization","password"])
        guard !(parts.queryItems ?? []).contains(where:{ restricted.contains($0.name.lowercased()) }) else { return false }
        var decoded = url.absoluteString
        for _ in 0..<3 {
            for (key,value) in fields where !value.isEmpty &&
                ["x-emby-token","x-plex-token","authorization","cookie"].contains(key.lowercased()) {
                if decoded.contains(value) { return false }
                if key.lowercased() == "authorization", let secret = value.split(separator:" ").last, decoded.contains(secret) { return false }
            }
            guard let next = decoded.removingPercentEncoding, next != decoded else { break }
            decoded = next
        }
        return true
    }
    static func publicHeaders(_ fields: [String:String]) -> [String:String] {
        fields.filter { key, value in
            if key.lowercased() == "user-agent" { return true }
            guard key.lowercased() == "referer", let ref = URL(string:value),
                  Endpoint.valid(ref), ref.scheme == "https", ref.query == nil,
                  ["","/"].contains(ref.path), ref.port == nil || ref.port == 443,
                  let host = ref.host?.lowercased() else { return false }
            return ["pan.quark.cn","yun.139.com","caiyun.139.com","cloud.189.cn","115.com",
                    "www.alipan.com","pan.baidu.com","drive.uc.cn","pan.xunlei.com","mypikpak.com"].contains(host)
        }
    }
    static func read(_ ticket: DirectStreamTicket, _ range: Range<Int64>,
                     transport: Transport = Transport(),observe: ((Int) -> Void)? = nil) async throws -> (Data,Int64) {
        guard range.lowerBound >= 0, range.upperBound > range.lowerBound,
              range.upperBound-range.lowerBound <= BlockFile.length else { throw PrismError.malformed }
        var url = ticket.url, headers = ticket.headers
        var external = ticket.privateOrigin.map { !$0.sameServer(url) } ?? false
        var seen = Set<String>()
        let interval = "\(range.lowerBound)-\(range.upperBound-1)"
        for hop in 0...5 {
            try Task.checkCancellation()
            guard Endpoint.valid(url), seen.insert(url.standardized.absoluteString).inserted else { throw PrismError.denied }
            if external, let root = ticket.privateOrigin {
                guard publicDestination(url,from:root,fields:ticket.headers) else { throw PrismError.denied }
                headers = [:]
                if transport.protocols == nil { try await AddressLookup.preflight(url) }
            }
            let allowedScheme = url.scheme?.lowercased() == "https" ||
                (url.scheme == "http" && ((ticket.allowLocalHTTP && Endpoint.isLocal(url)) || ticket.privateOrigin?.sameServer(url) == true || (external && ticket.privateOrigin?.scheme == "http")))
            guard allowedScheme else { throw PrismError.denied }
            var request = URLRequest(url:url)
            for (key,value) in headers {
                guard !key.contains("\r"), !key.contains("\n"), !value.contains("\r"), !value.contains("\n"),
                      !["host","content-length","transfer-encoding","connection"].contains(key.lowercased())
                else { throw PrismError.denied }
                request.setValue(value,forHTTPHeaderField:key)
            }
            request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            request.setValue("bytes="+interval,forHTTPHeaderField:"Range")
            let result: Transport.Reply
            if !external && ticket.privateOrigin?.sameServer(url) == true {
                result = try await transport.media(request,limit:range.count + 65536)
            } else if external && url.scheme == "http" {
                result = try await transport.media(request,limit:range.count + 65536)
            } else { result = try await transport.send(request,limit:range.count,range:true) }
            try Task.checkCancellation()
            observe?(result.code)
            let redirects = ticket.privateOrigin == nil ? [302,307,308] : [301,302,303,307,308]
            if redirects.contains(result.code) {
                guard hop < 5, let location = result.response.value(forHTTPHeaderField:"Location"),
                      !location.isEmpty, !location.contains("\\"),
                      let next = URL(string:location,relativeTo:url)?.absoluteURL,
                      Endpoint.valid(next),
                      next.scheme?.lowercased() == "https" ||
                        (url.scheme == "http" && next.scheme == "http" && ((ticket.allowLocalHTTP && Endpoint.isLocal(next)) || ticket.privateOrigin != nil)) else { throw PrismError.denied }
                if !Endpoint.sameOrigin(url,next) {
                    if let root = ticket.privateOrigin {
                        guard !root.sameServer(next), publicDestination(next,from:url,fields:ticket.headers) else { throw PrismError.denied }
                        external = true
                    } else { guard !Endpoint.isLocal(next) else { throw PrismError.denied } }
                    // An allow-list, not a deny-list. Even a bounce to the original
                    // origin must never recover credentials or a signed Referer.
                    headers = external ? [:] : publicHeaders(headers)
                }
                url = next
                continue
            }
            if !external, [404,405,410].contains(result.code), let alternate = ticket.fallbackURL,
               let root = ticket.privateOrigin, root.sameServer(alternate), !seen.contains(alternate.standardized.absoluteString) {
                url = alternate
                continue
            }
            let prefix = "bytes " + interval + "/"
            guard result.code == 206,
                  let header = result.response.value(forHTTPHeaderField:"Content-Range"), header.hasPrefix(prefix),
                  let size = Int64(header.dropFirst(prefix.count)), size >= range.upperBound,
                  result.data.count == range.count,
                  ["identity","gzip"].contains((result.response.value(forHTTPHeaderField:"Content-Encoding") ?? "identity").lowercased())
            else { throw PrismError.malformed }
            return (result.data,size)
        }
        throw PrismError.denied
    }
}

struct MediaInput {
    var address: String
    #if canImport(AMSMB2)
    var lease: AccessLease?
    #endif
    var file: BlockFile?
    var subscription = false
    static func remote(_ block: BlockFile) -> Self { Self(address:"prism://video", file:block) }
    static func open(_ ticket: DirectStreamTicket) async throws -> Self {
        let (_,size) = try await RangedHTTP.read(ticket,0..<1)
        return .remote(BlockFile(size:size) { range in
            let (bytes,reported) = try await RangedHTTP.read(ticket,range)
            guard reported == size else { throw PrismError.malformed }
            return bytes
        })
    }
}

final class BlockFile: @unchecked Sendable {
    static let length: Int64 = 2 * 1024 * 1024
    let size: Int64
    var sequential = false
    let fetch: (Range<Int64>) async throws -> Data
    init(size: Int64, fetch: @escaping (Range<Int64>) async throws -> Data) { self.size = size; self.fetch = fetch }

    #if canImport(Libmpv)
    func register(_ mpv: OpaquePointer) -> Bool {
        mpv_stream_cb_add_ro(mpv,"prism",Unmanaged.passUnretained(self).toOpaque()) { context, _, info in
            guard let context, let info else { return -1 }
            let source = Unmanaged<BlockFile>.fromOpaque(context).takeUnretainedValue()
            info.pointee.cookie = Unmanaged.passRetained(Cursor(source)).toOpaque()
            info.pointee.read_fn = { ptr, bytes, length in
                guard let ptr, let bytes else { return -1 }
                return Cursor.value(ptr).read(bytes,length)
            }
            if !source.sequential {
            info.pointee.seek_fn = { ptr, pos in
                guard let ptr, pos >= 0 else { return -1 }
                let cursor = Cursor.value(ptr)
                guard pos <= cursor.source.size else { return -1 }
                return cursor.seek(pos) ? pos : -1
            }
            info.pointee.size_fn = { ptr in ptr.map { Cursor.value($0).source.size } ?? -1 }
            }
            info.pointee.cancel_fn = { ptr in if let ptr { Cursor.value(ptr).cancel() } }
            info.pointee.close_fn = { ptr in
                if let ptr { Unmanaged<Cursor>.fromOpaque(ptr).takeRetainedValue().cancel() }
            }
            return 0
        } >= 0
    }

    #endif

    // One current block and at most one lookahead, per libmpv cursor. Never
    // wait on a Swift executor thread: read/seek are synchronous demux callbacks.
    final class Cursor: @unchecked Sendable {
        let source: BlockFile
        private let signal = NSCondition()
        private let reader = NSLock()
        private var stopped = false
        private var generation: UInt64 = 0
        private var offset: Int64 = 0
        private var start: Int64 = 0
        private var payload = Data()
        private var incoming: (start: Int64, bytes: Data?)?
        private var pending: Task<Void,Never>?

        init(_ file: BlockFile) { source = file }
        static func value(_ p: UnsafeMutableRawPointer) -> Cursor {
            Unmanaged<Cursor>.fromOpaque(p).takeUnretainedValue()
        }
        private func reset() {
            generation &+= 1
            pending?.cancel()
            pending = nil
            incoming = nil
            signal.broadcast()
        }
        func cancel() {
            signal.lock(); defer { signal.unlock() }
            stopped = true
            reset()
            payload = Data()
        }
        func seek(_ pos: Int64) -> Bool {
            signal.lock(); defer { signal.unlock() }
            guard !stopped, pos >= 0, pos <= source.size else { return false }
            reset()
            offset = pos
            if pos < start || pos-start >= payload.count { payload = Data() }
            return true
        }
        private func schedule(_ pos: Int64, ahead: Bool) {
            guard pos < source.size, incoming == nil, pending == nil else { return }
            let range = pos..<(pos+min(BlockFile.length,source.size-pos))
            let token = generation
            incoming = (pos,nil)
            pending = Task.detached(priority:ahead ? .utility : .userInitiated) { [source,weak self] in
                guard !Task.isCancelled else { return }
                let data = try? await source.fetch(range)
                self?.complete(source.sequential || data?.count == range.count ? data : nil, token:token, ahead:ahead)
            }
        }
        private func complete(_ bytes: Data?, token: UInt64, ahead: Bool) {
            signal.lock(); defer { signal.unlock() }
            guard !stopped, generation == token else { return }
            pending = nil
            if bytes == nil && ahead && !source.sequential { incoming = nil } else { incoming?.bytes = bytes }
            signal.broadcast()
        }
        func read(_ out: UnsafeMutablePointer<CChar>, _ count: UInt64) -> Int64 {
            reader.lock(); defer { reader.unlock() }
            signal.lock(); defer { signal.unlock() }
            if stopped { return -1 }
            if offset >= source.size || count == 0 { return 0 }
            let token = generation
            while offset < start || offset-start >= payload.count {
                schedule(offset,ahead:false)
                while pending != nil && token == generation && !stopped { signal.wait() }
                guard !stopped, token == generation else { return -1 }
                guard let block = incoming else { continue } // failed lookahead: retry on demand
                incoming = nil
                guard block.start == offset, let data = block.bytes else { return -1 }
                if source.sequential && data.isEmpty { return 0 }
                start = block.start
                payload = data
            }
            schedule(start+Int64(payload.count),ahead:true)
            let index = Int(offset-start)
            let n = min(Int(clamping:count),payload.count-index)
            payload.withUnsafeBytes { src in
                if let base = src.baseAddress { UnsafeMutableRawPointer(out).copyMemory(from:base.advanced(by:index),byteCount:n) }
            }
            offset += Int64(n)
            return Int64(n)
        }
    }
}
