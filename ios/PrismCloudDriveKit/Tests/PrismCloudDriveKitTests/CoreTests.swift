import XCTest
@testable import PrismCloudDriveKit

final class CoreContractTests: XCTestCase {

    func testSHA256KnownVectors() {
        XCTAssertEqual(SHA256.hex(SHA256.hash(Data("abc".utf8))),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex(SHA256.hash(Data())),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testPKCEBase64URLShape() {
        let verifier = SecureRandom.base64URL(SecureRandom.bytes(48))
        XCTAssertEqual(verifier.count, 64)
        XCTAssertFalse(verifier.contains("+"))
        XCTAssertFalse(verifier.contains("/"))
        XCTAssertFalse(verifier.contains("="))
        let challenge = SecureRandom.base64URL(SHA256.hash(Data(verifier.utf8)))
        XCTAssertEqual(challenge.count, 43)
        XCTAssertTrue(challenge.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }

    func testShareParsingForEverySupportedDrive() throws {
        let cases: [(Drive, String, String, String)] = [
            (.aliyun, "https://www.alipan.com/s/Abc123", "Abc123", ""),
            (.quark, "https://pan.quark.cn/s/Quark123", "Quark123", ""),
            (.pan115, "https://115.com/s/Sw115abc?pwd=ab12", "Sw115abc", "ab12"),
            (.pan115, "https://anxia.com/s/Sw115abc", "Sw115abc", ""),
            (.baidu, "https://pan.baidu.com/s/1BaiduXyz?pwd=zz99", "1BaiduXyz", "zz99"),
            (.baidu, "https://pan.baidu.com/share/init?surl=BaiduSurl99", "BaiduSurl99", ""),
            (.mobile_cloud, "https://caiyun.139.com/m/i?Abc123", "Abc123", ""),
            (.mobile_cloud, "https://yun.139.com/w/i/MCloud77", "MCloud77", ""),
            (.tianyi_cloud, "https://cloud.189.cn/t/Ty123abc", "Ty123abc", ""),
            (.tianyi_cloud, "https://cloud.189.cn/web/share?code=TianyiCode9", "TianyiCode9", ""),
            (.pan123, "https://www.123pan.com/s/Pan123.html", "Pan123", ""),
            (.uc, "https://drive.uc.cn/s/Uc123", "Uc123", ""),
            (.xunlei, "https://pan.xunlei.com/s/Xl123?pwd=xl99", "Xl123", "xl99"),
            (.pikpak, "https://mypikpak.com/s/Pk123", "Pk123", "")
        ]
        for (drive, link, code, password) in cases {
            let share = try DriveShare(drive, url: URL(string: link)!, password: "")
            XCTAssertEqual(share.drive, drive)
            XCTAssertEqual(share.code, code, link)
            XCTAssertEqual(share.password, password, link)
        }
    }

    func testExplicitPasswordWins() throws {
        let share = try DriveShare(.quark, url: URL(string: "https://pan.quark.cn/s/Quark123?pwd=aaaa")!, password: "bbbb")
        XCTAssertEqual(share.password, "bbbb")
    }

    func testShareParsingRejectsHostileInput() {
        let hostile = [
            "http://pan.quark.cn/s/Quark123",
            "https://pan.quark.cn.evil.example/s/Quark123",
            "https://user:pass@pan.quark.cn/s/Quark123",
            "https://pan.quark.cn/s/Quark%2F123",
            "https://pan.quark.cn/s/Quark123?pwd=aa&password=bb",
            "https://pan.quark.cn/other/Quark123"
        ]
        for link in hostile {
            XCTAssertThrowsError(try DriveShare(.quark, url: URL(string: link)!), link)
        }
        XCTAssertThrowsError(try DriveShare(.openlist, url: URL(string: "https://example.com/s/x")!))
    }

    func testReceiptRoundTripAndTamperRejection() throws {
        let nonce = UUID()
        let handle = Receipts.make(drive: .aliyun, account: "u1", folder: "cache", file: "f1",
                                   bytes: 100, remoteRevision: "md5|a b|中文", nonce: nonce)
        XCTAssertEqual(ReceiptCodec.remote(handle.revision), "md5|a b|中文")
        XCTAssertEqual(ReceiptCodec.nonce(handle.revision), nonce)
        XCTAssertEqual(try Receipts.verify(handle, account: "u1", folder: "cache", file: "f1",
                                           bytes: 100, remoteRevision: "md5|a b|中文"), handle)
        XCTAssertThrowsError(try Receipts.verify(handle, account: "u2", folder: "cache", file: "f1",
                                                 bytes: 100, remoteRevision: "md5|a b|中文"))
        XCTAssertThrowsError(try Receipts.verify(handle, account: "u1", folder: "cache", file: "f1",
                                                 bytes: 101, remoteRevision: "md5|a b|中文"))
        XCTAssertThrowsError(try Receipts.verify(handle, account: "u1", folder: "cache", file: "f1",
                                                 bytes: 100, remoteRevision: "md5|changed"))
        let otherNonce = Receipts.make(drive: .aliyun, account: "u1", folder: "cache", file: "f1",
                                       bytes: 100, remoteRevision: "md5|a b|中文", nonce: UUID())
        XCTAssertNotEqual(handle, otherNonce)
        XCTAssertNil(ReceiptCodec.remote("v1.not-base64"))
    }

    func testVideoChoicePrefersLargest4KMatch() {
        let entries = [
            ShareEntry(id: "1", name: "sample.mkv", bytes: 100, folder: false),
            ShareEntry(id: "2", name: "Dune.2021.2160p.mkv", bytes: 200, folder: false),
            ShareEntry(id: "3", name: "Dune.2021.mp4", bytes: 50, folder: false)
        ]
        XCTAssertEqual(VideoChoice.best(entries, hint: "Dune", name: \.name, size: \.bytes)?.id, "2")
        XCTAssertTrue(VideoChoice.supports("movie.m2ts"))
        XCTAssertFalse(VideoChoice.supports("poster.jpg"))
    }

    func testMemoryVaultRoundTripAndDelete() throws {
        let vault = MemoryCredentialVault()
        XCTAssertNil(try vault.read("k"))
        try vault.write(Data("v".utf8), key: "k")
        XCTAssertEqual(try vault.read("k"), Data("v".utf8))
        vault.delete("k")
        XCTAssertNil(try vault.read("k"))
    }

    func testCredentialSessionRefreshesExpiredCredentialOnce() async throws {
        let vault = MemoryCredentialVault()
        let clock = MutableClock(fixedNow)
        let refreshCount = Counter()
        let session = CredentialSession(vault: vault, key: "test.key", clock: { clock.now }) { credential in
            _ = refreshCount.hit("refresh")
            var next = credential
            next.accessToken = "new-token"
            next.expiresAt = fixedNow.addingTimeInterval(3600)
            return next
        }
        try await session.save(DriveCredential(account: "u", accessToken: "old", refreshToken: "r",
                                               expiresAt: fixedNow.addingTimeInterval(10)))
        let first = try await session.valid()
        XCTAssertEqual(first.accessToken, "new-token")
        let second = try await session.valid()
        XCTAssertEqual(second.accessToken, "new-token")
        XCTAssertEqual(refreshCount.value("refresh"), 1)
        XCTAssertEqual(readCredential(vault, .quark), nil)
    }

    func testCredentialSessionClearsOnConfirmedReauthorization() async throws {
        let vault = MemoryCredentialVault()
        let session = CredentialSession(vault: vault, key: "test.revoked", clock: { fixedNow }) { _ in
            throw PrismError.reauthorize
        }
        try await session.save(DriveCredential(account: "u", accessToken: "old", refreshToken: "r",
                                               expiresAt: fixedNow.addingTimeInterval(-10)))
        do {
            _ = try await session.valid()
            XCTFail("expected reauthorize")
        } catch let error as PrismError {
            XCTAssertEqual(error, .reauthorize)
        }
        let remaining = try vault.read("test.revoked")
        XCTAssertNil(remaining)
    }

    func testEndpointPolicy() {
        XCTAssertTrue(EndpointPolicy.valid(URL(string: "https://openapi.alipan.com/adrive/v1.0")!))
        XCTAssertFalse(EndpointPolicy.valid(URL(string: "https://user@openapi.alipan.com/")!))
        XCTAssertTrue(EndpointPolicy.isLocal(URL(string: "http://127.0.0.1:5244/api")!))
        XCTAssertTrue(EndpointPolicy.isLocal(URL(string: "http://192.168.1.20:5244")!))
        XCTAssertTrue(EndpointPolicy.secure(URL(string: "http://127.0.0.1:5244")!, allowLocalHTTP: true))
        XCTAssertFalse(EndpointPolicy.secure(URL(string: "http://example.com")!, allowLocalHTTP: true))
        XCTAssertFalse(EndpointPolicy.isLocal(URL(string: "https://8.8.8.8/")!))
    }

    func testRegistryCoversAllElevenDrives() {
        let vault = MemoryCredentialVault()
        let transport = MockTransport { request in jsonReply(request, 404, "{}") }
        let environment = DriveEnvironment.testing(transport: transport, vault: vault, clock: { fixedNow })
        XCTAssertEqual(Drive.allCases.count, 11)
        for drive in Drive.allCases {
            let browser = DriveRegistry.browser(for: drive, environment: environment)
            let authorized = DriveRegistry.authorized(for: drive, environment: environment)
            XCTAssertEqual(browser.drive, drive)
            XCTAssertEqual(authorized.drive, drive)
            XCTAssertFalse(browser.isBound)
            XCTAssertFalse(authorized.bound)
        }
        XCTAssertEqual(Drive.allCases.filter(\.isCore).count, 6)
    }

    func testAliyunLoginWithoutConfigurationYieldsUnavailable() async {
        let vault = MemoryCredentialVault()
        let transport = MockTransport { request in jsonReply(request, 404, "{}") }
        let environment = DriveEnvironment.testing(transport: transport, vault: vault, clock: { fixedNow })
        let drive = AliyunDrive(environment: environment)
        let states = await collectStates(drive.login())
        XCTAssertTrue(transport.requests.allSatisfy { $0.url?.host == "passport.aliyundrive.com" })
        XCTAssertEqual(states.count, 1)
        if case .unavailable = states[0] {} else { XCTFail("expected unavailable, got \(states)") }
    }

    func testMD5SHA1AndAES128For139() {
        XCTAssertEqual(MD5.hex(MD5.hash(Data("abc".utf8))), "900150983cd24fb0" + "d6963f7d28e17f72")
        XCTAssertEqual(SHA1.hex(SHA1.hash(Data("abc".utf8))), "a9993e364706816aba3e25717850c26c9cd0d89d")
        let key = Data(repeating: 0, count: 16)
        let cipher = hexData("dbe9a9740cbb4dca" + "c301ed52400d2e4a")
        let plain = AES128ECB.decrypt(cipher, key: key)
        XCTAssertEqual(plain.flatMap { String(data: $0, encoding: .utf8) }, "{\"ok\":1}")
    }

    private func hexData(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(String(text[index..<next]), radix: 16)!)
            index = next
        }
        return data
    }


    func testMobileCloudSignatureVector() {
        let body = "{\"msisdn\":\"\",\"random\":\"\",\"dycpwd\":\"ABC123\",\"cpid\":292,\"clienttype\":670,\"version\":\"mCloud_4.3.0_536\",\"pintype\":21,\"secinfo\":\"XYZ\",\"verType\":2,\"loginMode\":\"0\",\"extInfo\":{\"ifOpenAccount\":\"0\"}}"
        XCTAssertEqual(MobileCloudDrive.signature(dataString: body,
                                                  timestamp: "2026-12-17 19:00:00",
                                                  nonce: "NONCE1234567890"),
                       "BCAFAC9B8687EE04" + "971D625A5601F0BD")
    }

}

final class MutableClock: @unchecked Sendable {
    var now: Date
    init(_ date: Date) { now = date }

}
