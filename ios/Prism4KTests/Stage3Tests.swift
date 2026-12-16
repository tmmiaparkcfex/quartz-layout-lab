import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K

extension URLRequest {
    func requestBytes() throws -> Data {
        if let httpBody { return httpBody }
        let stream = try XCTUnwrap(httpBodyStream)
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating:0,count:4096), result = Data()
        while true {
            let n = stream.read(&bytes,maxLength:4096)
            guard n >= 0, result.count < 65536 else { throw PrismError.malformed }
            if n == 0 { return result }
            result.append(contentsOf:bytes.prefix(n))
        }
    }
}
struct Stub {
    let code: Int
    let data: Data
    let headers: [String:String]
    init(_ body: String = "", code: Int = 200, _ headers: [String:String] = [:]) {
        self.code = code
        self.data = Data(body.utf8)
        self.headers = headers
    }
}
final class MockHTTP: URLProtocol, @unchecked Sendable {
    static var reply: (URLRequest) throws -> Stub = { _ in throw PrismError.denied }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let stub = try Self.reply(request)
            var headers = stub.headers
            if headers["Content-Length"] == nil { headers["Content-Length"] = String(stub.data.count) }
            guard let url = request.url, let r = HTTPURLResponse(url:url,statusCode:stub.code,httpVersion:"HTTP/1.1",
                                                               headerFields:headers) else { throw PrismError.malformed }
            client?.urlProtocol(self,didReceive:r,cacheStoragePolicy:.notAllowed)
            if !stub.data.isEmpty { client?.urlProtocol(self,didLoad:stub.data) }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self,didFailWithError:error) }
    }
}

let mock = Transport(protocols:[MockHTTP.self])
let service = PrismAPI(base:"https://library.invalid/api/v1")
private let testHash = String(repeating:"ab",count:20)
private let magnetRow = Candidate(source_id:"self",provider:.magnet,file_hint:"home.mkv",
                                  magnet_uri:"magnet:?xt=urn:btih:"+testHash,seeders:12)
private let movie = Selection(movie:Movie(tmdb_id:42,media_type:"movie",title:"Test + 家庭"))
private let sub = CloudSubtitle(subtitle_id:"sub_t",title:"../injection.ass",language:"zh",format:"ass",
                                provider:"test",download_url:"/api/v1/subtitles/sub_t/download",is_bilingual:true)

func fails<T>(_ block: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do { _ = try await block(); XCTFail("expected rejection",file:file,line:line) } catch {}
}

