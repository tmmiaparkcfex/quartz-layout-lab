import Foundation

// Do not hand an untrusted playlist to a network-enabled demuxer. Resolve
// variants and segments through the same pinned client as the subscription.
// Only opaque media bytes reach the existing mpv read-only callback.
actor SubscriptionMedia {
    private let client: SubscriptionHTTP
    private var list: URL
    private var queued = [URL]()
    private var recent = [URL]()
    private var end = false
    private var variants = Set<URL>()
    private var initialization: URL?

    init(_ url: URL,client: SubscriptionHTTP = SubscriptionHTTP()) {
        list = url
        self.client = client
    }

    private func refill() async throws {
        for _ in 0..<4 {
            try Task.checkCancellation()
            let reply = try await client.get(list)
            guard let text = String(data:reply.data,encoding:.utf8),
                  text.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("#EXTM3U") else { throw PrismError.malformed }
            let base = reply.response.url ?? list
            var master = false
            var segment = false
            var items = [URL]()
            var next: URL?
            for line in text.split(whereSeparator:\.isNewline).map({ $0.trimmingCharacters(in:.whitespaces) }) {
                if line.hasPrefix("#EXT-X-STREAM-INF:") { master = true }
                else if line.hasPrefix("#EXT-X-KEY:") && !line.contains("METHOD=NONE") { throw PrismError.unsupported }
                else if line.hasPrefix("#EXT-X-BYTERANGE:") { throw PrismError.unsupported }
                else if line.hasPrefix("#EXT-X-MAP:") {
                    guard let path = line.capture(#"URI="([^"]+)""#,1),
                          let url = SubscriptionHTTP.resolve(path,from:base) else { throw PrismError.denied }
                    if initialization != url { initialization = url; queued.append(url) }
                } else if line.hasPrefix("#EXT-X-ENDLIST") { end = true }
                else if line.hasPrefix("#EXTINF:") { segment = true }
                else if !line.hasPrefix("#") && !line.isEmpty {
                    guard let url = SubscriptionHTTP.resolve(line,from:base) else { throw PrismError.denied }
                    if master { next = url; break }
                    guard segment, items.count < 8192 else { throw PrismError.malformed }
                    items.append(url)
                    segment = false
                }
            }
            if let next {
                guard variants.count < 3, variants.insert(next).inserted else { throw PrismError.malformed }
                list = next
                continue
            }
            guard !items.isEmpty else { throw PrismError.empty }
            let known = Set(recent)
            let fresh = items.filter { !known.contains($0) }
            queued += end ? fresh:Array(fresh.suffix(4))
            recent = items
            if !queued.isEmpty || end { return }
            try await Task.sleep(for:.seconds(2))
        }
        throw PrismError.empty
    }

    func next() async throws -> Data {
        if queued.isEmpty && !end { try await refill() }
        guard !queued.isEmpty else { return Data() }
        let url = queued.removeFirst()
        let bytes = try await client.get(url,limit:24*1024*1024).data
        guard !bytes.isEmpty, !bytes.starts(with:"#EXT".utf8), !bytes.starts(with:"<".utf8) else { throw PrismError.denied }
        return bytes
    }

    static func progressive(_ url: URL, client: SubscriptionHTTP = SubscriptionHTTP()) async throws -> MediaInput {
        func read(_ range: Range<Int64>) async throws -> (Data,Int64) {
            let reply = try await client.get(url,limit:range.count,range:range)
            let prefix = "bytes \(range.lowerBound)-\(range.upperBound-1)/"
            guard let header = reply.response.value(forHTTPHeaderField:"Content-Range"),
                  header.hasPrefix(prefix), let size = Int64(header.dropFirst(prefix.count)),
                  size >= range.upperBound, reply.data.count == range.count else { throw PrismError.malformed }
            return (reply.data,size)
        }
        let (_,size) = try await read(0..<1)
        let file = BlockFile(size:size) { range in
            let (bytes,n) = try await read(range)
            guard size == n else { throw PrismError.malformed }
            return bytes
        }
        return MediaInput(address:"prism://video",file:file,subscription:true)
    }
}
