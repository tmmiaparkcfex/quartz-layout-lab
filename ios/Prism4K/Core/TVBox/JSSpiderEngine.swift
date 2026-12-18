import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif


struct JSSpiderVideo: Equatable {
    var vodID: String?
    var title: String
    var poster: String?
    var playURL: String?
    var remarks: String?
}

struct JSSpiderResult: Equatable {
    var videos: [JSSpiderVideo]
    var categories: [String]
}

enum JSSpiderError: Error {
    case unsupported, timeout, malformed, denied
}

/// A JSON reader for declarative data exports. It never evaluates scripts
/// and exposes no callback, interpreter or network bridge to the document.
struct JSSpiderEngine {
    var http = EngineHTTP()
    static let timeout: TimeInterval = 6
    static let maxScriptBytes = 2_097_152
    static let maxResponseBytes = 2_097_152

    static func isJSSite(api: String) -> Bool {
        let value = api.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty, !value.lowercased().hasPrefix("csp_") else { return false }
        let lower = value.lowercased()
        if lower.contains("drpy") || lower.contains("catvod") || lower.contains("jsvm") { return true }
        let path = URL(string:value)?.path.lowercased() ?? lower
        return path.hasSuffix(".js") || path.hasSuffix(".mjs")
    }

    static func parseResult(_ value: Any) -> JSSpiderResult {
        func string(_ row: ObjectMap, _ keys: String...) -> String? {
            for key in keys {
                if let text = row[key] as? String, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    return text.trimmingCharacters(in:.whitespacesAndNewlines)
                }
                if let number = row[key] as? NSNumber { return number.stringValue }
            }
            return nil
        }
        func videos(from rows: [ObjectMap]) -> [JSSpiderVideo] {
            rows.compactMap { row in
                guard let title = string(row,"vod_name","title","name"), !title.isEmpty else { return nil }
                let rawPlay = string(row,"vod_play_url","play_url","url")
                var play = rawPlay
                if let raw = rawPlay {
                    // MacCMS style "第1集$https://...#第2集$..." -> first playable URL.
                    if let first = raw.components(separatedBy:"#").first {
                        let parts = first.components(separatedBy:"$")
                        play = (parts.last ?? first).trimmingCharacters(in:.whitespacesAndNewlines)
                    }
                }
                return JSSpiderVideo(
                    vodID:string(row,"vod_id","id"),
                    title:title,
                    poster:string(row,"vod_pic","pic","poster","cover"),
                    playURL:play,
                    remarks:string(row,"vod_remarks","remarks","note")
                )
            }
        }
        var root: ObjectMap?
        if let object = value as? ObjectMap { root = object }
        else if let text = value as? String,
                let data = text.data(using:.utf8),
                let parsed = try? JSONSerialization.jsonObject(with:data) as? ObjectMap {
            root = parsed
        }
        guard let root else { return JSSpiderResult(videos:[],categories:[]) }
        if let payload = root["data"] as? ObjectMap, root["list"] == nil {
            let list = (payload["list"] as? [ObjectMap]) ?? []
            let cats = (payload["class"] as? [ObjectMap]) ?? []
            if !list.isEmpty || !cats.isEmpty {
                return JSSpiderResult(
                    videos:videos(from:list),
                    categories:cats.compactMap { string($0,"type_name","name") }
                )
            }
        }
        if let list = root["list"] as? [ObjectMap] {
            let cats = (root["class"] as? [ObjectMap]) ?? []
            return JSSpiderResult(
                videos:videos(from:list),
                categories:cats.compactMap { string($0,"type_name","name") }
            )
        }
        if let list = root["data"] as? [ObjectMap] {
            return JSSpiderResult(videos:videos(from:list),categories:[])
        }
        if root["vod_name"] != nil || root["title"] != nil {
            return JSSpiderResult(videos:videos(from:[root]),categories:[])
        }
        return JSSpiderResult(videos:[],categories:[])
    }

    static func parseResultJSON(_ text: String) -> JSSpiderResult {
        let trimmed = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let data = trimmed.data(using:.utf8),
              let object = try? JSONSerialization.jsonObject(with:data) else {
            return JSSpiderResult(videos:[],categories:[])
        }
        return parseResult(object)
    }

    static func humanJarGuidance() -> String {
        "该接口中的点播站为安卓 JAR 插件，iPhone 无法运行；已自动整理其中的直播频道。电影/剧集点播请添加 JS / T4 / CMS 接口或 Emby / 个人网盘。"
    }

    static func allowedRequest(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return SubscriptionHTTP.allowed(url) || url.scheme?.lowercased() == "https" && Endpoint.valid(url) && url.host?.lowercased() == "image.tmdb.org"
    }

    // Treat these responses as inert data. No interpreter, host bridge,
    // script evaluation or nested calls from the document.
    func discover(scriptURL: URL) async throws -> JSSpiderResult {
        let reply = try await SubscriptionHTTP(transport:http.transport).get(scriptURL)
        guard let text = String(data:reply.data,encoding:.utf8) else { throw JSSpiderError.malformed }
        return try await discover(script:text,scriptURL:scriptURL)
    }
    func discover(script: String,scriptURL: URL) async throws -> JSSpiderResult {
        guard Self.allowedRequest(scriptURL), script.utf8.count <= Self.maxScriptBytes else { throw JSSpiderError.denied }
        var data = script.trimmingCharacters(in:.whitespacesAndNewlines)
        if data.hasPrefix("export default ") { data.removeFirst("export default ".count) }
        if data.last == ";" { data.removeLast() }
        guard data.first == "{", let obj = try JSONSerialization.jsonObject(with:Data(data.utf8)) as? ObjectMap else {
            throw JSSpiderError.unsupported
        }
        return Self.parseResult(obj)
    }
}
