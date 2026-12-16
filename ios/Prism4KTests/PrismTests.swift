import XCTest
@testable import Prism4K

final class PrismTests: XCTestCase {
    private let api = PrismAPI(base:"https://unit.invalid/api/v1")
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
        XCTAssertEqual(try api.request("media/tv/20").url?.path,"/api/v1/media/tv/20")
        XCTAssertEqual(try api.request("home").url?.path,"/api/v1/home")
    }

    func testResolvePrivacy() throws {
        let m = Movie(tmdb_id:8,media_type:"movie",title:"private title")
        let request = ResolveRequest(item:Selection(movie:m),providers:[.mobile_cloud,.pan115],exclude:["old"])
        let encoded = try JSONEncoder().encode(request)
        let r = try api.request("play/resolve",body:encoded)
        XCTAssertEqual(r.httpMethod,"POST")
        XCTAssertNil(r.value(forHTTPHeaderField:"Authorization"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        XCTAssertEqual(Set(object.keys),["tmdb_id","media_type","season","episode","user_providers","prefer_remux","exclude_source_ids"])
        XCTAssertTrue(object["season"] is NSNull)
        XCTAssertTrue(object["episode"] is NSNull)
        XCTAssertEqual(object["exclude_source_ids"] as? [String],["old"])
        let providers = try XCTUnwrap(object["user_providers"] as? [[String:Any]])
        XCTAssertEqual(Set(providers[0].keys),["provider","is_vip"])
        XCTAssertEqual(providers[1]["provider"] as? String,"pan115")
        XCTAssertEqual(providers[0]["is_vip"] as? Bool,false)
        XCTAssertFalse(String(decoding:encoded,as:UTF8.self).contains(m.title))
    }

    func testSearchAndReport() throws {
        let q = "HDR10+ & 沙丘"
        let url = try XCTUnwrap(try api.request("search",query:[URLQueryItem(name:"q",value:q)]).url)
        XCTAssertTrue(url.absoluteString.contains("%2B"))
        XCTAssertEqual(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first?.value,q)
        for event in [Report.Event.play_ok,.stalled_fallback,.share_dead] {
            let bytes = try JSONEncoder().encode(Report(source_id:"a",event:event,latency_ms:317))
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
            XCTAssertEqual(Set(obj.keys),["source_id","event","latency_ms"])
            XCTAssertEqual(obj["event"] as? String,event.rawValue)
        }
        XCTAssertThrowsError(try PrismAPI(base:"http://example.com/api/v1").request("home"))
        XCTAssertThrowsError(try PrismAPI(base:"https://user:secret@example.com/api/v1").request("home"))
    }
    func testNoDeadShelf() {
        var m = Movie(tmdb_id:1,media_type:"movie",title:"A",alive_4k_count:0)
        XCTAssertFalse(m.eligible)
        m.has_magnet_fallback = true
        XCTAssertTrue(m.eligible)
        m.magnet_seeders = 9
        XCTAssertFalse(m.eligible)
        m.magnet_seeders = 10
        XCTAssertTrue(m.eligible)
    }

    func testSmartQueue() throws {
        let data = Data(#"""
        {"playback_session_id":"1","candidates":[
        {"source_id":"M","provider":"magnet","magnet_uri":"magnet:?xt=urn:btih:abc","seeders":11,"spec":{"width":3840,"height":1600,"codec":"av1","bitrate_mbps":8}},
        {"source_id":"A","provider":"quark","share_url":"https://unit.invalid/1","spec":{"width":3800,"codec":"hevc","bitrate_mbps":9}},
        {"source_id":"B","provider":"mobile_cloud","share_url":"https://unit.invalid/2","spec":{"height":2100,"codec":"h264","bitrate_mbps":14}}]}
        """#.utf8)
        let rows = try JSONDecoder().decode(Resolution.self,from:data).candidates
        var bad = rows[1]
        bad.status = "dead"
        var low = rows[0]
        low.seeders = 9
        var queue = BackupQueue(rows + [rows[1]],bound:[.quark,.mobile_cloud],magnet:true)
        XCTAssertEqual(queue.pop()?.source_id,"A")
        XCTAssertEqual(queue.pop()?.source_id,"B")
        XCTAssertEqual(queue.pop()?.source_id,"M")
        XCTAssertNil(queue.pop())
        XCTAssertEqual(queue.tried,["A","B","M"])
        XCTAssertTrue(BackupQueue([bad,low],bound:[.quark],magnet:true).remaining.isEmpty)
        XCTAssertTrue(BackupQueue(rows,bound:[.quark],magnet:false,exclude:["A"]).remaining.isEmpty)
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
        XCTAssertEqual(Tokens.black,0x06070A)
        XCTAssertEqual(Tokens.elevated,0x101218)
        XCTAssertEqual(Tokens.cyan,0x5AC8FA)
        XCTAssertEqual(Tokens.gold,0xF5C451)
        XCTAssertEqual(Tokens.green,0x30D158)
        XCTAssertEqual(Tokens.edge,[0.28,0.08,0.14])
        XCTAssertEqual(Tokens.highlight,0.5)
        XCTAssertEqual(Tokens.heroRatio,0.64)
        XCTAssertEqual(Tokens.auraBlur,56)
        XCTAssertEqual(Tokens.thin,3.5)
        XCTAssertEqual(Tokens.thick,9)
        XCTAssertEqual(Tokens.springs.map { $0.0 },[0.34,0.48,0.40,0.22,0.50])
        XCTAssertEqual(Tokens.springs.map { $0.1 },[0.74,0.84,0.78,0.88,0.65])
    }
}
