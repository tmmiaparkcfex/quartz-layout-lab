import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K
import protocol PrismCloudDriveKit.HTTPTransport
import struct PrismCloudDriveKit.HTTPResponse
import class PrismCloudDriveKit.MemoryCredentialVault

private struct GatewayReplay: HTTPTransport {
    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResponse {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.host,"gateway.invalid")
        let data: String
        switch url.path {
        case "/api/auth/login": data = #"{"code":200,"data":{"token":"offline-fixture"}}"#
        case "/api/fs/list":
            XCTAssertEqual(request.value(forHTTPHeaderField:"Authorization"),"offline-fixture")
            data = #"{"code":200,"data":{"content":[{"name":"Series","is_dir":true},{"name":"Movie.2160p.mkv","size":8000},{"name":"poster.jpg"}],"total":3}}"#
        case "/api/fs/get":
            data = #"{"code":200,"data":{"raw_url":"https://cdn.invalid/movie.mkv","header":{"Authorization":"private","Cookie":"private","Referer":"https://drive.uc.cn/"},"sign":"private"}}"#
        case "/api/fs/mkdir":
            data = #"{"code":200,"data":{}}"#
        default: XCTFail("Unexpected network or mutation"); throw PrismError.denied
        }
        let response = try XCTUnwrap(HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil))
        return HTTPResponse(data:Data(data.utf8),response:response)
    }
}

final class DriveShelfTests: XCTestCase {
    func testProfileArchiveOnlyShowsRealReclaimedBytesWhenEnabled() {
        let hidden = DriveShelf(subscriptions:[],bound:[])
        XCTAssertFalse(hidden.displaysReclaimed(0))
        XCTAssertFalse(hidden.displaysReclaimed(1024))
        for shelf in [DriveShelf(subscriptions:[[]],bound:[]),DriveShelf(subscriptions:[],bound:[.openlist])] {
            XCTAssertFalse(shelf.displaysReclaimed(-1))
            XCTAssertFalse(shelf.displaysReclaimed(0))
            XCTAssertTrue(shelf.displaysReclaimed(1))
        }
    }
    func testVisibilityAndStablePriority() throws {
        XCTAssertFalse(DriveShelf(subscriptions:[],bound:[]).visible)
        XCTAssertFalse(DriveShelf(subscriptions:[],bound:[.magnet]).visible)
        XCTAssertTrue(DriveShelf(subscriptions:[[]],bound:[]).visible)
        for drive in DriveShelf.catalog {
            XCTAssertTrue(DriveShelf(subscriptions:[],bound:[drive]).visible)
        }
        let feeds: [[Drive]] = [[.baidu,.quark,.baidu],[.quark,.pan123]]
        let order = DriveShelf(subscriptions:feeds,bound:[.openlist]).ordered
        XCTAssertEqual(Array(order.prefix(3)),[.quark,.baidu,.pan123])
        XCTAssertEqual(order.count,11)
        XCTAssertEqual(Set(order).count,11)
        let restored = try JSONDecoder().decode([[Drive]].self,from:JSONEncoder().encode(feeds))
        XCTAssertEqual(DriveShelf(subscriptions:restored.reversed(),bound:[]).ordered,order)
        XCTAssertEqual(DriveShelf(subscriptions:[feeds[1]],bound:[]).required,[.quark,.pan123])
    }

    func testSubscriptionDomainsNotSubstrings() async throws {
        let input = #"{"sites":[{"type":3,"api":"csp_Quark","ext":"https://pan.baidu.com/s/abc"}],"list":[{"url":"https://pan.quark.cn/s/abc"},{"url":"https://pan.quark.cn/s/def"},{"url":"https://evil.invalid/m.mp4?q=https://115.com/"},{"url":"https://pan.baidu.com.evil.invalid/test.mp4"},{"url":"https://drive.uc.cn/s/abc"}]}"#
        let report = try await BuiltInTVBoxImporter().report(input)
        XCTAssertEqual(report.required,[.quark,.baidu,.uc])
        XCTAssertEqual(report.android,1)
        XCTAssertEqual(report.videos.compactMap(\.drive),[.quark,.quark,.uc])
        XCTAssertNil(DriveShelf.provider(URL(string:"https://bad@pan.quark.cn/s/test")!))
        XCTAssertFalse(Drive.pan115.acceptsAuthorization(URL(string:"https://115.com.evil.invalid/")!))
        XCTAssertFalse(Drive.baidu.acceptsAuthorization(URL(string:"https://openapi.baidu.com:9000/")!))
        XCTAssertTrue(Drive.aliyun.acceptsAuthorization(URL(string:"https://openapi.alipan.com/device")!))
        XCTAssertTrue(Drive.aliyun.acceptsAuthorization(URL(string:"https://passport.aliyundrive.com/qrcodeCheck.htm?lgToken=x")!))
        XCTAssertTrue(Drive.quark.acceptsAuthorization(URL(string:"https://su.quark.cn/4_eMHBJ?token=x")!))
        XCTAssertTrue(Drive.uc.acceptsAuthorization(URL(string:"https://su.uc.cn/4_eMHBJ?token=x")!))
        XCTAssertTrue(Drive.mobile_cloud.acceptsAuthorization(URL(string:"https://yun.139.com/w/#/qrcLogin?sID=a")!))
        XCTAssertTrue(Drive.tianyi_cloud.acceptsAuthorization(URL(string:"https://open.e.189.cn/api/account/qrClinentLogin.do?paras=x")!))
        XCTAssertTrue(Drive.xunlei.acceptsAuthorization(URL(string:"https://xluser-ssl.xunlei.com/api/v1/reurl?action=scan&code=x")!))
        XCTAssertTrue(Drive.pikpak.acceptsAuthorization(URL(string:"https://mypikpak.com/drive/qr-login?client_id=x")!))
        XCTAssertTrue(Drive.baidu.acceptsAuthorization(URL(string:"https://passport.baidu.com/v2/api/qrcode?sign=x")!))
        XCTAssertTrue(Drive.pan123.acceptsAuthorization(URL(string:"https://login.123pan.com/api/user/qr-code/result?uniID=x")!))
        XCTAssertTrue(Drive.pan115.acceptsAuthorization(URL(string:"https://115.com/scan/dg-abc")!))
        XCTAssertFalse(Drive.quark.acceptsAuthorization(URL(string:"https://su.quark.cn.evil.invalid/")!))
        XCTAssertNoThrow(try KitBridge.draft(.openlist,id:"test",secret:"fixture",address:"http://192.168.1.20:5244"))
    }

