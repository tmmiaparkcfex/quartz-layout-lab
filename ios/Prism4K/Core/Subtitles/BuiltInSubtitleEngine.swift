import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

enum SubtitleLanguage: String, CaseIterable {
    case chinese = "zh,chi,zho"
    case bilingual = "zh,chi,zho,en,eng"
    case english = "en,eng"

    static var current: Self { preference(in:.standard) }
    static func preference(in defaults: UserDefaults) -> Self {
        Self(rawValue:defaults.string(forKey:"subtitle") ?? "") ?? .chinese
    }
    var title: String {
        switch self {
        case .chinese: "中文优先"
        case .bilingual: "双语"
        case .english: "英文"
        }
    }
    var languages: String {
        switch self {
        case .chinese: "zh-cn,zh-tw"
        case .bilingual: "zh-cn,zh-tw,en"
        case .english: "en"
        }
    }
    var shooterCode: String { self == .english ? "eng":"chn" }

    func score(_ label: String,ext: String) -> Int {
        let mixed = label.capture("双语|中英|简英|繁英|bilingual|chs.eng|zh.en") != nil
        let traditional = label.capture("繁体|zh-tw|cht|zht") != nil
        let chinese = traditional || label.capture("简|中|zh|chs|chi") != nil
        let english = label.capture(#"\b(en|eng|english)\b|英"#) != nil
        let rank: Int
        if mixed { rank = self == .bilingual ? 400:200 }
        else if chinese { rank = self == .english ? 0:(traditional ? 270:300) }
        else if english { rank = self == .english ? 300:(self == .bilingual ? 100:0) }
        else { rank = 50 } // Some hash matches have no description.
        return rank == 0 ? 0 : rank + (ext == "ass" ? 10:0)
    }
}

struct BuiltInSubtitleEngine {
    var language: SubtitleLanguage = .chinese
    var openKey = ""
    var http = EngineHTTP()
    var cache = EngineCache()

