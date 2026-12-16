import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K

// Test-only domain fixture, deliberately NOT a vendor API. All fixture requests
// run through URLProtocol on .invalid hosts and never use device credentials.
private final class DriveFixture: AuthorizedDrive {
    let drive: Drive
    let bound = true
    let root = CacheRoot(account:"me",folder:"cache")
    var attempts = [UUID]()
    var removed = [String]()
    var mismatch = Set<String>()
    var wrongNonce = false
    var folderChanged = false
    var sdk: any DriveSDK {
        switch drive {
        case .quark: return QuarkDriveSDK(access:self)
        case .mobile_cloud: return MobileCloudSDK(access:self)
        case .tianyi_cloud: return TianyiCloudSDK(access:self)
        default: return Pan115ShareSDK(access:self)
        }
    }
    init(_ drive: Drive) { self.drive = drive }
    func login() -> AsyncStream<QRLoginState> { AsyncStream { $0.finish() } }
    private func step(_ action: String) async throws -> String {
        let url = URL(string:"https://fixture.invalid/"+drive.rawValue+"/"+action)!
        let data = try await mock.data(URLRequest(url:url))
        return String(decoding:data,as:UTF8.self)
    }
    func renew() async throws {
        if try await step("renew") == "expired" { throw PrismError.reauthorize }
    }
    func list(_ share: DriveShare, folder: String?, page: String?) async throws -> ShareResult {
        XCTAssertEqual(share.code,"abc123")
        XCTAssertEqual(share.password,"abcd")
        switch try await step("inspect") {
        case "revoked": return .revoked
        case "expired": return .expired
        case "wrong-password": throw PrismError.denied
        case "empty": return .available(SharePage(entries:[]))
        default: break
        }
        if folder == nil {
            return .available(SharePage(entries:[ShareEntry(id:"dir",name:"A",bytes:0,folder:true)]))
        }
        if page == nil {
            return .available(SharePage(entries:[ShareEntry(id:"a",name:"sample.mp4",bytes:999,folder:false)],nextPage:"next"))
        }
        return .available(SharePage(entries:[ShareEntry(id:"b",name:"movie.2160p.mkv",bytes:64,folder:false)]))
    }
    func folder(named: String, create: Bool) async throws -> CacheRoot {
        XCTAssertEqual(named,".Prism4K_AutoCache")
        _ = try await step("folder")
        return !create && folderChanged ? CacheRoot(account:"another",folder:"cache") : root
    }
    func receive(_ share: DriveShare, file: ShareEntry, root: CacheRoot, nonce: UUID) async throws -> CloudFileHandle {
        XCTAssertEqual(file.id,"b")
        XCTAssertEqual(root,self.root)
        attempts.append(nonce)
        if try await step("receive") == "quota" { throw PrismError.quota }
        return handle("new",nonce:wrongNonce ? UUID() : nonce)
    }
    func handle(_ id: String, account: String = "me", folder: String = "cache", nonce: UUID = UUID()) -> CloudFileHandle {
        CloudFileHandle(drive:drive,account:account,folderID:folder,fileID:id,bytes:64,revision:"v1",creationNonce:nonce)
    }
    func receipt(_ file: CloudFileHandle) async throws -> CloudFileHandle {
        _ = try await step("receipt")
        return mismatch.contains(file.fileID) ? handle(file.fileID) : file
    }
    func original(_ file: CloudFileHandle) async throws -> DirectStreamTicket {
        let link = try await step("original")
        let url = try XCTUnwrap(URL(string:link))
        return DirectStreamTicket(url:url,headers:["User-Agent":"Prism"])
    }
    func removeIfUnchanged(_ file: CloudFileHandle, purgeOnlyThisEntry: Bool) async throws -> Bool {
        XCTAssertTrue(purgeOnlyThisEntry)
        XCTAssertEqual(file.account,root.account)
        XCTAssertEqual(file.folderID,root.folder)
        _ = try await step("remove")
        removed.append(file.fileID)
        return true
    }
}