    func testNoBindingBeforeCommitAndLogoutFencesOldFolder() async throws {
        let vault = MemoryCredentialVault()
        let store = AccountStore(vault:vault,transport:GatewayReplay())
        XCTAssertThrowsError(try KitBridge.draft(.openlist,id:"test",secret:"fixture",address:"http://gateway.invalid"))
        // 123 and 115 now use free QR login; no developer AppID/Secret form is required.
        XCTAssertThrowsError(try KitBridge.draft(.pan123,id:"",secret:"",address:""))
        XCTAssertThrowsError(try KitBridge.draft(.pan115,id:"",secret:"",address:""))
        XCTAssertThrowsError(try KitBridge.draft(.baidu,id:"",secret:"",address:""))
        let draft = try KitBridge.draft(.openlist,id:"test",secret:"fixture",address:"https://gateway.invalid",transport:GatewayReplay())
        XCTAssertThrowsError(try store.commit(draft))
        for await state in draft.login() {
            guard case .success = state else { return XCTFail("Expected gateway verification") }
        }
        XCTAssertFalse(draft.bound)
        XCTAssertNil(store.account(.openlist))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try store.commit(draft)
        }
        do { try await cancelled.value; XCTFail("Cancelled binding committed") } catch is CancellationError {}
        XCTAssertTrue(vault.keys().isEmpty)
        try store.commit(draft)
        let restarted = AccountStore(vault:vault,transport:GatewayReplay())
        let old = try XCTUnwrap(restarted.account(.openlist))
        XCTAssertNil(old.configuration.password)
        XCTAssertNil(old.configuration.username)
        let session = try restarted.session(.openlist,generation:old.generation)
        XCTAssertTrue(session.bound)
        let entries = try await session.directory(nil)
        XCTAssertEqual(entries.map(\.folder),[true,false])
        let (ticket,_) = try await session.stream(entries[1].id)
        XCTAssertEqual(ticket.headers["Referer"],"https://drive.uc.cn/")
        XCTAssertNil(ticket.headers["Cookie"])
        XCTAssertNil(ticket.headers["Sign"])
        XCTAssertNil(ticket.headers["Authorization"])
        let root = try await session.folder(named:AutoCache.folderName,create:true)
        XCTAssertEqual(root.folder,"/"+AutoCache.folderName)
        try restarted.unbind(.openlist)
        XCTAssertFalse(session.bound)
        XCTAssertTrue(vault.keys().isEmpty)
        try restarted.commit(draft)
        XCTAssertThrowsError(try restarted.session(.openlist,generation:old.generation))
        XCTAssertThrowsError(try ScopedVault(store:restarted,drive:.openlist,generation:old.generation).write(old.credential,key:"old"))
        try restarted.unbind(.openlist)
        XCTAssertNil(restarted.account(.openlist))
    }

    func testOnlyPublicRedirectHeadersSurvive() {
        let fields = ["Cookie":"private","authorization":"private","Sign":"private","X-Signed":"private",
                      "Referer":"https://www.alipan.com/","User-Agent":"Prism"]
        XCTAssertEqual(RangedHTTP.publicHeaders(fields),["User-Agent":"Prism","Referer":"https://www.alipan.com/"])
        XCTAssertTrue(RangedHTTP.publicHeaders(["Referer":"https://www.alipan.com/?secret=1"]).isEmpty)
    }
}
