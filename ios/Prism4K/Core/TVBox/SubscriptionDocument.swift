import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// JSON plus comments, single-quoted strings, bare ASCII keys and trailing
// commas. Not an interpreter. Reject unterminated strings/comments and deep
// containers before Foundation builds an object graph.
enum SubscriptionDocument {
    static func json(_ text: String) throws -> Any {
        let b = Array(text.utf8)
        var i = 0, depth = 0, last: UInt8 = 0, quote: UInt8 = 0
        var result = [UInt8]()
        func identifier(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 95 }
        while i < b.count {
            let c = b[i]; i += 1
            if quote != 0 {
                if c == 92 {
                    guard i < b.count else { throw PrismError.malformed }
                    if b[i] != 39 { result.append(c) }
                    result.append(b[i]); i += 1
                } else if c == quote {
                    quote = 0; result.append(34); last = 34
                } else {
                    if c == 34 { result.append(92) }
                    result.append(c)
                }
                continue
            }
            if c == 47 && i < b.count {
                if b[i] == 47 {
                    while i < b.count && b[i] != 10 && b[i] != 13 { i += 1 }
                    result.append(32); continue
                }
                if b[i] == 42 {
                    i += 1
                    while i+1 < b.count && !(b[i] == 42 && b[i+1] == 47) { i += 1 }
                    guard i+1 < b.count else { throw PrismError.malformed }
                    i += 2; result.append(32); continue
                }
            }
            if c == 34 || c == 39 { quote = c; result.append(34); continue }
            if (last == 123 || last == 44) && identifier(c) {
                let start = i-1
                while i < b.count && (identifier(b[i]) || (48...57).contains(b[i])) { i += 1 }
                var n = i
                while n < b.count && b[n] <= 32 { n += 1 }
                let key = n < b.count && b[n] == 58
                if key { result.append(34) }
                result.append(contentsOf:b[start..<i])
                if key { result.append(34) }
                last = 34; continue
            }
            if c == 123 || c == 91 { depth += 1 }
            if c == 125 || c == 93 {
                depth -= 1
                if last == 44 {
                    while let x = result.last, x <= 32 { result.removeLast() }
                    result.removeLast()
                }
            }
            guard (0...20).contains(depth) else { throw PrismError.malformed }
            if c > 32 { last = c }
            result.append(c)
        }
        guard quote == 0, depth == 0 else { throw PrismError.malformed }
        return try JSONSerialization.jsonObject(with:Data(result))
    }
}

final class CMSXML: NSObject, XMLParserDelegate {
    private var rows = [ObjectMap]()
    private var record = ObjectMap()
    private var text = ""
    private var depth = 0
    private var inside = false

    static func read(_ string: String) throws -> [ObjectMap] {
        guard !string.contains("\0"), !string.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !string.localizedCaseInsensitiveContains("<!ENTITY") else { throw PrismError.denied }
        let parser = XMLParser(data:Data(string.utf8))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let handler = CMSXML()
        parser.delegate = handler
        guard parser.parse(), handler.depth == 0 else { throw PrismError.malformed }
        return handler.rows
    }
    func parser(_ parser: XMLParser,didStartElement name: String,namespaceURI: String?,qualifiedName: String?,
                attributes: [String:String]) {
        depth += 1
        if depth > 20 { parser.abortParsing() }
        text = ""
        if name == "video" || name == "vod" { record = [:]; inside = true }
    }
    func parser(_ parser: XMLParser,foundCharacters value: String) { text += value }
    func parser(_ parser: XMLParser,foundCDATA data: Data) { text += String(decoding:data,as:UTF8.self) }
    func parser(_ parser: XMLParser,didEndElement name: String,namespaceURI: String?,qualifiedName: String?) {
        depth -= 1
        guard inside else { return }
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        switch name {
        case "name","vod_name": record["vod_name"] = value
        case "pic","vod_pic": record["vod_pic"] = value
        case "note","vod_remarks": record["vod_remarks"] = value
        case "dd","vod_play_url":
            let previous = record.str("vod_play_url")
            record["vod_play_url"] = previous.isEmpty ? value:previous+"$$$"+value
        case "video","vod": rows.append(record); inside = false
        default: break
        }
        text = ""
    }
}
