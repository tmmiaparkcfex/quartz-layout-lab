import Foundation

struct LiveChannelEntry: Equatable {
    let movieID: String
    let video: TVBoxVideo
}

struct LiveChannel: Identifiable, Equatable {
    let id: String
    let name: String
    let group: String
    let logoURL: URL?
    let sources: [TVBoxVideo]
    var lineCount: Int { sources.count }
    var backupCount: Int { max(0, sources.count - 1) }
    var primary: TVBoxVideo? { sources.first }
    var subtitle: String { lineCount > 1 ? "\(lineCount) 条线路" : "单线路" }
}

/// Normalizes public M3U/TVBox channel names, merges duplicate lines into one
/// channel with backups, and sorts the result into the five flagship groups.
enum LiveChannelGuide {
    static let groups = ["央视","卫视","4K 超清","港澳台","其他"]

    static func canonicalName(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:"　",with:" ")
            .replacingPattern(#"\s+"#,with:" ")
        // Remove capture quality/feed suffixes repeatedly (e.g. 安徽卫视 高清 备用).
        let noise = #"(?i)(?:[\s\-_·|/]*(?:\b(?:HD|FHD|UHD|SD|4K|8K|HDR|HEVC|1080P|2160P|50FPS|60FPS|IPV6|IPV4)\b|高清|超清|蓝光|标清|流畅|测试|备用|备用源|线路\d+|源\d+|直播|频道))*$"#
        value = value.replacingPattern(noise,with:"")
        value = value.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"-_·|/ ")))
        let upper = value.uppercased()
        if upper.contains("CCTV-4K") || upper.contains("CCTV4K") {
            value = "CCTV-4K"
        } else if let number = value.capture(#"(?i)^CCTV[\s\-_]*(\d+)"#,1) {
            value = "CCTV-\(number)"
        } else if value.uppercased().hasPrefix("CCTV") {
            value = value.uppercased().replacingPattern(#"[\s\-_]+"#,with:"-")
        }
        return value
    }

    static func group(for canonical: String, rawNames: [String]) -> String {
        let raws = rawNames.joined(separator:" ")
        if raws.range(of:#"(?i)(?:4K|8K|UHD|2160P|超高清)"#,options:.regularExpression) != nil {
            return "4K 超清"
        }
        let upper = canonical.uppercased()
        if upper.contains("CCTV") || canonical.contains("央视") || canonical.contains("中央") { return "央视" }
        if canonical.contains("卫视") { return "卫视" }
        if ["翡翠","TVB","凤凰","澳门","澳视","香港","港台","台湾","中天","民视","三立","明珠","本港","NOW"].contains(where: { canonical.localizedCaseInsensitiveContains($0) }) {
            return "港澳台"
        }
        return "其他"
    }

    static func displayName(_ canonical: String, rawNames: [String]) -> String {
        if !canonical.isEmpty { return canonical }
        return rawNames.first ?? "直播频道"
    }

    static func merge(_ entries: [LiveChannelEntry]) -> [LiveChannel] {
        struct Bucket {
            var key: String
            var raws: [String]
            var sources: [TVBoxVideo]
            var seen: Set<String>
            var logo: URL?
            var order: Int
        }
        var buckets = [Bucket]()
        var index = [String:Int]()
        for entry in entries where entry.video.live {
            let canonical = canonicalName(entry.video.name)
            let key = canonical.normalizedTitle.isEmpty ? entry.video.name.normalizedTitle : canonical.normalizedTitle
            guard !key.isEmpty else { continue }
            let marker = entry.video.url.absoluteString
            if let i = index[key] {
                buckets[i].raws.append(entry.video.name)
                if buckets[i].seen.insert(marker).inserted { buckets[i].sources.append(entry.video) }
                if buckets[i].logo == nil { buckets[i].logo = entry.video.logo }
            } else {
                index[key] = buckets.count
                var seen = Set<String>()
                seen.insert(marker)
                buckets.append(Bucket(key:key,raws:[entry.video.name],sources:[entry.video],seen:seen,
                                      logo:entry.video.logo,order:buckets.count))
            }
        }
        let channels = buckets.map { bucket -> LiveChannel in
            let canonical = canonicalName(bucket.raws.first ?? bucket.key)
            let name = displayName(canonical,rawNames:bucket.raws)
            let group = bucket.sources.first?.group ?? group(for:canonical,rawNames:bucket.raws)
            let logo = bucket.logo ?? bucket.sources.compactMap(\.logo).first
            return LiveChannel(id:bucket.key,name:name,group:group,logoURL:logo,sources:bucket.sources)
        }
        return channels.sorted { a, b in
            let ga = groups.firstIndex(of:a.group) ?? groups.count
            let gb = groups.firstIndex(of:b.group) ?? groups.count
            if ga != gb { return ga < gb }
            let pa = buckets.first(where:{ $0.key == a.id })?.order ?? 0
            let pb = buckets.first(where:{ $0.key == b.id })?.order ?? 0
            return pa < pb
        }
    }

    static func grouped(_ channels: [LiveChannel]) -> [LiveChannelGroup] {
        var titles = groups
        for channel in channels where !titles.contains(channel.group) { titles.append(channel.group) }
        return titles.compactMap { title in
            let items = channels.filter { $0.group == title }
            return items.isEmpty ? nil : LiveChannelGroup(id:title,title:title,items:items)
        }
    }
}

struct LiveChannelGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let items: [LiveChannel]
}
