import Foundation

struct SegmentFeed: Codable {
    enum Platform: String, Codable { case tencent, iqiyi }
    struct Segment: Codable {
        let start: Double
        let name: String
    }
    let platform: Platform
    let id: String
    let parts: [Segment]
    var fetched = Set<Int>()

    static func validName(_ value: String) -> Bool {
        // QQ uses names like t/v1/30000/60000. Accept path components, not URLs.
        (1...128).contains(value.utf8.count) && !value.contains("..") &&
            value.split(separator:"/",omittingEmptySubsequences:false).allSatisfy { part in
                !part.isEmpty && part != "." && part.allSatisfy {
                    $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0))
                }
            }
    }
    static func plan(_ count: Int) -> [Int] {
        guard count > 0 else { return [] }
        if count <= 20 { return Array(0..<count) }
        // Four contiguous opening segments; the next sixteen include the very last.
        return Array(0..<4) + (1...16).map { 3 + ($0*(count-4)+8)/16 }
    }
    func needed(at seconds: Double) -> [Int] {
        guard seconds.isFinite, seconds >= 0,
              let current = parts.lastIndex(where:{ $0.start <= seconds }) else { return [] }
        return [current,current+1].filter { parts.indices.contains($0) && !fetched.contains($0) }
    }
    func fetch(_ index: Int,http: EngineHTTP) async throws -> [Comment] {
        try Task.checkCancellation()
        let item = parts[index]
        switch platform {
        case .tencent:
            guard id.capture("^[a-z0-9]{11}$") != nil, Self.validName(item.name) else { throw PrismError.denied }
            let url = "https://dm.video.qq.com/barrage/segment/\(id)/"+item.name
            let data = try await http.json(url,headers:["Referer":"https://v.qq.com/"])
            try Task.checkCancellation()
            return Comment.tencent(data)
        case .iqiyi:
            guard id.capture("^[0-9]{4,20}$") != nil else { throw PrismError.denied }
            let url = "https://cmts.iqiyi.com/bullet/\(id.suffix(4).prefix(2))/\(id.suffix(2))/\(id)_300_\(index+1).z"
            let bytes = try await http.bytes(url,headers:["Referer":"https://www.iqiyi.com/"])
            try Task.checkCancellation()
            return CommentXML.read(bytes,offset:item.start)
        }
    }
}

struct CommentTimeline: Codable {
    var rows = [Comment]()
    var feeds = [SegmentFeed]()
    var source = ""
    var picks = [BuiltInDanmakuEngine.Pick]()
    var selected: BuiltInDanmakuEngine.Pick?
    var inputCount = 0
    var busy = false
    var cachedAt = Date()
    func isFresh(hours: Int) -> Bool {
        let age = Date().timeIntervalSince(cachedAt)
        return age >= 0 && age < Double(hours)*3600
    }
    enum Pass { case opening, spread, nearby(Double) }
    struct Batch {
        let feed: Int
        let index: Int
        let rows: [Comment]
    }
    static func sample(_ values: [Comment],limit: Int) -> [Comment] {
        guard limit > 0 else { return [] }
        guard values.count > limit else { return values }
        return (0..<limit).map { values[$0*(values.count-1)/max(1,limit-1)] }
    }
    static func balanced(_ input: [Comment],limit: Int = 60000) -> [Comment] {
        var seen = Set<Comment>()
        let ordered = input.filter { seen.insert($0).inserted }.sorted { $0.timeSec < $1.timeSec }
        guard ordered.count > limit else { return ordered }
        // Allocate per occupied 30s interval, with spare capacity going to denser
        // intervals. This prevents even a huge opening flood evicting the ending.
        let bins = Dictionary(grouping:ordered,by:{ Int($0.timeSec/30) })
        var result = [Comment](), remaining = bins.count
        for key in bins.keys.sorted(by:{ bins[$0]!.count < bins[$1]!.count }) {
            let quota = (limit-result.count)/remaining
            result += sample(bins[key]!,limit:quota)
            remaining -= 1
        }
        return result.sorted { $0.timeSec < $1.timeSec }
    }
    func fill(_ pass: Pass,http: EngineHTTP) async -> CommentTimeline {
        var queue = [(Int,Int)]()
        for (i,feed) in feeds.enumerated() {
            let plan = SegmentFeed.plan(feed.parts.count)
            let indexes: [Int]
            switch pass {
            case .opening: indexes = Array(plan.prefix(4))
            case .spread: indexes = Array(plan.dropFirst(4))
            case .nearby(let t): indexes = feed.needed(at:t)
            }
            for j in indexes where !feed.fetched.contains(j) { queue.append((i,j)) }
        }
        guard !queue.isEmpty, !Task.isCancelled else { return self }
        var next = self
        var extra = [Comment]()
        // A single three-request window is shared by both platforms.
        await withTaskGroup(of:Batch?.self) { group in
            var pending = 0
            for (i,j) in queue {
                guard !Task.isCancelled else { group.cancelAll(); return }
                let feed = feeds[i]
                group.addTask {
                    guard !Task.isCancelled, let raw = try? await feed.fetch(j,http:http),
                          !Task.isCancelled, !raw.isEmpty else { return nil }
                    let values = raw.sorted { $0.timeSec < $1.timeSec }
                    return Batch(feed:i,index:j,rows:Self.sample(values,limit:2000))
                }
                pending += 1
                if pending == 3 {
                    if let batch = await group.next() ?? nil {
                        extra += batch.rows
                        next.feeds[batch.feed].fetched.insert(batch.index)
                    }
                    pending -= 1
                }
            }
            for await batch in group {
                if let batch {
                    extra += batch.rows
                    next.feeds[batch.feed].fetched.insert(batch.index)
                }
            }
        }
        guard !Task.isCancelled, !extra.isEmpty else { return self }
        next.rows = Self.balanced(rows+extra)
        return next
    }
}
