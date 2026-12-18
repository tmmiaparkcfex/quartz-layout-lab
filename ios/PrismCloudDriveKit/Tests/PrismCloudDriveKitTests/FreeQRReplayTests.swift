import Foundation
import XCTest
@testable import PrismCloudDriveKit

final class FreeQRReplayTests: XCTestCase {
    func testWebSessionsCannotBecomePlatformCredentials() async throws {
        let vault = MemoryCredentialVault()
        for drive in [Drive.pan115,.baidu,.aliyun,.pan123] {
            let key = CredentialSession.key(for:drive)
            let old = DriveCredential(account:"offline",accessToken:"sample",extras:["web_qr":"1"])
            try vault.write(JSONEncoder().encode(old),key:key)
            let session = CredentialSession(vault:vault,key:key) { _ in
                XCTFail("No renewal before valid authorization")
                throw PrismError.reauthorize
            }
            let record = await session.load()
            XCTAssertNil(record)
        }
    }
    func testCookieIsNotAccessToken() {
        XCTAssertFalse(DriveCredential(account:"offline",cookie:"sample").canUseOpenAPI)
        XCTAssertFalse(DriveCredential(account:"offline",accessToken:"sample",cookie:"sample").canUseOpenAPI)
    }
    func testPlatformFieldsRequired() {
        XCTAssertFalse(DriveCredential(account:"").canUseOpenAPI)
        XCTAssertTrue(DriveCredential(account:"offline",accessToken:"sample").canUseOpenAPI)
    }
}
