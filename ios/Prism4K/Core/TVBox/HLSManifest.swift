import Foundation

/// Only known HLS tags survive. Never supply the untrusted document to a system player.
enum HLSManifest {
    enum Kind: String { case playlist, segment, key, map }
    static func rewrite(_ bytes: Data, base: URL, link: (URL,Kind) throws -> String) throws -> Data {
        guard bytes.count <= BuiltInTVBoxImporter.cap, let text = String(data:bytes,encoding:.utf8),
              !text.contains("\0"), !text.contains("{$"), SubscriptionHTTP.allowed(base) else { throw PrismError.denied }
        var lines = text.trimmingCharacters(in:CharacterSet(charactersIn:"\u{feff}"))
            .split(whereSeparator:\.isNewline).map { $0.trimmingCharacters(in:.whitespaces) }
        guard lines.first == "#EXTM3U", lines.count < 24000 else { throw PrismError.malformed }
        lines.removeFirst()
        var result = ["#EXTM3U"], next = Kind.segment, references = 0
        func replace(_ raw: String, as kind: Kind) throws -> String {
            guard let target = SubscriptionHTTP.resolve(raw,from:base),
                  base.scheme == "http" || target.scheme == "https" else { throw PrismError.denied }
            references += 1
            return try link(target,kind)
        }
        let plain: Set<String> = ["#EXTINF","#EXT-X-VERSION","#EXT-X-TARGETDURATION","#EXT-X-PLAYLIST-TYPE",
                                  "#EXT-X-MEDIA-SEQUENCE","#EXT-X-DISCONTINUITY","#EXT-X-DISCONTINUITY-SEQUENCE",
                                  "#EXT-X-ENDLIST","#EXT-X-BYTERANGE","#EXT-X-INDEPENDENT-SEGMENTS",
                                  "#EXT-X-PROGRAM-DATE-TIME","#EXT-X-STREAM-INF","#EXT-X-GAP"]
        for var line in lines where !line.isEmpty {
            guard line.utf8.count <= 8192, !line.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains)
            else { throw PrismError.denied }
            if !line.hasPrefix("#") {
                result.append(try replace(line,as:next))
                next = .segment
                continue
            }
            let tag = String(line.prefix(while:{ $0 != ":" }))
            // Do not hand a tolerant parser any alternative spelling of a
            // URI attribute which escaped the strict rewrite below.
            if line.capture(#"(?i)uri\s+="#) != nil { throw PrismError.denied }
            if tag == "#EXT-X-KEY" || tag == "#EXT-X-MAP" || tag == "#EXT-X-MEDIA" {
                if line == "#EXT-X-KEY:METHOD=NONE" { result.append(line); continue }
                if tag == "#EXT-X-KEY" {
                    guard line.capture(#"(?:[:,])METHOD=AES-128(?:,|$)"#) != nil,
                          !line.contains("KEYFORMAT"), line.components(separatedBy:"METHOD=").count == 2
                    else { throw PrismError.unsupported }
                }
                if tag == "#EXT-X-MEDIA", !line.uppercased().contains("URI") { result.append(line); continue }
                guard let match = line.range(of:#"[:,]URI="[^"]+""#,options:.regularExpression),
                      line.uppercased().components(separatedBy:"URI=").count == 2,
                      line[..<match.lowerBound].filter({ $0 == "\"" }).count.isMultiple(of:2)
                else { throw PrismError.denied }
                let range = line.index(match.lowerBound,offsetBy:6)..<line.index(before:match.upperBound)
                let kind: Kind = tag == "#EXT-X-KEY" ? .key : (tag == "#EXT-X-MAP" ? .map:.playlist)
                let path = try replace(String(line[range]),as:kind)
                guard !line.contains("\\"), line.filter({ $0 == "\"" }).count.isMultiple(of:2) else {
                    throw PrismError.denied
                }
                line.replaceSubrange(range,with:path)
            } else {
                guard !line.uppercased().contains("URI=") else { throw PrismError.denied }
                guard plain.contains(tag) else { continue }
                if tag == "#EXT-X-STREAM-INF" { next = .playlist }
                if tag == "#EXTINF" { line = String(line.prefix(while:{ $0 != "," })) + "," }
            }
            result.append(line)
        }
        guard references > 0, next != .playlist else { throw PrismError.malformed }
        return Data((result.joined(separator:"\n")+"\n").utf8)
    }
}
