import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K

final class V461Tests: XCTestCase {
    private typealias Engine = BuiltInDanmakuEngine
    private let cache = EngineCache(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    private let media = MediaKey(title:"Prism",year:2024,season:1,episode:2)
    private var engine: Engine { Engine(http:EngineHTTP(transport:mock),cache:cache,base:"https://danmu.test/fixture/") }
    private let search = #"""
    {"data":{"animes":[
    {"animeTitle":"Prism (2024) from youku","episodes":[{"episodeNumber":2,"episodeId":"B"}]},
    {"animeTitle":"Prism (2024) from qq","episodes":[{"episodeNumber":1,"episodeId":"wrong"},{"episodeNumber":2,"episodeId":"A"}]},
    {"animeTitle":"Prism (2024) from qq","episodes":[{"episodeNumber":2,"episodeId":"duplicate"}]},
    {"animeTitle":"Prism (2024) from migu","episodes":[{"episodeNumber":2,"episodeId":"../bad"}]},
    {"animeTitle":"Prism 第二季 from iqiyi","episodes":[{"episodeNumber":2,"episodeId":"other"}]},
    {"animeTitle":"Prism Extra from youku","episodes":[{"episodeNumber":2,"episodeId":"C"}]}
    ]}}
    """#
    private let detail = #"{"comments":[{"p":"0.1,1,16777215,[qq]","m":"one"},{"p":"9.9,1,5,[qq]","m":"ONE"},{"p":"10,1,4,[qq]","m":"one"}]}"#

    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        try? FileManager.default.removeItem(at:cache.root)
        super.tearDown()
    }

    func testUnconfiguredInvalidAndForeignBasesNeverSend() async {
        MockHTTP.reply = { _ in XCTFail("unexpected network"); throw PrismError.denied }
        for raw in [nil,"","https://danmu.test//","https://danmu.test/path/other","https://danmu.test/..",
                    "https://danmu.test/a%2fb","https://danmu.test/a?b","https://user@danmu.test/x","https://else.invalid/x"] {
            let client = Engine(http:EngineHTTP(transport:mock),cache:cache,base:raw)
            XCTAssertFalse(client.available)
            let result = await client.prepare(media)
            XCTAssertTrue(result.rows.isEmpty)
        }
        XCTAssertFalse(Engine(base:"https://danmu.test/fixture").available)
        let result = await engine.loadCandidate(.init(id:"../../bad",title:"Prism",platform:"腾讯"),media:media)
        XCTAssertTrue(result.rows.isEmpty)
    }

    func testWindowColorTimeOrderAndCaps() {
        func row(_ time: Double,_ text: String,_ color: Int = 0xffffff) -> Comment {
            Comment(time,"1",color,text,"test")!
        }
        let values = [row(9.999,"A b",3),row(0,"ab"),row(10,"AB"),row(19.999,"a b"),row(20,"ab")]
        XCTAssertEqual(Engine.sample(values),[values[0],values[2],values[4]])
        let burst = (0..<30).map { row(Double($0)/100,"r\($0)") } + [row(0.99,"last",7)]
        let batch = Engine.sample(burst)
        XCTAssertEqual(batch.count,14)
        XCTAssertEqual(batch.last?.colorRGB,7)
        let dense = (0..<10_500).map { row(Double($0),"r\($0)") }
        let long = Engine.sample(dense+[row(1.1,"special",8)])
        XCTAssertEqual(long.count,10_000)
        XCTAssertTrue(long.contains(where:{ $0.colorRGB == 8 }))
        XCTAssertEqual(long.map(\.timeSec),long.map(\.timeSec).sorted())
    }

    func testAutomaticIndexSwitchCacheExpiryAndEpisodeIsolation() async throws {
        let old = CommentTimeline(rows:[Comment(0,"1",1,"legacy","old")!])
        cache.save(old,"Danmaku/v4-\(media.slot).json")
        var paths = [String]()
        MockHTTP.reply = { [search,detail] req in
            let path = try XCTUnwrap(req.url?.path)
            paths.append(path)
            XCTAssertNil(req.value(forHTTPHeaderField:"Authorization"))
            return Stub(path.hasSuffix("episodes") ? search : detail)
        }
        let first = await engine.prepare(media)
        XCTAssertEqual(first.picks.map(\.id),["A","B"])
        XCTAssertEqual(first.selected?.platform,"腾讯")
        XCTAssertEqual(first.inputCount,3)
        XCTAssertEqual(first.rows.count,2)
        XCTAssertEqual(paths,["/fixture/api/v2/search/episodes","/fixture/api/v2/comment/A"])
        let second = try XCTUnwrap(first.picks.last)
        let switched = await engine.loadCandidate(second,media:media)
        XCTAssertEqual(switched.selected,second)
        XCTAssertEqual(paths.count,3)
        XCTAssertEqual(paths.last,"/fixture/api/v2/comment/B")
        let cached = await engine.prepare(media)
        XCTAssertEqual(cached.picks,first.picks)
        XCTAssertEqual(cached.rows,first.rows)
        _ = await engine.loadCandidate(second,media:media)
        XCTAssertEqual(paths.count,3)
        let files = try FileManager.default.contentsOfDirectory(atPath:cache.url("Danmaku").path)
        for file in files {
            XCTAssertFalse(file.contains("fixture"))
            if var saved: CommentTimeline = cache.load("Danmaku/"+file), saved.selected == second {
                saved.cachedAt = Date(timeIntervalSinceNow:-86401)
                cache.save(saved,"Danmaku/"+file)
            }
        }
        _ = await engine.loadCandidate(second,media:media)
        XCTAssertEqual(paths.count,4)
        var next = media
        next.episode = 3
        _ = await engine.loadCandidate(second,media:next)
        XCTAssertEqual(paths.count,5)
        next.title = "Other"
        _ = await engine.loadCandidate(second,media:next)
        XCTAssertEqual(paths.count,6)
    }

    func testManualSingleSearchAndSelectionWithoutResearch() async throws {
        var calls = 0
        MockHTTP.reply = { [search,detail] req in
            calls += 1
            let url = try XCTUnwrap(req.url)
            if calls == 1 {
                XCTAssertEqual(url.path,"/fixture/api/v2/search/episodes")
                XCTAssertEqual(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems,
                               [URLQueryItem(name:"anime",value:"P + 光")])
                return Stub(search)
            }
            XCTAssertEqual(url.path,"/fixture/api/v2/comment/B")
            return Stub(detail)
        }
        let picks = try await engine.searchCandidates(" P + 光 ",season:1,episode:2)
        XCTAssertEqual(calls,1)
        XCTAssertEqual(picks.map(\.id),["A","B","C"])
        let pick = try XCTUnwrap(picks.first(where:{ $0.id == "B" }))
        XCTAssertEqual(Engine.siblings(of:pick,in:picks).map(\.id),["A","B"])
        let result = await engine.loadCandidate(pick,media:media)
        XCTAssertEqual(result.selected,pick)
        XCTAssertEqual(calls,2)
    }

    func testBusyRedirectAndOversizeDoNotPoisonExistingCache() async throws {
        var calls = 0
        MockHTTP.reply = { [search,detail] req in
            calls += 1
            switch calls {
            case 1: return Stub(search)
            case 2: return Stub(detail)
            case 3: return Stub(code:429)
            case 4: return Stub(code:302,["Location":"https://else.invalid/"])
            case 5: return Stub(detail,code:200,["Content-Length":String(Engine.maxBytes+1)])
            default: throw PrismError.denied
            }
        }
        let first = await engine.prepare(media)
        let pick = try XCTUnwrap(first.picks.last)
        let busy = await engine.loadCandidate(pick,media:media)
        XCTAssertTrue(busy.busy)
        for _ in 0..<2 {
            let bad = await engine.loadCandidate(pick,media:media)
            XCTAssertTrue(bad.rows.isEmpty)
        }
        let original = await engine.prepare(media)
        XCTAssertEqual(calls,5)
        XCTAssertEqual(original.rows,first.rows)
        XCTAssertEqual(original.selected,first.selected)
    }

    func testCancelledSearchDoesNotFetchOrPublishDetail() async {
        let started = expectation(description:"request started")
        MockHTTP.reply = { [search] req in
            XCTAssertEqual(req.url?.path,"/fixture/api/v2/search/episodes")
            started.fulfill()
            Thread.sleep(forTimeInterval:0.15)
            return Stub(search)
        }
        let task = Task { await engine.prepare(media,opening:{ _ in XCTFail("late opening") }) }
        await fulfillment(of:[started],timeout:3)
        task.cancel()
        let result = await task.value
        XCTAssertTrue(result.rows.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:cache.url("Danmaku").path))
    }
}