    private func path(_ key: MediaKey,_ ext: String) -> String { "Subtitles/\(language.rawValue)/\(key.slot)/selected."+ext }
    func cached(_ key: MediaKey) -> SubtitleFile? {
        for ext in ["ass","srt"] {
            guard let data = try? Data(contentsOf:cache.url(path(key,ext))),
                  (try? SubtitleService.validate(data,ext:ext)) != nil else { continue }
            return try? SubtitleFile(bytes:data,ext:ext,directory:FileManager.default.temporaryDirectory)
        }
        return nil
    }
    private func timed(_ op: @escaping () async throws -> (Data,String)?) async -> (Data,String)? {
        await withTaskGroup(of:Optional<(Data,String)>.self) { group in
            group.addTask { try? await op() }
            group.addTask { try? await Task.sleep(for:.seconds(4)); return nil }
            let first = await group.next()
            group.cancelAll()
            return first ?? nil
        }
    }
    func warm(_ item: Selection,input: MediaInput? = nil,force: Bool = false) async -> SubtitleFile? {
        guard item.movie.tmdb_id > 0, input?.file?.sequential != true, !Task.isCancelled else { return nil }
        if !force, let hit = cached(item.key) { return hit }
        var found: (Data,String)?
        if !openKey.isEmpty { found = await timed { try await openSubtitles(item) } }
        #if canImport(CryptoKit)
        if found == nil, let input { found = await timed { try await shooter(input,item.key) } }
        #endif
        guard !Task.isCancelled, let (data,ext) = found, (try? SubtitleService.validate(data,ext:ext)) != nil else { return nil }
        do {
            try cache.write(data,path(item.key,ext))
            try? FileManager.default.removeItem(at:cache.url(path(item.key,ext == "srt" ? "ass":"srt")))
            return cached(item.key)
        } catch { return nil }
    }
    private func download(_ link: String,_ ext: String,domains: [String]) async throws -> (Data,String) {
        guard let u = BuiltInTVBoxImporter.webURL(link), u.scheme == "https", let host = u.host?.lowercased(),
              domains.contains(where:{ host == $0 || host.hasSuffix("."+$0) }) else { throw PrismError.denied }
        let reply = try await http.transport.send(URLRequest(url:u,timeoutInterval:4),limit:SubtitleService.limit)
        let formats = ext == "ass" ? ["text/x-ssa","text/x-ass","application/x-ass"] : ["text/srt","application/x-subrip"]
        guard reply.code == 200, let content = reply.response.value(forHTTPHeaderField:"Content-Type"),
              let mime = content.split(separator:";").first?.trimmingCharacters(in:.whitespaces).lowercased(),
              !content.contains("\r"), !content.contains("\n"),
              (formats + ["text/plain","application/octet-stream"]).contains(mime)
        else { throw PrismError.malformed }
        let data = reply.data
        try SubtitleService.validate(data,ext:ext)
        return (data,ext)
    }
    private func openSubtitles(_ item: Selection) async throws -> (Data,String)? {
        let base = "https://api.opensubtitles.com/api/v1/"
        let h = ["Api-Key":openKey,"User-Agent":"Prism4K v3.4"]
        var q = ["query":item.key.title,"languages":language.languages]
        if let season = item.season { q["season_number"] = String(season) }
        if let ep = item.episode { q["episode_number"] = String(ep.number) }
        if let y = item.movie.year { q["year"] = String(y) }
        let response = try await http.json(base+"subtitles",q,headers:h)
        var choices = [(Int,Int,String)]()
        for row in response.rows("data") {
            let info = row.mapAt("attributes")
            for file in info.rows("files") {
                let name = file.str("file_name")
                let ext = (name as NSString).pathExtension.lowercased()
                if ["ass","srt"].contains(ext), let id = Int(file.str("file_id")) {
                    choices.append((language.score(info.str("language")+" "+name,ext:ext),id,ext))
                }
            }
        }
        guard let best = choices.max(by:{ $0.0 < $1.0 }), best.0 > 0 else { return nil }
        let ticket = try await http.json(base+"download",headers:h,post:JSONSerialization.data(withJSONObject:["file_id":best.1]))
        return try await download(ticket.str("link"),best.2,domains:["opensubtitles.com","opensubtitles.org","opensubtitles.vip"])
    }
    #if canImport(CryptoKit)
    private func shooter(_ input: MediaInput,_ key: MediaKey) async throws -> (Data,String)? {
        let handle: FileHandle?
        let size: Int64
        if let file = input.file { size = file.size; handle = nil }
        else {
            guard input.address.hasPrefix("/") else { return nil }
            let local = try FileHandle(forReadingFrom:URL(fileURLWithPath:input.address))
            size = Int64(clamping:try local.seekToEnd())
            handle = local
        }
        defer { try? handle?.close() }
        guard size > 12288 else { return nil }
        var hashes = [String]()
        for offset in [4096,size/3*2,size/3,size-8192] {
            try Task.checkCancellation()
            let bytes: Data
            if let file = input.file { bytes = try await file.fetch(offset..<(offset+4096)) }
            else {
                try handle?.seek(toOffset:UInt64(offset))
                bytes = try handle?.read(upToCount:4096) ?? Data()
            }
            guard bytes.count == 4096 else { return nil }
            hashes.append(Insecure.MD5.hash(data:bytes).map { String(format:"%02x",$0) }.joined())
        }
        var form = URLComponents()
        form.queryItems = [.init(name:"filehash",value:hashes.joined(separator:";")),.init(name:"pathinfo",value:key.title+".mkv"),
                           .init(name:"format",value:"json"),.init(name:"lang",value:language.shooterCode)]
        var request = URLRequest(url:URL(string:"https://www.shooter.cn/api/subapi.php")!,timeoutInterval:4)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.data(using:.utf8)
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        let data = try await http.transport.data(request)
        let rows = try JSONSerialization.jsonObject(with:data) as? [ObjectMap] ?? []
        var choices = [(Int,String,String)]()
        for row in rows {
            for file in row.rows("Files") {
                let ext = file.str("Ext").lowercased()
                if ["ass","srt"].contains(ext) { choices.append((language.score(row.str("Desc"),ext:ext),file.str("Link"),ext)) }
            }
        }
        guard let best = choices.max(by:{ $0.0 < $1.0 }), best.0 > 0 else { return nil }
        return try await download(best.1,best.2,domains:["shooter.cn","shooterapi.com"])
    }
    #endif
}
