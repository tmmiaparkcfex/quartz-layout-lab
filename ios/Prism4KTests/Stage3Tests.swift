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
private let movie = Selection(movie:Movie(tmdb_id:42,media_type:"movie",title:"Test + 家庭"))
func fails<T>(_ block: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do { _ = try await block(); XCTFail("expected rejection",file:file,line:line) } catch {}
}

final class Stage3Tests: XCTestCase {
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        try? FileManager.default.removeItem(at:cache.root)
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
    func testDirectTicketRejectsAllCleartextIncludingLAN() async throws {
        MockHTTP.reply = { _ in XCTFail("Forbidden request"); return Stub() }
        for endpoint in ["http://192.168.1.8.example.com","http://192.168.1.8","http://localhost","http://127.0.0.1",
                         "http://u:p@127.0.0.1","http://8.8.8.8","http://localhost?token=private"] {
            let ticket = DirectStreamTicket(url:try XCTUnwrap(URL(string:endpoint)))
            await fails { try await RangedHTTP.read(ticket,0..<1,transport:mock) }
        }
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

    func testSubtitlePreferenceMappingAndPersistence() throws {
        let suit = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName:suit))
        defer { prefs.removePersistentDomain(forName:suit) }
        XCTAssertEqual(SubtitleLanguage.allCases.map(\.title),["中文优先","双语","英文"])
        XCTAssertEqual(SubtitleLanguage.allCases.map(\.rawValue),["zh,chi,zho","zh,chi,zho,en,eng","en,eng"])
        XCTAssertEqual(SubtitleLanguage.preference(in:prefs),.chinese)
        for mode in SubtitleLanguage.allCases {
            prefs.set(mode.rawValue,forKey:"subtitle")
            XCTAssertEqual(SubtitleLanguage.preference(in:prefs),mode)
        }
        prefs.set("legacy-input",forKey:"subtitle")
        XCTAssertEqual(SubtitleLanguage.preference(in:prefs),.chinese)
    }
    func testLanguageChangesRanking() {
        let zh = SubtitleLanguage.chinese, both = SubtitleLanguage.bilingual, en = SubtitleLanguage.english
        XCTAssertGreaterThan(zh.score("简中",ext:"srt"),zh.score("双语",ext:"ass"))
        XCTAssertGreaterThan(both.score("双语",ext:"srt"),both.score("简中",ext:"ass"))
        XCTAssertGreaterThan(en.score("en",ext:"srt"),en.score("双语",ext:"ass"))
        XCTAssertEqual(en.score("zh-cn",ext:"ass"),0)
        XCTAssertEqual(zh.score("eng",ext:"ass"),0)
        XCTAssertEqual(SubtitleLanguage.allCases.map(\.shooterCode),["chn","chn","eng"])
    }
    func testSubtitleRequestsHonorLanguageAndTitle() async throws {
        for (mode,languages) in zip(SubtitleLanguage.allCases,["zh-cn,zh-tw","zh-cn,zh-tw,en","en"]) {
            let engine = BuiltInSubtitleEngine(language:mode,openKey:"fixture",http:EngineHTTP(transport:mock))
            var calls = 0
            MockHTTP.reply = { req in
                calls += 1
                let url = try XCTUnwrap(req.url)
                XCTAssertEqual(url.host,"api.opensubtitles.com")
                let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
                XCTAssertEqual(items.first { $0.name == "languages" }?.value,languages)
                XCTAssertEqual(items.first { $0.name == "query" }?.value,movie.movie.title)
                return Stub(#"{"data":[]}"#)
            }
            let result = await engine.warm(movie,force:true)
            XCTAssertNil(result)
            XCTAssertEqual(calls,1)
        }
    }
    func testUnmatchedPrivateFileAndCleartextStreamStayPrivate() async {
        let engine = BuiltInSubtitleEngine(openKey:"fixture",http:EngineHTTP(transport:mock))
        var item = movie
        item.movie.tmdb_id = 0
        item.movie.localID = "private"
        MockHTTP.reply = { _ in XCTFail("Forbidden request"); return Stub() }
        let result = await engine.warm(item,force:true)
        XCTAssertNil(result)
        let file = BlockFile(size:16384) { _ in XCTFail("No seeking live sources"); return Data() }
        file.sequential = true
        let live = await engine.warm(movie,input:MediaInput(address:"live",file:file),force:true)
        XCTAssertNil(live)
    }
    private let cache = EngineCache(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    private func subtitle(_ stub: Stub, link: String = "https://dl.opensubtitles.org/film.ass",
                          ext: String = "ass") async -> SubtitleFile? {
        let engine = BuiltInSubtitleEngine(openKey:"fixture",http:EngineHTTP(transport:mock),cache:cache)
        MockHTTP.reply = { req in
            switch req.url?.path {
            case "/api/v1/subtitles":
                return Stub(#"{"data":[{"attributes":{"language":"zh-cn","files":[{"file_name":"../fake.\#(ext)","file_id":2}]}}]}"#)
            case "/api/v1/download":
                XCTAssertEqual(req.httpMethod,"POST")
                return Stub(#"{"link":"\#(link)"}"#)
            default:
                XCTAssertEqual(req.url?.host,"dl.opensubtitles.org")
                XCTAssertNil(req.value(forHTTPHeaderField:"Api-Key"))
                return stub
            }
        }
        return await engine.warm(movie,force:true)
    }
    func testSubtitleDownloadSelectAndCleanup() async throws {
        let ass = Stub("[Script Info]\nTitle: 自有\n[Events]\nDialogue: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,测试",
                       ["Content-Type":"text/x-ssa; charset=utf-8"])
        var file = await subtitle(ass)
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
        let body = Stub("[Script Info]\n[Events]\nDialogue: Test",["Content-Type":"text/plain"])
        for link in ["http://dl.opensubtitles.org/film","https://opensubtitles.org.invalid/f","https://user@dl.opensubtitles.org/file"] {
            let file = await subtitle(body,link:link)
            XCTAssertNil(file)
        }
        for stub in [Stub("html",["Content-Type":"text/html"]),Stub("no subtitles",["Content-Type":"text/plain"]),
                     Stub("x",["Content-Length":"3000000","Content-Type":"text/plain"]),
                     Stub(code:302,["Location":"https://evil.invalid/f"])] {
            let file = await subtitle(stub)
            XCTAssertNil(file)
        }
        XCTAssertThrowsError(try SubtitleService.validate(body.data,ext:"xml"))
        XCTAssertThrowsError(try SubtitleService.validate(body.data+Data("\n[Fonts]".utf8),ext:"ass"))
        XCTAssertThrowsError(try SubtitleService.validate(Data(repeating:65,count:SubtitleService.limit+1),ext:"ass"))
    }
    func testSRTDeclaredTypeAndCueHeader() async throws {
        let timing = "00:00:03,000 --> 00:00:04,000"
        for newline in ["\n","\r\n"] {
            let body = ["1",timing,"字幕"].joined(separator:newline)
            let result = await subtitle(Stub(body,["Content-Type":"Application/X-SubRip; charset=UTF-8"]),ext:"srt")
            let file = try XCTUnwrap(result)
            XCTAssertEqual(try Data(contentsOf:file.path),Data(body.utf8))
            XCTAssertThrowsError(try file.select { _ in false })
        }
        let srt = ["Content-Type":"application/x-subrip"]
        for stub in [Stub(timing), Stub(timing,["Content-Type":"text/html"]),
                     Stub("1\r\n00:00:03,000 --> invalid",srt), Stub(timing + "\0",srt)] {
            let file = await subtitle(stub,ext:"srt")
            XCTAssertNil(file)
        }
    }
}
