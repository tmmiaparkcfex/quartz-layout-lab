import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Prism4K

final class V45Tests: XCTestCase {
    private let base = URL(string:"https://feed.invalid/list")!
    private var importer: BuiltInTVBoxImporter {
        BuiltInTVBoxImporter(http:EngineHTTP(transport:mock))
    }
    override func tearDown() {
        MockHTTP.reply = { _ in throw PrismError.denied }
        super.tearDown()
    }

    func testFlagshipVersionIconAndSeedMetadata() throws {
        let films = BuiltInSeedCatalog.films
        XCTAssertEqual(films.count,12)
        XCTAssertEqual(BuiltInSeedCatalog.names.count,12)
        for film in films {
            XCTAssertNotNil(film.overview?.nonEmpty,film.title)
            XCTAssertNotNil(film.director?.nonEmpty,film.title)
            XCTAssertGreaterThan(film.runtime ?? 0,0,film.title)
            XCTAssertEqual(film.aura_colors?.count,3,film.title)
        }
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let icon = root.appendingPathComponent("Prism4K/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
        let bytes = try Data(contentsOf:icon)
        XCTAssertEqual(bytes.prefix(8),Data([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a]))
        XCTAssertEqual(Int(bytes[16]) << 24 | Int(bytes[17]) << 16 | Int(bytes[18]) << 8 | Int(bytes[19]),1024)
        XCTAssertEqual(Int(bytes[20]) << 24 | Int(bytes[21]) << 16 | Int(bytes[22]) << 8 | Int(bytes[23]),1024)
        XCTAssertEqual(bytes[25],2) // RGB, opaque, no alpha channel
        let project = try String(contentsOf:root.appendingPathComponent("project.yml"),encoding:.utf8)
        XCTAssertTrue(project.contains("MARKETING_VERSION: 4.5.0"))
        XCTAssertTrue(project.contains("CURRENT_PROJECT_VERSION: 45"))
        XCTAssertTrue(project.contains("ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon"))
        XCTAssertTrue(project.contains("CFBundleDisplayName: Prism"))
        let theatre = try String(contentsOf:root.appendingPathComponent("Prism4K/UI/Theatre.swift"),encoding:.utf8)
        XCTAssertTrue(theatre.contains(".scrollTargetBehavior(.viewAligned)"))
        XCTAssertTrue(theatre.contains(".visualEffect"))
        XCTAssertTrue(theatre.contains("PlaybackLaunchOrb"))
        XCTAssertFalse(theatre.contains("skewForLight"))
        XCTAssertTrue(FileManager.default.fileExists(atPath:root.appendingPathComponent("Prism4K/UI/LaunchSplash.swift").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:root.appendingPathComponent("Prism4K/UI/InteractiveDismiss.swift").path))
        let bind = try String(contentsOf:root.appendingPathComponent("Prism4K/UI/BindCard.swift"),encoding:.utf8)
        XCTAssertTrue(bind.contains("请用 \\(drive.name) App 扫一扫"))
        XCTAssertFalse(bind.contains("Text(challenge"))
        XCTAssertFalse(bind.contains("设备码  \\(challenge)"))
    }

    func testHomeCuratorTakeoverAndLiveOnly() {
        let seed = BuiltInSeedCatalog.home
        XCTAssertEqual(HomeCurator.curate(home:seed,userMovies:[],live:[],hasRealUserSource:false).heroPool.count,12)
        var real = Movie(tmdb_id:9001,media_type:"movie",title:"我的真片")
        real.localID = "real-1"
        real.overview = "真实片源"
        let result = HomeCurator.curate(home:seed,userMovies:[real],live:[],hasRealUserSource:true)
        XCTAssertFalse(result.usesSeed)
        XCTAssertEqual(result.heroPool.map(\.id),[real.id])
        XCTAssertEqual(result.shelves.flatMap(\.items).map(\.id),[real.id])
        XCTAssertFalse(result.shelves.contains { $0.id.hasPrefix("seed-") })
        let onlyLive = HomeCurator.curate(home:seed,userMovies:[],live:[LiveChannel(id:"cctv1",name:"CCTV-1",group:"央视",logoURL:nil,sources:[TVBoxVideo(name:"CCTV-1",url:base,drive:nil,live:true)])],hasRealUserSource:true)
        XCTAssertTrue(onlyLive.onlyLive)
        XCTAssertTrue(onlyLive.heroPool.isEmpty)
        XCTAssertTrue(onlyLive.shelves.isEmpty)
        XCTAssertEqual(onlyLive.live.count,1)
    }

    func testLiveChannelNormalizationDedupAndGrouping() {
        let videos = [
            TVBoxVideo(name:"安徽卫视 高清",url:URL(string:"https://live.invalid/ah1.m3u8")!,drive:nil,live:true),
            TVBoxVideo(name:"安徽卫视 超清",url:URL(string:"https://live.invalid/ah2.m3u8")!,drive:nil,live:true),
            TVBoxVideo(name:"安徽卫视",url:URL(string:"https://live.invalid/ah3.m3u8")!,drive:nil,live:true),
            TVBoxVideo(name:"安徽卫视",url:URL(string:"https://live.invalid/ah3.m3u8")!,drive:nil,live:true),
            TVBoxVideo(name:"CCTV-1 综合",url:URL(string:"https://live.invalid/cctv1.m3u8")!,drive:nil,live:true),
            TVBoxVideo(name:"CCTV-5 体育",url:URL(string:"https://live.invalid/cctv5.m3u8")!,drive:nil,live:true),
            TVBoxVideo(name:"CCTV-4K 超高清",url:URL(string:"https://live.invalid/cctv4k.m3u8")!,drive:nil,live:true),
            TVBoxVideo(name:"湖南卫视",url:URL(string:"https://live.invalid/hn.m3u8")!,drive:nil,live:true),
            TVBoxVideo(name:"翡翠台",url:URL(string:"https://live.invalid/tvb.m3u8")!,drive:nil,live:true)
        ]
        let entries = videos.enumerated().map { LiveChannelEntry(movieID:"m\($0.offset)",video:$0.element) }
        let channels = LiveChannelGuide.merge(entries)
        let anhui = channels.first { $0.name == "安徽卫视" }
        XCTAssertNotNil(anhui)
        XCTAssertEqual(anhui?.lineCount,3)
        XCTAssertEqual(anhui?.group,"卫视")
        XCTAssertEqual(channels.first { $0.name == "CCTV-1" }?.group,"央视")
        XCTAssertEqual(channels.first { $0.name == "CCTV-4K" }?.group,"4K 超清")
        XCTAssertEqual(channels.first { $0.name == "翡翠台" }?.group,"港澳台")
        XCTAssertEqual(Set(channels.map(\.group)),Set(["央视","卫视","4K 超清","港澳台"]))
        XCTAssertEqual(LiveChannelGuide.canonicalName("CCTV1综合"),"CCTV-1")
        XCTAssertEqual(LiveChannelGuide.canonicalName("湖南卫视 HD 备用"),"湖南卫视")
    }

    func testTMDBChineseOverviewFallbackDirectorAndRuntime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let cache = EngineCache(root:root)
        let item = Movie(tmdb_id:9,media_type:"movie",title:"Film")
        var sawLanguages = [String]()
        MockHTTP.reply = { req in
            let language = req.url.flatMap { URLComponents(url:$0,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{ $0.name == "language" })?.value } ?? ""
            sawLanguages.append(language)
            if language == "zh-CN" {
                return Stub(#"{"id":9,"title":"电影","overview":"","runtime":121,"credits":{"crew":[{"name":"导演甲","job":"Director"},{"name":"编剧甲","job":"Writer"}],"cast":[{"name":"演员","character":"角色"}]}}"#)
            }
            return Stub(#"{"id":9,"title":"Film","overview":"English fallback overview","runtime":121,"credits":{"crew":[{"name":"Director A","job":"Director"}],"cast":[]}}"#)
        }
        let scraper = BuiltInTMDBScraper(key:"fixture",http:EngineHTTP(transport:mock),cache:cache)
        let detail = try await scraper.detail(item)
        XCTAssertEqual(detail.overview,"English fallback overview")
        XCTAssertEqual(detail.director,"导演甲")
        XCTAssertEqual(detail.writers,["编剧甲"])
        XCTAssertEqual(detail.runtime,121)
        XCTAssertTrue(sawLanguages.contains("zh-CN"))
        XCTAssertTrue(sawLanguages.contains("en-US"))
    }

    func testJSDetectionResultParsingAndJarGuidance() throws {
        XCTAssertTrue(JSSpiderEngine.isJSSite(api:"https://site.invalid/drpy2.js"))
        XCTAssertTrue(JSSpiderEngine.isJSSite(api:"https://site.invalid/catvod/spider.mjs"))
        XCTAssertFalse(JSSpiderEngine.isJSSite(api:"csp_SomeJar"))
        XCTAssertFalse(JSSpiderEngine.isJSSite(api:""))
        let parsed = JSSpiderEngine.parseResultJSON(#"{"list":[{"vod_name":"JS片","vod_id":"7","vod_pic":"https://img.invalid/p.jpg","vod_play_url":"第1集$https://media.invalid/a.m3u8#第2集$https://media.invalid/b.m3u8","vod_remarks":"4K"}],"class":[{"type_name":"电影"}]}"#)
        XCTAssertEqual(parsed.videos.count,1)
        XCTAssertEqual(parsed.videos.first?.title,"JS片")
        XCTAssertEqual(parsed.videos.first?.playURL,"https://media.invalid/a.m3u8")
        XCTAssertEqual(parsed.categories,["电影"])
        XCTAssertTrue(JSSpiderEngine.humanJarGuidance().contains("安卓 JAR 插件"))
        XCTAssertTrue(JSSpiderEngine.humanJarGuidance().contains("JS / T4 / CMS"))
        // A JS site is no longer counted as an Android JAR site.
        let bytes = Data(#"{"sites":[{"type":3,"api":"https://site.invalid/spider.js"}]}"#.utf8)
        let report = try importer.parseSummary(bytes)
        XCTAssertTrue(report.videos.isEmpty)
        XCTAssertEqual(report.jsSites,1)
        XCTAssertEqual(report.android,0)
    }

    func testJavaScriptCoreSpiderSandboxParsesHomeContent() async throws {
        #if canImport(JavaScriptCore)
        let script = #"""
        function homeContent() {
            return { list: [
                { vod_name: "沙盒影片", vod_id: "1", vod_pic: "https://img.invalid/p.jpg",
                  vod_play_url: "第1集$https://pan.quark.cn/s/abc123", vod_remarks: "4K" }
            ] };
        }
        """#
        let result = try await JSSpiderEngine().discover(script:script,scriptURL:URL(string:"https://site.invalid/spider.js"))
        XCTAssertEqual(result.videos.map(\.title),["沙盒影片"])
        XCTAssertEqual(result.videos.first?.playURL,"https://pan.quark.cn/s/abc123")
        let blocked = JSSpiderEngine.allowedRequest(URL(string:"http://127.0.0.1/private")!)
        XCTAssertFalse(blocked)
        #endif
    }
}
