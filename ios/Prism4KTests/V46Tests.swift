import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K

final class V46Tests: XCTestCase {
    let origin = URL(string:"https://media.invalid/folder/index.json")!
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        super.tearDown()
    }
    func testServerURLsAndConsent() throws {
        XCTAssertEqual(try MediaServer.base("media.invalid/prefix/").absoluteString,"https://media.invalid/prefix")
        XCTAssertThrowsError(try MediaServer.base("http://media.invalid"))
        XCTAssertEqual(try MediaServer.base("http://media.invalid",confirmed:true).scheme,"http")
        XCTAssertThrowsError(try MediaServer.base("media.invalid?query=1"))
        XCTAssertEqual(MediaServer.roots(try MediaServer.base("media.invalid/prefix/emby")).map(\.path),["/prefix/emby","/prefix"])
    }
    func testServerAuthUsesPrefixAndHeader() async throws {
        var count = 0
        MockHTTP.reply = { request in
            count += 1
            XCTAssertEqual(request.httpMethod,"POST")
            XCTAssertTrue(request.value(forHTTPHeaderField:"X-Emby-Authorization")?.hasPrefix("MediaBrowser Client=\"Prism\"") == true)
            XCTAssertNil(request.url?.query)
            if count == 1 { return Stub(code:404) }
            XCTAssertEqual(request.url?.path,"/prefix/emby/Users/AuthenticateByName")
            let result: ObjectMap = ["AccessToken":UUID().uuidString,"User":["Id":"demo"]]
            return Stub(String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self))
        }
        let session = try await MediaServer(transport:mock).login(base:MediaServer.base("media.invalid/prefix"),user:"demo",password:UUID().uuidString,device:"test",client:"Prism")
        XCTAssertEqual(session.userID,"demo")
        XCTAssertEqual(count,2)
    }
    func testNoAuthRetryOrForward() async {
        for code in [401,302,403] {
            var count = 0
            MockHTTP.reply = { _ in count += 1; return Stub(code:code,["Location":"https://next.invalid"]) }
            do {
                _ = try await MediaServer(transport:mock).login(base:origin,user:"demo",password:UUID().uuidString,device:"test",client:"Prism")
                XCTFail("not authenticated")
            } catch { if code == 401 { XCTAssertTrue((error as? MediaServerError)?.reason.contains("401") == true) } }
            XCTAssertEqual(count,1)
        }
    }
    func testBoundedTraversal() {
        var walk = DirectoryWalk<String>()
        for depth in 0...6 { walk.add("d\(depth)",depth:depth); walk.add("d\(depth)",depth:depth) }
        var depths = [Int]()
        while let (_,n) = walk.take() { depths.append(n) }
        XCTAssertEqual(depths,[0,1,2,3,4])
        for name in ["..","./","a/b","a\\b",""] { XCTAssertFalse(DirectoryWalk<String>.childName(name)) }
    }
    func testSeasonChapters() {
        let ep = EpisodeIndex.episode(number:2,title:"Episode",chapters:[["MarkerType":"IntroEnd","StartPositionTicks":20000000],["MarkerType":"CreditsStart","StartPositionTicks":"50000000"]])
        XCTAssertEqual(ep.intro_end_sec,2)
        XCTAssertEqual(ep.creditsStart,5)
        var a = Movie(tmdb_id:0,media_type:"tv",title:"Test")
        a.fileSeason = 2; a.fileEpisode = 2
        var b = a; b.fileSeason = 1
        XCTAssertEqual(EpisodeIndex.seasons([a,b,a]).map(\.number),[1,2])
    }
    func testCSVRelativeMixedEncoding() throws {
        let bytes = Data("节目,#genre#\nA,./中文%20 文件.m3u8#b.m3u8\nA,./b.m3u8".utf8)
        let rows = try BuiltInTVBoxImporter().extract(bytes,base:origin)
        XCTAssertEqual(rows.count,2)
        XCTAssertEqual(rows.first?.url.path,"/folder/中文  文件.m3u8")
        let channels = LiveChannelGuide.merge(rows.map { LiveChannelEntry(movieID:$0.name,video:$0) })
        XCTAssertEqual(channels.first?.sources.count,2)
        XCTAssertEqual(channels.first?.group,"节目")
    }
    func testCatalogQueryPagingAndIdentity() throws {
        let url = try BuiltInTVBoxImporter.catalogURL(origin,page:3,query:"沙丘 +")
        let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems
        XCTAssertEqual(items?.first { $0.name == "wd" }?.value,"沙丘 +")
        XCTAssertEqual(items?.first { $0.name == "pg" }?.value,"3")
        XCTAssertEqual(BuiltInTVBoxImporter.identity("https://MEDIA.invalid"),BuiltInTVBoxImporter.identity("https://media.invalid/"))
    }
    func testRedirectUsesOnlyTargetQuery() async throws {
        var count = 0
        MockHTTP.reply = { req in
            count += 1
            for name in ["Cookie","Authorization","X-Emby-Token","Referer"] { XCTAssertNil(req.value(forHTTPHeaderField:name)) }
            if count == 1 { return Stub(code:302,["Location":"https://cdn.invalid/a%20b?part=2"]) }
            XCTAssertEqual(req.url?.query,"part=2")
            return Stub("ok")
        }
        _ = try await SubscriptionHTTP(transport:mock).get(URL(string:"https://start.invalid/list?part=1")!)
        XCTAssertEqual(count,2)
        XCTAssertFalse(SubscriptionHTTP.publicIPv6("::1"))
        XCTAssertFalse(SubscriptionHTTP.publicIPv6("fe80::1"))
        XCTAssertFalse(SubscriptionHTTP.publicIPv6("::ffff:7f00:1"))
    }
    func testHLSKeyAndMapIsolation() throws {
        let sample = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"a.key\"\n#EXT-X-MAP:URI=\"a.mp4\"\n#EXTINF:4,\na.m4s\n#EXT-X-ENDLIST"
        var kinds = [String]()
        let data = try HLSManifest.rewrite(Data(sample.utf8),base:origin) { url,kind in
            kinds.append(kind.rawValue)
            XCTAssertEqual(url.host,self.origin.host)
            return "/opaque"
        }
        XCTAssertEqual(kinds,["key","map","segment"])
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("a.key"))
    }
    func testHLSBlocksExternalLocalResources() {
        for line in ["file:///test","#EXT-X-KEY:METHOD=AES-128,URI=\"file:///test\"","#EXT-X-MEDIA:URI=\"http://localhost/test\"","#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"a\"","#EXT-X-PART:URI=\"file:///test\"","data:text/html,abc"] {
            XCTAssertThrowsError(try HLSManifest.rewrite(Data(("#EXTM3U\n"+line+"\nseg.ts").utf8),base:origin) { _,_ in "/opaque" })
        }
    }
    func testASSAttachments() throws {
        let body = "[Script Info]\n[Events]\nDialogue: test\n[Fonts]\nfontname: A.ttf\n!!!!\n[Graphics]\nfilename: A.png\n!!!!"
        try SubtitleService.validate(Data(body.utf8),ext:"ass")
        XCTAssertThrowsError(try SubtitleService.validate(Data(body.replacingOccurrences(of:"A.ttf",with:"../A.ttf").utf8),ext:"ass"))
    }
    func testGestureCountAndMatch() {
        XCTAssertFalse(ViewerSettings.dismissal(x:200,y:200,dx:180,dy:2))
        XCTAssertTrue(ViewerSettings.dismissal(x:24,y:200,dx:180,dy:2))
        XCTAssertTrue(ViewerSettings.dismissal(x:120,y:20,dx:2,dy:150))
        XCTAssertFalse(ViewerSettings.counts(0,8,2).contains("部影片"))
        let media = MediaKey(title:"沙丘2",year:2024,season:nil,episode:nil)
        XCTAssertTrue(BuiltInDanmakuEngine.matches("沙丘：第二部",media,year:2023))
        XCTAssertFalse(BuiltInDanmakuEngine.matches("沙丘：第二部",media,year:2022))
    }
    func testSubscriptionDiagnostics() async {
        for value in ["198.18.0.1","198.19.255.254","::1"] {
            XCTAssertThrowsError(try SubscriptionHTTP.validateResolution(value)) {
                XCTAssertEqual($0 as? SubscriptionNetworkIssue,.resolution)
            }
        }
        XCTAssertTrue(SubscriptionNetworkIssue.resolution.message.contains("DNS"))
        XCTAssertThrowsError(try BuiltInTVBoxImporter().extract(Data("{".utf8))) {
            guard case PrismError.malformed = $0 else { XCTFail("expected syntax error"); return }
        }
        MockHTTP.reply = { _ in Stub(code:302,["Location":"http://localhost/private"]) }
        do {
            _ = try await SubscriptionHTTP(transport:mock).get(origin)
            XCTFail("unsafe redirect")
        } catch { XCTAssertEqual(error as? SubscriptionNetworkIssue,.redirect) }
        var report = TVBoxReport()
        report.issue = .resolution; report.unreadable = 1
        XCTAssertEqual(report.message,SubscriptionNetworkIssue.resolution.message)
    }
    func testKeylessSearchDoesNotCallMirrors() async {
        var count = 0
        MockHTTP.reply = { _ in count += 1; throw PrismError.denied }
        let scraper = BuiltInTMDBScraper(key:"",http:EngineHTTP(transport:mock))
        do { _ = try await scraper.search("Movie"); XCTFail("missing configuration") }
        catch { XCTAssertEqual(count,0) }
        XCTAssertFalse(BuiltInSeedCatalog.films.isEmpty)
    }
    func testProxyPlaceholderIsNotALiteralOrPrivateBypass() throws {
        let bounds = ["198.18.0.0","198.18.255.255","198.19.0.0","198.19.255.255"]
        for ip in bounds {
            XCTAssertTrue(AddressLookup.synthetic(ip))
            XCTAssertFalse(SubscriptionHTTP.publicIPv4(ip))
            XCTAssertNoThrow(try AddressLookup.validate(origin,answers:[ip]))
            XCTAssertThrowsError(try AddressLookup.validate(URL(string:"https://"+ip+"/index")!,answers:[ip]))
            XCTAssertThrowsError(try AddressLookup.validate(origin,answers:[ip,"10.0.0.1"]))
        }
        XCTAssertFalse(AddressLookup.synthetic("198.17.255.255"))
        XCTAssertFalse(AddressLookup.synthetic("198.20.0.0"))
        XCTAssertThrowsError(try AddressLookup.validate(origin,answers:[]))
        XCTAssertNoThrow(try AddressLookup.validate(origin,answers:["2600::1"]))
        for bad in ["::1","::ffff:7f00:1","fe80::1","fc00::1","169.254.1.1","127.0.0.1"] {
            XCTAssertThrowsError(try AddressLookup.validate(origin,answers:["2600::1",bad]))
        }
    }
    func testMediaViewsPagingLazySeriesAndStream() async throws {
        let client = MediaCatalog(root:try MediaServer.base("media.invalid/emby"),userID:"demo",
                                  headers:MediaServer.headers(device:"test",client:"Prism",token:UUID().uuidString),transport:mock)
        var calls = 0
        MockHTTP.reply = { req in
            calls += 1
            let url = try XCTUnwrap(req.url)
            let fields = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
            func field(_ name:String) -> String? { fields.first { $0.name == name }?.value }
            XCTAssertNotNil(req.value(forHTTPHeaderField:"X-Emby-Token"))
            XCTAssertNil(field("api_key"))
            switch url.path {
            case "/emby/Users/demo/Views":
                return Stub(#"{"Items":[{"Id":"lib","Name":"Library","CollectionType":"tvshows"},{"Id":"other","CollectionType":"music"}]}"#)
            case "/emby/Users/demo/Items":
                XCTAssertEqual(field("StartIndex"),"60")
                XCTAssertEqual(field("Limit"),"60")
                XCTAssertEqual(field("ParentId"),"lib")
                XCTAssertEqual(field("SearchTerm"),"电影")
                XCTAssertEqual(field("SortBy"),"DateCreated")
                XCTAssertEqual(field("SortOrder"),"Descending")
                XCTAssertEqual(field("IncludeItemTypes"),"Movie,Series")
                return Stub(#"{"Items":[{"Id":"show","Type":"Series","Name":"S"},{"Id":"e","Type":"Episode","Name":"E"}]}"#)
            case "/emby/Shows/show/Seasons":
                return Stub(#"{"Items":[{"Id":"season","IndexNumber":2}]}"#)
            case "/emby/Shows/show/Episodes":
                XCTAssertEqual(field("SeasonId"),"season")
                return Stub(#"{"Items":[{"Id":"e","IndexNumber":3,"Chapters":[{"MarkerType":"IntroEnd","StartPositionTicks":50000000}]}]}"#)
            case "/emby/Items/e/PlaybackInfo":
                XCTAssertEqual(req.httpMethod,"POST")
                XCTAssertEqual(field("UserId"),"demo")
                return Stub(#"{"MediaSources":[{"Id":"file","DirectStreamUrl":"/emby/s?part=4","MediaStreams":[{"Type":"Subtitle","Index":1,"Codec":"ass","IsExternal":true}]}]}"#)
            default: throw PrismError.denied
            }
        }
        let views = try await client.views()
        XCTAssertEqual(views.count,1)
        let movies = try await client.page(2,view:views.first?.id,search:"电影")
        XCTAssertEqual(movies.count,1)
        XCTAssertEqual(movies.first?.poster.path,"/emby/Items/show/Images/Primary")
        XCTAssertEqual(calls,2)
        let seasons = try await client.seasons("show")
        XCTAssertEqual(calls,3)
        let episodes = try await client.episodes("show",season:try XCTUnwrap(seasons.first))
        XCTAssertEqual(episodes.first?.intro_end_sec,5)
        XCTAssertEqual(calls,4)
        let media = try await client.playback(try XCTUnwrap(episodes.first?.serverID))
        XCTAssertEqual(media.ticket.url.query,"part=4")
        XCTAssertEqual(media.subtitles.first?.url.path,"/emby/Videos/e/file/Subtitles/1/Stream.ass")
        XCTAssertEqual(calls,5)
    }
    func testServerRedirectKeepsRangeNeverAuth() async throws {
        var calls = 0
        let headers = MediaServer.headers(device:"test",client:"Prism",token:UUID().uuidString)
        let ticket = DirectStreamTicket(url:origin,headers:headers,privateOrigin:origin)
        MockHTTP.reply = { req in
            calls += 1
            XCTAssertEqual(req.value(forHTTPHeaderField:"Range"),"bytes=4-6")
            if calls == 1 {
                XCTAssertNotNil(req.value(forHTTPHeaderField:"X-Emby-Token"))
                return Stub(code:302,["Location":"https://edge.invalid/a?part=4"])
            }
            for key in ["X-Emby-Token","X-Emby-Authorization","X-Plex-Token","Authorization","Referer","Cookie"] {
                XCTAssertNil(req.value(forHTTPHeaderField:key))
            }
            if calls == 2 { return Stub(code:307,["Location":"/b?part=5"]) }
            XCTAssertEqual(req.url?.query,"part=5")
            return Stub("abc",code:206,["Content-Range":"bytes 4-6/7"])
        }
        let result = try await RangedHTTP.read(ticket,4..<7,transport:mock)
        XCTAssertEqual(result.1,7)
        XCTAssertEqual(calls,3)
    }
    func testMediaRefusesPrivateRedirectOrCredentialEcho() async throws {
        let token = UUID().uuidString
        let fields = MediaServer.headers(device:"test",client:"Prism",token:token)
        for link in ["https://localhost/a","https://edge.invalid/a?api_key=x","https://edge.invalid/a?auth="+token,
                     "http://edge.invalid/a","https://edge.invalid/"+token] {
            XCTAssertFalse(RangedHTTP.publicDestination(try XCTUnwrap(URL(string:link)),from:origin,fields:fields))
        }
        let client = MediaCatalog(root:origin,userID:"",headers:fields,transport:mock)
        MockHTTP.reply = { _ in Stub(#"{"MediaSources":[{"Id":"movie","DirectStreamUrl":"file:///local"}]}"#) }
        let media = try await client.playback("video")
        XCTAssertTrue(media.ticket.url.path.hasSuffix("/Videos/video/stream"))
        XCTAssertTrue(origin.sameServer(media.ticket.url))
        MockHTTP.reply = { _ in Stub(code:401) }
        do { _ = try await client.playback("video"); XCTFail("Denied") } catch MediaServerError.credentials {}
    }
    func testFuzzyTitleRankingDoesNotCrossSequels() {
        let media = MediaKey(title:"沙丘2",year:2024,season:nil,episode:nil)
        let movies = [
            Movie(tmdb_id:1,media_type:"movie",title:"沙丘",year:2024),
            Movie(tmdb_id:2,media_type:"movie",title:"沙丘：第二部",year:2024)
        ]
        XCTAssertEqual(BuiltInTMDBScraper.best(movies,for:media)?.tmdb_id,2)
        XCTAssertGreaterThan(BuiltInTMDBScraper.score("银河之旅：归途","银河之旅"),0.9)
        XCTAssertGreaterThan(BuiltInTMDBScraper.score("Interstelar","Interstellar"),0.9)
        XCTAssertEqual(BuiltInTMDBScraper.score("银河之旅归途2","银河之旅归途3"),0)
    }
    func testSettingsRoundTripAndPasscodeSeparation() throws {
        let key = UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey:key) }
        ViewerSettings.write(1.25,key)
        XCTAssertEqual(ViewerSettings.read(Double.self,key),1.25)
        let pass = String(UUID().uuidString.prefix(4))
        let input = try XCTUnwrap(URL(string:"https://media.invalid/demo?pwd="+pass))
        XCTAssertEqual(BuiltInTVBoxImporter.passcode(input),pass)
        XCTAssertNil(BuiltInTVBoxImporter.passcode(origin))
    }
    func testBoundedProgressive200AndHeaderIsolation() async throws {
        MockHTTP.reply = { req in
            XCTAssertNil(req.value(forHTTPHeaderField:"Authorization"))
            return Stub("media")
        }
        let input = try await SubscriptionMedia.progressive(origin,client:SubscriptionHTTP(transport:mock))
        let file = try XCTUnwrap(input.file)
        XCTAssertEqual(file.size,5)
        let part = try await file.fetch(1..<4)
        XCTAssertEqual(part,Data("edi".utf8))
    }
    func testRejectAmbiguousPlaylistURI() {
        let media = "#EXTM3U\n#EXT-X-MAP:URI=\"valid.mp4\",URI =\"file:///bad\"\nx.ts"
        XCTAssertThrowsError(try HLSManifest.rewrite(Data(media.utf8),base:origin) { _,_ in "/mapped" })
    }
}
