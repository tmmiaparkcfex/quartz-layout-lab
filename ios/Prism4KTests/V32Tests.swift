import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K

private final class DelayedTMDB: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var searches = 0, active = 0, peak = 0, activeDetails = 0, peakDetails = 0
    static func reset() {
        lock.lock(); defer { lock.unlock() }
        searches = 0; active = 0; peak = 0; activeDetails = 0; peakDetails = 0
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let search = url.path == "/3/search/multi"
        let item = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "query" }?.value
        let n = search ? String((item ?? "").dropFirst(4)) : url.lastPathComponent
        Self.lock.lock()
        if search {
            Self.searches += 1; Self.active += 1; Self.peak = max(Self.peak,Self.active)
        } else {
            Self.activeDetails += 1; Self.peakDetails = max(Self.peakDetails,Self.activeDetails)
        }
        Self.lock.unlock()
        let body = search ?
            #"{"results":[{"id":\#(n),"media_type":"movie","title":"Film\#(n)","release_date":"2014-01-02","vote_average":8.1,"poster_path":"/p.jpg","backdrop_path":"/b.jpg"}]}"# :
            #"{"id":\#(n),"title":"Film\#(n)","images":{"logos":[{"iso_639_1":"zh","file_path":"/l.png"}]},"credits":{"cast":[{"name":"Actor"}]}}"#
        DispatchQueue.global().asyncAfter(deadline:.now() + (search ? 0.055:0.28)) { [self] in
            Self.lock.lock()
            if search { Self.active -= 1 } else { Self.activeDetails -= 1 }
            Self.lock.unlock()
            let reply = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:nil)!
            client?.urlProtocol(self,didReceive:reply,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor private final class WallLog {
    let start = Date()
    var events = [String:[Movie]]()
    var warmed = Set<String>()
    var firstCard: TimeInterval?
    var firstFull: TimeInterval?
    var lastCard: TimeInterval?
    var beforeDetails = 0
    func publish(_ m: Movie) -> Bool {
        let elapsed = Date().timeIntervalSince(start)
        if m.cast == nil {
            firstCard = firstCard ?? elapsed
            lastCard = elapsed
            if firstFull == nil { beforeDetails += 1 }
        } else { firstFull = firstFull ?? elapsed }
        events[m.id,default:[]].append(m)
        return true
    }
}

final class V32Tests: XCTestCase {
    private let cache = EngineCache(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    private var snapshot: HomeSnapshot { HomeSnapshot(cache:cache) }
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        try? FileManager.default.removeItem(at:cache.root)
        super.tearDown()
    }
    private func movie(_ id: Int) -> Movie { Movie(tmdb_id:id,media_type:"movie",title:"Film\(id)") }
    private func page(_ id: Int) -> Home {
        Home(hero_banners:[movie(id)],shelves:[Shelf(id:"best",title:"高分经典",items:[movie(id)])])
    }
    func testLegacySnapshotCannotBeReusedAsNativeMetadata() throws {
        XCTAssertTrue(snapshot.write(page(42)))
        let path = cache.url(HomeSnapshot.path)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:path)) as? [String:Any])
        old["version"] = 1
        try cache.write(JSONSerialization.data(withJSONObject:old),HomeSnapshot.path)
        XCTAssertNil(snapshot.read())
        var row = movie(7)
        row.poster_url = "http://localhost/poster"
        XCTAssertNil(row.forDisk.poster_url)
    }
    @MainActor func testOnlineMetadataDoesNotImplyPlayback() async throws {
        let tmdb = try XCTUnwrap(BuiltInTMDBScraper(key:"").card(["id":22,"title":"Film"],type:"movie"))
        XCTAssertNil(tmdb.localID)
        XCTAssertNil(tmdb.best_spec)
        XCTAssertEqual(tmdb.displaySource,"TMDB 资料")
        #if os(iOS) && !SWIFT_PACKAGE
        let cinema = Cinema(homeCache:cache)
        cinema.offline = false
        XCTAssertTrue(cinema.needsSource(tmdb))
        cinema.play(tmdb)
        XCTAssertTrue(cinema.sourceGuide)
        XCTAssertNil(cinema.playing)
        XCTAssertFalse(cinema.binding)
        cinema.chooseSource()
        XCTAssertEqual(cinema.tab,1)
        XCTAssertTrue(cinema.adding)
        XCTAssertNil(cinema.addingChoices)
        XCTAssertFalse(cinema.sourceGuide)
        #endif
    }
    func testSnapshotRoundTripAndNoTickets() throws {
        var m = Movie(tmdb_id:7,media_type:"tv",title:"片名",original_title:"Film",logo_url:"https://image.tmdb.org/l.png",
                      backdrop_url:"https://image.tmdb.org/b.jpg",poster_url:"https://image.tmdb.org/p.jpg",aura_colors:["#4080FF"],
                      year:2020,rating:8.2,genres:["Drama"],best_spec:Probe(width:3840,height:2160,bitrate_mbps:43.8,
                      codec:"HEVC",hdr:"DV",audio:"Atmos",fps:24,has_zh_sub:true,resolution:"4K"),overview:"内容",
                      seasons:[Season(season_number:2,episodes:[Episode(episode_number:4,name:"Ep",still_url:"https://image.tmdb.org/e.jpg",intro_end_sec:22)])],
                      cast:[ActorCredit(name:"A",profile_url:"https://image.tmdb.org/a.jpg",character:"B")],
                      recommendations:[movie(9)],similar:[movie(10)])
        let page = Home(hero_banners:[m],shelves:[Shelf(id:"a",title:"热门剧集",items:[m])])
        XCTAssertTrue(snapshot.write(page))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(page),try encoder.encode(XCTUnwrap(snapshot.read())))
        XCTAssertNil(HomeSnapshot(cache:cache,namespace:"legacy").read())
        m.poster_url = "https://example.invalid/a?ticket=mustNotPersist"
        m.cast?[0].profile_url = "https://me:mustNotPersist@example.invalid/1"
        m.similar?[0].logo_url = "https://example.invalid/#mustNotPersist"
        m.seasons?[0].episodes[0].still_url = m.poster_url
        var local = movie(12)
        local.localID = "mustNotPersist"
        local.title = "mustNotPersist"
        XCTAssertTrue(snapshot.write(Home(hero_banners:[m,local],shelves:[])))
        let bytes = try Data(contentsOf:cache.url(HomeSnapshot.path))
        XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("mustNotPersist"))
        XCTAssertEqual(snapshot.read()?.hero_banners.count,1)
    }

    @MainActor func testBootBeforeAnyRequestAndCorruption() async throws {
        let feed = HomeFeed()
        let disk = snapshot
        feed.restore(disk) { home,_ in XCTAssertTrue(home.hero_banners.isEmpty) }
        try cache.write(Data("{".utf8),HomeSnapshot.path)
        feed.restore(disk) { home,_ in XCTAssertTrue(home.shelves.isEmpty) }
        let lanes = ShelfCopy.order.enumerated().map { index,name in
            Shelf(id:"lane\(index)",title:name,items:(1...20).map { movie(index*20+$0) })
        }
        let page = Home(hero_banners:[movie(22)],shelves:lanes)
        XCTAssertTrue(disk.write(page))
        let start = Date()
        var events = [Int]()
        feed.restore(disk) { home,offline in
            events.append(0)
            XCTAssertEqual(home.shelves.flatMap(\.items).count,120)
            XCTAssertTrue(offline)
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(events,[0])
        let published = events
        let empty = Home(hero_banners:[],shelves:[])
        await feed.refresh(disk,collection:{ _ in
            XCTAssertEqual(published,[0]); return nil
        }) { home,_ in
            events.append(1)
            XCTAssertEqual(home.hero_banners.first?.tmdb_id,22)
        }
        XCTAssertEqual(events,[0,1])
        XCTAssertFalse(disk.write(empty))
        XCTAssertEqual(disk.read()?.shelves.count,6)
        print("V32: restore 6x20 metadata before network \(elapsed*1000) ms")
        #if os(iOS) && !SWIFT_PACKAGE
        // Exercise the app initializer itself, with a real cached JPEG.
        let name = "gEU2QniE6E77NI6lCU6MxlNBvIx"
        let url = try XCTUnwrap(Bundle.main.url(forResource:"sim-"+name,withExtension:"jpg"))
        let link = "https://image.tmdb.org/t/p/w780/"+name+".jpg"
        try cache.write(Data(contentsOf:url),"MetadataCache/Art/"+link.fingerprint)
        var full = page
        full.hero_banners[0].poster_url = link
        XCTAssertTrue(HomeSnapshot(cache:cache).write(full))
        let boot = Date()
        let cinema = Cinema(homeCache:cache)
        let duration = Date().timeIntervalSince(boot)
        XCTAssertFalse(cinema.loading)
        XCTAssertTrue(cinema.offline)
        XCTAssertEqual(cinema.home.shelves.count,6)
        XCTAssertNotNil(ArtworkCache.shared.images.object(forKey:("movie-22"+link+"small") as NSString))
        print("V32: simulator Cinema boot with JPEG \(duration*1000) ms")
        #endif
    }

    @MainActor func testIndependentStreamingDoesNotWaitForOldDeadline() async throws {
        let feed = HomeFeed()
        let disk = snapshot
        feed.restore(disk) { _,_ in }
        let start = Date()
        var first: TimeInterval?
        var counts = Set<Int>()
        var initialHero: String?
        let movies = (1...5).map(movie)
        await feed.refresh(disk,collection:{ i in
            try? await Task.sleep(for:.milliseconds(30*(5-i)))
            return Shelf(id:"lane\(i)",title:BuiltInTMDBScraper.collections[i].0,items:[movies[i],movies[i]])
        }) { home,offline in
            XCTAssertFalse(offline)
            if first == nil { first = Date().timeIntervalSince(start) }
            if initialHero == nil { initialHero = home.hero_banners.first?.id }
            if home.shelves.count < 5 { XCTAssertEqual(home.hero_banners.first?.id,initialHero) }
            counts.insert(home.shelves.count)
            XCTAssertTrue(home.shelves.allSatisfy { $0.items.count == 1 })
        }
        let elapsed = Date().timeIntervalSince(start)
        let firstTime = try XCTUnwrap(first)
        print("V32: first lane \(firstTime*1000) ms; native home \(elapsed*1000) ms")
        XCTAssertLessThan(firstTime,1.5)
        XCTAssertEqual(counts,Set(1...5))
        XCTAssertEqual(disk.read()?.shelves.map(\.title),BuiltInTMDBScraper.collections.map { $0.0 })
        XCTAssertEqual(disk.read()?.hero_banners.map(\.id),movies.map(\.id))
        XCTAssertLessThan(elapsed,2.0)
    }

    @MainActor func testLateNativeGenerationAndSnapshotIsolation() async throws {
        let feed = HomeFeed()
        let disk = snapshot
        feed.restore(disk) { _,_ in }
        let old = page(1), fresh = page(2)
        let late = Task { await feed.refresh(disk,collection:{ _ in
            try? await Task.sleep(for:.milliseconds(250)); return old.shelves.first
        }) { _,_ in XCTFail("obsolete generation") } }
        await Task.yield()
        try await Task.sleep(for:.milliseconds(20))
        await feed.refresh(disk,collection:{ i in
            try? await Task.sleep(for:.milliseconds(45))
            return i == 1 ? fresh.shelves.first : nil
        }) { _,_ in }
        let accepted = await late.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(disk.read()?.shelves.first?.items.first?.tmdb_id,2)
        await feed.refresh(HomeSnapshot(cache:cache,namespace:"new"),collection:{ _ in nil }) {
            home,_ in XCTAssertTrue(home.hero_banners.isEmpty); XCTAssertTrue(home.shelves.isEmpty)
        }
    }

    @MainActor func testSlidingSearchAndSecondPhaseAcrossSources() async throws {
        DelayedTMDB.reset()
        let scraper = BuiltInTMDBScraper(key:"fixture",http:EngineHTTP(transport:Transport(protocols:[DelayedTMDB.self])),cache:cache)
        let items = (1...12).map { i -> Movie in
            var value = movie(i)
            value.localID = "local\(i)"
            value.tmdb_id = 0
            value.best_spec = Probe(width:3840)
            return value
        }
        let log = WallLog()
        let ingest = LibraryIngest()
        var other = items[0]
        other.localID = "another-source"
        let second = [other] + Array(items.suffix(4))
        let publish: LibraryIngest.Publish = { log.publish($0) }
        let warm: LibraryIngest.Warm = { log.warmed.insert($0.id) }
        async let tv: Void = ingest.run(second,scraper:scraper,publish:publish,warm:warm)
        await ingest.run([items[0]] + items.prefix(8),scraper:scraper,publish:publish,warm:warm)
        await tv
        print("V32: \(DelayedTMDB.searches) searches peak \(DelayedTMDB.peak), detail peak \(DelayedTMDB.peakDetails), first \(1000*(log.firstCard ?? -1)) ms, last \(1000*(log.lastCard ?? -1)) ms, first detail \(1000*(log.firstFull ?? -1)) ms")
        XCTAssertEqual(DelayedTMDB.searches,12)
        XCTAssertEqual(DelayedTMDB.peak,6)
        XCTAssertEqual(DelayedTMDB.peakDetails,2)
        XCTAssertGreaterThan(log.beforeDetails,6)
        XCTAssertEqual(log.events.count,13)
        XCTAssertEqual(log.warmed.count,13)
        for (id,events) in log.events {
            XCTAssertEqual(events.count,2)
            let first = try XCTUnwrap(events.first)
            XCTAssertEqual(first.id,id)
            XCTAssertEqual(first.title,"Film\(first.tmdb_id)")
            XCTAssertEqual(first.rating,8.1)
            XCTAssertEqual(first.year,2014)
            XCTAssertEqual(first.best_spec?.width,3840)
            XCTAssertTrue(first.poster_url?.hasSuffix("/p.jpg") == true)
            XCTAssertTrue(first.backdrop_url?.hasSuffix("/b.jpg") == true)
            XCTAssertNil(first.cast)
            XCTAssertEqual(events.last?.cast?.first?.name,"Actor")
            XCTAssertTrue(events.last?.logo_url?.hasSuffix("/l.png") == true)
            XCTAssertEqual(events.last?.poster_url,first.poster_url)
        }
    }

    @MainActor func testQuickTVAndFailedDetailsPreserveFileAndPoster() async throws {
        let scraper = BuiltInTMDBScraper(key:"fixture",http:EngineHTTP(transport:mock),cache:cache)
        var row = movie(1)
        row.title = "Film.S03E09.2160p.mkv"
        row.localID = "tvbox"
        var paths = [String]()
        MockHTTP.reply = { request in
            let path = try XCTUnwrap(request.url?.path)
            paths.append(path)
            if path == "/3/search/multi" { return Stub(#"{"results":[{"id":7,"name":"Film","media_type":"tv","poster_path":"/tv.jpg"}]}"#) }
            return Stub("{}",code:429)
        }
        let log = WallLog()
        await LibraryIngest().run([row],scraper:scraper,publish:{ m in
            XCTAssertEqual(paths,["/3/search/multi"])
            return log.publish(m)
        },warm:{ log.warmed.insert($0.id) })
        XCTAssertEqual(paths,["/3/search/multi","/3/tv/7"])
        let lit = try XCTUnwrap(log.events["tvbox"]?.first)
        XCTAssertEqual(Selection(movie:lit).initialPart.episode?.number,9)
        XCTAssertEqual(lit.fileSeason,3)
        XCTAssertTrue(lit.poster_url?.hasSuffix("/tv.jpg") == true)
        XCTAssertEqual(log.warmed,["tvbox"])
        await LibraryIngest().run([row],scraper:scraper,publish:{ _ in false },warm:{ _ in XCTFail("removed") })
        XCTAssertEqual(paths.count,2)
        #if os(iOS) && !SWIFT_PACKAGE
        let cinema = Cinema(homeCache:cache)
        let variants = ["tvbox","alternate","other-source"].map { id -> Movie in
            var m = lit
            m.localID = id
            return m
        }
        for item in variants {
            let input = URL(string:"https://media.invalid/"+item.id+".m3u8")!
            cinema.library[item.id] = LibraryEntry(movie:item,subscription:TVBoxVideo(name:item.title,url:input,drive:nil),
                source:item.id == "other-source" ? "second":"first",input:.hls(input),artHeaders:[:])
        }
        for item in variants {
            cinema.play(item)
            XCTAssertEqual(cinema.playing?.movie.id,item.id)
            XCTAssertEqual(cinema.playing?.episode?.number,9)
        }
        #endif
    }

    @MainActor func testCancellationStopsLaterPublicationAndWarm() async {
        let scraper = BuiltInTMDBScraper(key:"fixture",http:EngineHTTP(transport:mock),cache:cache)
        MockHTTP.reply = { _ in Stub(#"{"results":[{"id":1,"title":"Film","media_type":"movie","poster_path":"/film.jpg"}]}"#) }
        let log = WallLog()
        let entries = (1...12).map { Movie(tmdb_id:0,media_type:"movie",title:"Film",localID:"entry\($0)") }
        let owner = Task {
            await LibraryIngest().run(entries,scraper:scraper,publish:{ m in
                withUnsafeCurrentTask { $0?.cancel() }
                return log.publish(m)
            },warm:{ _ in XCTFail("cancelled import") })
        }
        await owner.value
        XCTAssertTrue(owner.isCancelled)
        XCTAssertEqual(log.events.count,1)
    }

    func testPinnedFoldThresholdAndClearOrbit() throws {
        XCTAssertEqual(HomeStage(scrollOffset:-20).fold,0)
        XCTAssertEqual(HomeStage(scrollOffset:120).fold,0.5)
        XCTAssertFalse(HomeStage(scrollOffset:148.8).miniature)
        XCTAssertTrue(HomeStage(scrollOffset:149).miniature)
        let end = HomeStage(scrollOffset:800)
        XCTAssertEqual(end.fold,1)
        XCTAssertEqual(end.degrees,-22)
        XCTAssertEqual(end.blur,10)
        XCTAssertEqual(end.scale,0.74)
        XCTAssertEqual(end.opacity,0.35)
        XCTAssertEqual(HomeStage.capsuleWidth(320),112)
        XCTAssertEqual(NavigationOrbit.shadeStops.map { $0.0 },[0,140,240])
        XCTAssertEqual(NavigationOrbit.shadeStops.map { $0.1 },[0.78,0.36,0])
        #if os(Windows) || os(macOS)
        let url = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Prism4K/UI/Theatre.swift")
        let source = try String(contentsOf:url,encoding:.utf8)
        let core = source.components(separatedBy:"private struct GravityCore: View").last?
            .components(separatedBy:"private extension View").first ?? ""
        XCTAssertTrue(core.contains("Color.clear.contentShape(Rectangle()).ignoresSafeArea()"))
        XCTAssertTrue(core.contains("NavigationOrbit.shadeStops"))
        XCTAssertFalse(core.contains("Material"))
        XCTAssertFalse(core.contains(".blur("))
        #endif
    }
}
