import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K

final class V31Tests: XCTestCase {
    private let cache = EngineCache(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    private let http = EngineHTTP(transport:mock)
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        try? FileManager.default.removeItem(at:cache.root)
        super.tearDown()
    }
    func testOrbitThresholdOrderingAndDepth() {
        XCTAssertEqual(NavigationOrbit.titles,["首页","片库","搜索","我的"])
        XCTAssertEqual(NavigationOrbit.stars.count,4)
        XCTAssertNil(NavigationOrbit.direction(x:16,y:0))
        XCTAssertNil(NavigationOrbit.direction(x:1,y:50))
        XCTAssertEqual(NavigationOrbit.direction(x:-17,y:-3),1)
        XCTAssertEqual(NavigationOrbit.direction(x:9,y:-20),2)
        XCTAssertEqual(NavigationOrbit.direction(x:42,y:3),3)
        XCTAssertEqual(NavigationOrbit.depth(-900),1)
        XCTAssertEqual(NavigationOrbit.depth(-120),0.5)
        XCTAssertEqual(NavigationOrbit.depth(40),0)
        let petals = NavigationOrbit.petals
        XCTAssertEqual(petals.count,5)
        for i in petals.indices {
            for j in petals.indices where i != j {
                XCTAssertGreaterThan(hypot(Double(petals[i].0-petals[j].0),Double(petals[i].1-petals[j].1)),44)
            }
        }
    }
    func testRestrainedCopyAndCustomControls() throws {
        #if os(Windows) || os(macOS)
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Prism4K")
        let files = try XCTUnwrap(FileManager.default.enumerator(at:root,includingPropertiesForKeys:nil))
        var count = 0
        for case let path as URL in files where path.pathExtension == "swift" {
            count += 1
            let body = try String(contentsOf:path,encoding:.utf8)
            for phrase in ["爆炸级","盲盒神片","洗白","虫洞跃迁","臻映","天花板","保底真","免费真","上拉弹出",
                           "影片服务","在线片库","127.0.0.1:8000","PrismAPI","TorrServer","MagnetBridge","磁力流式",
                           "tvbox/import","play/resolve","play/report","高级与网络服务","115 目录 ID","播放时显示实测参数",
                           "语言代码","forKey:\"service\"","forKey:\"magnet\"","forKey:\"torrServer\""] {
                XCTAssertFalse(body.contains(phrase),path.lastPathComponent)
            }
            XCTAssertNil(body.range(of:#"\b(Toggle|Slider|TabView)\s*\("#,options:.regularExpression))
        }
        XCTAssertGreaterThan(count,20)
        #endif
    }
    func testReleaseParsingAndCollisionIsolation() {
        let release = ReleaseName("The.Expanse.2015.S03E09.2160p.HDR10.Atmos.mkv")
        XCTAssertEqual(release.media,MediaKey(title:"The Expanse",year:2015,season:3,episode:9))
        XCTAssertEqual(release.tags,["2160p","HDR10","Atmos"])
        XCTAssertEqual(ReleaseName("三体 第1季第12集 4K.mp4").media.episode,12)
        var q = release.media
        q.episode = 10
        XCTAssertNotEqual(q.slot,release.media.slot)
        q = release.media; q.year = 2024
        XCTAssertNotEqual(q.slot,release.media.slot)
        q = release.media; q.season = 4
        XCTAssertNotEqual(q.slot,release.media.slot)
    }
    func testTMDBSeasonCreditsAndOfflineCache() async throws {
        let media = MediaKey(title:"Prism",year:2020,season:2,episode:4)
        MockHTTP.reply = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host,"api.themoviedb.org")
            if url.path == "/3/search/multi" {
                return Stub(#"{"results":[{"id":6,"media_type":"tv","name":"Prism","first_air_date":"2020-01-01"}]}"#)
            }
            if url.path == "/3/tv/6/season/2" { return Stub(#"{"episodes":[{"episode_number":4,"name":"Lights","still_path":"/four.jpg"}]}"#) }
            XCTAssertEqual(url.path,"/3/tv/6")
            return Stub(#"{"id":6,"name":"Prism","poster_path":"/poster.jpg","backdrop_path":"/wide.jpg","images":{"logos":[{"iso_639_1":"en","file_path":"/en.png"},{"iso_639_1":"zh","file_path":"/zh.png"}]},"credits":{"cast":[{"name":"A"}]}}"#)
        }
        let scraper = BuiltInTMDBScraper(key:"fixture",http:http,cache:cache)
        let details = try await scraper.scrape(media)
        XCTAssertTrue(details.logo_url?.hasSuffix("/zh.png") == true)
        XCTAssertTrue(details.backdrop_url?.contains("/w1280/") == true)
        XCTAssertEqual(details.cast?.first?.name,"A")
        XCTAssertEqual(details.seasons?.first?.episodes.first?.number,4)
        MockHTTP.reply = { _ in XCTFail("cache miss"); throw PrismError.denied }
        let offline = try await scraper.scrape(media)
        XCTAssertEqual(offline.id,details.id)
    }
    func testTVBoxDataOnlyAndFiltering() throws {
        let bytes = Data(##"{"sites":[{"type":3,"api":"csp_Unsafe","ext":"https://host.invalid/plugin.jar"}],"vod_list":[{"vod_name":"Prism 4K","vod_pic":"https://host.invalid/wrong.jpg","vod_play_url":"1$https://v.invalid/a.mp4#2$https://pan.quark.cn/s/share1#3$file:///etc/passwd#4$javascript:bad#5$https://host.invalid/a.js"}],"lives":[{"channels":[{"name":"News","urls":["https://v.invalid/news.m3u8"]}]}]}"##.utf8)
        let rows = try BuiltInTVBoxImporter(require4K:true).extract(bytes)
        XCTAssertEqual(rows.count,2)
        XCTAssertEqual(rows.last?.drive,.quark)
        XCTAssertEqual(try BuiltInTVBoxImporter(require4K:false).extract(bytes).count,3)
        XCTAssertNil(BuiltInTVBoxImporter.webURL("http://external.invalid/test.json"))
        XCTAssertNil(BuiltInTVBoxImporter.webURL("https://me:pw@host.invalid/test.json"))
    }
    func testTVBoxOnlyFetchesSubscriptionAndCatalog() async throws {
        var calls = [String]()
        MockHTTP.reply = { req in
            let path = try XCTUnwrap(req.url?.path)
            XCTAssertEqual(req.httpMethod,"GET")
            calls.append(path)
            switch path {
            case "/feed": return Stub(#"{"sites":[{"api":"https://site.invalid/api","type":1},{"type":3,"api":"https://site.invalid/script"}]}"#)
            case "/api": return Stub(#"{"list":[{"vod_name":"Test 2160p","vod_play_url":"https://v.invalid/film.mp4"}]}"#)
            default: throw PrismError.denied
            }
        }
        let importer = BuiltInTVBoxImporter(http:http)
        let rows = try await importer.load("https://site.invalid/feed")
        XCTAssertEqual(calls,["/feed","/api"])
        XCTAssertEqual(rows.count,1)
    }
    func testRealXMLAndSegmentSchemas() throws {
        let bili = CommentXML.read(Data(#"<i><d p="12.5,5,25,16711680">A &amp; B</d></i>"#.utf8))
        XCTAssertEqual(bili.first?.text,"A & B")
        XCTAssertEqual(bili.first?.colorRGB,0xff0000)
        XCTAssertEqual(bili.first?.mode,.top)
        let xml = "<danmu><bulletInfo><showTime>2.5</showTime><content>彩色</content><position>200</position><color>005599</color></bulletInfo></danmu>"
        let iq = CommentXML.read(Data(xml.utf8),offset:300)
        XCTAssertEqual(iq.first?.timeSec,302.5)
        XCTAssertEqual(iq.first?.mode,.bottom)
        XCTAssertEqual(iq.first?.colorRGB,0x005599)
        #if canImport(Compression)
        let packed = try XCTUnwrap(Data(base64Encoded:"eJxNzUsKgDAMRdEdmVLoQHhk7twN+KlYqInYiNtXEcXhgQsXYyfLzuj3nKM1MimjzHq0aYnsqwD6hEHFohhbLAZ6hVVLsqTC3jnQpyvPurFzIdT1nd8C/Uf0zE9n+i8G"))
        let unpacked = CommentXML.read(packed,offset:300)
        XCTAssertEqual(unpacked.first?.timeSec,302.5)
        XCTAssertEqual(unpacked.first?.colorRGB,0x005599)
        #endif
        let qq: ObjectMap = ["barrage_list":[["time_offset":"2550","content":"你好","content_style":##"{"position":2,"gradient_colors":["#FF4D6D","#ffffff"]}"##]]]
        let row = Comment.tencent(qq).first
        XCTAssertEqual(row?.colorRGB,0xff4d6d)
        XCTAssertEqual(row?.mode,.top)
        XCTAssertEqual(row?.timeSec,2.55)
        XCTAssertTrue(Comment.aggregated(["is_live":false,"comments":[["text":"demo","time_sec":1]]]).isEmpty)
        XCTAssertTrue(CommentXML.read(Data("<!DOCTYPE i><i/>".utf8)).isEmpty)
        XCTAssertNil(Comment(.nan,"scroll",0,"x","test"))
    }
    func testRejectTrailersUGCAndWrongSeason() {
        let key = MediaKey(title:"三体",year:2023,season:1,episode:2)
        for name in ["三体解说","三体预告","三体剪辑","三体第二季","三体Reaction"] {
            XCTAssertFalse(BuiltInDanmakuEngine.matches(name,key))
        }
        XCTAssertTrue(BuiltInDanmakuEngine.matches("<em>三体</em> 第一季",key))
        XCTAssertFalse(BuiltInDanmakuEngine.matches("三体",key,year:2021))
        let client = BuiltInDanmakuEngine()
        let site: ObjectMap = ["enName":"qq","episodeInfoList":[["id":"z1234567890","duration":1200,"title":"第2集"]]]
        let video: ObjectMap = ["title":"三体","year":2023,"typeName":"电视剧","episodeSites":[site]]
        func info(_ type: Int) -> ObjectMap {
            let row: ObjectMap = ["doc":["dataType":type],"videoInfo":video]
            return ["data":["normalList":["itemList":[row]]]]
        }
        XCTAssertNil(client.vid(info(1),key))
        XCTAssertEqual(client.vid(info(2),key),"z1234567890")
        let album: ObjectMap = ["channel":"电视剧","title":"三体","videos":[["number":"2","tvId":1234567,"duration":1800]]]
        XCTAssertEqual(client.iqiyiID(["data":["templates":[["albumInfo":album]]]],key)?.0,"1234567")
    }
    func testBuiltinCacheAndAggregatedEngine() async throws {
        let client = BuiltInDanmakuEngine(http:http,cache:cache,base:"https://danmu.test")
        MockHTTP.reply = { req in
            switch req.url?.path {
            case "/api/v2/search/episodes":
                return Stub(#"{"animes":[{"animeTitle":"PrismProbe (2024)【外语电影】from youku","episodes":[{"episodeId":"23","episodeNumber":"2"}]}]}"#)
            case "/api/v2/comment/23":
                return Stub(#"{"comments":[{"p":"4.5,4,16777215,[youku]","m":"Hi"}]}"#)
            default: return Stub("{}")
            }
        }
        let media = MediaKey(title:"PrismProbe",year:2024,season:1,episode:2)
        let rows = await client.load(media)
        XCTAssertEqual(rows.first?.source,"优酷")
        XCTAssertEqual(rows.first?.mode,.bottom)
        XCTAssertEqual(rows.first?.colorRGB,0xffffff)
        MockHTTP.reply = { _ in XCTFail("unexpected request"); throw PrismError.denied }
        let offline = await client.load(media)
        XCTAssertEqual(rows,offline)
        MockHTTP.reply = { _ in Stub("{}") }
        let reset = await BuiltInDanmakuEngine(http:http,cache:cache,base:"https://danmu.test").load(media,refresh:true)
        XCTAssertTrue(reset.isEmpty)
    }
    func testBusyFallbackAndDenseSampling() async throws {
        let engine = BuiltInDanmakuEngine(http:http,cache:cache,base:"https://danmu.test")
        MockHTTP.reply = { _ in Stub("{}",code:429) }
        let busy = await engine.prepare(MediaKey(title:"BusyProbe",episode:1))
        XCTAssertTrue(busy.busy)
        XCTAssertTrue(busy.rows.isEmpty)

        let dense = (0..<60_000).compactMap {
            Comment(Double($0/100),"scroll",$0 % 2 == 0 ? 0xff0000:0xffffff,"text\($0 % 900)","优酷")
        }
        let sampled = BuiltInDanmakuEngine.sample(dense)
        XCTAssertLessThanOrEqual(sampled.count,10_000)
        XCTAssertEqual(Set(sampled.map { "\(Int($0.timeSec/10)):\($0.text)" }).count,sampled.count)
        let firstWindow = sampled.filter { $0.timeSec < 10 }
        XCTAssertEqual(Set(firstWindow.map(\.text)).count,firstWindow.count)
        XCTAssertGreaterThan(sampled.count,Set(sampled.map(\.text)).count)
        XCTAssertTrue(Dictionary(grouping:sampled,by:{ Int($0.timeSec) }).values.allSatisfy { $0.count <= 14 })
        XCTAssertEqual(BuiltInDanmakuEngine.normalize("【qiyi】 第1集 正片 (2024)【电影】from youku").contains("第1集"),false)
        XCTAssertEqual(DanmuPlatform.name("[bilibili1]"),"B站")
        XCTAssertEqual(DanmuPlatform.name("[migu]"),"咪咕")
    }
    func testClockScrubCollisionAndPause() {
        let rows = [Comment(0,"scroll",0xFFFF00,"one","test")!,Comment(0.05,"scroll",0xFFFFFF,"two","test")!,
                    Comment(2,"5",0xFFFFFF,"fixed","test")!]
        var tracks = CommentScheduler()
        func tick(_ t: Double) {
            tracks.advance(t,comments:rows,screen:600,lines:1,speed:1,blockTop:false,blockBottom:false,measure:{ _ in 100 })
        }
        tick(0); tick(0.05)
        XCTAssertEqual(tracks.live.count,1)
        tick(0.05)
        XCTAssertEqual(tracks.live.first?.x(at:0.05,screen:600),595)
        tracks.seek(2,in:rows)
        XCTAssertTrue(tracks.live.isEmpty)
        tick(2)
        XCTAssertEqual(tracks.live.first?.comment.mode,.top)
        tick(10)
        XCTAssertTrue(tracks.live.isEmpty)
    }
    func testSubtitleRankAndWarmMount() async throws {
        XCTAssertGreaterThan(SubtitleLanguage.bilingual.score("中英",ext:"srt"),SubtitleLanguage.bilingual.score("简中",ext:"ass"))
        XCTAssertGreaterThan(SubtitleLanguage.bilingual.score("zh",ext:"ass"),SubtitleLanguage.bilingual.score("zh",ext:"srt"))
        let item = Selection(movie:Movie(tmdb_id:1,media_type:"movie",title:"Prism"))
        let client = BuiltInSubtitleEngine(openKey:"fixture",http:http,cache:cache)
        MockHTTP.reply = { req in
            switch req.url?.path {
            case "/api/v1/subtitles": return Stub(#"{"data":[{"attributes":{"language":"zh-cn","files":[{"file_name":"film.srt","file_id":1}]}}]}"#)
            case "/api/v1/download": return Stub(#"{"link":"https://dl.opensubtitles.org/film.srt"}"#)
            default: XCTAssertEqual(req.url?.host,"dl.opensubtitles.org")
            }
            return Stub("1\r\n00:00:00,000 --> 00:00:04,500\r\nPrism",["Content-Type":"text/srt"])
        }
        let result = await client.warm(item)
        let subtitle = try XCTUnwrap(result)
        try subtitle.select { command in command.first == "sub-add" && command.last == "select" }
        XCTAssertNotNil(client.cached(item.key))
        for mode in [SubtitleLanguage.bilingual,.english] {
            XCTAssertNil(BuiltInSubtitleEngine(language:mode,cache:cache).cached(item.key))
        }
    }
    func testSixOriginalShelvesAndRestrainedUnknownNames() {
        let names = ["正在热映","杜比精选","高分经典","热门剧集","动画","纪录片"]
        XCTAssertEqual(names.map(ShelfCopy.clean),names)
        XCTAssertEqual(ShelfCopy.clean("杜比视界影院天花板"),"杜比精选")
        XCTAssertEqual(ShelfCopy.clean("高分经典 · 爆炸级"),"高分经典")
        XCTAssertEqual(ShelfCopy.clean("她的电影节"),"她的电影节")
        XCTAssertTrue(BuiltInTMDBScraper.collections.contains { $0.0 == "高分经典" })
        XCTAssertFalse(BuiltInTMDBScraper.collections.contains { $0.0 == "杜比精选" })
    }
    func testCompactPanelKeepsBothControlRowsClear() {
        for h in [274.0,295,320,354,381,405,430,1024] {
            let card = ControlGeometry.height(h)
            XCTAssertTrue((150...256).contains(card))
            XCTAssertGreaterThanOrEqual(h-8-54-card-(8+40),14)
        }
    }
    func testPGCAnonymousSiteBoundaries() async throws {
        let client = Transport.AnonymousPGC(mock)
        defer { client.close() }
        var order = [String]()
        MockHTTP.reply = { req in
            let host = try XCTUnwrap(req.url?.host)
            order.append(host)
            XCTAssertNil(req.value(forHTTPHeaderField:"Authorization"))
            XCTAssertTrue(req.value(forHTTPHeaderField:"User-Agent")?.contains("Prism4K") == true)
            if host == "www.bilibili.com" { return Stub("",code:302,["Location":"https://m.bilibili.com/"]) }
            if host == "m.bilibili.com" { return Stub("ok") }
            return Stub("",code:412)
        }
        try await client.visit()
        await fails { try await client.json("https://api.bilibili.com/x/web-interface/search/type",[:]) }
        await fails { try await client.json("https://api.bilibili.com.invalid/x",[:]) }
        await fails { try await client.json("https://user@api.bilibili.com/x",[:]) }
        XCTAssertEqual(order,["www.bilibili.com","m.bilibili.com","api.bilibili.com"])
        MockHTTP.reply = { _ in Stub("",code:302,["Location":"https://unrelated.invalid/"]) }
        await fails { try await client.visit() }
    }
    func testLongSegmentPlanAndSafeNames() {
        XCTAssertEqual(SegmentFeed.plan(0),[])
        XCTAssertEqual(SegmentFeed.plan(3),[0,1,2])
        XCTAssertEqual(SegmentFeed.plan(17),Array(0..<17))
        for n in [21,35,86,347,2880] {
            let p = SegmentFeed.plan(n)
            XCTAssertEqual(p.count,20)
            XCTAssertEqual(Set(p).count,p.count)
            XCTAssertEqual(Array(p.prefix(4)),[0,1,2,3])
            XCTAssertEqual(p.last,n-1)
            for (a,b) in zip(p,p.dropFirst()) { XCTAssertLessThanOrEqual(b-a,(n-4+15)/16) }
        }
        XCTAssertTrue(SegmentFeed.validName("t/v1/30000/60000"))
        for bad in ["../secret","https://host/v","a//b","a%2Fb","a?b","a\\b","/v"] {
            XCTAssertFalse(SegmentFeed.validName(bad))
        }
    }
    func testOpeningThenSpreadAndPlaybackGap() async throws {
        let parts = (0..<347).map { SegmentFeed.Segment(start:Double($0)*30,name:"t/v1/"+String($0)) }
        let feed = SegmentFeed(platform:.tencent,id:"x1234567890",parts:parts)
        MockHTTP.reply = { req in
            let n = try XCTUnwrap(Int(req.url?.lastPathComponent ?? ""))
            return Stub("{\"barrage_list\":[{\"time_offset\":\(n*30000),\"content\":\"x\"}]}")
        }
        let start = await CommentTimeline(feeds:[feed]).fill(.opening,http:http)
        XCTAssertEqual(start.rows.map(\.timeSec),[0,30,60,90])
        let spread = await start.fill(.spread,http:http)
        XCTAssertEqual(spread.rows.count,20)
        XCTAssertEqual(spread.rows.last?.timeSec,10380)
        let restored = try JSONDecoder().decode(CommentTimeline.self,from:JSONEncoder().encode(spread))
        XCTAssertEqual(restored.feeds[0].needed(at:5195),[173,174])
        let sought = await restored.fill(.nearby(5195),http:http)
        XCTAssertEqual(sought.rows.count,22)
        XCTAssertTrue(sought.feeds[0].needed(at:5195).isEmpty)
        MockHTTP.reply = { _ in XCTFail("duplicate request"); throw PrismError.denied }
        let duplicate = await sought.fill(.nearby(5195),http:http)
        XCTAssertEqual(sought.rows,duplicate.rows)
        let stopped = Task {
            try? await Task.sleep(nanoseconds:10_000_000)
            return await sought.fill(.nearby(6200),http:http)
        }
        stopped.cancel()
        let after = await stopped.value
        XCTAssertEqual(sought.rows,after.rows)
    }
    func testLateIQAbsoluteSecondsAndInvalidNullReference() {
        let xml = "<danmu><bulletInfo><name>a&#0;</name><showTime>4801</showTime><content>晚场</content></bulletInfo></danmu>"
        let rows = CommentXML.read(Data(xml.utf8),offset:4800)
        XCTAssertEqual(rows.first?.timeSec,4801)
    }
    func testBudgetHonorsSparseEndAgainstOpeningFlood() {
        let early = (0..<600).map { Comment(Double($0)/100,"scroll",0,"x","test")! }
        let end = [Comment(5200,"scroll",0,"mid","test")!,Comment(10390,"scroll",0,"last","test")!]
        let sampled = CommentTimeline.balanced(early+early+end+end,limit:120)
        XCTAssertEqual(sampled.count,120)
        XCTAssertEqual(Set(sampled).count,120)
        XCTAssertEqual(sampled.suffix(2).map(\.text),["mid","last"])
    }
}
