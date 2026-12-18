import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(Compression)
import Compression
#endif

enum DanmuPlatform {
    static let priority = ["腾讯","爱奇艺","优酷","B站","咪咕","芒果"]
    static func name(_ raw: String) -> String {
        let key = raw.lowercased().replacingPattern(#"^\[|\]$"#)
        switch key {
        case "youku": return "优酷"
        case "qiyi", "iqiyi": return "爱奇艺"
        case "qq", "tencent": return "腾讯"
        case "bilibili", "bilibili1", "bili": return "B站"
        case "migu": return "咪咕"
        case "mango", "mgtv": return "芒果"
        default: return raw.isEmpty ? "" : raw
        }
    }
    static func rank(_ name: String) -> Int { priority.firstIndex(of:name) ?? priority.count }
}

struct Comment: Codable, Hashable {
    enum Mode: String, Codable { case scroll, top, bottom }
    let timeSec: Double
    let mode: Mode
    let colorRGB: Int
    let text, source: String
    static func color(_ raw: String, hex: Bool = false) -> Int {
        let value = raw.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        let digits = value.replacingPattern("^(?:#|0x)")
        if !hex && digits == value, let n = Int(value) { return n & 0xffffff }
        let expanded = digits.count == 3 ? digits.map { String(repeating:String($0),count:2) }.joined() : digits
        return (Int(expanded,radix:16) ?? 0xffffff) & 0xffffff
    }
    init?(_ time: Double?,_ mode: String,_ rgb: Int,_ body: String,_ source: String) {
        let text = body.replacingPattern(#"\s+"#,with:" ").trimmingCharacters(in:.whitespacesAndNewlines)
        guard let time, time.isFinite, (0...86400).contains(time), !text.isEmpty, text.count <= 180 else { return nil }
        timeSec = time
        self.mode = ["5","top"].contains(mode) ? .top : (["4","bottom"].contains(mode) ? .bottom:.scroll)
        colorRGB = rgb & 0xffffff
        self.text = text
        self.source = source
    }
    static func aggregated(_ obj: ObjectMap,custom: Bool = false) -> [Comment] {
        if obj["is_live"] as? Bool == false { return [] }
        let rows = obj["comments"] as? [ObjectMap] ?? obj.rows("data")
        return rows.compactMap { row in
            let label = row.str("source","platform")
            guard !["local","demo","本地演示"].contains(label.lowercased()) else { return nil }
            let source = custom ? "自定义弹幕源" :
                (["腾讯","B站","爱奇艺","优酷","芒果","自定义弹幕源"].contains(label) ? label:"弹幕源")
            let p = row.str("p").components(separatedBy:",")
            if p.count >= 3 {
                return Comment(Double(p[0]),p[1],color(p[2]),row.str("m","text"),source)
            }
            let t = Double(row.str("time_sec","time","t")) ?? Double(row.str("time_ms")).map { $0/1000 }
            return Comment(t,row.str("mode"),color(row.str("color_rgb","color_hex","color")),row.str("text","content","m"),source)
        }
    }
    /// 弹弹play / danmu_api v2：`p = 时间,方向,十进制RGB,平台来源`。
    static func danmuAPI(_ obj: ObjectMap, platform: String = "") -> [Comment] {
        if obj["is_live"] as? Bool == false { return [] }
        let rows = obj["comments"] as? [ObjectMap] ?? obj["data"] as? [ObjectMap] ?? obj.mapAt("data").rows("comments")
        return rows.compactMap { row in
            let p = row.str("p").components(separatedBy:",")
            guard p.count >= 3 else { return nil }
            let source = p.count >= 4 ? DanmuPlatform.name(p[3]) : platform
            return Comment(Double(p[0]),p[1],color(p[2]),row.str("m","text"),
                           source.isEmpty ? platform : source)
        }
    }
    static func tencent(_ obj: ObjectMap) -> [Comment] {
        obj.rows("barrage_list").compactMap { row in
            let raw = Data(row.str("content_style").utf8)
            let style = (try? JSONSerialization.jsonObject(with:raw) as? ObjectMap) ?? row.mapAt("content_style")
            let gradient = (style["gradient_colors"] as? [String])?.first ?? style.str("gradient_colors").capture("#[0-9a-f]{6}")
            let pos = style.str("position")
            let c = gradient ?? (style.str("color").isEmpty ? row.str("color"):style.str("color"))
            let mode = pos == "2" ? "top" : (pos == "3" ? "bottom":style.str("mode"))
            return Comment(Double(row.str("time_offset")).map { $0/1000 },mode,color(c),row.str("content","text"),"腾讯")
        }
    }
}

final class CommentXML: NSObject, XMLParserDelegate {
    private var output = [Comment]()
    private var parts = [String]()
    private var buffer = ""
    private var fields = [String:String]()
    private var offset = 0.0
    static func read(_ data: Data,offset: Double = 0) -> [Comment] {
        var bytes = data
        #if canImport(Compression)
        // Apple's COMPRESSION_ZLIB consumes raw DEFLATE, not the RFC 1950 wrapper.
        if data.first == 0x78, data.count > 6 {
            var out = [UInt8](repeating:0,count:8*1024*1024)
            let capacity = out.count
            let length = data.withUnsafeBytes { p -> Int in
                guard let src = p.bindMemory(to:UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(&out,capacity,src+2,data.count-6,nil,COMPRESSION_ZLIB)
            }
            guard length > 0, length < capacity else { return [] }
            bytes = Data(out.prefix(length))
        }
        #endif
        guard bytes.count <= 8*1024*1024, bytes.range(of:Data("<!DOCTYPE".utf8)) == nil else { return [] }
        // Some public IQ segments contain illegal null references in a name.
        // Strip only this invalid XML 1.0 sequence, not arbitrary markup.
        if bytes.range(of:Data("&#0;".utf8)) != nil {
            bytes = Data(String(decoding:bytes,as:UTF8.self).replacingOccurrences(of:"&#0;",with:"").utf8)
        }
        let parser = XMLParser(data:bytes), delegate = CommentXML()
        delegate.offset = offset
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        return parser.parse() ? delegate.output : []
    }
    func parser(_ parser: XMLParser,didStartElement name: String,namespaceURI: String?,qualifiedName: String?,attributes: [String:String]) {
        buffer = ""
        if name == "d" { parts = (attributes["p"] ?? "").components(separatedBy:",") }
        if ["comment","bulletinfo"].contains(name.lowercased()) { fields = [:] }
    }
    func parser(_ parser: XMLParser,foundCharacters string: String) { if buffer.utf8.count < 1024 { buffer += string } }
    func parser(_ parser: XMLParser,foundCDATA CDATABlock: Data) { buffer += String(decoding:CDATABlock,as:UTF8.self) }
    func parser(_ parser: XMLParser,didEndElement name: String,namespaceURI: String?,qualifiedName: String?) {
        guard output.count < 50000 else { return }
        let tag = name.lowercased()
        if tag == "d", parts.count >= 4 {
            if let c = Comment(Double(parts[0]),parts[1],Comment.color(parts[3]),buffer,"B站") { output.append(c) }
        } else if ["bulletinfo","comment"].contains(tag) {
            guard fields["status"] == nil || fields["status"] == "1" else { return }
            // The 300s feed uses absolute SECONDS (e.g. 4801 in segment 17).
            // Also accept a relative timeline or an absolute millisecond clock.
            let t = Double(fields["showtime"] ?? "").map { value -> Double in
                if (offset...offset+300).contains(value) { return value }
                if (0...300).contains(value) { return offset+value }
                return value > 86400 ? value/1000:value
            } ?? Double(fields["time"] ?? "")
            let p = fields["position"] ?? ""
            let mode = ["100","1","5"].contains(p) ? "top" : (["200","2","4"].contains(p) ? "bottom":fields["mode"] ?? "")
            let color = Comment.color(fields["color"] ?? "",hex:true)
            if let c = Comment(t,mode,color,fields["content"] ?? fields["text"] ?? "","爱奇艺") { output.append(c) }
            fields = [:]
        } else if ["content","text","time","showtime","color","mode","position","status"].contains(tag) {
            fields[tag] = buffer.trimmingCharacters(in:.whitespacesAndNewlines)
        }
    }
}

// Use one velocity per lane for scrolling comments. A second item can enter
// only after its predecessor's trailing edge has cleared the launch point.
// Fixed and moving rows share the same occupancy map.
struct CommentScheduler {
    struct Flight {
        var comment: Comment
        var row: Int
        var start, width, velocity, end: Double
        func x(at t: Double, screen: Double) -> Double {
            velocity == 0 ? (screen-width)/2 : screen-velocity*(t-start)
        }
    }
    private(set) var live = [Flight]()
    private var cursor = 0
    private var previous: Double?
    mutating func seek(_ t: Double, in comments: [Comment]) {
        live = []
        previous = t
        var a = 0, b = comments.count
        while a < b {
            let m = (a+b)/2
            if comments[m].timeSec < t { a = m+1 } else { b = m }
        }
        cursor = a
    }
    mutating func advance(_ t: Double,comments: [Comment],screen: Double,lines: Int,speed: Double,
                          blockTop: Bool,blockBottom: Bool,measure: (String)->Double) {
        if let last = previous, t < last-0.12 || t-last > 1.0 { seek(t,in:comments) }
        previous = t
        live.removeAll { $0.end <= t }
        while cursor < comments.count, comments[cursor].timeSec <= t {
            let c = comments[cursor]
            cursor += 1
            if t-c.timeSec > 0.4 || (blockTop && c.mode == .top) || (blockBottom && c.mode == .bottom) { continue }
            let moving = c.mode == .scroll
            let v = moving ? max(1,screen/6*speed):0
            let w = measure(c.text)
            let rows = c.mode == .bottom ? Array((0..<lines).reversed()) : Array(0..<lines)
            guard let lane = rows.first(where:{ n in
                !live.contains { f in f.row == n && (!moving || f.velocity != v || (t-f.start)*v < f.width+24) }
            }) else { continue }
            live.append(Flight(comment:c,row:lane,start:t,width:w,velocity:v,end:t+(moving ? (screen+w)/v:4/speed)))
        }
    }
}
