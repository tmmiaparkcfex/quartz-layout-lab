import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

struct BuiltInSubtitleEngine {
    var api: PrismAPI?
    var openKey = ""
    var http = EngineHTTP()
    var cache = EngineCache()

    static func score(_ label: String,ext: String,bilingual: Bool = false) -> Int {
        var rank = 0
        if bilingual || label.capture("双语|中英|简英|繁英|bilingual|chs.eng|zh.en") != nil { rank = 400 }
        else if label.capture("繁体|zh-tw|cht|tra|zht") != nil { rank = 200 }
        else if label.capture("简|中|zh|chs|chi") != nil { rank = 300 }
        else if label.capture("en|英") != nil { rank = 100 }
        return rank + (ext == "ass" ? 10:0)
    }
    private func path(_ key: MediaKey,_ ext: String) -> String { "Subtitles/\(key.slot)/selected."+ext }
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
        if !force, let hit = cached(item.key) { return hit }
        var found: (Data,String)?
        if let api, item.movie.tmdb_id > 0 {
            // Only use the canonical TMDB title. Do not send filenames, paths, or credentials.
            var clean = item
            clean.movie.localID = nil
            let service = SubtitleService(api:api,transport:http.transport)
            found = await timed {
                let rows = try await service.search(clean)
                func rank(_ r: CloudSubtitle) -> Int { Self.score(r.language+r.title,ext:r.ext,bilingual:r.is_bilingual) }
                for row in rows.sorted(by:{ rank($0) > rank($1) }).prefix(3) {
                    if let file = try? await service.download(row) { return (try Data(contentsOf:file.path),row.ext) }
                }
                return nil
            }
        }
        if found == nil, !openKey.isEmpty { found = await timed { try await openSubtitles(item) } }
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
        let data = try await http.bytes(link,limit:SubtitleService.limit)
        try SubtitleService.validate(data,ext:ext)
        return (data,ext)
    }
    private func openSubtitles(_ item: Selection) async throws -> (Data,String)? {
        let base = "https://api.opensubtitles.com/api/v1/"
        let h = ["Api-Key":openKey,"User-Agent":"Prism4K v3.1"]
        var q = ["query":item.key.title,"languages":"zh-cn,zh-tw,en"]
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
                    choices.append((Self.score(info.str("language")+" "+name,ext:ext),id,ext))
                }
            }
        }
        guard let best = choices.max(by:{ $0.0 < $1.0 }) else { return nil }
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
                           .init(name:"format",value:"json"),.init(name:"lang",value:"chn")]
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
                if ["ass","srt"].contains(ext) { choices.append((Self.score(row.str("Desc"),ext:ext),file.str("Link"),ext)) }
            }
        }
        guard let best = choices.max(by:{ $0.0 < $1.0 }) else { return nil }
        return try await download(best.1,best.2,domains:["shooter.cn","shooterapi.com"])
    }
    #endif
}