final class Stage3Tests: XCTestCase {
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        super.tearDown()
    }
    func testRangeCredentialsAndBounce() async throws {
        let ticket = DirectStreamTicket(url:URL(string:"https://media.invalid/video")!,
            headers:["cookie":"device","Authorization":"Bearer private","X-Emby-Token":"hidden","User-Agent":"Test",
                     "Referer":"https://media.invalid/?secret","X-Plex-Token":"private","X-Future":"secret"])
        var steps = 0
        MockHTTP.reply = { r in
            steps += 1
            XCTAssertEqual(r.httpMethod,"GET")
            XCTAssertEqual(r.value(forHTTPHeaderField:"Range"),"bytes=5-7")
            XCTAssertEqual(r.value(forHTTPHeaderField:"Accept-Encoding"),"identity")
            XCTAssertEqual(r.value(forHTTPHeaderField:"User-Agent"),"Test")
            if steps <= 2 {
                XCTAssertEqual(r.value(forHTTPHeaderField:"Cookie"),"device")
                XCTAssertEqual(r.value(forHTTPHeaderField:"Authorization"),"Bearer private")
            } else {
                for header in ["Cookie","Authorization","X-Emby-Token","X-Plex-Token","X-Future","Referer"] {
                    XCTAssertNil(r.value(forHTTPHeaderField:header))
                }
            }
            switch steps {
            case 1: return Stub(code:302,["Location":"/same"])
            case 2: return Stub(code:307,["Location":"https://cdn.invalid/edge"])
            case 3: return Stub(code:302,["Location":"https://media.invalid/final"])
            default: return Stub("abc",code:206,["Content-Range":"bytes 5-7/42"])
            }
        }
        let (data,size) = try await RangedHTTP.read(ticket,5..<8,transport:mock)
        XCTAssertEqual(steps,4)
        XCTAssertEqual(data,Data("abc".utf8))
        XCTAssertEqual(size,42)
    }
    func testRangeRejectsInvalidResponsesAndDowngrades() async {
        let ticket = DirectStreamTicket(url:URL(string:"https://media.invalid/video")!)
        for bad in [Stub(code:302,["Location":"http://media.invalid/clear"]),
                    Stub(code:307,["Location":"/video"]),Stub(code:301,["Location":"/wrong"]),
                    Stub(code:302,["Location":"https://u:p@else.invalid"]),
                    Stub(code:302,["Location":"https://127.0.0.1/private"]),
                    Stub("1"), Stub("abc",code:206,["Content-Range":"bytes 0-0/2"]),
                    Stub("a",code:206,["Content-Range":"bytes 0-0/0"]),
                    Stub("a",code:206,["Content-Range":"bytes 1-1/9"])] {
            var count = 0
            MockHTTP.reply = { _ in count += 1; return bad }
            await fails { try await RangedHTTP.read(ticket,0..<1,transport:mock) }
            XCTAssertEqual(count,1)
        }
        var hops = 0
        MockHTTP.reply = { _ in hops += 1; return Stub(code:302,["Location":"/h\(hops)"]) }
        await fails { try await RangedHTTP.read(ticket,0..<1,transport:mock) }
        XCTAssertEqual(hops,6)
        hops = 0
        MockHTTP.reply = { _ in
            hops += 1
            if hops == 6 { return Stub("a",code:206,["Content-Range":"bytes 0-0/2"]) }
            return Stub(code:307,["Location":"/h\(hops)"])
        }
        let ok = try? await RangedHTTP.read(ticket,0..<1,transport:mock)
        XCTAssertEqual(ok?.1,2)
    }
    func testPortChangeStripsAuthButKeepsOfficialRootReferer() async throws {
        let ticket = DirectStreamTicket(url:URL(string:"https://media.invalid/video")!,
            headers:["Cookie":"device","Authorization":"secret","Referer":"https://pan.quark.cn/"])
        MockHTTP.reply = { r in
            if r.url?.port == nil { return Stub(code:307,["Location":"https://media.invalid:8443/video"]) }
            XCTAssertNil(r.value(forHTTPHeaderField:"Cookie"))
            XCTAssertNil(r.value(forHTTPHeaderField:"Authorization"))
            XCTAssertEqual(r.value(forHTTPHeaderField:"Referer"),"https://pan.quark.cn/")
            return Stub("a",code:206,["Content-Range":"bytes 0-0/4"])
        }
        let result = try await RangedHTTP.read(ticket,0..<1,transport:mock)
        XCTAssertEqual(result.1,4)
    }
    func testExplicitLANOnly() async throws {
        for bad in ["http://192.168.1.8.example.com","http://192.168.1.257","http://172.32.0.1","http://127.0.0.2",
                    "http://u:p@127.0.0.1","http://8.8.8.8","http://localhost?token=private"] {
            XCTAssertThrowsError(try MagnetBridge.localRoot(bad))
        }
        let root = try MagnetBridge.localRoot("http://192.168.0.2:8090")
        let stream = root.appendingPathComponent("stream")
        MockHTTP.reply = { _ in Stub("a",code:206,["Content-Range":"bytes 0-0/2"]) }
        for origin in [nil,URL(string:"http://192.168.0.2:8091"),URL(string:"http://localhost")] {
            await fails { try await RangedHTTP.read(DirectStreamTicket(url:stream,trustedBridge:origin),0..<1,transport:mock) }
        }
        let result = try await RangedHTTP.read(DirectStreamTicket(url:stream,trustedBridge:root),0..<1,transport:mock)
        XCTAssertEqual(result.1,2)
    }
    func testCursorPrefetchSeekAndCancel() throws {
        let length = BlockFile.length
        let ready = DispatchSemaphore(value:0)
        let cancelled = DispatchSemaphore(value:0)
        let source = BlockFile(size:3*length) { range in
            if range.lowerBound == length {
                ready.signal()
                do { try await Task.sleep(for:.seconds(10)) }
                catch { cancelled.signal(); throw error }
            }
            return Data(repeating:UInt8(1+range.lowerBound/length),count:range.count)
        }
        let cursor = BlockFile.Cursor(source)
        var byte: CChar = 0
        XCTAssertEqual(cursor.read(&byte,1),1)
        XCTAssertEqual(byte,1)
        XCTAssertEqual(ready.wait(timeout:.now()+3),.success)
        XCTAssertTrue(cursor.seek(2*length))
        XCTAssertEqual(cancelled.wait(timeout:.now()+3),.success)
        XCTAssertEqual(cursor.read(&byte,1),1)
        XCTAssertEqual(byte,3)
        XCTAssertTrue(cursor.seek(3*length))
        XCTAssertEqual(cursor.read(&byte,1),0)
        cursor.cancel()
        XCTAssertEqual(cursor.read(&byte,1),-1)
        XCTAssertFalse(cursor.seek(0))
    }
    func testCancelWakesBlockedRead() {
        let started = DispatchSemaphore(value:0), returned = DispatchSemaphore(value:0)
        let cursor = BlockFile.Cursor(BlockFile(size:3) { _ in
            started.signal()
            try await Task.sleep(for:.seconds(10))
            return Data([1,2,3])
        })
        DispatchQueue.global().async {
            var b: CChar = 0
            XCTAssertEqual(cursor.read(&b,1),-1)
            returned.signal()
        }
        XCTAssertEqual(started.wait(timeout:.now()+3),.success)
        cursor.cancel()
        XCTAssertEqual(returned.wait(timeout:.now()+3),.success)
    }

    func testMockAndUnconfiguredHealthAreNotRealReady() async throws {
        let bridge = MagnetBridge(api:service,transport:mock)
        MockHTTP.reply = { _ in Stub(#"{"ready":true,"engine":"torrserver","hint":"模拟 TorrServer 引擎（测试注入）已就绪"}"#) }
        let status = try await bridge.health()
        XCTAssertTrue(status.contains("测试"))
        MockHTTP.reply = { _ in Stub(#"{"ready":false,"engine":"unconfigured","active_sessions":0}"#) }
        await fails { try await bridge.health() }
    }
    func testMagnetLifecycleAndRange() async throws {
        let bridge = MagnetBridge(api:PrismAPI(base:"http://127.0.0.1:8000/api/v1"),transport:mock)
        var methods = [String]()
        MockHTTP.reply = { request in
            let u = try XCTUnwrap(request.url)
            methods.append(request.httpMethod ?? "")
            XCTAssertNil(request.value(forHTTPHeaderField:"Authorization"))
            switch request.httpMethod {
            case "POST":
                XCTAssertEqual(u.path,"/api/v1/magnet/sessions")
                let json = try XCTUnwrap(try JSONSerialization.jsonObject(with:request.requestBytes()) as? [String:Any])
                XCTAssertEqual(json["magnet_uri"] as? String,magnetRow.magnet_uri)
                XCTAssertTrue(json["preferred_index"] is NSNull)
                XCTAssertEqual(json["file_hint"] as? String,"home.mkv")
                return Stub(#"{"session_id":"mag_me","stream_url":"/api/v1/magnet/sessions/mag_me/stream","ready":true,"file_size_bytes":42}"#)
            case "DELETE":
                XCTAssertEqual(u.path,"/api/v1/magnet/sessions/mag_me")
                return Stub("{}")
            default:
                if u.path.hasSuffix("/health") { return Stub(#"{"ready":true,"engine":"libtorrent"}"#) }
                XCTAssertEqual(u.path,"/api/v1/magnet/sessions/mag_me/stream")
                return Stub("a",code:206,["Content-Range":"bytes 0-0/42"])
            }
        }
        let status = try await bridge.health()
        XCTAssertTrue(status.contains("libtorrent"))
        let lease = try await bridge.open(magnetRow)
        let result = try await RangedHTTP.read(lease.ticket,0..<1,transport:mock)
        XCTAssertEqual(result.1,42)
        await lease.close()
        await lease.close()
        XCTAssertEqual(methods,["GET","POST","GET","DELETE"])
    }
    func testMagnetCancelledDuringPostAndInvalidReply() async {
        let bridge = MagnetBridge(api:service,transport:mock)
        for cancel in [true,false] {
            var deletes = 0
            let posted = DispatchSemaphore(value:0)
            let release = DispatchSemaphore(value:0)
            MockHTTP.reply = { r in
                if r.httpMethod == "DELETE" {
                    XCTAssertEqual(r.url?.path,"/api/v1/magnet/sessions/mag_self")
                    deletes += 1
                    return Stub()
                }
                if cancel {
                    posted.signal()
                    _ = release.wait(timeout:.now()+4)
                    return Stub(#"{"ready":true,"file_size_bytes":999,"session_id":"mag_self","stream_url":"/api/v1/magnet/sessions/mag_self/stream"}"#)
                }
                return Stub(#"{"ready":true,"file_size_bytes":999,"session_id":"mag_self","stream_url":"https://evil.invalid/file"}"#)
            }
            let work = Task.detached { try await bridge.open(magnetRow) }
            if cancel {
                XCTAssertEqual(posted.wait(timeout:.now()+3),.success)
                work.cancel()
                release.signal()
            }
            await fails { try await work.value }
            XCTAssertEqual(deletes,1)
        }
        MockHTTP.reply = { _ in Stub(code:503) }
        await fails { try await bridge.open(magnetRow) }
        XCTAssertThrowsError(try MagnetBridge.hash("magnet:?xt=urn:btih:wrong"))
    }
    func testTorrServerUsesStatPlayWithoutPersistentAdd() async throws {
        let bridge = MagnetBridge(api:service,torrServer:"http://10.0.0.1:8090",transport:mock)
        var calls = 0
        MockHTTP.reply = { r in
            calls += 1
            XCTAssertEqual(r.url?.host,"10.0.0.1")
            XCTAssertEqual(r.httpMethod,"GET")
            XCTAssertTrue(r.url?.query?.contains("stat=1") == true)
            return Stub(#"{"file_stats":[{"id":1,"length":7777,"path":"sample.mp4"},{"id":2,"length":456,"path":"home.mkv"}]}"#)
        }
        let session = try await bridge.open(magnetRow)
        XCTAssertTrue(session.ticket.url.query?.contains("index=2") == true)
        XCTAssertTrue(session.ticket.url.query?.contains("play=1") == true)
        XCTAssertFalse(session.ticket.url.query?.contains("save") == true)
        await session.close()
        XCTAssertEqual(calls,1)
    }
    func testSubtitleSearchDownloadSelectAndCleanup() async throws {
        let subtitles = SubtitleService(api:service,transport:mock)
        MockHTTP.reply = { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("search") {
                let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
                XCTAssertEqual(items.first(where:{ $0.name == "languages" })?.value,"zh,en")
                XCTAssertEqual(items.first(where:{ $0.name == "title" })?.value,movie.movie.title)
                XCTAssertEqual(items.first(where:{ $0.name == "season" })?.value,"")
                return Stub(#"{"items":[{"subtitle_id":"sub_t","title":"../fake.ass","language":"zh-CN","format":"ass","is_bilingual":true,"provider":"test","download_url":"/api/v1/subtitles/sub_t/download"}]}"#)
            }
            XCTAssertEqual(url.path,sub.download_url)
            return Stub("[Script Info]\nTitle: 自有\n[Events]\nDialogue: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,测试",
                        ["Content-Type":"text/x-ssa; charset=utf-8"])
        }
        let rows = try await subtitles.search(movie)
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.is_bilingual)
        var file: SubtitleFile? = try await subtitles.download(row)
        let path = try XCTUnwrap(file?.path.path)
        XCTAssertFalse(path.contains("fake"))
        XCTAssertTrue(FileManager.default.fileExists(atPath:path))
        var args = [String]()
        try file?.select { args = $0; return true }
        XCTAssertEqual(args,["sub-add",path,"select"])
        file = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath:path))
    }
    func testSubtitleRefusesUnsafeInput() async throws {
        let client = SubtitleService(api:service,transport:mock)
        var privateMovie = movie
        privateMovie.movie.localID = "private"
        MockHTTP.reply = { _ in XCTFail("Forbidden request"); return Stub() }
        await fails { try await client.search(privateMovie) }
        for (id,ext,path) in [("../etc","ass",sub.download_url), ("sub_t","xml",sub.download_url),
                              ("sub_t","ass","https://evil.invalid/file"), ("sub_t","ass",sub.download_url+"?token=1")] {
            let row = CloudSubtitle(subtitle_id:id,title:"",language:"",format:ext,provider:"",download_url:path,is_bilingual:false)
            await fails { try await client.download(row) }
        }
        for stub in [Stub("html",["Content-Type":"text/html"]),Stub("no subtitles",["Content-Type":"text/plain"]),
                     Stub("x",["Content-Length":"3000000","Content-Type":"text/plain"]),
                     Stub(code:302,["Location":"https://evil.invalid/f"]) ] {
            MockHTTP.reply = { _ in stub }
            await fails { try await client.download(sub) }
        }
        let row = CloudSubtitle(subtitle_id:"sub_t",title:"",language:"",format:"srt",provider:"",download_url:sub.download_url,is_bilingual:false)
        MockHTTP.reply = { _ in Stub("1\r\n00:00:03,000 --> 00:00:04,000\r\n测试",["Content-Type":"application/x-subrip"]) }
        let track = try await client.download(row)
        XCTAssertEqual(track.path.pathExtension,"srt")
        XCTAssertThrowsError(try track.select { _ in false })
    }
    func testSRTDeclaredTypeAndCueHeader() async throws {
        let client = SubtitleService(api:service,transport:mock)
        let row = CloudSubtitle(subtitle_id:sub.id,title:"",language:"zh",format:"srt",
                                provider:"test",download_url:sub.download_url,is_bilingual:false)
        let timing = "00:00:03,000 --> 00:00:04,000"
        for newline in ["\n","\r\n"] {
            let body = ["1",timing,"字幕"].joined(separator:newline)
            MockHTTP.reply = { _ in Stub(body,["Content-Type":"Application/X-SubRip; charset=UTF-8"]) }
            let file = try await client.download(row)
            XCTAssertEqual(try Data(contentsOf:file.path),Data(body.utf8))
        }
        let srt = ["Content-Type":"application/x-subrip"]
        for stub in [Stub(timing), Stub(timing,["Content-Type":"text/html"]),
                     Stub("1\r\n00:00:03,000 --> invalid",srt), Stub(timing + "\0",srt)] {
            MockHTTP.reply = { _ in stub }
            await fails { try await client.download(row) }
        }
    }
}
