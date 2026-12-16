import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct CloudSubtitle: Decodable, Identifiable {
    let subtitle_id, title, language, format, provider, download_url: String
    let is_bilingual: Bool
    var id: String { subtitle_id }
    var ext: String { format.lowercased() }
    var valid: Bool {
        Endpoint.safeID(id) && id.utf8.count <= 80 && ["ass","srt"].contains(ext) &&
            download_url == "/api/v1/subtitles/\(id)/download"
    }
}

/// Retained for the lifetime of the decoder, including tracks not currently selected.
final class SubtitleFile: @unchecked Sendable {
    let path: URL
    init(bytes: Data, ext: String, directory: URL) throws {
        guard ["ass","srt"].contains(ext), directory.isFileURL else { throw PrismError.denied }
        path = directory.appendingPathComponent("Prism-"+UUID().uuidString).appendingPathExtension(ext)
        try bytes.write(to:path,options:.withoutOverwriting)
    }
    deinit { try? FileManager.default.removeItem(at:path) }
    func select(_ command: ([String]) -> Bool) throws {
        try Task.checkCancellation()
        guard command(["sub-add",path.path,"select"]) else { throw PrismError.unsupported }
    }
}

struct SubtitleService {
    static let limit = 2 * 1024 * 1024
    let api: PrismAPI
    var transport = Transport()
    var directory = FileManager.default.temporaryDirectory

    func search(_ item: Selection) async throws -> [CloudSubtitle] {
        let movie = item.movie
        guard movie.localID == nil, movie.tmdb_id > 0, ["movie","tv"].contains(movie.media_type)
        else { throw PrismError.denied } // never send private filenames
        let request = try api.request("subtitles/search",query:[
            .init(name:"tmdb_id",value:String(movie.tmdb_id)), .init(name:"media_type",value:movie.media_type),
            .init(name:"title",value:movie.title), .init(name:"season",value:item.season.map(String.init) ?? ""),
            .init(name:"episode",value:item.episode.map { String($0.number) } ?? ""),
            .init(name:"languages",value:"zh,en")
        ])
        struct Results: Decodable { let items: [CloudSubtitle] }
        let bytes = try await transport.data(request)
        var seen = Set<String>()
        return Array(try JSONDecoder().decode(Results.self,from:bytes).items
            .filter { $0.valid && seen.insert($0.id).inserted }.prefix(60))
    }

    func download(_ item: CloudSubtitle) async throws -> SubtitleFile {
        guard item.valid else { throw PrismError.denied }
        let request = try api.request("subtitles/\(item.id)/download")
        let reply = try await transport.send(request,limit:Self.limit)
        let types = item.ext == "ass" ? ["text/x-ssa","text/x-ass","application/x-ass"] : ["application/x-subrip","text/srt"]
        // Validate the declared HTTP media type, not a platform-inferred MIME type.
        guard reply.code == 200, let declared = reply.response.value(forHTTPHeaderField:"Content-Type"),
              let mediaType = declared.split(separator:";",maxSplits:1,omittingEmptySubsequences:false).first
        else { throw PrismError.malformed }
        let mime = mediaType.trimmingCharacters(in:.whitespaces).lowercased()
        guard !declared.contains("\r"), !declared.contains("\n"),
              (types+["text/plain","application/octet-stream"]).contains(mime),
              !reply.data.isEmpty else { throw PrismError.malformed }
        try Self.validate(reply.data,ext:item.ext)
        try Task.checkCancellation()
        return try SubtitleFile(bytes:reply.data,ext:item.ext,directory:directory)
    }
    static func validate(_ bytes: Data,ext: String) throws {
        guard ["ass","srt"].contains(ext), !bytes.isEmpty, bytes.count <= limit,
              !bytes.contains(0), let text = String(data:bytes,encoding:.utf8) else { throw PrismError.malformed }
        let body = text.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}")))
        if ext == "ass" {
            let lower = body.lowercased()
            guard lower.hasPrefix("[script info]"), lower.contains("[events]"), lower.contains("dialogue:"),
                  !lower.contains("[fonts]"), !lower.contains("[graphics]") else { throw PrismError.malformed }
        } else {
            // Normalize only the bounded validation prefix. Preserve the original bytes for mpv.
            let head = String(body.prefix(160)).replacingOccurrences(of:"\r\n",with:"\n")
            let timing = try NSRegularExpression(pattern:
                #"^(?:[0-9]+[ \t]*\n)?[0-9]{1,3}:[0-9]{2}:[0-9]{2}[,.][0-9]{3}\s+-->\s+[0-9]{1,3}:[0-9]{2}:[0-9]{2}[,.][0-9]{3}"#)
            guard timing.firstMatch(in:head,range:NSRange(head.startIndex...,in:head)) != nil
            else { throw PrismError.malformed }
        }
    }
}
