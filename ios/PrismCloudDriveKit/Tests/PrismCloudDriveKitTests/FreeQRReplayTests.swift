import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PrismCloudDriveKit

final class FreeQRReplayTests: XCTestCase {
    func testBaiduFreePassportQRReplay() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let url = try XCTUnwrap(req.url)
            if url.path.hasSuffix("/v2/api/getqrcode") {
                XCTAssertEqual(url.host,"passport.baidu.com")
                XCTAssertEqual(queryValue(req,"lp"),"pc")
                return jsonReply(req,200,#"{"errno":0,"sign":"fixture-sign","imgurl":"passport.baidu.com/v2/api/qrcode?sign=fixture-sign&lp=pc&qrloginfrom=pc"}"#)
            }
            if url.path.hasSuffix("/channel/unicast") {
                XCTAssertEqual(queryValue(req,"channel_id"),"fixture-sign")
                return jsonReply(req,200,#"{"errno":0,"channel_v":"{\"status\":1,\"v\":\"BDUSS=fixturebduss; STOKEN=fixturestoken\"}"}"#)
            }
            XCTFail("Unexpected Baidu free QR route: \(url.path)")
            throw PrismError.denied
        }
        let environment = DriveEnvironment.testing(transport:mock,vault:vault,clock:{ fixedNow })
        let drive = BaiduDrive(environment:environment)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states.count,2)
        if case .code(let text, let action) = states[0] {
            XCTAssertEqual(text,"fixture-sign")
            XCTAssertEqual(action?.host,"passport.baidu.com")
            XCTAssertEqual(action?.path,"/v2/api/qrcode")
        } else { XCTFail("expected QR code state") }
        guard case .success = states[1] else { return XCTFail("expected success") }
        let saved = readCredential(vault,.baidu)
        XCTAssertEqual(saved?.cookie,"BDUSS=fixturebduss; STOKEN=fixturestoken")
        XCTAssertEqual(saved?.extras["web_qr"],"1")
        XCTAssertTrue(drive.bound)
    }

    func testPan115FreeWebQRReplay() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let url = try XCTUnwrap(req.url)
            switch url.path {
            case "/api/1.0/web/1.0/token":
                XCTAssertEqual(url.host,"qrcodeapi.115.com")
                return jsonReply(req,200,#"{"state":1,"code":0,"data":{"uid":"u115","time":1700000000,"sign":"sig115","qrcode":"https://115.com/scan/dg-u115"}}"#)
            case "/get/status/","/get/status":
                XCTAssertEqual(queryValue(req,"uid"),"u115")
                XCTAssertEqual(queryValue(req,"sign"),"sig115")
                return jsonReply(req,200,#"{"state":1,"code":0,"data":{"status":2}}"#)
            case "/app/1.0/web/1.0/login/qrcode":
                XCTAssertEqual(req.httpMethod,"POST")
                XCTAssertTrue(bodyText(req).contains("uid=u115"))
                return jsonReply(req,200,#"{"state":1,"code":0,"data":{"user_id":"115user"}}"#,headers:["Set-Cookie":"UID=fixtureuid; Path=/; Domain=.115.com"])
            default: XCTFail("Unexpected 115 free QR route: \(url.path)"); throw PrismError.denied
            }
        }
        let environment = DriveEnvironment.testing(transport:mock,vault:vault,clock:{ fixedNow })
        let drive = Pan115Drive(environment:environment)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states.count,2)
        if case .code(let text, let action) = states[0] {
            XCTAssertEqual(text,"https://115.com/scan/dg-u115")
            XCTAssertEqual(action?.absoluteString,text)
        } else { XCTFail("expected QR code state") }
        guard case .success = states[1] else { return XCTFail("expected success") }
        XCTAssertEqual(readCredential(vault,.pan115)?.cookie,"UID=fixtureuid")
        XCTAssertEqual(readCredential(vault,.pan115)?.extras["web_qr"],"1")
        XCTAssertTrue(drive.bound)
    }

    func testPan123FreeWebQRReplay() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let url = try XCTUnwrap(req.url)
            switch url.path {
            case "/api/user/qr-code/generate":
                XCTAssertEqual(url.host,"login.123pan.com")
                XCTAssertEqual(req.value(forHTTPHeaderField:"app-version"),"3")
                return jsonReply(req,200,#"{"code":200,"data":{"uniID":"uni-1","url":"https://www.123pan.com/qr-login"}}"#)
            case "/api/user/qr-code/result":
                XCTAssertEqual(queryValue(req,"uniID"),"uni-1")
                return jsonReply(req,200,#"{"code":200,"data":{"loginStatus":3,"token":"t123web"}}"#)
            default: XCTFail("Unexpected 123 free QR route: \(url.path)"); throw PrismError.denied
            }
        }
        let environment = DriveEnvironment.testing(transport:mock,vault:vault,clock:{ fixedNow })
        let drive = Pan123Drive(environment:environment)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states.count,2)
        if case .code(let text, let action) = states[0] {
            XCTAssertTrue(text.contains("env=production&uniID=uni-1&source=123pan&type=login"))
            XCTAssertEqual(action?.absoluteString,text)
        } else { XCTFail("expected QR code state") }
        guard case .success = states[1] else { return XCTFail("expected success") }
        XCTAssertEqual(readCredential(vault,.pan123)?.accessToken,"t123web")
        XCTAssertEqual(readCredential(vault,.pan123)?.extras["web_qr"],"1")
        XCTAssertTrue(drive.bound)
    }
}
