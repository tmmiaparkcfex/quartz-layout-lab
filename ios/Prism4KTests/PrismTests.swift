import XCTest
@testable import Prism4K

final class PrismTests: XCTestCase {
    func testHomeAndDetail() throws {
        let json = #"""
        {"hero_banners":[{"tmdb_id":693134,"media_type":"movie","title":"沙丘2","best_spec":{"width":3840,"height":1608,"codec":"HEVC 10bit","bitrate_mbps":32.6,"fps":23.976,"has_zh_sub":true}}],
         "shelves":[{"id":"series","title":"剧集","items":[{"tmdb_id":20,"media_type":"tv","title":"测试","seasons":[{"season_number":1,"episodes":[{"episode_number":1,"intro_start_sec":0,"intro_end_sec":45},{"episode_number":2}]}]}]}]}
        """#
        let page = try JSONDecoder().decode(Home.self,from:Data(json.utf8))
        XCTAssertEqual(page.hero_banners.first?.best_spec?.fps,23.976)
        XCTAssertTrue(page.hero_banners.first?.best_spec?.verified == true)
        let m = try XCTUnwrap(page.shelves.first?.items.first)
        let item = try XCTUnwrap(Selection(movie:m).parts.first)
        XCTAssertEqual(item.episode?.intro_end_sec,45)
        XCTAssertEqual(item.next?.episode?.number,2)
        XCTAssertNil(item.next?.next)
        XCTAssertNil(m.best_spec)
    }

    func testRemoteMetadataCannotSetPlayableIdentity() throws {
        let data = Data(#"{"tmdb_id":1,"media_type":"movie","title":"A","localID":"private","alive_4k_count":0,"has_magnet":true}"#.utf8)
        let m = try JSONDecoder().decode(Movie.self,from:data)
        XCTAssertNil(m.localID)
        XCTAssertTrue(m.eligible)
        XCTAssertNil(m.best_spec)
        let encoded = String(decoding:try JSONEncoder().encode(m),as:UTF8.self)
        XCTAssertFalse(encoded.contains("private"))
        XCTAssertFalse(encoded.contains("has_magnet"))
    }

    func testNativeSearchOnly() async throws {
        let q = "HDR10+ & 沙丘"
        defer { MockHTTP.reply = { _ in throw PrismError.denied } }
        MockHTTP.reply = { r in
            let url = try XCTUnwrap(r.url)
            XCTAssertEqual(url.host,"api.themoviedb.org")
            XCTAssertEqual(url.path,"/3/search/multi")
            XCTAssertEqual(r.httpMethod,"GET")
            XCTAssertNil(r.value(forHTTPHeaderField:"Authorization"))
            XCTAssertTrue(url.absoluteString.contains("%2B"))
            let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems
            XCTAssertEqual(items?.first { $0.name == "query" }?.value,q)
            return Stub(#"{"results":[{"id":1,"media_type":"movie","title":"Test"}]}"#)
        }
        let rows = try await BuiltInTMDBScraper(key:"fixture",http:EngineHTTP(transport:mock)).search(q)
        XCTAssertEqual(rows.first?.displaySource,"TMDB 资料")
        XCTAssertNil(rows.first?.best_spec)
    }
    func testOnlyValidMetadata() {
        XCTAssertFalse(Movie(tmdb_id:0,media_type:"movie",title:"A").eligible)
        XCTAssertFalse(Movie(tmdb_id:9,media_type:"episode",title:"A").eligible)
        XCTAssertTrue(Movie(tmdb_id:1,media_type:"movie",title:"A").eligible)
        XCTAssertTrue(Movie(tmdb_id:0,media_type:"tv",title:"A",doubanID:3).eligible)
    }

    func testSmartQueue() throws {
        let data = Data(#"""
        [
        {"source_id":"M","provider":"magnet","share_url":"https://unit.invalid/3","spec":{"width":3840,"height":1600,"codec":"av1","bitrate_mbps":8}},
        {"source_id":"A","provider":"quark","share_url":"https://unit.invalid/1","spec":{"width":3800,"codec":"hevc","bitrate_mbps":9}},
        {"source_id":"B","provider":"mobile_cloud","share_url":"https://unit.invalid/2","spec":{"height":2100,"codec":"h264","bitrate_mbps":14}}]
        """#.utf8)
        let rows = try JSONDecoder().decode([Candidate].self,from:data)
        var bad = rows[1]
        bad.status = "dead"
        var low = rows[1]
        low.spec?.width = 1280
        var queue = BackupQueue(rows + [rows[1]],bound:[.quark,.mobile_cloud,.magnet])
        XCTAssertEqual(queue.pop()?.source_id,"A")
        XCTAssertEqual(queue.pop()?.source_id,"B")
        XCTAssertNil(queue.pop())
        XCTAssertEqual(queue.tried,["A","B"])
        XCTAssertTrue(BackupQueue([bad,low],bound:[.quark]).remaining.isEmpty)
        XCTAssertTrue(BackupQueue(rows,bound:[.quark],exclude:["A"]).remaining.isEmpty)
        XCTAssertFalse(Probe(width:3840,bitrate_mbps:13.99,codec:"AVC").verified)
        XCTAssertFalse(Probe(width:1920,height:1080,bitrate_mbps:60,codec:"HEVC").verified)
    }

    func testContinuousStall() {
        var gate = StallGate()
        XCTAssertEqual(gate.sample(now:1,position:211.5,phase:.playing,hasBackup:true),.wait)
        XCTAssertEqual(gate.sample(now:3.5,position:211.5,phase:.playing,hasBackup:true),.wait)
        XCTAssertEqual(gate.sample(now:3.51,position:211.5,phase:.playing,hasBackup:true),.switchAt(211.5))
        XCTAssertEqual(gate.sample(now:6,position:211.5,phase:.playing,hasBackup:true),.wait)
        XCTAssertEqual(gate.sample(now:7,position:212,phase:.playing,hasBackup:true),.wait)
        XCTAssertEqual(gate.sample(now:10,position:212,phase:.playing,hasBackup:false),.exhausted)
        XCTAssertEqual(gate.sample(now:25,position:212,phase:.playing,hasBackup:false),.wait)
    }
    func testBlockedStatesResetStall() {
        for phase in [StallGate.Phase.opening,.paused,.seeking,.switching,.ended,.exhausted] {
            var gate = StallGate()
            _ = gate.sample(now:0,position:100,phase:.playing,hasBackup:true)
            XCTAssertEqual(gate.sample(now:30,position:100,phase:phase,hasBackup:true),.wait)
            XCTAssertEqual(gate.sample(now:60,position:100,phase:.playing,hasBackup:true),.wait)
            XCTAssertEqual(gate.sample(now:62,position:100.1,phase:.playing,hasBackup:true),.wait)
        }
    }
    func testReceiptScopedLRU() {
        var ledger = Ledger()
        func receipt(_ key: String,_ account: String = "me") -> CloudFileHandle {
            CloudFileHandle(drive:.quark,account:account,folderID:"app",fileID:key,bytes:1024,revision:"v1",creationNonce:UUID())
        }
        let first = receipt("a"), second = receipt("b"), foreign = receipt("c","other"), pinned = receipt("d")
        for (i,f) in [first,second,foreign,pinned].enumerated() { ledger.noteCreation(f,at:Date(timeIntervalSince1970:Double(i))) }
        ledger.touch(first,at:Date(timeIntervalSince1970:10))
        let victims = ledger.evictions(drive:.quark,account:"me",folder:"app",keep:1,pinned:[pinned.creationNonce])
        XCTAssertEqual(victims,[second])
        XCTAssertTrue(ledger.evictions(drive:.quark,account:"me",folder:"other",keep:0,pinned:[]).isEmpty)
        ledger.confirmedRemoval(receipt("b"))
        XCTAssertEqual(ledger.reclaimed,0)
        ledger.confirmedRemoval(second)
        ledger.confirmedRemoval(second)
        XCTAssertEqual(ledger.reclaimed,1024)
        XCTAssertEqual(ledger.occupied,3072)
    }
    func testGlassTokens() {
        XCTAssertEqual(Tokens.black,0x04060B)
        XCTAssertEqual(Tokens.elevated,0x101524)
        XCTAssertEqual(Tokens.cyan,0x64D2FF)
        XCTAssertEqual(Tokens.gold,0xFFD166)
        XCTAssertEqual(Tokens.green,0x30D158)
        XCTAssertEqual(Tokens.edge,[0.48,0.18])
        XCTAssertEqual(Tokens.highlight,0.5)
        XCTAssertEqual(Tokens.heroRatio,0.74)
        XCTAssertEqual(Tokens.auraBlur,62)
        XCTAssertEqual(Tokens.thin,4.0)
        XCTAssertEqual(Tokens.thick,9)
        XCTAssertEqual(Tokens.springs.map { $0.0 },[0.34,0.48,0.40,0.22,0.50])
        XCTAssertEqual(Tokens.springs.map { $0.1 },[0.74,0.84,0.78,0.88,0.65])
    }
}
