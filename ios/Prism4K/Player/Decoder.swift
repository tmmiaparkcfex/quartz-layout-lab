import Foundation
import Libmpv

struct Chapter: Identifiable { let id: Double; let name: String }
struct Track: Identifiable { let id: Int; let label: String; let audio: Bool }
struct Frame {
    enum End { case eof, error }
    var position = 0.0, duration = 0.0, cache = 0.0
    var fps = 0.0, rate: Double?
    var buffering = false, seeking = false, loaded = false
    var end: End?
    var codec = "—", color = "—", audio = "—", hw = "—", size = "—"
    var tracks = [Track](), chapters = [Chapter]()
    var aid: Int?, sid: Int?
}
struct Pixels { let w,h,stride: Int; let bytes: Data }

private final class Handle {
    let raw: OpaquePointer
    let source: MediaInput
    // Keep the CAMetalLayer and scoped URL alive until termination on a worker.
    let surface: AnyObject?
    init(_ input: MediaInput, _ surface: AnyObject?) throws {
        guard let p = mpv_create() else { throw PrismError.unsupported }
        raw = p
        source = input
        self.surface = surface
        mpv_request_log_messages(raw,"no")
    }
    deinit { mpv_terminate_destroy(raw) }
    func option(_ key: String, _ value: String) throws {
        guard mpv_set_option_string(raw,key,value) >= 0 else { throw PrismError.unsupported }
    }
    @discardableResult func command(_ args: [String], result: UnsafeMutablePointer<mpv_node>? = nil) -> Bool {
        var strings: [UnsafePointer<CChar>?] = args.map { s in s.withCString { strdup($0).map { UnsafePointer($0) } } }
        defer { for p in strings { if let p { free(UnsafeMutablePointer(mutating:p)) } } }
        guard !strings.contains(where: { $0 == nil }) else { return false }
        strings.append(nil)
        return strings.withUnsafeMutableBufferPointer { buffer in
            if let result { return mpv_command_ret(raw,buffer.baseAddress,result) >= 0 }
            return mpv_command(raw,buffer.baseAddress) >= 0
        }
    }
    func text(_ key: String) -> String? {
        guard let s = mpv_get_property_string(raw,key) else { return nil }
        defer { mpv_free(s) }
        return String(cString:s)
    }
    func number(_ key: String) -> Double? {
        var x = 0.0
        guard mpv_get_property(raw,key,MPV_FORMAT_DOUBLE,&x) >= 0, x.isFinite else { return nil }
        return x
    }
    func flag(_ key: String) -> Bool {
        var x: Int32 = 0
        return mpv_get_property(raw,key,MPV_FORMAT_FLAG,&x) >= 0 && x != 0
    }
}

