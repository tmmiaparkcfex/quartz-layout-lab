import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K

final class V462Tests: XCTestCase {
    let mock = Transport(protocols:[MockHTTP.self])
    let root = URL(string:"https://media.invalid/emby")!
    var catalog: MediaCatalog {
        MediaCatalog(root:root,userID:"viewer",headers:["X-Emby-Token":"fixture-only"],transport:mock)
    }
    var importer: BuiltInTVBoxImporter { BuiltInTVBoxImporter(http:EngineHTTP(transport:mock)) }
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        super.tearDown()
    }

    func testWrappingGBAndLargeDocuments() throws {
        let raw = Data(#"{"list":[{"vod_name":"样片","vod_play_url":"a.mp4"}]}"#.utf8)
        for bytes in [raw.base64EncodedData(),Data([137,80,78,71,0,42,42])+raw.base64EncodedData()] {
            XCTAssertEqual(try importer.extract(bytes,base:root).first?.name,"样片")
        }
        #if os(Windows) || canImport(Darwin)
        XCTAssertEqual(try SubscriptionDocument.text(Data([0xd6,0xd0,0xce,0xc4])),"中文")
        #endif
        let large = raw + Data(repeating:32,count:2_097_153)
        XCTAssertEqual(try importer.extract(large,base:root).count,1)
        XCTAssertEqual(BuiltInTVBoxImporter.cap,8*1024*1024)
        XCTAssertThrowsError(try importer.extract(Data(count:BuiltInTVBoxImporter.cap+1)))
    }

    func testRepositoriesAndSuccessBudgets() async throws {
        let repos = ["bad","one","one","two","three","four"].map { ["url":"https://media.invalid/"+$0,"name":"R"] }
        let data = try JSONSerialization.data(withJSONObject:["urls":repos])
        MockHTTP.reply = { request in
            let path = try XCTUnwrap(request.url?.path)
            if path == "/bad" { return Stub(code:403) }
            if path == "/four" { XCTFail("repository quota"); return Stub(code:404) }
            return Stub(#"{"list":[{"vod_name":"m","url":"\#(path).mp4"}]}"#)
        }
        let report = try await importer.report(String(decoding:data,as:UTF8.self))
        XCTAssertEqual(report.videos.map(\.url.path),["/one.mp4","/two.mp4","/three.mp4"])
        XCTAssertEqual(report.unreadable,1)
        let fixture: ObjectMap = [
            "lives":(0..<24).map { "https://live.invalid/l\($0)" },
            "sites":(0..<23).map { ["type":"1","api":"https://vod.invalid/v\($0)"] }
        ]
        let bytes = try JSONSerialization.data(withJSONObject:fixture)
        MockHTTP.reply = { req in
            let url = try XCTUnwrap(req.url)
            if ["/v0","/l0"].contains(url.path) { return Stub(code:404) }
            if ["/v1","/l1"].contains(url.path) { return Stub(#"{"list":[]}"#) }
            if url.host == "live.invalid" {
                return Stub("#EXTM3U\n#EXTINF:-1,TV\n\(url.path).m3u8")
            }
            XCTAssertEqual(url.query,"ac=detail&pg=1")
            return Stub(#"{"list":[{"vod_name":"TV","vod_pic":"poster.jpg","vod_remarks":"HD","vod_play_url":"第01集$\#(url.path)/1.m3u8#第02集$\#(url.path)/2.m3u8"}]}"#)
        }
        let result = try await importer.report(String(decoding:bytes,as:UTF8.self))
        XCTAssertEqual(result.videos.filter(\.live).count,8)
        let vod = result.videos.filter { !$0.live }
        XCTAssertEqual(vod.count,32)
        XCTAssertEqual(result.videos.prefix(32).filter(\.live).count,0)
        XCTAssertEqual(Set(vod.compactMap(\.seriesID)).count,16)
        XCTAssertEqual(vod.prefix(2).compactMap(\.episode),[1,2])
        XCTAssertTrue(vod.allSatisfy { $0.logo?.lastPathComponent == "poster.jpg" && $0.remarks == "HD" })
        XCTAssertEqual(result.catalogs.count,23)
        XCTAssertEqual(result.unreadable,2)
        let named = Data(#"{"vod_id":"n","vod_name":"剧","vod_play_url":"引子$a.mp4#正片$b.mp4$$$引子$c.mp4#正片$d.mp4"}"#.utf8)
        let parts = try importer.extract(named,base:root)
        XCTAssertEqual(Set(parts.compactMap(\.seriesID)).count,1)
        XCTAssertEqual(parts.compactMap(\.episode),[1,2,1,2])
        XCTAssertEqual(parts.last?.episodeTitle,"正片")
    }

    func testLiteralRulesOnly() async throws {
        let engine = JSSpiderEngine(http:EngineHTTP(transport:mock))
        let result = try await engine.discover(script:"var rule = {host:'https://site.invalid',url:'/cms',list:[{vod_name:'v',url:'a.mp4'}]};",scriptURL:root)
        XCTAssertEqual(result.catalog?.absoluteString,"https://site.invalid/cms")
        XCTAssertEqual(result.videos.first?.title,"v")
        XCTAssertEqual(JSSpiderEngine.timeout,1.5)
        for raw in ["var rule={url:fetch('bad')};","var rule={};while(true){}"] {
            do { _ = try await engine.discover(script:raw,scriptURL:root); XCTFail("executable input") } catch {}
        }
        do { _ = try await engine.discover(script:"{}",scriptURL:root,deadline:0); XCTFail("deadline") }
        catch JSSpiderError.timeout {}
    }

    func testFivePublicHopsAndDowngradeIsolation() async throws {
        let client = SubscriptionHTTP(transport:mock)
        MockHTTP.reply = { req in
            XCTAssertNil(req.value(forHTTPHeaderField:"Cookie"))
            XCTAssertNil(req.value(forHTTPHeaderField:"Authorization"))
            let n = Int(req.url?.lastPathComponent ?? "") ?? 0
            return n == 5 ? Stub("ok"):Stub(code:302,["Location":"http://other.invalid/\(n+1)"])
        }
        let result = try await client.get(root)
        XCTAssertEqual(result.code,200)
        for target in ["http://other.invalid/6","http://127.0.0.1/no","http://other.invalid/path?private=fixture"] {
            MockHTTP.reply = { _ in Stub(code:302,["Location":target]) }
            do { _ = try await client.get(root); XCTFail("redirect policy") }
            catch SubscriptionNetworkIssue.redirect {}
        }
        MockHTTP.reply = { _ in Stub(code:403) }
        do { _ = try await client.get(root); XCTFail("403") }
        catch let issue as SubscriptionNetworkIssue { XCTAssertTrue(issue.message.contains("403")) }
    }

    func testBoundedCompression() throws {
        #if canImport(zlib)
        let cases: [(String,[UInt8])] = [
            ("gzip",[31,139,8,0,0,0,0,0,2,10,203,72,205,201,201,7,0,134,166,16,54,5,0,0,0]),
            ("deflate",[120,156,203,72,205,201,201,7,0,6,44,2,21]),
            ("deflate",[203,72,205,201,201,7,0])
        ]
        for (coding,bytes) in cases {
            let wire = Data("HTTP/1.1 200 OK\r\nContent-Encoding: \(coding)\r\n\r\n".utf8)+Data(bytes)
            XCTAssertEqual(try SubscriptionWire.decode(wire,url:root,limit:32).data,Data("hello".utf8))
            XCTAssertThrowsError(try SubscriptionWire.decode(wire.dropLast(),url:root,limit:32))
        }
        #endif
    }

    func testPooledRequestsAndDNSCache() async throws {
        let pool = Transport.Pool(protocols:[MockHTTP.self])
        defer { pool.close() }
        let client = SubscriptionHTTP(transport:mock,pool:pool)
        MockHTTP.reply = { req in
            XCTAssertEqual(req.timeoutInterval,12)
            return Stub(req.url?.lastPathComponent ?? "")
        }
        async let a = client.get(root.appendingPathComponent("a"),timeout:12)
        async let b = client.get(root.appendingPathComponent("b"),timeout:12)
        let replies = try await [a,b]
        XCTAssertEqual(replies.map { String(decoding:$0.data,as:UTF8.self) },["a","b"])
        XCTAssertTrue(client.pool === pool)
        let cache = AddressLookup.Cache()
        try await cache.check(root,now:0) { _ in ["198.18.0.2"] }
        try await cache.check(root.appendingPathComponent("other"),now:59.99) { _ in XCTFail("cache miss"); return [] }
        do {
            try await cache.check(root,now:60) { _ in ["198.18.0.2","192.168.0.1"] }
            XCTFail("unsafe DNS answer")
        } catch {}
    }

    func testPacketAlignmentAndSwitch() throws {
        var ts = Data(repeating:0,count:376)
        ts[0] = 71; ts[188] = 71
        for prefix in [Data("GIF89a".utf8),Data(repeating:0,count:255)] {
            XCTAssertEqual(try HLSPlaybackPolicy.segment(prefix+ts),ts)
        }
        XCTAssertThrowsError(try HLSPlaybackPolicy.segment(Data(repeating:0,count:256)+ts))
        XCTAssertThrowsError(try HLSPlaybackPolicy.segment(Data("GIF89a".utf8)))
        XCTAssertFalse(HLSPlaybackPolicy.stalled(5.99,live:true))
        XCTAssertTrue(HLSPlaybackPolicy.stalled(6,live:true))
        XCTAssertFalse(HLSPlaybackPolicy.stalled(6,live:false))
        XCTAssertEqual(HLSPlaybackPolicy.concurrency,16)
        var gate = StallGate()
        for t in [0.0,3,5.9] {
            XCTAssertEqual(gate.sample(now:t,position:10,phase:.playing,hasBackup:true,live:true),.wait)
        }
        XCTAssertEqual(gate.sample(now:6,position:10,phase:.playing,hasBackup:true,live:true),.switchAt(10))
        let first = root.appendingPathComponent("a.m3u8"), next = root.appendingPathComponent("b.m3u8")
        XCTAssertTrue(HLSPlaybackPolicy.direct(first,live:true))
        XCTAssertFalse(HLSPlaybackPolicy.direct(first,live:false))
        var lines = LiveLineMetrics()
        lines.record(first,seconds:3); lines.record(next,seconds:1)
        XCTAssertEqual(lines.preferred([first,next,first]),[next,first])
    }

    func testLateQRIsNeverPublished() async {
        XCTAssertEqual(Set(Drive.primaryChinese),[.quark,.uc,.mobile_cloud,.tianyi_cloud,.xunlei,.pikpak])
        XCTAssertEqual(Set(Drive.secondaryGateways),[.aliyun,.baidu,.pan115,.pan123,.openlist])
        for selected: Drive in [.uc,.mobile_cloud,.tianyi_cloud,.xunlei,.quark] {
            let stale = UUID(), current = UUID()
            let late = Task { await Task.yield(); return stale }
            var visible = selected
            let received = await late.value
            if Drive.quark.acceptsCallback(received,current:current,selected:selected,cancelled:false) { visible = .quark }
            XCTAssertEqual(visible,selected)
            XCTAssertFalse(Drive.quark.acceptsCallback(stale,current:current,selected:selected,cancelled:false))
            XCTAssertFalse(selected.acceptsCallback(current,current:current,selected:selected,cancelled:true))
            XCTAssertTrue(selected.acceptsCallback(current,current:current,selected:selected,cancelled:false))
            XCTAssertFalse(selected.acceptsAuthorization(URL(string:"https://uop.quark.cn.invalid/test")!))
        }
    }

    func testPlaybackProfilePrefixesQueryAndRangeFallback() async throws {
        let trailing = try XCTUnwrap(URL(string:"https://media.invalid/emby/"))
        for base in [root,trailing] {
            try await checkPlayback(MediaCatalog(root:base,userID:"viewer",headers:catalog.headers,transport:mock))
        }
    }

    private func checkPlayback(_ catalog: MediaCatalog) async throws {
        for path in ["/videos/v/file","/emby/videos/v/file","videos/v/file"] {
            MockHTTP.reply = { request in
                let url = try XCTUnwrap(request.url)
                if url.path.hasSuffix("/PlaybackInfo") {
                    XCTAssertEqual(url.path,"/emby/Items/v/PlaybackInfo")
                    XCTAssertEqual(request.httpMethod,"POST")
                    XCTAssertEqual(url.query,"AutoOpenLiveStream=true&IsPlayback=true&UserId=viewer")
                    let body = try JSONSerialization.jsonObject(with:request.requestBytes()) as? ObjectMap
                    XCTAssertEqual(body?.mapAt("DeviceProfile").rows("DirectPlayProfiles").first?.str("Type"),"Video")
                    return Stub(#"{"MediaSources":[{"Id":"source","Container":"mp4","DirectStreamUrl":"\#(path)?sig=a%2Bb%2F%3D&n=2"}]}"#)
                }
                XCTAssertEqual(request.value(forHTTPHeaderField:"Range"),"bytes=0-3")
                if url.host == "cdn.invalid" {
                    XCTAssertNil(request.value(forHTTPHeaderField:"X-Emby-Token"))
                    XCTAssertEqual(url.query,"x=a%2Fb")
                    return Stub("data",code:206,["Content-Range":"bytes 0-3/90"])
                }
                XCTAssertEqual(request.value(forHTTPHeaderField:"X-Emby-Token"),"fixture-only")
                if url.path == "/emby/videos/v/file" {
                    XCTAssertEqual(url.query,"sig=a%2Bb%2F%3D&n=2")
                    return Stub(code:404)
                }
                XCTAssertEqual(url.path,"/emby/Videos/v/stream.mp4")
                XCTAssertEqual(url.query,"Static=true&MediaSourceId=source")
                return Stub(code:302,["Location":"https://cdn.invalid/file?x=a%2Fb"])
            }
            let stream = try await catalog.playback("v")
            XCTAssertEqual(stream.ticket.url.path,"/emby/videos/v/file")
            XCTAssertEqual(stream.ticket.url.query,"sig=a%2Bb%2F%3D&n=2")
            var statuses = [Int]()
            let (data,size) = try await RangedHTTP.read(stream.ticket,0..<4,transport:mock) { statuses.append($0) }
            XCTAssertEqual(statuses,[404,302,206])
            XCTAssertEqual(size,90)
            XCTAssertEqual(data,Data("data".utf8))
        }
    }

    func testPlaybackPreservesEscapesAndAuthority() async throws {
        let origin = "https://media.invalid"
        let prefix = "/proxy%2Ftenant//emby"
        let resource = "videos/a%2Fb%20c//file?sig=a%2Bb%2F%3D&n=2&n=1+x"
        let local = origin + prefix + "/" + resource
        let external = "https://cdn.invalid/" + resource
        for (path,direct,expected) in [
            ("",resource,origin+"/"+resource),
            (prefix+"/",resource,local),
            (prefix,"/"+resource,local),
            (prefix+"/",prefix+"/"+resource,local),
            (prefix,local,local),
            (prefix+"/","//cdn.invalid/"+resource,external),
            (prefix,external,external)
        ] {
            let base = try MediaServer.base(origin+path)
            let client = MediaCatalog(root:base,userID:"viewer",headers:catalog.headers,transport:mock)
            MockHTTP.reply = { request in
                let url = try XCTUnwrap(request.url)
                if url.path.hasSuffix("/PlaybackInfo") {
                    return Stub(#"{"MediaSources":[{"Id":"source","DirectStreamUrl":"\#(direct)"}]}"#)
                }
                XCTAssertEqual(url.absoluteString,expected)
                XCTAssertEqual(request.value(forHTTPHeaderField:"Range"),"bytes=4-6")
                XCTAssertEqual(request.value(forHTTPHeaderField:"X-Emby-Token"),expected == external ? nil:"fixture-only")
                return Stub("abc",code:206,["Content-Range":"bytes 4-6/7"])
            }
            let ticket = try await client.playback("v").ticket
            XCTAssertEqual(ticket.url.absoluteString,expected)
            if expected == external { XCTAssertNil(ticket.fallbackURL) }
            let (bytes,length) = try await RangedHTTP.read(ticket,4..<7,transport:mock)
            XCTAssertEqual(bytes,Data("abc".utf8))
            XCTAssertEqual(length,7)
        }
    }

    func testSparseViewsAndOnDemand() async throws {
        let views = (0..<25).map { ["Id":"v\($0)","Name":"Group"] }
        let bytes = try JSONSerialization.data(withJSONObject:["Items":views])
        for third in [true,false] {
            MockHTTP.reply = { req in
                let url = try XCTUnwrap(req.url)
                if url.path.hasSuffix("Views") { return Stub(String(decoding:bytes,as:UTF8.self)) }
                let q = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems
                let view = q?.first { $0.name=="ParentId" }?.value ?? ""
                XCTAssertEqual(q?.first { $0.name=="Limit" }?.value,"60")
                XCTAssertTrue(["v0","v1","v2","v3","v4","v5","v24"].contains(view))
                if view == "v2" { throw URLError(.timedOut) }
                if ["v0","v1","v24"].contains(view) || (third && view=="v5") {
                    return Stub(#"{"Items":[{"Id":"\#(view)","Name":"A","Type":"Movie"}]}"#)
                }
                return Stub(#"{"Items":[]}"#)
            }
            let first = try await catalog.initial()
            XCTAssertEqual(first.views.count,25)
            XCTAssertEqual(first.sections.compactMap { $0.view?.id },third ? ["v0","v1","v5"]:["v0","v1"])
            let tail = try await catalog.page(1,view:first.views.last?.id)
            XCTAssertEqual(tail.first?.id,"v24")
        }
    }

    func testAnonymousDiscoveryNeverLogsIn() async throws {
        var schemes = [String]()
        MockHTTP.reply = { req in
            XCTAssertEqual(req.url?.path,"/System/Info/Public")
            XCTAssertNil(req.httpBody)
            for key in ["Authorization","Cookie","X-Emby-Token","X-Emby-Authorization"] {
                XCTAssertNil(req.value(forHTTPHeaderField:key))
            }
            schemes.append(req.url?.scheme ?? "")
            if schemes.count == 1 { throw URLError(.secureConnectionFailed) }
            return Stub("{}")
        }
        let plain = try await MediaServer(transport:mock).discover("media.invalid:8096")
        XCTAssertEqual(schemes,["https","http"])
        XCTAssertThrowsError(try MediaServer.base(plain.absoluteString))
        let secure = try await MediaServer(transport:mock).discover("media.invalid:8096")
        XCTAssertEqual(secure.scheme,"https")
        XCTAssertEqual(schemes,["https","http","https"])
    }

    func testMultiLineDollarSeparatorsKeepBothFirstEpisodes() throws {
        let body = #"{"list":[{"vod_name":"沙丘","vod_play_url":"第01集$https://a.example/1.m3u8#第02集$https://a.example/2.m3u8$$$第01集$https://b.example/1.m3u8"}]}"#
        let rows = try importer.extract(Data(body.utf8),base:root)
        let urls = Set(rows.map(\.url.absoluteString))
        XCTAssertTrue(urls.contains("https://a.example/1.m3u8"))
        XCTAssertTrue(urls.contains("https://b.example/1.m3u8"))
        XCTAssertFalse(urls.contains { $0.hasPrefix("$") })
    }

    func testCompactNoticeKeepsOnDemandAlongsideAndroidAndLive() {
        let movie = TVBoxVideo(name:"沙丘",url:URL(string:"https://a.example/1.m3u8")!,drive:nil)
        let channel = TVBoxVideo(name:"CCTV1",url:URL(string:"https://a.example/live.m3u8")!,drive:nil,live:true)
        let mixed = TVBoxReport(videos:[movie,channel],android:2)
        XCTAssertTrue(mixed.compactNotice?.contains("已导入 1 部点播") == true)
        XCTAssertTrue(mixed.compactNotice?.contains("1 个直播频道") == true)
        XCTAssertTrue(mixed.compactNotice?.contains("另跳过 2 个安卓 JAR 站点") == true)
        let jarOnly = TVBoxReport(android:2)
        XCTAssertEqual(jarOnly.compactNotice,JSSpiderEngine.humanJarGuidance())
    }
}