final class DriveTests: XCTestCase {
    private let links: [(Drive,String)] = [
        (.quark,"https://pan.quark.cn/s/abc123"), (.mobile_cloud,"https://caiyun.139.com/m/i?abc123"),
        (.tianyi_cloud,"https://cloud.189.cn/t/abc123"), (.pan115,"https://115.com/s/abc123?password=abcd")
    ]
    private func row(_ drive: Drive, _ url: String) -> Candidate {
        Candidate(source_id:"source",provider:drive,share_url:url,share_pwd:drive == .pan115 ? nil : "abcd",
                  spec:Probe(width:3840,bitrate_mbps:20,codec:"hevc"))
    }
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        super.tearDown()
    }
    func testFourShareRoutesAndNoUnapprovedTraffic() async throws {
        let absent: [any DriveSDK] = [QuarkDriveSDK(),MobileCloudSDK(),TianyiCloudSDK(),Pan115ShareSDK()]
        MockHTTP.reply = { _ in XCTFail("Unapproved SDK must not send traffic"); return Stub() }
        for (drive,url) in links {
            let sdk = try XCTUnwrap(absent.first { $0.drive == drive })
            let parsed = try sdk.parse(XCTUnwrap(URL(string:url)),password:"abcd")
            XCTAssertEqual(parsed.code,"abc123")
            XCTAssertEqual(parsed.password,"abcd")
            XCTAssertThrowsError(try sdk.approved())
            let cache = AutoCache(ledger:Ledger(),persist:{ _ in })
            await fails { try await cache.open(sdk,candidate:row(drive,url),reportDead:{ XCTFail() }) }
            for bad in ["https://pan.quark.cn.example.com/s/abc","https://user:pwd@115.com/s/abc",
                        "http://cloud.189.cn/t/abc","https://yun.139.com/m/i?../etc"] {
                XCTAssertThrowsError(try sdk.parse(XCTUnwrap(URL(string:bad)),password:""))
            }
        }
    }

    func testFourDrivesQuotaLRUReceiptPinsAndOriginal() async throws {
        for (drive,url) in links {
            let fixture = DriveFixture(drive)
            var remaining = 1
            MockHTTP.reply = { request in
                let path = try XCTUnwrap(request.url?.lastPathComponent)
                if path == "receive" && remaining > 0 { remaining -= 1; return Stub("quota") }
                if path == "original" { return Stub("https://cdn.invalid/movie") }
                return Stub("ok")
            }
            var ledger = Ledger()
            let old = fixture.handle("old"), fresh = fixture.handle("fresh")
            let foreign = fixture.handle("other",account:"other"), outside = fixture.handle("outside",folder:"elsewhere")
            for (index,file) in [foreign,outside,old,fresh].enumerated() {
                ledger.noteCreation(file,at:Date(timeIntervalSince1970:Double(index)))
            }
            var saved = Ledger()
            let cache = AutoCache(ledger:ledger,persist:{ saved = $0 })
            let ticket = try await cache.open(fixture.sdk,candidate:row(drive,url),reportDead:{ XCTFail() })
            let created = try XCTUnwrap(ticket.ownedFile)
            XCTAssertEqual(created.drive,drive)
            XCTAssertEqual(ticket.url.absoluteString,"https://cdn.invalid/movie")
            XCTAssertEqual(fixture.attempts.count,2)
            XCTAssertEqual(Set(fixture.attempts),[created.creationNonce])
            XCTAssertEqual(fixture.removed,["old"])
            fixture.mismatch.insert("fresh")
            await cache.clean(fixture.sdk,keep:0)
            XCTAssertEqual(fixture.removed,["old"]) // pinned, changed, foreign and outside all survive
            await cache.release(created)
            await cache.clean(fixture.sdk,keep:0)
            XCTAssertEqual(fixture.removed,["old","new"])
            XCTAssertEqual(saved.reclaimed,128)
            XCTAssertEqual(saved.records.map(\.file),[foreign,outside,fresh])
        }
    }

    func testFourDrivesPermanentQuotaAndChangedOwnership() async {
        for (drive,url) in links {
            for mode in ["quota","switched","bad-nonce","unsafe-url"] {
                let fixture = DriveFixture(drive)
                fixture.wrongNonce = mode == "bad-nonce"
                fixture.folderChanged = mode == "switched"
                MockHTTP.reply = { r in
                    switch r.url?.lastPathComponent {
                    case "receive" where mode == "quota" || mode == "switched": return Stub("quota")
                    case "original": return Stub("http://cdn.invalid/video")
                    default: return Stub("ok")
                    }
                }
                let cache = AutoCache(ledger:Ledger(),persist:{ _ in })
                await fails { try await cache.open(fixture.sdk,candidate:row(drive,url),reportDead:{ XCTFail() }) }
                XCTAssertEqual(fixture.attempts.count,mode == "quota" ? 2 : 1)
                XCTAssertTrue(fixture.removed.isEmpty)
            }
        }
    }

    func testFourDrivesDeadReportOnlyForConfirmedLoss() async throws {
        for (drive,url) in links {
            for reason in ["wrong-password","empty","timeout","token","revoked","expired"] {
                let fixture = DriveFixture(drive)
                var reports = 0
                MockHTTP.reply = { r in
                    if r.url?.path == "/api/v1/play/report" {
                        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with:r.requestBytes()) as? [String:Any])
                        XCTAssertEqual(json["event"] as? String,"share_dead")
                        XCTAssertEqual(Set(json.keys),["source_id","event","latency_ms"])
                        XCTAssertNil(r.value(forHTTPHeaderField:"Authorization"))
                        reports += 1
                        return Stub("{}")
                    }
                    if r.url?.lastPathComponent == "renew" { return Stub(reason == "token" ? "expired" : "ok") }
                    if reason == "timeout" { throw URLError(.timedOut) }
                    return Stub(reason)
                }
                let cache = AutoCache(ledger:Ledger(),persist:{ _ in })
                let candidate = row(drive,url)
                let backup = Candidate(source_id:"next",provider:drive,share_url:url,spec:candidate.spec)
                var queue = BackupQueue([candidate,backup],bound:[drive],magnet:false)
                let first = try XCTUnwrap(queue.pop())
                do {
                    _ = try await cache.open(fixture.sdk,candidate:first) {
                        await service.report(Report(source_id:first.source_id,event:.share_dead,latency_ms:0),transport:mock)
                    }
                    XCTFail("Expected a failed share")
                } catch PrismError.reauthorize { XCTAssertEqual(reason,"token") }
                catch PrismError.shareDead { XCTAssertTrue(["expired","revoked"].contains(reason)) }
                catch { XCTAssertTrue(["wrong-password","empty","timeout"].contains(reason)) }
                XCTAssertEqual(reports,["expired","revoked"].contains(reason) ? 1 : 0)
                XCTAssertEqual(queue.pop()?.source_id,"next")
                XCTAssertTrue(fixture.attempts.isEmpty)
            }
        }
    }

    func testPan115OfficialDeviceAndPersonalEndpoints() async throws {
        let client = Pan115Wire(transport:mock)
        XCTAssertFalse(Pan115Wire.validApp("123&other"))
        MockHTTP.reply = { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "proapi.115.com" {
                XCTAssertEqual(request.value(forHTTPHeaderField:"Authorization"),"Bearer test")
                XCTAssertEqual(request.value(forHTTPHeaderField:"User-Agent"),Pan115Wire.agent)
            } else { XCTAssertNil(request.value(forHTTPHeaderField:"Authorization")) }
            let content = request.httpMethod == "POST" ? String(decoding:try request.requestBytes(),as:UTF8.self) : ""
            switch url.path {
            case "/open/authDeviceCode":
                XCTAssertEqual(url.host,"passportapi.115.com")
                XCTAssertTrue(content.contains("client%5Fid=123") || content.contains("client_id=123"))
                XCTAssertTrue(content.contains("sha256"))
                return Stub(#"{"state":1,"code":0,"data":{"uid":"u","qrcode":"https://115.com/confirm","sign":"test","time":12}}"#)
            case "/get/status","/get/status/":
                XCTAssertEqual(url.host,"qrcodeapi.115.com")
                XCTAssertTrue(url.query?.contains("uid=u") == true)
                return Stub(#"{"state":1,"code":0,"data":{"status":2}}"#)
            case "/open/deviceCodeToToken","/open/refreshToken":
                XCTAssertTrue(content.contains(url.path.hasSuffix("refreshToken") ? "refresh" : "verifier"))
                return Stub(#"{"state":1,"code":0,"data":{"access_token":"test","refresh_token":"refresh","expires_in":7200}}"#)
            case "/open/ufile/files":
                XCTAssertEqual(request.httpMethod,"GET")
                return Stub(#"{"state":true,"data":[{"fid":"42","fn":"movie.mkv","fc":"1","pc":"own"}]}"#)
            case "/open/folder/add":
                XCTAssertTrue(content.contains(".Prism4K_AutoCache"))
                return Stub(#"{"state":true,"data":{"file_name":".Prism4K_AutoCache","file_id":"111"}}"#)
            case "/open/ufile/downurl":
                XCTAssertTrue(content.contains("pick_code"))
                return Stub(#"{"state":true,"data":{"42":{"pick_code":"own","url":{"url":"https://cdn.invalid/original"}}}}"#)
            default: XCTFail("Unexpected route"); throw PrismError.malformed
            }
        }
        let code = try await client.begin(app:"123",challenge:String(repeating:"a",count:43))
        XCTAssertEqual(code.officialLink?.host,"115.com")
        let status = try await client.status(code)
        XCTAssertEqual(status,2)
        let grant = try await client.exchange(code.uid,verifier:"verifier")
        let refreshed = try await client.refresh(grant.refresh_token)
        let nodes = try await client.list(folder:"0",access:refreshed.access_token)
        let file = try XCTUnwrap(nodes.first)
        let folder = try await client.folder(access:refreshed.access_token)
        XCTAssertEqual(folder,"111")
        let ticket = try await client.original(id:file.fid,code:XCTUnwrap(file.pc),access:refreshed.access_token)
        XCTAssertNil(ticket.headers["Authorization"])
        XCTAssertEqual(ticket.url.host,"cdn.invalid")
        XCTAssertNil(ticket.ownedFile)
    }

    func testPan115ExpiredAndWrongPickCode() async {
        let client = Pan115Wire(transport:mock)
        MockHTTP.reply = { _ in Stub(#"{"state":0,"code":40140137,"data":{}}"#) }
        do { _ = try await client.refresh("old"); XCTFail() }
        catch PrismError.reauthorize {} catch { XCTFail() }
        MockHTTP.reply = { _ in Stub(#"{"state":0,"code":40140125,"data":{}}"#) }
        do { _ = try await client.list(folder:"0",access:"expired"); XCTFail() }
        catch Pan115Wire.Failure.expiredAccess {} catch { XCTFail() }
        MockHTTP.reply = { _ in Stub(#"{"state":true,"data":{"42":{"pick_code":"other","url":{"url":"https://cdn.invalid/video"}}}}"#) }
        await fails { try await client.original(id:"42",code:"own",access:"test") }
    }
}
