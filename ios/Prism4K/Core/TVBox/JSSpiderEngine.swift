import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(JavaScriptCore)
import JavaScriptCore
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

/// Zero-server JS spider sandbox. On Apple platforms drpy2 / CatVod style
/// scripts run inside an isolated `JavaScriptCore` context with a strictly
/// allow-listed synchronous HTTP bridge and a hard 6 second budget. On
/// non-Apple hosts only the pure parsing/policy helpers compile.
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

    func discover(scriptURL: URL) async throws -> JSSpiderResult {
        let reply = try await SubscriptionHTTP(transport:http.transport).get(scriptURL)
        guard reply.data.count <= Self.maxScriptBytes,
              let text = String(data:reply.data,encoding:.utf8) else { throw JSSpiderError.malformed }
        return try await discover(script:text,scriptURL:scriptURL)
    }

    func discover(script: String, scriptURL: URL?) async throws -> JSSpiderResult {
        guard script.utf8.count <= Self.maxScriptBytes else { throw JSSpiderError.malformed }
        #if canImport(JavaScriptCore)
        let deadlineScript = script
        let base = scriptURL?.absoluteString ?? ""
        let outcome: String = try await withThrowingTaskGroup(of:String.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos:.userInitiated).async {
                        do {
                            let value = try JSSpiderEngine.evaluate(script:deadlineScript,base:base)
                            continuation.resume(returning:value)
                        } catch {
                            continuation.resume(throwing:error)
                        }
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds:UInt64(Self.timeout * 1_000_000_000))
                throw JSSpiderError.timeout
            }
            guard let first = try await group.next() else { throw JSSpiderError.malformed }
            group.cancelAll()
            return first
        }
        if let data = outcome.data(using:.utf8),
           let object = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
           let error = object["__error"] as? String, !error.isEmpty {
            throw JSSpiderError.malformed
        }
        return Self.parseResultJSON(outcome)
        #else
        throw JSSpiderError.unsupported
        #endif
    }

    #if canImport(JavaScriptCore)
    private static func evaluate(script: String, base: String) throws -> String {
        guard let context = JSContext() else { throw JSSpiderError.unsupported }
        var exceptionText: String?
        context.exceptionHandler = { _, exception in
            exceptionText = exception?.toString() ?? "JavaScript exception"
        }
        let native: @convention(block) (String, String, String, String) -> String = { address, method, headersText, body in
            guard let url = URL(string:address), allowedRequest(url) else {
                return #"{"error":"request_blocked"}"#
            }
            var request = URLRequest(url:url,timeoutInterval:6)
            request.httpMethod = method.isEmpty ? "GET" : method.uppercased()
            if let data = headersText.data(using:.utf8),
               let headers = try? JSONSerialization.jsonObject(with:data) as? [String:String] {
                for (key,value) in headers where HTTPBuildSafe.header(key,value) {
                    request.setValue(value,forHTTPHeaderField:key)
                }
            }
            if let body, !body.isEmpty, request.httpMethod != "GET" { request.httpBody = Data(body.utf8) }
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) Prism4K/4.5",forHTTPHeaderField:"User-Agent")
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 6
            let session = URLSession(configuration:configuration)
            let semaphore = DispatchSemaphore(value:0)
            var payload = Data()
            var status = 0
            var failure = ""
            let task = session.dataTask(with:request) { data, response, error in
                if let error { failure = error.localizedDescription }
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
                payload = Data((data ?? Data()).prefix(Self.maxResponseBytes))
                semaphore.signal()
            }
            task.resume()
            if semaphore.wait(timeout:.now()+6) == .timedOut { task.cancel(); return #"{"error":"request_timeout"}"# }
            session.finishTasksAndInvalidate()
            if !failure.isEmpty { return #"{"error":"request_failed"}"# }
            let text = String(data:payload,encoding:.utf8) ?? ""
            let object: [String:Any] = ["status":status,"body":text]
            guard let encoded = try? JSONSerialization.data(withJSONObject:object),
                  let json = String(data:encoded,encoding:.utf8) else { return #"{"error":"encoding"}"# }
            return json
        }
        context.setObject(unsafeBitCast(native,to:AnyObject.self),forKeyedSubscript:"__nativeReq" as NSString)
        let bootstrap = #"""
        var __prismBase = \(String(reflecting:base));
        function __prismCallReq(url, options) {
            options = options || {};
            var headers = options.headers || {};
            var method = options.method || options.httpMethod || 'GET';
            var body = options.body || options.data || null;
            if (typeof body === 'object' && body !== null) { body = JSON.stringify(body); }
            var out = JSON.parse(__nativeReq(String(url), String(method), JSON.stringify(headers), body === null ? '' : String(body)));
            if (out.error) throw new Error(out.error);
            return out;
        }
        function req(url, options) { return __prismCallReq(url, options).body; }
        function request(url, options) { return JSON.parse(__prismCallReq(url, options).body); }
        function fetch(url, options) {
            try { var out = __prismCallReq(url, options);
                return Promise.resolve({ ok: out.status >= 200 && out.status < 300, status: out.status,
                    text: function(){ return Promise.resolve(out.body); },
                    json: function(){ return Promise.resolve(JSON.parse(out.body)); } });
            } catch (e) { return Promise.reject(e); }
        }
        function parseHtml(html) {
            html = String(html || '');
            var rows = [];
            var blocks = html.split(/<(?:li|div|article)[^>]*class=["'][^"']*(?:vod|item|video)[^"']*["'][^>]*>/i);
            for (var i = 1; i < blocks.length; i++) {
                var b = blocks[i];
                var title = (b.match(/title=["']([^"']+)["']/i) || b.match(/alt=["']([^"']+)["']/i) || [null,''])[1];
                var pic = (b.match(/src=["']([^"']+)["']/i) || [null,''])[1];
                var link = (b.match(/href=["']([^"']+)["']/i) || [null,''])[1];
                if (title || link) rows.push({ vod_name:title, vod_pic:pic, vod_id:link, url:link });
            }
            if (!rows.length) {
                var titles = html.match(/<a[^>]+href=["']([^"']+)["'][^>]*>([^<]{1,80})<\/a>/gi) || [];
                for (var j = 0; j < Math.min(titles.length, 80); j++) {
                    var m = titles[j].match(/href=["']([^"']+)["'][^>]*>([^<]+)</i);
                    if (m) rows.push({ vod_name:m[2].trim(), vod_id:m[1] });
                }
            }
            return { list: rows };
        }
        """#
        context.evaluateScript(bootstrap)
        context.evaluateScript(script)
        if let exceptionText { throw JSSpiderError.malformed }
        let invoke = #"""
        (function(){
            try {
                if (typeof init === 'function') { try { init(); } catch (e) {} }
                var result = null;
                if (typeof homeContent === 'function') { result = homeContent(true); }
                else if (typeof globalThis.homeContent === 'function') { result = globalThis.homeContent(true); }
                else if (typeof rule === 'object' && rule !== null) { result = rule; }
                if (result && typeof result.then === 'function') { return JSON.stringify({__error:'async_promise_unsupported'}); }
                if (typeof result === 'string') { return result; }
                return JSON.stringify(result === undefined ? null : result);
            } catch (e) {
                return JSON.stringify({__error:String(e)});
            }
        })()
        """#
        let value = context.evaluateScript(invoke)
        if let exceptionText { throw JSSpiderError.malformed }
        let output = value?.toString() ?? "{}"
        return output
    }
    #endif
}

private enum HTTPBuildSafe {
    static func header(_ key: String, _ value: String) -> Bool {
        !key.isEmpty && !value.contains("\r") && !value.contains("\n") && key.utf8.count <= 128 && value.utf8.count <= 2048
    }
}