actor Decoder {
    private var core: Handle?
    private var state = Frame()
    private var tick = 0
    private var tracksChanged = false

    func load(_ source: MediaInput, surface: AnyObject?, position: Double, language: String = "zh", night: Bool = false) throws {
        close()
        let h = try Handle(source,surface)
        let preview = surface == nil
        try h.option("terminal","no")
        try h.option("config","no")
        try h.option("load-scripts","no")
        try? h.option("ytdl","no")
        try h.option("tls-verify","yes")
        if source.subscription {
            try h.option("access-references","no")
            try h.option("demuxer-lavf-o","protocol_whitelist=[prism]")
        } else if source.address.hasPrefix("https://") {
            // Direct HLS only. Never open embedded local files, scripts, or playlist handlers.
            try h.option("demuxer-lavf-o","protocol_whitelist=[https,tls,tcp,crypto]")
            try h.option("access-references","no")
        }
        try h.option("sub-auto","no")
        try h.option("audio-file-auto","no")
        try h.option("osd-level","0")
        try h.option("demuxer-thread","yes")
        try h.option("vd-lavc-threads",preview ? "2" : "0")
        try h.option("start",String(max(position,0)))
        if let surface {
            var wid = Int64(Int(bitPattern:Unmanaged.passUnretained(surface).toOpaque()))
            guard mpv_set_option(h.raw,"wid",MPV_FORMAT_INT64,&wid) >= 0 else { throw PrismError.unsupported }
            for (key,value) in [
                ("vo","gpu-next"),("gpu-api","vulkan"),("gpu-context","moltenvk"),("hwdec","videotoolbox"),
                ("cache","yes"),("cache-secs","60"),("demuxer-max-bytes","128MiB"),("demuxer-max-back-bytes","24MiB"),
                ("video-sync","display-resample"),("tone-mapping","auto"),("hdr-compute-peak","yes"),
                ("sub-ass","yes"),("slang",language),("audio-channels","auto-safe")
            ] { try h.option(key,value) }
            try? h.option("ad-lavc-ac3drc",night ? "1":"0")
            try? h.option("target-colorspace-hint","yes")
            try? h.option("sub-ass-override","force")
        } else {
            for (key,value) in [("vo","null"),("audio","no"),("sub","no"),("pause","yes"),("hr-seek","no"),
                                ("cache","no"),("demuxer-max-bytes","4MiB"),("vf","scale=336:-2")] {
                try h.option(key,value)
            }
        }
        guard mpv_initialize(h.raw) >= 0, source.file?.register(h.raw) != false,
              h.command(["loadfile",source.address,"replace"]) else { throw PrismError.unsupported }
        core = h
        state = Frame()
        tick = 0
        tracksChanged = true
    }

    private var subtitles = [SubtitleFile]()
    func addSubtitle(_ file: SubtitleFile) throws {
        guard let core, state.loaded, state.end == nil, subtitles.count < 12 else { throw PrismError.denied }
        try file.select { core.command($0) }
        subtitles.append(file)
        tracksChanged = true
        tick = 0
    }

    func close() {
        core = nil
        subtitles.removeAll()
    }
    @discardableResult func set(_ key: String,_ value: String) -> Bool {
        guard let core else { return false }
        return mpv_set_property_string(core.raw,key,value) >= 0
    }
    func seek(_ t: Double) { core?.command(["seek",String(max(t,0)),"absolute+exact"]) }
    func filters(night: Bool) -> Bool {
        // MPVKit includes FFmpeg equalizer/volume but not acompressor.
        // Apply real decoder DRC to formats supporting it, plus a speech EQ.
        _ = set("ad-lavc-ac3drc",night ? "1" : "0")
        return set("af",night ? "lavfi=[equalizer=f=2100:t=q:w=0.9:g=5,volume=-3dB]" : "")
    }
    func poll() -> Frame {
        guard let h = core else { return state }
        while let event = mpv_wait_event(h.raw,0)?.pointee, event.event_id != MPV_EVENT_NONE {
            switch event.event_id {
            case MPV_EVENT_FILE_LOADED: state.loaded = true
            case MPV_EVENT_END_FILE:
                if let reason = event.data?.assumingMemoryBound(to:mpv_event_end_file.self).pointee.reason {
                    state.end = reason == MPV_END_FILE_REASON_EOF ? .eof : .error
                }
            case MPV_EVENT_SHUTDOWN: state.end = .error
            default: break
            }
        }
        guard state.loaded, state.end == nil else { return state }
        state.position = h.number("time-pos") ?? state.position
        state.duration = h.number("duration") ?? state.duration
        state.seeking = h.flag("seeking")
        state.buffering = h.flag("paused-for-cache")
        state.cache = h.number("demuxer-cache-duration") ?? 0
        state.aid = h.text("aid").flatMap(Int.init)
        state.sid = h.text("sid").flatMap(Int.init)
        if tick % 5 == 0 {
            state.rate = h.number("video-bitrate").map { ($0 + (h.number("audio-bitrate") ?? 0)) / 1_000_000 }
            state.codec = [h.text("video-format"),h.text("video-params/pixelformat")].compactMap { $0 }.joined(separator:" ")
            state.color = [h.text("video-params/primaries"),h.text("video-params/gamma")].compactMap { $0 }.joined(separator:" ")
            state.size = (h.text("width") ?? "—") + "×" + (h.text("height") ?? "—")
            state.audio = [h.text("audio-codec-name"),h.text("audio-out-params/hr-channels")].compactMap { $0 }.joined(separator:" ")
            state.hw = h.text("hwdec-current") ?? "—"
            state.fps = h.number("container-fps") ?? 0
            let count = min(200, Int(h.number("track-list/count") ?? 0))
            if tracksChanged || state.tracks.isEmpty {
                state.tracks = (0..<max(0,count)).compactMap { i in
                    let p = "track-list/\(i)/"
                    guard let kind = h.text(p+"type"), ["audio","sub"].contains(kind),
                          let id = h.text(p+"id").flatMap(Int.init) else { return nil }
                    let parts = ["title","lang","codec","audio-channels"].compactMap { h.text(p+$0) }
                    return Track(id:id,label:parts.isEmpty ? "#\(id)" : parts.joined(separator:" · "),audio:kind == "audio")
                }
                let n = min(1000, Int(h.number("chapter-list/count") ?? 0))
                state.chapters = (0..<max(n,0)).compactMap { i in
                    guard let t = h.number("chapter-list/\(i)/time") else { return nil }
                    return Chapter(id:t,name:h.text("chapter-list/\(i)/title") ?? "章节 \(i+1)")
                }
                tracksChanged = false
            }
        }
        tick += 1
        return state
    }

    // Read back just the current video (no controls or subtitles) at low frequency.
    // Sample the perimeter while the mpv node owns the pixels.
    func ambient() -> Int? {
        guard let h = core, state.loaded else { return nil }
        var node = mpv_node()
        guard h.command(["screenshot-raw","video","rgba"],result:&node) else { return nil }
        defer { mpv_free_node_contents(&node) }
        guard node.format == MPV_FORMAT_NODE_MAP, let map = node.u.list?.pointee else { return nil }
        var w = 0, height = 0, row = 0
        var data: mpv_byte_array?
        for i in 0..<Int(map.num) {
            let v = map.values[i]
            switch String(cString:map.keys[i]!) {
            case "w": w = Int(v.u.int64)
            case "h": height = Int(v.u.int64)
            case "stride": row = Int(v.u.int64)
            case "data" where v.format == MPV_FORMAT_BYTE_ARRAY: data = v.u.ba?.pointee
            default: break
            }
        }
        guard let data, let ptr = data.data?.assumingMemoryBound(to:UInt8.self), w > 1, height > 1,
              row >= 4*w, data.size >= row*height else { return nil }
        var channels = [0,0,0]
        for i in 1...20 {
            for x in [w/10,w*9/10] {
                let start = (i*height/21)*row+x*4
                for n in 0...2 { channels[n] += Int(ptr[start+n]) }
            }
        }
        return channels.reduce(0) { ($0 << 8) | min(255,$1/27) }
    }

    // Independent, muted keyframe decoder. Never seeks or pauses the main player.
    func thumbnail(_ input: MediaInput, at time: Double) async throws -> Pixels {
        try load(input,surface:nil,position:time)
        defer { close() }
        guard let h = core else { throw PrismError.empty }
        for _ in 0..<60 {
            try Task.checkCancellation()
            guard let event = mpv_wait_event(h.raw,0.05)?.pointee else { continue }
            if event.event_id == MPV_EVENT_END_FILE { break }
            if event.event_id != MPV_EVENT_PLAYBACK_RESTART { continue }
            var node = mpv_node()
            guard h.command(["screenshot-raw","video","rgba"],result:&node) else { break }
            defer { mpv_free_node_contents(&node) }
            guard node.format == MPV_FORMAT_NODE_MAP, let map = node.u.list?.pointee else { break }
            var w = 0, height = 0, stride = 0
            var raw: mpv_byte_array?
            for i in 0..<Int(map.num) {
                let v = map.values[i]
                switch String(cString:map.keys[i]!) {
                case "w": w = Int(v.u.int64)
                case "h": height = Int(v.u.int64)
                case "stride": stride = Int(v.u.int64)
                case "data" where v.format == MPV_FORMAT_BYTE_ARRAY: raw = v.u.ba?.pointee
                default: break
                }
            }
            guard let raw, let ptr = raw.data, w > 0, height > 0, stride >= 4*w,
                  raw.size >= stride*height else { break }
            return Pixels(w:w,h:height,stride:stride,bytes:Data(bytes:ptr,count:stride*height))
        }
        throw PrismError.empty
    }
}
