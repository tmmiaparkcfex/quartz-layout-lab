import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PrismCloudDriveKit

final class ProviderReplayTests: XCTestCase {

    // MARK: 阿里云盘

    func testAliyunDeviceLoginPersistsCredential() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/oauth/authorize/qrcode") {
                return jsonReply(req, 200, #"{"device_code":"dev-1","user_code":"U123","verification_uri":"https://openapi.alipan.com/device","verification_uri_complete":"https://openapi.alipan.com/device?code=U123","expires_in":30,"interval":1}"#)
            }
            if path.hasSuffix("/oauth/token") {
                return jsonReply(req, 200, #"{"access_token":"tok-new","refresh_token":"ref-new","expires_in":3600}"#)
            }
            if path.hasSuffix("/adrive/v1.0/user/get") {
                return jsonReply(req, 200, #"{"user_id":"u-9","user_name":"neo","default_drive_id":"drive-9"}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = AliyunDrive(environment: environment, configuration: DriveConfiguration(clientID: "cid", clientSecret: "sec"))
        let states = await collectStates(drive.login())
        XCTAssertEqual(states.count, 2)
        if case .code(let text, let action) = states[0] {
            XCTAssertEqual(text, "U123")
            XCTAssertEqual(action?.absoluteString, "https://openapi.alipan.com/device?code=U123")
        } else {
            XCTFail("expected code state")
        }
        XCTAssertEqual(states[1], .success)
        let saved = readCredential(vault, .aliyun)
        XCTAssertEqual(saved?.account, "u-9")
        XCTAssertEqual(saved?.accessToken, "tok-new")
        XCTAssertEqual(saved?.refreshToken, "ref-new")
        XCTAssertEqual(saved?.extras["drive_id"], "drive-9")
    }

    func testAliyunListAndDirectStream() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .aliyun, DriveCredential(account: "u-9", accessToken: "tok", refreshToken: "ref",
                                                           expiresAt: futureExpiry, extras: ["drive_id": "drive-9"]))
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/openFile/list") {
                return jsonReply(req, 200, #"{"items":[{"file_id":"f1","name":"movie.mkv","type":"file","size":12345,"updated_at":"2024-01-02T03:04:05Z","revision_id":"rev1"},{"file_id":"d1","name":"Movies","type":"folder"}],"next_marker":"m2"}"#)
            }
            if path.hasSuffix("/openFile/getDownloadUrl") {
                return jsonReply(req, 200, #"{"url":"https://dl.example.com/f1","expiration":"2026-12-17T00:00:00Z","size":12345}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = AliyunDrive(environment: environment)
        let page = try await drive.listDirectory(folderID: nil, cursor: nil)
        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(page.items[0].id, "f1")
        XCTAssertFalse(page.items[0].isFolder)
        XCTAssertEqual(page.items[0].sizeBytes, 12345)
        XCTAssertTrue(page.items[1].isFolder)
        XCTAssertEqual(page.nextCursor, "m2")

        let listRequest = mock.requests.first { $0.url?.path.hasSuffix("/openFile/list") == true }!
        XCTAssertEqual(headerValue(listRequest, "Authorization"), "Bearer tok")
        XCTAssertTrue(bodyText(listRequest).contains("\"drive_id\":\"drive-9\""))

        let ticket = try await drive.directStreamURL(fileID: "f1")
        XCTAssertEqual(ticket.url.absoluteString, "https://dl.example.com/f1")
        XCTAssertEqual(ticket.sizeBytes, 12345)
        XCTAssertEqual(ticket.expiresAt, HTTPBuild.iso8601("2026-12-17T00:00:00Z"))
        XCTAssertTrue(ticket.headers["User-Agent"]?.contains("Prism4K") == true)
    }

    func testAliyunRefreshesOnUnauthorizedAndRetries() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .aliyun, DriveCredential(account: "u-9", accessToken: "old", refreshToken: "ref",
                                                           expiresAt: futureExpiry, extras: ["drive_id": "drive-9"]))
        let counter = Counter()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/oauth/token") {
                return jsonReply(req, 200, #"{"access_token":"fresh","refresh_token":"ref2","expires_in":3600}"#)
            }
            if path.hasSuffix("/openFile/list") {
                if counter.hit("list") == 1 { return jsonReply(req, 401, "{}") }
                return jsonReply(req, 200, #"{"items":[],"next_marker":""}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = AliyunDrive(environment: environment, configuration: DriveConfiguration(clientID: "cid", clientSecret: "sec"))
        let page = try await drive.listDirectory(folderID: nil, cursor: nil)
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertEqual(counter.value("list"), 2)
        XCTAssertEqual(readCredential(vault, .aliyun)?.accessToken, "fresh")
        let lists = mock.requests.filter { $0.url?.path.hasSuffix("/openFile/list") == true }
        XCTAssertEqual(headerValue(lists[0], "Authorization"), "Bearer old")
        XCTAssertEqual(headerValue(lists[1], "Authorization"), "Bearer fresh")
    }

    // MARK: 夸克

    func testQuarkShareReceiveReceiptAndVerifiedRemoval() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .quark, DriveCredential(account: "q-user", accessToken: "",
                                                          expiresAt: futureExpiry, cookie: "__puus=session"))
        let counter = Counter()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            if path.hasSuffix("/share/sharepage/token") {
                return jsonReply(req, 200, #"{"status":200,"code":0,"data":{"stoken":"st1"}}"#)
            }
            if path.hasSuffix("/share/sharepage/detail") {
                return jsonReply(req, 200, #"{"status":200,"code":0,"data":{"list":[{"fid":"file1","file_name":"Dune.2160p.mkv","size":1000,"file_type":0,"share_fid_token":"ft1"}],"total":1}}"#)
            }
            if path.hasSuffix("/share/sharepage/save") {
                return jsonReply(req, 200, #"{"status":200,"code":0,"data":{"task_id":"task1"}}"#)
            }
            if path.hasSuffix("/task") {
                return jsonReply(req, 200, #"{"status":200,"code":0,"data":{"status":2}}"#)
            }
            if path.hasSuffix("/file/sort") {
                let pdir = queryValue(req, "pdir_fid") ?? ""
                if pdir == "cache1" {
                    return jsonReply(req, 200, #"{"status":200,"code":0,"data":{"list":[{"fid":"new1","file_name":"Dune.2160p.mkv","size":1000,"file_type":0}],"total":1}}"#)
                }
                return jsonReply(req, 200, #"{"status":200,"code":0,"data":{"list":[],"total":0}}"#)
            }
            if path.hasSuffix("/file/info") {
                let size = counter.value("tamper") == 1 ? 999 : 1000
                return jsonReply(req, 200, "{\"status\":200,\"code\":0,\"data\":{\"fid\":\"new1\",\"file_name\":\"Dune.2160p.mkv\",\"size\":\(size),\"pdir_fid\":\"cache1\",\"md5\":\"md5abc\",\"updated_at\":\"2025-01-01T00:00:00Z\"}}")
            }
            if path.hasSuffix("/file/download") {
                return jsonReply(req, 200, #"{"status":200,"code":0,"data":[{"fid":"new1","file_name":"Dune.2160p.mkv","size":1000,"download_url":"https://dl.quark.cn/new1"}]}"#)
            }
            if path.hasSuffix("/file/delete") {
                _ = counter.hit("delete")
                return jsonReply(req, 200, #"{"status":200,"code":0,"data":{}}"#)
            }
            if method == "POST" && path.hasSuffix("/clouddrive/file") {
                return jsonReply(req, 200, #"{"status":200,"code":0,"data":{"fid":"cache1","file_name":".Prism4K_AutoCache"}}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = QuarkDrive(environment: environment,
                               configuration: DriveConfiguration(extra: ["taskPollNanos": "1000000"]))
        let root = try await drive.folder(named: AutoCacheFolder.name, create: true)
        XCTAssertEqual(root.folder, "cache1")
        XCTAssertEqual(root.account, "q-user")

        let share = try DriveShare(.quark, url: URL(string: "https://pan.quark.cn/s/Quark123")!, password: "abcd")
        let listed = try await drive.list(share, folder: nil, page: nil)
        guard case .available(let sharePage) = listed else { return XCTFail("expected available share page") }
        XCTAssertEqual(sharePage.entries.first?.id, "file1")
        XCTAssertEqual(sharePage.entries.first?.bytes, 1000)

        let nonce = UUID()
        let handle = try await drive.receive(share, file: sharePage.entries[0], root: root, nonce: nonce)
        XCTAssertEqual(handle.fileID, "new1")
        XCTAssertEqual(handle.bytes, 1000)
        XCTAssertEqual(handle.folderID, "cache1")
        XCTAssertEqual(handle.creationNonce, nonce)
        XCTAssertNotNil(ReceiptCodec.remote(handle.revision))

        let fetched = try await drive.receipt(handle)
        XCTAssertEqual(fetched, handle)

        let ticket = try await drive.original(handle)
        XCTAssertEqual(ticket.url.absoluteString, "https://dl.quark.cn/new1")
        XCTAssertEqual(ticket.headers["Cookie"], "__puus=session")
        XCTAssertEqual(ticket.headers["Referer"], "https://pan.quark.cn/")

        // Forged nonce must be refused before any remote delete call.
        let forged = CloudFileHandle(drive: handle.drive, account: handle.account, folderID: handle.folderID,
                                     fileID: handle.fileID, bytes: handle.bytes,
                                     revision: ReceiptCodec.revision(remote: "md5abc", nonce: UUID()),
                                     creationNonce: UUID())
        let forgedResult = try await drive.removeIfUnchanged(forged, purgeOnlyThisEntry: false)
        XCTAssertFalse(forgedResult)
        XCTAssertEqual(counter.value("delete"), 0)

        let removed = try await drive.removeIfUnchanged(handle, purgeOnlyThisEntry: true)
        XCTAssertTrue(removed)
        XCTAssertEqual(counter.value("delete"), 1)

        // Remote file changed after the receipt: fail closed, never delete.
        _ = counter.hit("tamper")
        let refused = try await drive.removeIfUnchanged(handle, purgeOnlyThisEntry: true)
        XCTAssertFalse(refused)
        XCTAssertEqual(counter.value("delete"), 1)
    }

    // MARK: 115

    func testPan115ListAndOriginalStream() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .pan115, DriveCredential(account: "115user", accessToken: "t115",
                                                           refreshToken: "r115", expiresAt: futureExpiry))
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/open/ufile/files") {
                return jsonReply(req, 200, #"{"state":1,"code":0,"data":[{"fid":"f1","fn":"movie.mkv","fc":"1","fs":2000,"pc":"pick1"},{"fid":"d1","fn":"Movies","fc":"0"}]}"#)
            }
            if path.hasSuffix("/open/ufile/info") {
                return jsonReply(req, 200, #"{"state":1,"code":0,"data":{"fid":"f1","fn":"movie.mkv","fs":2000,"pid":"0","pc":"pick1"}}"#)
            }
            if path.hasSuffix("/open/ufile/downurl") {
                return jsonReply(req, 200, #"{"state":1,"code":0,"data":{"f1":{"file_name":"movie.mkv","file_size":2000,"pick_code":"pick1","url":{"url":"https://cdn.115.com/f1"}}}}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = Pan115Drive(environment: environment)
        let page = try await drive.listDirectory(folderID: nil, cursor: nil)
        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(page.items[0].id, "f1")
        XCTAssertFalse(page.items[0].isFolder)
        XCTAssertEqual(page.items[0].sizeBytes, 2000)
        XCTAssertTrue(page.items[1].isFolder)
        let listRequest = mock.requests.first { $0.url?.path.hasSuffix("/open/ufile/files") == true }!
        XCTAssertEqual(headerValue(listRequest, "Authorization"), "Bearer t115")
        let ticket = try await drive.directStreamURL(fileID: "f1")
        XCTAssertEqual(ticket.url.absoluteString, "https://cdn.115.com/f1")
        XCTAssertEqual(ticket.sizeBytes, 2000)
    }

    // MARK: 百度

    func testBaiduListAndDlink() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .baidu, DriveCredential(account: "uk-1", accessToken: "btok",
                                                          expiresAt: futureExpiry, extras: ["uk": "uk-1"]))
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/xpan/file") {
                return jsonReply(req, 200, #"{"errno":0,"list":[{"fs_id":101,"path":"/movies/a.mkv","server_filename":"a.mkv","size":999,"isdir":0,"server_mtime":1700000000},{"fs_id":102,"path":"/movies","server_filename":"movies","isdir":1}]}"#)
            }
            if path.hasSuffix("/xpan/multimedia") {
                return jsonReply(req, 200, #"{"errno":0,"list":[{"fs_id":101,"dlink":"https://dl.baidu.com/101?sign=x","size":999}]}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = BaiduDrive(environment: environment)
        let page = try await drive.listDirectory(folderID: nil, cursor: nil)
        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(page.items[0].id, "101")
        XCTAssertFalse(page.items[0].isFolder)
        XCTAssertEqual(page.items[1].id, "/movies")
        XCTAssertTrue(page.items[1].isFolder)
        let ticket = try await drive.directStreamURL(fileID: "101")
        XCTAssertEqual(ticket.url.host, "dl.baidu.com")
        XCTAssertEqual(queryValue(URLRequest(url: ticket.url), "access_token"), "btok")
        XCTAssertEqual(ticket.headers["User-Agent"], "pan.baidu.com")
        XCTAssertEqual(ticket.sizeBytes, 999)
    }

    // MARK: 移动云盘

    func testMobileCloudShareReceiveAndCleanup() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .mobile_cloud, DriveCredential(account: "m-user", accessToken: "mtok", expiresAt: futureExpiry))
        let counter = Counter()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/api/file/list") {
                return jsonReply(req, 200, #"{"code":0,"data":{"items":[],"nextPage":null}}"#)
            }
            if path.hasSuffix("/api/folder/create") {
                return jsonReply(req, 200, #"{"code":0,"data":{"id":"cache-m"}}"#)
            }
            if path.hasSuffix("/api/share/list") {
                return jsonReply(req, 200, #"{"code":0,"data":{"items":[{"id":"file1","name":"Dune.2160p.mkv","size":5000,"isFolder":false}],"nextPage":null}}"#)
            }
            if path.hasSuffix("/api/share/save") {
                return jsonReply(req, 200, #"{"code":0,"data":{"fileId":"newm1"}}"#)
            }
            if path.hasSuffix("/api/file/info") {
                return jsonReply(req, 200, #"{"code":0,"data":{"id":"newm1","parentId":"cache-m","size":5000,"etag":"e1"}}"#)
            }
            if path.hasSuffix("/api/file/download") {
                return jsonReply(req, 200, #"{"code":0,"data":{"url":"https://dl.139.com/newm1","size":5000}}"#)
            }
            if path.hasSuffix("/api/file/delete") {
                _ = counter.hit("delete")
                return jsonReply(req, 200, #"{"code":0,"data":{}}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = MobileCloudDrive(environment: environment)
        let root = try await drive.folder(named: AutoCacheFolder.name, create: true)
        XCTAssertEqual(root.folder, "cache-m")
        let share = try DriveShare(.mobile_cloud, url: URL(string: "https://caiyun.139.com/m/i?Abc123")!)
        let listed = try await drive.list(share, folder: nil, page: nil)
        guard case .available(let sharePage) = listed, let entry = sharePage.entries.first else {
            return XCTFail("expected share entry")
        }
        let handle = try await drive.receive(share, file: entry, root: root, nonce: UUID())
        XCTAssertEqual(handle.fileID, "newm1")
        let receiptAfter = try await drive.receipt(handle)
        XCTAssertEqual(receiptAfter, handle)
        let ticket = try await drive.original(handle)
        XCTAssertEqual(ticket.url.absoluteString, "https://dl.139.com/newm1")
        let removedAfter = try await drive.removeIfUnchanged(handle, purgeOnlyThisEntry: true)
        XCTAssertTrue(removedAfter)
        XCTAssertEqual(counter.value("delete"), 1)
    }

    // MARK: 天翼云盘

    func testTianyiListAndShareFlow() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .tianyi_cloud, DriveCredential(account: "ty-user", accessToken: "tytok", expiresAt: futureExpiry))
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/listFiles.action") {
                return jsonReply(req, 200, #"{"fileListAO":{"folderList":[{"id":"cache-ty","name":".Prism4K_AutoCache"},{"id":"d1","name":"Movies"}],"fileList":[{"id":"f1","name":"movie.mkv","size":1000,"lastOpTime":1700000000}]}}"#)
            }
            if path.hasSuffix("/getShareInfoByCodeV2.action") {
                return jsonReply(req, 200, #"{"shareId":"sh1"}"#)
            }
            if path.hasSuffix("/listShareDir.action") {
                return jsonReply(req, 200, #"{"fileListAO":{"folderList":[],"fileList":[{"id":"sf1","name":"Dune.2160p.mkv","size":2000}]}}"#)
            }
            if path.hasSuffix("/saveFile.action") {
                return jsonReply(req, 200, #"{"fileId":"newty1"}"#)
            }
            if path.hasSuffix("/createFolder.action") {
                return jsonReply(req, 200, #"{"id":"cache-ty"}"#)
            }
            if path.hasSuffix("/getFileInfo.action") {
                let fid = queryValue(req, "fileId") ?? ""
                if fid == "newty1" {
                    return jsonReply(req, 200, #"{"id":"newty1","name":"Dune.2160p.mkv","size":2000,"parentId":"cache-ty","md5":"md5tynew"}"#)
                }
                return jsonReply(req, 200, #"{"id":"f1","name":"movie.mkv","size":1000,"parentId":"-1","md5":"md5ty"}"#)
            }
            if path.hasSuffix("/getFileDownloadUrl.action") {
                let fid = queryValue(req, "fileId") ?? ""
                if fid == "newty1" {
                    return jsonReply(req, 200, #"{"fileDownloadUrl":"https://dl.189.cn/newty1","size":2000}"#)
                }
                return jsonReply(req, 200, #"{"fileDownloadUrl":"https://dl.189.cn/f1","size":1000}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = TianyiCloudDrive(environment: environment)
        let page = try await drive.listDirectory(folderID: nil, cursor: nil)
        XCTAssertEqual(page.items.count, 3)
        XCTAssertEqual(page.items.first?.id, "cache-ty")
        XCTAssertTrue(page.items.first?.isFolder == true)
        let root = try await drive.folder(named: AutoCacheFolder.name, create: true)
        XCTAssertEqual(root.folder, "cache-ty")
        let share = try DriveShare(.tianyi_cloud, url: URL(string: "https://cloud.189.cn/t/Ty123abc")!)
        let listed = try await drive.list(share, folder: nil, page: nil)
        guard case .available(let sharePage) = listed, let entry = sharePage.entries.first else {
            return XCTFail("expected share page")
        }
        let handle = try await drive.receive(share, file: entry, root: root, nonce: UUID())
        XCTAssertEqual(handle.fileID, "newty1")
        let receiptAfter = try await drive.receipt(handle)
        XCTAssertEqual(receiptAfter, handle)
        let ticket = try await drive.original(handle)
        XCTAssertEqual(ticket.url.absoluteString, "https://dl.189.cn/newty1")
        let ticketForNew = try await drive.directStreamURL(fileID: "f1")
        XCTAssertEqual(ticketForNew.sizeBytes, 1000)
    }

    // MARK: 123 云盘

    func testPan123LoginListAndStream() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/api/v1/access_token") {
                return jsonReply(req, 200, #"{"code":0,"data":{"accessToken":"t123","expiresIn":3600}}"#)
            }
            if path.hasSuffix("/api/v1/user/info") {
                return jsonReply(req, 200, #"{"code":0,"data":{"uid":"123u"}}"#)
            }
            if path.hasSuffix("/api/v1/file/list") {
                return jsonReply(req, 200, #"{"code":0,"data":{"fileList":[{"fileId":555,"fileName":"movie.mkv","size":7000,"type":0,"parentFileId":0,"etag":"e123","updatedAt":"2025-01-01T00:00:00Z"}],"next":0}}"#)
            }
            if path.hasSuffix("/api/v1/file/download_info") {
                return jsonReply(req, 200, #"{"code":0,"data":{"downloadUrl":"https://dl.123pan.com/555","size":7000}}"#)
            }
            if path.hasSuffix("/api/v1/file/detail") {
                return jsonReply(req, 200, #"{"code":0,"data":{"fileId":"555","fileName":"movie.mkv","size":7000,"parentFileId":0,"etag":"e123"}}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let config = DriveConfiguration(clientID: "cid", clientSecret: "csec")
        let drive = Pan123Drive(environment: environment, configuration: config)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states, [.success])
        XCTAssertEqual(readCredential(vault, .pan123)?.accessToken, "t123")
        XCTAssertEqual(readCredential(vault, .pan123)?.account, "123u")

        let page = try await drive.listDirectory(folderID: "0", cursor: "0")
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items[0].id, "555")
        XCTAssertEqual(page.items[0].name, "movie.mkv")
        let ticket = try await drive.directStreamURL(fileID: "555")
        XCTAssertEqual(ticket.url.absoluteString, "https://dl.123pan.com/555")
        let listRequest = mock.requests.first { $0.url?.path.hasSuffix("/api/v1/file/list") == true }!
        XCTAssertEqual(headerValue(listRequest, "Authorization"), "Bearer t123")
    }

    // MARK: 迅雷

    func testXunleiListAndRedirectDownload() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .xunlei, DriveCredential(account: "xl-u", accessToken: "xltok", expiresAt: futureExpiry))
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/drive/v1/files") {
                return jsonReply(req, 200, #"{"files":[{"id":"xf1","name":"movie.mkv","kind":"drive#file","size":3000,"modified_time":1700000000,"parent_id":""},{"id":"xd1","name":"Movies","kind":"drive#folder"}],"next_page_token":""}"#)
            }
            if path.hasSuffix("/drive/v1/files/xf1/download_url") {
                return jsonReply(req, 302, "", headers: ["Location": "https://dl.xunlei.com/xf1"])
            }
            if path.hasSuffix("/drive/v1/files/xf1") {
                return jsonReply(req, 200, #"{"id":"xf1","name":"movie.mkv","size":3000,"parent_id":"","modified_time":1700000000,"sha1":"sha1x"}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = XunleiDrive(environment: environment)
        let page = try await drive.listDirectory(folderID: nil, cursor: nil)
        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(page.items[0].id, "xf1")
        XCTAssertFalse(page.items[0].isFolder)
        XCTAssertTrue(page.items[1].isFolder)
        let ticket = try await drive.directStreamURL(fileID: "xf1")
        XCTAssertEqual(ticket.url.absoluteString, "https://dl.xunlei.com/xf1")
    }

    // MARK: PikPak

    func testPikPakTokenLoginAndStream() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/drive/v1/files") {
                return jsonReply(req, 200, #"{"files":[{"id":"pf1","name":"movie.mkv","kind":"drive#file","size":9000,"parent_id":"","modified_time":1700000000}],"next_page_token":""}"#)
            }
            if path.hasSuffix("/drive/v1/files/pf1/download") {
                return jsonReply(req, 200, #"{"web_content_link":"https://dl.pikpak.com/pf1","size":9000}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let config = DriveConfiguration(token: "pktok", extra: ["account": "pk-user"])
        let drive = PikPakDrive(environment: environment, configuration: config)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states, [.success])
        XCTAssertEqual(readCredential(vault, .pikpak)?.accessToken, "pktok")
        let page = try await drive.listDirectory(folderID: nil, cursor: nil)
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items[0].id, "pf1")
        let ticket = try await drive.directStreamURL(fileID: "pf1")
        XCTAssertEqual(ticket.url.absoluteString, "https://dl.pikpak.com/pf1")
        XCTAssertEqual(ticket.sizeBytes, 9000)
    }

    // MARK: OpenList

    func testOpenListListRawURLHeadersAndRemoveGuard() async throws {
        let vault = MemoryCredentialVault()
        let counter = Counter()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/api/me") {
                return jsonReply(req, 200, #"{"code":200,"data":{"username":"admin"}}"#)
            }
            if path.hasSuffix("/api/fs/list") {
                return jsonReply(req, 200, #"{"code":200,"data":{"content":[{"name":"Movies","size":0,"is_dir":true},{"name":"movie.mkv","size":4000,"is_dir":false}],"total":2}}"#)
            }
            if path.hasSuffix("/api/fs/get") {
                let body = bodyText(req)
                if body.contains("Prism4K_AutoCache") && body.contains("movie.mkv") {
                    return jsonReply(req, 200, #"{"code":200,"data":{"name":"movie.mkv","is_dir":false,"size":4000,"raw_url":"/d/cache.mkv","header":{},"sign":"sig-2","modified":"2025-01-01T00:00:00Z"}}"#)
                }
                if body.contains("Prism4K_AutoCache") {
                    return jsonReply(req, 200, #"{"code":200,"data":{"name":".Prism4K_AutoCache","is_dir":true,"size":0}}"#)
                }
                return jsonReply(req, 200, #"{"code":200,"data":{"name":"movie.mkv","is_dir":false,"size":4000,"raw_url":"/d/movie.mkv?sign=abc","header":{"Referer":"http://127.0.0.1:5244/"},"sign":"sig-123","modified":"2025-01-01T00:00:00Z"}}"#)
            }
            if path.hasSuffix("/api/fs/mkdir") {
                return jsonReply(req, 200, #"{"code":200,"data":null}"#)
            }
            if path.hasSuffix("/api/fs/remove") {
                _ = counter.hit("remove")
                return jsonReply(req, 200, #"{"code":200,"data":null}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let config = DriveConfiguration.openList(baseURL: "http://127.0.0.1:5244", token: "oltok")
        let drive = OpenListDrive(environment: environment, configuration: config)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states, [.success])
        XCTAssertEqual(readCredential(vault, .openlist)?.account, "admin")

        let page = try await drive.listDirectory(folderID: nil, cursor: nil)
        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(page.items[0].id, "/Movies")
        XCTAssertTrue(page.items[0].isFolder)
        XCTAssertEqual(page.items[1].id, "/movie.mkv")
        XCTAssertEqual(page.items[1].sizeBytes, 4000)

        let ticket = try await drive.directStreamURL(fileID: "/movie.mkv")
        XCTAssertEqual(ticket.url.absoluteString, "http://127.0.0.1:5244/d/movie.mkv?sign=abc")
        XCTAssertEqual(ticket.headers["Referer"], "http://127.0.0.1:5244/")
        XCTAssertEqual(ticket.headers["Sign"], "sig-123")
        XCTAssertEqual(ticket.sizeBytes, 4000)

        let root = try await drive.folder(named: AutoCacheFolder.name, create: true)
        XCTAssertEqual(root.folder, "/.Prism4K_AutoCache")

        let nonce = UUID()
        let handle = Receipts.make(drive: .openlist, account: "admin", folder: "/.Prism4K_AutoCache",
                                   file: "/.Prism4K_AutoCache/movie.mkv", bytes: 4000,
                                   remoteRevision: "sig-2|4000|2025-01-01T00:00:00Z", nonce: nonce)
        let receiptAfter = try await drive.receipt(handle)
        XCTAssertEqual(receiptAfter, handle)
        let removedAfter = try await drive.removeIfUnchanged(handle, purgeOnlyThisEntry: true)
        XCTAssertTrue(removedAfter)
        XCTAssertEqual(counter.value("remove"), 1)

        // Any path outside /.Prism4K_AutoCache is refused before touching the API.
        let outside = Receipts.make(drive: .openlist, account: "admin", folder: "/Movies",
                                    file: "/Movies/movie.mkv", bytes: 4000,
                                    remoteRevision: "sig-2|4000|2025-01-01T00:00:00Z", nonce: UUID())
        let outsideRemoved = try await drive.removeIfUnchanged(outside, purgeOnlyThisEntry: false)
        XCTAssertFalse(outsideRemoved)
        XCTAssertEqual(counter.value("remove"), 1)
    }

    // MARK: Shared fail-closed behaviour

    func testRemoveRejectsTamperedNonceAcrossProviders() async throws {
        let vault = MemoryCredentialVault()
        try seedCredential(vault, .aliyun, DriveCredential(account: "u-9", accessToken: "tok", refreshToken: "ref",
                                                           expiresAt: futureExpiry, extras: ["drive_id": "drive-9"]))
        let counter = Counter()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/openFile/get") {
                return jsonReply(req, 200, #"{"file_id":"f1","name":"movie.mkv","type":"file","size":100,"revision_id":"rev1","parent_file_id":"cache1","updated_at":"2024-01-02T03:04:05Z"}"#)
            }
            if path.hasSuffix("/openFile/delete") {
                _ = counter.hit("delete")
                return jsonReply(req, 200, #"{"file_id":"f1"}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = AliyunDrive(environment: environment)
        let nonce = UUID()
        let real = Receipts.make(drive: .aliyun, account: "u-9", folder: "cache1", file: "f1",
                                 bytes: 100, remoteRevision: "rev1", nonce: nonce)
        let tampered = CloudFileHandle(drive: real.drive, account: real.account, folderID: real.folderID,
                                       fileID: real.fileID, bytes: real.bytes,
                                       revision: ReceiptCodec.revision(remote: "rev1", nonce: UUID()),
                                       creationNonce: nonce)
        let tamperedRemoved = try await drive.removeIfUnchanged(tampered, purgeOnlyThisEntry: true)
        XCTAssertFalse(tamperedRemoved)
        XCTAssertEqual(counter.value("delete"), 0)
        let realRemoved = try await drive.removeIfUnchanged(real, purgeOnlyThisEntry: true)
        XCTAssertTrue(realRemoved)
        XCTAssertEqual(counter.value("delete"), 1)
    }

    // MARK: 扫码登录（真域名）

    func testTianyiQRLoginLiveFlow() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/api/portal/unifyLoginForPC.action") {
                return jsonReply(req, 302, "", headers: ["Location": "https://open.e.189.cn/api/logbox/separate/web/index.html?appId=0000000000&lt=LT123456&reqId=RID789&encryptUrl=ENC"])
            }
            if path.hasSuffix("/api/logbox/separate/web/index.html") {
                return jsonReply(req, 200, "<html></html>")
            }
            if path.hasSuffix("/api/logbox/oauth2/appConf.do") {
                return jsonReply(req, 200, #"{"result":"0","msg":"成功","data":{"paramId":"PID-1","accountType":"02"}}"#)
            }
            if path.hasSuffix("/api/logbox/oauth2/getUUID.do") {
                return jsonReply(req, 200, #"{"result":0,"msg":"操作成功","uuid":"https://open.e.189.cn/api/account/qrClinentLogin.do?paras=new_uuid%3Dabc%7C0000000000","encryuuid":"ENC-UUID"}"#)
            }
            if path.hasSuffix("/api/logbox/oauth2/qrcodeLoginState.do") {
                return jsonReply(req, 200, #"{"status":0,"redirectUrl":"https://m.cloud.189.cn/zhuanti/2020/loginErrorPc/index.html?code=xyz"}"#)
            }
            if path.hasSuffix("/getSessionForPC.action") {
                return jsonReply(req, 200, #"{"res_code":0,"accessToken":"ty-token","refreshToken":"ty-refresh","expiresIn":7200}"#)
            }
            if path.hasSuffix("/api/open/user/getUserInfo.action") {
                return jsonReply(req, 200, #"{"userId":"ty-user"}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = TianyiCloudDrive(environment: environment)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states.count, 2)
        if case .code(let text, let action) = states[0] {
            XCTAssertTrue(text.contains("new_uuid%3Dabc%7C0000000000"))
            XCTAssertEqual(action?.absoluteString, text)
        } else {
            XCTFail("expected QR code")
        }
        XCTAssertEqual(states[1], .success)
        let saved = readCredential(vault, .tianyi_cloud)
        XCTAssertEqual(saved?.accessToken, "ty-token")
        XCTAssertEqual(saved?.refreshToken, "ty-refresh")
        XCTAssertEqual(saved?.account, "ty-user")
        let stateRequest = mock.requests.first { $0.url?.path.hasSuffix("/qrcodeLoginState.do") == true }!
        let body = bodyText(stateRequest)
        XCTAssertTrue(body.contains("clientType=1"))
        XCTAssertTrue(body.contains("cb_SaveName=3"))
        XCTAssertTrue(body.contains("encryuuid=ENC-UUID"))
        XCTAssertEqual(headerValue(stateRequest, "REQID"), "RID789")
        XCTAssertEqual(headerValue(stateRequest, "lt"), "LT123456")
    }

    func testXunleiQRLoginLiveFlow() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/v1/auth/device/code") {
                return jsonReply(req, 200, #"{"device_code":"xl-dev","user_code":"XLU","expires_in":120,"interval":1,"verification_url":"https://i.xunlei.com/center/account/personal/qrcode-login/?client_id=fixture-Xunlei","verification_uri_complete":"https://i.xunlei.com/center/account/personal/qrcode-login/?client_id=fixture-Xunlei&user_code=XLU","short_uri_complete":"https://xluser-ssl.xunlei.com/api/v1/reurl?action=scan&code=10t5ll"}"#)
            }
            if path.hasSuffix("/v1/auth/token") {
                return jsonReply(req, 200, #"{"access_token":"xl-token","refresh_token":"xl-refresh","expires_in":3600,"sub":"xl-user"}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = XunleiDrive(environment: environment)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states.count, 2)
        if case .code(let text, let action) = states[0] {
            XCTAssertEqual(text, "https://xluser-ssl.xunlei.com/api/v1/reurl?action=scan&code=10t5ll")
            XCTAssertEqual(action?.absoluteString, text)
        } else {
            XCTFail("expected QR code")
        }
        XCTAssertEqual(states[1], .success)
        let saved = readCredential(vault, .xunlei)
        XCTAssertEqual(saved?.accessToken, "xl-token")
        XCTAssertEqual(saved?.refreshToken, "xl-refresh")
        XCTAssertEqual(saved?.account, "xl-user")
        let deviceRequest = mock.requests.first { $0.url?.path.hasSuffix("/v1/auth/device/code") == true }!
        let body = bodyText(deviceRequest)
        XCTAssertTrue(body.contains("client_id=XW5SkOhLDjnOZP7J"))
        XCTAssertTrue(body.contains("scope=profile"))
    }

    func testMobileCloudQRLoginLiveFlow() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            if (req.url?.path ?? "").hasSuffix("/user/thirdlogin") {
                return jsonReply(req, 200, #"{"success":true,"code":"0000","message":"成功","data":{"authToken":"m-token","token":"","simplifyAccount":"fixture-user","encryptAccount":"Zml4dHVyZQ==","userDomainId":"ud-1"}}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = MobileCloudDrive(environment: environment)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states.count, 2)
        if case .code(let text, let action) = states[0] {
            XCTAssertTrue(text.hasPrefix("https://yun.139.com/w/#/qrcLogin?sID="))
            XCTAssertTrue(text.contains("cType=9"))
            XCTAssertEqual(action?.absoluteString, text)
        } else {
            XCTFail("expected QR code")
        }
        XCTAssertEqual(states[1], .success)
        let saved = readCredential(vault, .mobile_cloud)
        XCTAssertEqual(saved?.accessToken, "m-token")
        XCTAssertEqual(saved?.account, "fixture-user")
        let loginRequest = mock.requests.first { $0.url?.path.hasSuffix("/user/thirdlogin") == true }!
        XCTAssertEqual(headerValue(loginRequest, "mcloud-client"), "10701")
        XCTAssertEqual(headerValue(loginRequest, "mcloud-version"), "7.18.3")
        XCTAssertNotNil(headerValue(loginRequest, "mcloud-sign"))
        let body = bodyText(loginRequest)
        XCTAssertTrue(body.contains("\"pintype\":21"))
        XCTAssertTrue(body.contains("\"clienttype\":670"))
        XCTAssertTrue(body.contains("\"verType\":2"))
    }

    func testPikPakQRLoginLiveFlow() async throws {
        let vault = MemoryCredentialVault()
        let mock = MockTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/v1/auth/device/code") {
                return jsonReply(req, 200, #"{"device_code":"pp-dev","user_code":"PPU","expires_in":300,"interval":1,"verification_url":"https://mypikpak.com/drive/qr-login?client_id=fixture-PikPak","verification_uri_complete":"https://mypikpak.com/drive/qr-login?client_id=fixture-PikPak&user_code=PPU","short_uri_complete":""}"#)
            }
            if path.hasSuffix("/v1/auth/token") {
                return jsonReply(req, 200, #"{"access_token":"pp-token","refresh_token":"pp-refresh","expires_in":3600,"sub":"pp-user"}"#)
            }
            return jsonReply(req, 404, "{}")
        }
        let environment = DriveEnvironment.testing(transport: mock, vault: vault, clock: { fixedNow })
        let drive = PikPakDrive(environment: environment)
        let states = await collectStates(drive.login())
        XCTAssertEqual(states.count, 2)
        if case .code(let text, let action) = states[0] {
            XCTAssertEqual(text, "https://mypikpak.com/drive/qr-login?client_id=fixture-PikPak&user_code=PPU")
            XCTAssertEqual(action?.absoluteString, text)
        } else {
            XCTFail("expected QR code")
        }
        XCTAssertEqual(states[1], .success)
        let saved = readCredential(vault, .pikpak)
        XCTAssertEqual(saved?.accessToken, "pp-token")
        XCTAssertEqual(saved?.refreshToken, "pp-refresh")
        XCTAssertEqual(saved?.account, "pp-user")
        let deviceRequest = mock.requests.first { $0.url?.path.hasSuffix("/v1/auth/device/code") == true }!
        XCTAssertEqual(deviceRequest.url?.host, "user.mypikpak.com")
        XCTAssertTrue(bodyText(deviceRequest).contains("client_id=YUMx5nI8ZU8Ap8pm"))
    }
}
