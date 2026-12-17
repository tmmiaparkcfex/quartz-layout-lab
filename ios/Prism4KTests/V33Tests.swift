import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(iOS) && !SWIFT_PACKAGE
import UIKit
#endif
@testable import Prism4K

final class V33Tests: XCTestCase {
    private let http = EngineHTTP(transport:mock)
    private let base = URL(string:"https://feed.invalid/folder/list.json")!
    private var importer: BuiltInTVBoxImporter { BuiltInTVBoxImporter(http:http) }
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        super.tearDown()
    }

    func testNewwexStructureAndDefaultFilter() async throws {
        // Shape captured from the public subscription. No upstream identifiers,
        // tickets, scraper code, playlist addresses, or channel URLs in fixtures.
        let sites = (0..<97).map { ["key":"k\($0)","name":"站点","type":3,"api":"csp_Example",
                                     "indexs":1,"searchable":1,"quickSearch":1,"filterable":1,"ext":"skip.jar"] as ObjectMap }
        let lives: [ObjectMap] = [
            ["name":"A","type":0,"url":"./a.m3u","playerType":1],
            ["name":"B","type":0,"url":"http://live.invalid/list.php","playerType":1,"ua":"ignore"]
        ]
        let fixture: ObjectMap = ["spider":"ignore.jar","wallpaper":"ignore","logo":"ignore","sites":sites,
                                  "parses":[],"doh":[],"rules":[],"ads":[],"lives":lives,"headers":["Cookie":"ignore"]]
        let bytes = try JSONSerialization.data(withJSONObject:fixture)
        let raw = String(decoding:bytes,as:UTF8.self)
        MockHTTP.reply = { req in
            XCTAssertEqual(req.value(forHTTPHeaderField:"User-Agent"),"okhttp/3.15")
            XCTAssertNil(req.value(forHTTPHeaderField:"Cookie"))
            XCTAssertNil(req.value(forHTTPHeaderField:"Authorization"))
            XCTAssertEqual(req.timeoutInterval,8)
            switch req.url?.path {
            case "/folder/list.json": return Stub(raw)
            case "/folder/a.m3u":
                return Stub("#EXTM3U\r\n#EXTINF:-1 tvg-logo=\"../a.png\",One\r\n./one.m3u8\r\n#EXTINF:-1,dup\r\n./one.m3u8")
            case "/list.php":
                return Stub("#EXTM3U\n#EXTINF:-1,Two\nhttp://video.invalid/two\n#EXTINF:-1,LAN\nhttp://127.0.0.1/forbidden")
            default: XCTFail("unexpected fetch"); throw PrismError.denied
            }
        }
        let result = try await importer.report(base.absoluteString)
        XCTAssertEqual(result.android,97)
        XCTAssertEqual(result.lives,2)
        XCTAssertEqual(result.fetched,2)
        XCTAssertEqual(result.videos.map(\.name),["One","Two"])
        XCTAssertTrue(result.videos.allSatisfy(\.live))
        XCTAssertEqual(result.videos.first?.logo?.absoluteString,"https://feed.invalid/a.png")
        XCTAssertEqual(result.videos.first?.url.path,"/folder/one.m3u8")
        XCTAssertEqual(result.skipped,2)
        XCTAssertTrue(result.message.contains("未验证播放"))
        XCTAssertFalse(result.message.contains("invalid"))
    }

    func testStringAwareCommentsXMLAndHLS() throws {
        let json = #"""
        /* not a script */ { videos:[
            {title:'Line // one /* two */',url:"https://movie.invalid/a.mp4?path=http://x/*a*/"}, // comment
            {"name":"Quote \"//x", "url":"b.mov"},], }
        """#
        let items = try importer.extract(Data(json.utf8),base:base)
        XCTAssertEqual(items.count,2)
        XCTAssertEqual(items.first?.name,"Line // one /* two */")
        XCTAssertTrue(items.first?.url.absoluteString.contains("http://x/*a*/") == true)
        XCTAssertEqual(items.last?.url.path,"/folder/b.mov")
        XCTAssertThrowsError(try importer.extract(Data("[]/*incomplete".utf8)))
        let xml = "<rss><list><video><name>A &amp; B</name><dl><dd><![CDATA[1$../a.mp4#2$../b.mp4]]></dd></dl></video></list></rss>"
        let result = try importer.extract(Data(xml.utf8),base:base)
        XCTAssertEqual(result.map(\.name),["A & B 第1集","A & B 第2集"])
        XCTAssertEqual(result.first?.url.path,"/a.mp4")
        let xxe = "<!DOCTYPE rss [<!ENTITY x SYSTEM 'file:///test'>]><rss>&x;</rss>"
        XCTAssertThrowsError(try importer.extract(Data(xxe.utf8)))
        let hls = Data("#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXTINF:4.5,\nseg.ts\n#EXT-X-ENDLIST".utf8)
        XCTAssertTrue(try importer.extract(hls).isEmpty)
        let playlist = try importer.extract(hls,base:base)
        XCTAssertEqual(playlist.map(\.url),[base])
        XCTAssertTrue(playlist.first?.playlist == true)
        XCTAssertThrowsError(try importer.extract(Data(repeating:32,count:BuiltInTVBoxImporter.cap+1)))
        XCTAssertThrowsError(try importer.extract(Data(String(repeating:"[",count:50).utf8)))
    }

    func testCMSAndT4BoundedFailureIsolation() async throws {
        MockHTTP.reply = { req in
            XCTAssertTrue(req.url?.query?.contains("ac=detail") == true)
            switch req.url?.path {
            case "/zero": return Stub("<rss><video><name>XML</name><dd>movie.mkv</dd></video></rss>")
            case "/one": return Stub(#"{"list":[{"vod_name":"Mac","vod_play_url":"1$./a.mp4"}]}"#)
            case "/four": return Stub(#"{"data":[{"name":"T4","url":"https://v.invalid/one.m3u8"}]}"#)
            case "/bad": return Stub("bad",code:503)
            case "/loop": return Stub(#"{"sites":[{"type":1,"api":"https://site.invalid/loop"}]}"#)
            default: XCTFail("unexpected call"); throw PrismError.denied
            }
        }
        let raw = """
        {"sites":[{"api":"http://site.invalid/zero","type":0},{"api":"https://site.invalid/one","type":1},
        {"api":"http://site.invalid/four","type":4},{"api":"https://site.invalid/bad","type":1},
        {"api":"https://site.invalid/loop","type":1},{"api":"https://site.invalid/evil.js","type":4}]}
        """
        let result = try await importer.report(raw)
        XCTAssertEqual(result.videos.map(\.name),["XML","Mac 第1集","T4"])
        XCTAssertEqual(result.failed,1)
        XCTAssertEqual(result.fetched,4)
        XCTAssertEqual(result.skipped,2)
        let empty = try await importer.report(#"{"sites":[{"type":3,"api":"csp_Skip"}]}"#)
        XCTAssertTrue(empty.videos.isEmpty)
        XCTAssertEqual(empty.android,1)
        XCTAssertTrue(empty.message.contains("未发现"))
    }

    func testQuotedEXTINFAndChildDiagnostics() async throws {
        MockHTTP.reply = { req in
            XCTAssertEqual(req.url?.scheme,"https")
            XCTAssertNil(req.value(forHTTPHeaderField:"Cookie"))
            switch req.url?.path {
            case "/catalog":
                return Stub(#"{"lives":["a.m3u","b.m3u","c.m3u"]}"#)
            case "/a.m3u":
                return Stub("#EXTM3U\n#EXTINF:-1 tvg-logo=\"a,b.png\" group-title='North,East',News, HD\nHTtPs://cdn.invalid/a.m3u8")
            case "/b.m3u": return Stub("not json")
            case "/c.m3u": return Stub("",code:503)
            default: XCTFail("unexpected child or media request"); throw PrismError.denied
            }
        }
        let report = try await importer.report("HtTpS://feed.invalid/catalog")
        XCTAssertEqual(report.fetched,1)
        XCTAssertEqual(report.unreadable,1)
        XCTAssertEqual(report.malformed,1)
        XCTAssertEqual(report.failed,2)
        XCTAssertEqual(report.videos.map(\.name),["News, HD"])
        XCTAssertEqual(report.videos.first?.logo?.lastPathComponent,"a,b.png")
        XCTAssertEqual(report.videos.first?.url.scheme,"https")
        XCTAssertTrue(report.message.contains("读取失败 1 个，格式错误 1 个"))
        XCTAssertFalse(report.message.contains("invalid"))
    }

    func testExpiredArtworkCannotReplaceOfflineSeed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let cache = EngineCache(root:root)
        let scraper = BuiltInTMDBScraper(key:"fixture",http:http,cache:cache)
        let link = "https://image.tmdb.org/t/p/w780/no-cover.jpg"
        let film = Movie(tmdb_id:55,media_type:"movie",title:"Cached",poster_url:link)
        cache.save([film],"MetadataCache/shelf-0.json")
        MockHTTP.reply = { _ in throw PrismError.denied }
        let missing = await scraper.collection(0)
        XCTAssertNil(missing)
        try cache.write(Data("invalid JPEG".utf8),"MetadataCache/Art/"+link.fingerprint)
        let corrupt = await scraper.collection(0)
        XCTAssertNil(corrupt)
        let stored: [Movie]? = cache.load("MetadataCache/shelf-0.json")
        XCTAssertEqual(stored?.first?.id,film.id)
        MockHTTP.reply = { _ in Stub(#"{"results":[{"id":123,"title":"Recovered","poster_path":"/p.jpg"}]}"#) }
        let online = await scraper.collection(0)
        XCTAssertEqual(online?.items.first?.title,"Recovered")
    }

    func testIsolatedHTTPRedirectAndWire() async throws {
        for host in ["localhost","[::1]","[::ffff:127.0.0.1]","192.168.1.1","172.16.0.1","127.1","127.0.0.2",
                     "10.0.0.1","0177.0.0.1","2130706433","0x7f000001","169.254.169.254","a.local","foo.localhost"] {
            XCTAssertNil(SubscriptionHTTP.resolve("http://\(host)/test",from:nil))
        }
        MockHTTP.reply = { request in
            XCTAssertEqual(request.url?.host,"feed.invalid")
            return Stub("",code:302,["Location":"https://127.0.0.1/private"])
        }
        await fails { try await self.importer.load(self.base.absoluteString) }
        await fails { try await self.http.bytes("http://external.invalid/list") }
        let body = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nfoo\r\n2\r\nba\r\n0\r\n\r\n".utf8)
        XCTAssertEqual(try SubscriptionWire.decode(body,url:base,limit:5).data,Data("fooba".utf8))
        XCTAssertThrowsError(try SubscriptionWire.decode(body,url:base,limit:4))
        let truncated = Data("HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nabc".utf8)
        XCTAssertThrowsError(try SubscriptionWire.decode(truncated,url:base,limit:12))
    }

    func testScopedHLSRequestsAndRange() async throws {
        MockHTTP.reply = { req in
            switch req.url?.path {
            case "/folder/list.json": return Stub("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=400\nchild.m3u8")
            case "/folder/child.m3u8": return Stub("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:5,\n1.ts\n#EXT-X-ENDLIST")
            case "/folder/1.ts": return Stub("packet")
            case "/direct": return Stub("x",code:206,["Content-Range":"bytes 0-0/10"])
            case "/evil": return Stub("#EXTM3U\n#EXTINF:4,\nhttp://10.1.1.1/x\n#EXT-X-ENDLIST")
            default: XCTFail("unexpected media request"); throw PrismError.denied
            }
        }
        let client = SubscriptionHTTP(transport:mock)
        let stream = SubscriptionMedia(base,client:client)
        let packet = try await stream.next()
        XCTAssertEqual(packet,Data("packet".utf8))
        let end = try await stream.next()
        XCTAssertTrue(end.isEmpty)
        let bad = SubscriptionMedia(URL(string:"https://feed.invalid/evil")!,client:client)
        await fails { try await bad.next() }
        let input = try await SubscriptionMedia.progressive(URL(string:"http://feed.invalid/direct")!,client:client)
        XCTAssertEqual(input.file?.size,10)
        XCTAssertTrue(input.subscription)
    }

    @MainActor func testColdSeedAndDamagedCacheAndPublicFallback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let cache = EngineCache(root:root)
        let disk = HomeSnapshot(cache:cache,service:"test")
        let feed = HomeFeed(seed:BuiltInSeedCatalog.home)
        let seed = BuiltInSeedCatalog.films
        XCTAssertEqual(Set(seed.map(\.id)).count,12)
        XCTAssertEqual(BuiltInSeedCatalog.names.count,12)
        #if os(iOS) && !SWIFT_PACKAGE
        let mark = try XCTUnwrap(UIImage(named:"TMDBMark"))
        XCTAssertGreaterThan(mark.size.width,mark.size.height)
        #endif
        XCTAssertTrue(seed.contains { $0.media_type == "tv" })
        for movie in seed {
            XCTAssertTrue(movie.referenceOnly && movie.year != nil && movie.rating != nil && movie.genres?.isEmpty == false)
            #if os(iOS) && !SWIFT_PACKAGE
            let image = try XCTUnwrap(UIImage(named:try XCTUnwrap(movie.poster_url)+".jpg"))
            XCTAssertEqual(image.cgImage?.width,414)
            XCTAssertGreaterThan(ArtworkCache.colors(image).count,1)
            #endif
        }
        for damaged in [false,true] {
            if damaged { try cache.write(Data("{".utf8),HomeSnapshot.path) }
            feed.restore(disk) { home,offline in
                XCTAssertTrue(offline)
                XCTAssertEqual(home.hero_banners.first?.title,"星际穿越")
                XCTAssertEqual(home.shelves.flatMap(\.items).count,12)
            }
        }
        MockHTTP.reply = { req in
            XCTAssertEqual(req.timeoutInterval,8)
            XCTAssertNil(req.value(forHTTPHeaderField:"Authorization"))
            XCTAssertFalse(req.url?.query?.contains("api_key") == true)
            return Stub(#"{"subjects":[{"title":"Test","rate":"8.8","id":"157336","cover":"https://img9.doubanio.com/view/photo/x.jpg"},{"title":"skip","id":"3","cover":"https://evil.invalid/view/photo/x.jpg"}]}"#)
        }
        let source = PublicDiscovery(http:http)
        await feed.refresh(disk,server:{ nil },collection:{ _ in nil },discovery:{ await source.hot($0) }) { home,_ in
            XCTAssertFalse(home.shelves.isEmpty)
        }
        let fresh = try XCTUnwrap(disk.read())
        let movie = try XCTUnwrap(fresh.hero_banners.first)
        XCTAssertEqual(movie.id,"douban-movie-157336")
        XCTAssertTrue(movie.referenceOnly)
        XCTAssertEqual(movie.tmdb_id,0)
        XCTAssertEqual(movie.rating,8.8)
        XCTAssertTrue(fresh.shelves.flatMap(\.items).contains { $0.id == "douban-tv-157336" })
        XCTAssertTrue(fresh.shelves.flatMap(\.items).contains { $0.poster_url == "prism-art-0" })
        await fails { try await service.detail(movie) }
        await fails { try await service.resolve(ResolveRequest(item:Selection(movie:movie),providers:[])) }
        await feed.refresh(disk,server:{ nil },collection:{ _ in nil }) { home,_ in
            XCTAssertEqual(home.hero_banners.first?.id,movie.id)
        }
    }
}
