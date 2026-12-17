import Foundation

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
