import Foundation

struct BackupQueue {
    private(set) var remaining: [Candidate]
    private(set) var tried = [String]()

    init(_ rows: [Candidate], bound: Set<Drive>, magnet: Bool, exclude: Set<String> = []) {
        var seen = exclude
        var direct = [Candidate](), last = [Candidate]()
        for row in rows where !row.source_id.isEmpty && row.status != "dead" {
            guard row.spec?.verified == true, !seen.contains(row.source_id) else { continue }
            if row.provider == .magnet {
                guard magnet, (row.seeders ?? 0) >= 10,
                      let uri = row.magnet_uri, uri.lowercased().hasPrefix("magnet:?"),
                      URLComponents(string:uri)?.queryItems?.contains(where: {
                          $0.name.lowercased() == "xt" && $0.value?.lowercased().hasPrefix("urn:btih:") == true
                      }) == true else { continue }
                last.append(row)
            } else {
                guard bound.contains(row.provider), let link = row.share_url, let url = URL(string: link),
                      url.scheme == "https", url.user == nil, url.password == nil, url.host != nil else { continue }
                direct.append(row)
            }
            seen.insert(row.source_id)
        }
        remaining = direct + last // backend order is authoritative inside each tier
    }
    mutating func pop() -> Candidate? {
        guard !remaining.isEmpty else { return nil }
        let next = remaining.removeFirst()
        tried.append(next.source_id)
        return next
    }
}

struct StallGate {
    enum Phase { case opening, playing, paused, seeking, switching, ended, exhausted }
    enum Decision: Equatable { case wait, switchAt(Double), exhausted }
    private var lastPosition: Double?
    private var lastMovement: Double?
    private var latched = false

    mutating func sample(now: Double, position: Double, phase: Phase, hasBackup: Bool) -> Decision {
        guard phase == .playing, position.isFinite, position >= 0 else { self = Self(); return .wait }
        if lastPosition == nil || abs(position - (lastPosition ?? 0)) > 0.01 {
            lastMovement = now
            lastPosition = position
            latched = false
        }
        guard !latched, let lastMovement, now - lastMovement > 2.5 else { return .wait }
        latched = true
        return hasBackup ? .switchAt(position) : .exhausted
    }
}

struct CloudFileHandle: Codable, Equatable {
    let drive: Drive
    let account: String
    let folderID: String
    let fileID: String
    let bytes: Int64
    let revision: String
    let creationNonce: UUID
}
struct Ledger: Codable {
    struct Record: Codable { let file: CloudFileHandle; var used: Date }
    private(set) var records: [Record] = []
    private(set) var reclaimed: Int64 = 0
    var occupied: Int64 { records.reduce(0) { $0 + $1.file.bytes } }

    mutating func noteCreation(_ f: CloudFileHandle, at date: Date) {
        guard f.bytes >= 0, f.bytes <= Int64.max - occupied, !f.revision.isEmpty,
              ![f.fileID,f.folderID,f.account].contains(""), f.fileID != f.folderID,
              f.folderID != "0", f.fileID != "0",
              !records.contains(where: { $0.file.creationNonce == f.creationNonce || ($0.file.drive == f.drive && $0.file.account == f.account && $0.file.fileID == f.fileID) })
        else { return }
        records.append(Record(file: f, used: date))
    }
    mutating func touch(_ f: CloudFileHandle, at date: Date) {
        if let i = records.firstIndex(where: { $0.file == f }) { records[i].used = date }
    }
    func evictions(drive: Drive, account: String, folder: String, keep: Int, pinned: Set<UUID>) -> [CloudFileHandle] {
        records.filter { $0.file.drive == drive && $0.file.account == account && $0.file.folderID == folder }
            .sorted { $0.used > $1.used }.dropFirst(max(keep,0)).reversed().map(\.file)
            .filter { !pinned.contains($0.creationNonce) }
    }
    mutating func confirmedRemoval(_ f: CloudFileHandle) {
        guard let i = records.firstIndex(where: { $0.file == f }) else { return }
        records.remove(at: i)
        reclaimed += min(Int64.max - reclaimed, f.bytes)
    }
}

enum Tokens {
    static let black = 0x06070A, elevated = 0x101218, cyan = 0x5AC8FA, gold = 0xF5C451, green = 0x30D158
    static let edge = [0.28, 0.08, 0.14]
    static let highlight = 0.5, auraBlur = 56.0, heroRatio = 0.64, thin = 3.5, thick = 9.0
    static let springs = [(0.34, 0.74), (0.48, 0.84), (0.40, 0.78), (0.22, 0.88), (0.50, 0.65)]
}

enum VideoChoice {
    static func supports(_ name: String) -> Bool {
        ["mkv","mp4","mov","webm","avi","ts","m2ts","m4v"].contains((name as NSString).pathExtension.lowercased())
    }
    static func best<T>(_ files: [T], hint: String, name: KeyPath<T,String>, size: KeyPath<T,Int64>) -> T? {
        let needle = (hint as NSString).lastPathComponent.lowercased()
        func score(_ item: T) -> Int {
            let value = (item[keyPath:name] as NSString).lastPathComponent.lowercased()
            if !needle.isEmpty && value == needle { return 4 }
            if !needle.isEmpty && value.contains(needle) { return 3 }
            if value.contains("sample") || value.contains("trailer") { return 0 }
            return value.contains("2160") || value.contains("4k") || value.contains("uhd") ? 2 : 1
        }
        return files.max {
            (score($0),$0[keyPath:size]) < (score($1),$1[keyPath:size])
        }
    }
}
