import XCTest
import UIKit

final class Screenshots: XCTestCase {
    // Compare the center of the actual hero in the same device's two
    // captures, not the edges of the orbit controls or the status bar.
    private func sharpness(_ image: UIImage) throws -> Double {
        let cg = try XCTUnwrap(image.cgImage)
        let region = CGRect(x:CGFloat(cg.width)*0.22,y:CGFloat(cg.height)*0.19,
                            width:CGFloat(cg.width)*0.56,height:CGFloat(cg.height)*0.26)
        let crop = try XCTUnwrap(cg.cropping(to:region))
        let n = 256
        var bytes = [UInt8](repeating:0,count:n*n)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data:buffer.baseAddress,width:n,height:n,bitsPerComponent:8,
                bytesPerRow:n,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue))
            context.draw(crop,in:CGRect(x:0,y:0,width:n,height:n))
        }
        var energy = 0
        for i in 1..<bytes.count where i%n != 0 { energy += abs(Int(bytes[i])-Int(bytes[i-1])) }
        return Double(energy)/Double(bytes.count)
    }

    @MainActor func testColdOfflineLibraryAndKeyboard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-PrismColdOffline","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        defer { app.terminate() }
        func find(_ id: String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        if find("launchSplash").waitForExistence(timeout:1.5) {
            _ = find("launchSplash").waitForNonExistence(timeout:5)
        }
        func press(_ id: String) {
            let item = find(id)
            XCTAssertTrue(item.waitForExistence(timeout:8),id)
            Thread.sleep(forTimeInterval:0.65)
            XCTAssertTrue(item.isHittable,id)
            item.tap()
        }
        let hero = find("heroTouch")
        XCTAssertTrue(hero.waitForExistence(timeout:12))
        XCTAssertEqual(hero.label,"星际穿越")
        Thread.sleep(forTimeInterval:0.9)
        let shot = XCUIScreen.main.screenshot()
        XCTAssertGreaterThan(try sharpness(shot.image),3)
        let proof = XCTAttachment(screenshot:shot)
        proof.name = "Cold-offline-bundled"
        proof.lifetime = .keepAlways
        add(proof)
        XCTAssertTrue(find("play").label.contains("查看简介"))
        press("play")
        XCTAssertTrue(find("detailBack").waitForExistence(timeout:6))
        press("detailPlay")
        XCTAssertTrue(app.staticTexts["当前仅展示影片资料，去片库添加 TVBox 订阅或媒体源即可播放"].waitForExistence(timeout:6))
        XCTAssertFalse(find("guideService").exists)
        press("guideLibrary")
        XCTAssertTrue(find("sourceTVBox").waitForExistence(timeout:6))
        press("source-Emby")
        XCTAssertTrue(find("serverUser").waitForExistence(timeout:5))
        XCTAssertFalse(find("apiMode").exists)
        press("sourceBack")
        XCTAssertTrue(find("sourceTVBox").waitForExistence(timeout:5))
        press("sourceClose")
        for i in 0..<4 { XCTAssertTrue(find("matrix\(i)").waitForExistence(timeout:6)) }
        press("matrix0")
        XCTAssertTrue(find("filter4K").waitForExistence(timeout:6))
        XCTAssertEqual(find("filter4K").value as? String,"关闭")
        XCTAssertFalse(app.staticTexts["同步到影片服务"].exists)
        press("subscriptionInput")
        let editorKeyboard = app.keyboards.firstMatch
        XCTAssertTrue(editorKeyboard.waitForExistence(timeout:8))
        XCTAssertGreaterThan(editorKeyboard.frame.height,120)
        XCTAssertTrue(find("keyboardDone").waitForExistence(timeout:5))
        XCTAssertEqual(app.buttons.matching(identifier:"keyboardDone").count,1)
        // Blank padding between the source title and the close control.
        find("sourceClose").coordinate(withNormalizedOffset:CGVector(dx:0,dy:0.5))
            .withOffset(CGVector(dx:-45,dy:0)).tap()
        XCTAssertTrue(editorKeyboard.waitForNonExistence(timeout:5))
        press("filter4K")
        XCTAssertEqual(find("filter4K").value as? String,"开启")
        press("sourceClose")
        press("orbit")
        press("star2")
        press("finderField")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout:8))
        XCTAssertGreaterThan(keyboard.frame.height,120)
        XCTAssertTrue(find("keyboardDone").waitForExistence(timeout:5))
        XCTAssertEqual(app.buttons.matching(identifier:"keyboardDone").count,1)
        // Blank header space, not Return, toolbar, a button, or a swipe.
        let field = find("finderField")
        field.coordinate(withNormalizedOffset:CGVector(dx:0.7,dy:0)).withOffset(CGVector(dx:0,dy:-38)).tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout:5))
        press("genre0")
        press("resetGenre")
        press("finderField")
        XCTAssertTrue(keyboard.waitForExistence(timeout:8))
        field.typeText("interstellar")
        press("keyboardDone")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout:5))
        press("quickmovie-157336")
        press("guideClose")
        press("clearSearch")
        XCTAssertTrue(find("genre5").waitForExistence(timeout:5))
        press("orbit")
        press("star3")
        XCTAssertTrue(find("advanced").waitForExistence(timeout:6))
        XCTAssertFalse(find("driveShelf").exists)
        XCTAssertFalse(find("preference-退播清理缓存").exists)
        XCTAssertFalse(find("pass0").exists)
        press("advanced")
        XCTAssertTrue(find("expandDanmu").waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["影片服务"].exists)
        XCTAssertFalse(find("danmuInput").exists)
        XCTAssertFalse(find("saveDanmu").exists)
        for name in ["双语","英文"] {
            let option = app.buttons[name].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout:5))
            option.tap()
            XCTAssertEqual(option.value as? String,"已选")
        }
        press("expandDanmu")
        press("danmuInput")
        XCTAssertTrue(keyboard.waitForExistence(timeout:8))
        press("keyboardDone")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout:5))
        XCTAssertTrue(find("saveDanmu").exists)
        press("expandDanmu")
        XCTAssertTrue(find("danmuInput").waitForNonExistence(timeout:5))
        press("advancedClose")
        XCTAssertTrue(find("advancedClose").waitForNonExistence(timeout:5))
        let night = "preference-深夜人声增强"
        let before = try XCTUnwrap(find(night).value as? String)
        XCTAssertTrue(["开启","关闭"].contains(before))
        press(night)
        let after = before == "开启" ? "关闭":"开启"
        XCTAssertEqual(find(night).value as? String,after)
        app.terminate()
        app.launch()
        XCTAssertTrue(hero.waitForExistence(timeout:12))
        press("orbit")
        press("star3")
        XCTAssertTrue(find("advanced").waitForExistence(timeout:6))
        XCTAssertFalse(find("pass0").exists)
        XCTAssertFalse(find("preference-退播清理缓存").exists)
        XCTAssertTrue(find(night).waitForExistence(timeout:6))
        XCTAssertEqual(find(night).value as? String,after)
        press(night)
        XCTAssertEqual(find(night).value as? String,before)
        press("advanced")
        XCTAssertTrue(find("expandDanmu").waitForExistence(timeout:5))
        XCTAssertFalse(find("danmuInput").exists)
        XCTAssertEqual(app.buttons["英文"].firstMatch.value as? String,"已选")
        app.buttons["中文优先"].firstMatch.tap()
        XCTAssertEqual(app.buttons["中文优先"].firstMatch.value as? String,"已选")
        press("advancedClose")
    }

    @MainActor func testMiniPlaysSelectedLocalFilm() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-PrismUITest","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let hero = app.descendants(matching:.any).matching(identifier:"heroTouch").firstMatch
        XCTAssertTrue(hero.waitForExistence(timeout:15))
        Thread.sleep(forTimeInterval:0.75)
        for _ in 0..<6 {
            if hero.label == "光谱 · 本地演示" { break }
            hero.swipeLeft()
            Thread.sleep(forTimeInterval:0.75)
        }
        XCTAssertEqual(hero.label,"光谱 · 本地演示")
        let origin = hero.coordinate(withNormalizedOffset:CGVector(dx:0.52,dy:0.76))
        origin.press(forDuration:0.07,thenDragTo:origin.withOffset(CGVector(dx:0,dy:-190)),
                     withVelocity:.slow,thenHoldForDuration:0.5)
        let play = app.buttons["miniPlay"]
        XCTAssertTrue(play.waitForExistence(timeout:6))
        XCTAssertEqual(play.label,"播放光谱 · 本地演示")
        play.tap()
        XCTAssertTrue(app.descendants(matching:.any).matching(identifier:"controlHub").firstMatch.waitForExistence(timeout:15))
        Thread.sleep(forTimeInterval:1)
        XCTAssertTrue(app.frame.width > app.frame.height)
    }

    @MainActor func testLaunchSplashScreenshot() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-PrismUITest","-PrismSplashHold","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        let splash = app.descendants(matching:.any).matching(identifier:"launchSplash").firstMatch
        XCTAssertTrue(splash.waitForExistence(timeout:8))
        Thread.sleep(forTimeInterval:0.9)
        let capture = XCUIScreen.main.screenshot()
        let data = capture.pngRepresentation
        XCTAssertGreaterThan(data.count,50000)
        let file = XCTAttachment(data:data,uniformTypeIdentifier:"public.png")
        file.name = "Prism-00-Launch.png"
        file.lifetime = .keepAlways
        add(file)
    }

    @MainActor func testSixPages() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-PrismUITest","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        func element(_ id: String) -> XCUIElement { app.descendants(matching:.any).matching(identifier:id).firstMatch }
        func tap(_ id: String) {
            let target = element(id)
            XCTAssertTrue(target.waitForExistence(timeout:12),id)
            Thread.sleep(forTimeInterval:0.55)
            for _ in 0..<15 {
                if target.isHittable { break }
                Thread.sleep(forTimeInterval:0.2)
            }
            XCTAssertTrue(target.isHittable,id)
            target.tap()
        }
        func gone(_ id: String) -> Bool {
            for _ in 0..<20 {
                if !element(id).exists { return true }
                Thread.sleep(forTimeInterval:0.2)
            }
            return !element(id).exists
        }
        @discardableResult func shot(_ name: String) -> UIImage {
            Thread.sleep(forTimeInterval:1.2)
            let capture = XCUIScreen.main.screenshot()
            let data: Data
            if capture.image.imageOrientation == .up {
                data = capture.pngRepresentation
            } else {
                // iOS 18 stores landscape XCUIScreen PNGs as portrait with EXIF
                // orientation 8. Flatten orientation only, preserving native pixels.
                let image = capture.image
                let format = UIGraphicsImageRendererFormat()
                format.scale = image.scale
                let renderer = UIGraphicsImageRenderer(size:image.size,format:format)
                data = renderer.pngData { _ in image.draw(at:.zero) }
            }
            XCTAssertGreaterThan(data.count,50000)
            let file = XCTAttachment(data:data,uniformTypeIdentifier:"public.png")
            file.name = "Prism-"+name+".png"
            file.lifetime = .keepAlways
            add(file)
            return capture.image
        }
        func navigate(_ index: Int) {
            tap("orbit")
            tap("star\(index)")
        }
        XCTAssertTrue(element("heroTouch").waitForExistence(timeout:15))
        XCTAssertFalse(element("miniPlay").exists)
        let baseline = try sharpness(shot("01-Home"))
        XCTAssertGreaterThan(baseline,3)
        tap("heroTouch")
        XCTAssertTrue(element("detailBack").waitForExistence(timeout:8))
        XCTAssertFalse(element("technicalSpecs").exists)
        XCTAssertFalse(app.staticTexts["技术参数"].exists)
        shot("02-Detail")
        tap("detailPlay")
        XCTAssertTrue(element("guideLibrary").waitForExistence(timeout:5))
        XCTAssertFalse(element("guideService").exists)
        XCTAssertEqual(element("guideLibrary").label,"去片库添加来源")
        tap("guideClose")
        XCTAssertTrue(element("detailBack").waitForExistence(timeout:5))
        tap("detailBack")
        tap("orbit")
        XCTAssertEqual(element("orbit").label,"收起导航")
        let open = try sharpness(shot("07-Orbit"))
        print("V32: hero contrast home \(baseline) orbit \(open)")
        XCTAssertGreaterThan(open,baseline*0.88)
        app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.32)).tap()
        XCTAssertTrue(gone("star1"))
        XCTAssertFalse(element("detailBack").exists)
        tap("orbit")
        tap("orbit")
        XCTAssertTrue(gone("star1"))

        let hero = element("heroTouch")
        XCTAssertTrue(hero.waitForExistence(timeout:6))
        let origin = hero.coordinate(withNormalizedOffset:CGVector(dx:0.52,dy:0.76))
        let target = origin.withOffset(CGVector(dx:0,dy:-190))
        origin.press(forDuration:0.07,thenDragTo:target,withVelocity:.slow,thenHoldForDuration:0.5)
        XCTAssertTrue(element("miniPlay").waitForExistence(timeout:6))
        let back = element("miniReturn")
        XCTAssertEqual(back.label,"星际穿越")
        XCTAssertTrue(back.isHittable)
        XCTAssertGreaterThan(back.frame.minX,element("wordmark").frame.maxX)
        XCTAssertLessThan(element("miniPlay").frame.maxX,element("dice").frame.minX)
        let folded = try sharpness(shot("11-HomeScrolled"))
        XCTAssertLessThan(folded,baseline*0.7)
        tap("miniPlay")
        // This movie has metadata but no source: exercise the real play
        // route (including offline guidance), not a test-only destination.
        XCTAssertTrue(element("guideLibrary").waitForExistence(timeout:5))
        tap("guideClose")
        tap("miniReturn")
        XCTAssertTrue(gone("miniPlay"))
        XCTAssertTrue(hero.waitForExistence(timeout:5))
        Thread.sleep(forTimeInterval:0.7)
        hero.swipeLeft()
        Thread.sleep(forTimeInterval:0.75)
        XCTAssertEqual(hero.label,"沙丘 2")
        tap("heroTouch")
        tap("detailBack")
        let stick = element("orbit")
        XCTAssertTrue(stick.waitForExistence(timeout:6))
        Thread.sleep(forTimeInterval:0.65)
        let center = stick.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        center.press(forDuration:0.24,thenDragTo:center.withOffset(CGVector(dx:-88,dy:0)))
        XCTAssertTrue(element("tvbox").waitForExistence(timeout:8))
        shot("03-Library")
        tap("lens3")
        XCTAssertTrue(element("librarymovie-354912").waitForExistence(timeout:6))
        XCTAssertTrue(gone("librarysnapshot-sintel"))
        tap("lens5")
        XCTAssertTrue(element("liveChannel").waitForExistence(timeout:6))
        shot("14-LiveTV")
        tap("lens0")
        XCTAssertTrue(element("librarysnapshot-sintel").waitForExistence(timeout:6))
        navigate(2)
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout:8))
        shot("04-Search")
        navigate(3)
        let cleanup = "preference-退播清理缓存"
        func hidden() {
            XCTAssertTrue(element("advanced").waitForExistence(timeout:8))
            XCTAssertTrue(gone("driveShelf"))
            XCTAssertFalse(element("pass0").exists)
            XCTAssertFalse(element(cleanup).exists)
            XCTAssertFalse(app.buttons["绑定网盘"].exists)
            XCTAssertTrue(app.staticTexts["片库影片"].exists)
            XCTAssertFalse(app.staticTexts["已释放缓存"].exists)
            XCTAssertFalse(app.staticTexts["0 B"].exists)
        }
        hidden()
        XCTAssertFalse(element("client115").exists)
        shot("05-Profile")
        tap("advanced")
        XCTAssertTrue(element("expandDanmu").waitForExistence(timeout:6))
        XCTAssertTrue(app.staticTexts["播放与字幕"].exists)
        XCTAssertTrue(app.staticTexts["关于 Prism · 4.6.0"].exists)
        XCTAssertEqual(app.buttons["中文优先"].firstMatch.value as? String,"已选")
        XCTAssertFalse(element("danmuInput").exists)
        XCTAssertFalse(element("saveDanmu").exists)
        shot("13-Settings")
        tap("advancedClose")
        XCTAssertTrue(gone("advancedClose"))
        navigate(1)
        tap("addSource")
        tap("personalDrives")
        for i in 0..<9 { XCTAssertTrue(element("drive"+String(i)).waitForExistence(timeout:5)) }
        XCTAssertFalse(element("drive9").exists)
        XCTAssertFalse(element("client115").exists)
        XCTAssertFalse(element("openListAddress").exists)
        XCTAssertTrue(element("moreGateways").exists)
        shot("10-BindCard")
        tap("moreGateways")
        XCTAssertTrue(element("drive9").waitForExistence(timeout:5))
        XCTAssertTrue(element("drive10").waitForExistence(timeout:5))
        tap("moreGateways")
        tap("drive0")
        XCTAssertTrue(element("qrBox").waitForExistence(timeout:6))
        XCTAssertTrue(element("qrImage").waitForExistence(timeout:6))
        XCTAssertTrue(app.staticTexts["请用 夸克网盘 App 扫一扫"].waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format:"label CONTAINS '://'")).firstMatch.exists)
        shot("15-QRBox")
        tap("qrRefresh")
        XCTAssertTrue(element("qrImage").waitForExistence(timeout:5))
        tap("driveBack")
        XCTAssertTrue(element("drive0").waitForExistence(timeout:5))
        tap("drive0")
        tap("qrClose")
        XCTAssertTrue(gone("qrBox"))
        navigate(3)
        hidden()
        navigate(1)
        tap("addSource")
        tap("sourceTVBox")
        tap("subscriptionInput")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:6))
        element("subscriptionInput").typeText("#EXTM3U\n#EXTINF:-1,Demo\nhttps://drive-demo.invalid/demo.m3u8")
        tap("keyboardDone")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5))
        tap("importSubscription")
        tap("noticeClose")
        navigate(3)
        func visible() {
            XCTAssertTrue(element("driveShelf").waitForExistence(timeout:8))
            XCTAssertTrue(element(cleanup).waitForExistence(timeout:6))
            XCTAssertTrue(element("pass0").waitForExistence(timeout:6))
            XCTAssertEqual(element("pass0").label,"百度网盘")
            XCTAssertEqual(element("pass0").value as? String,"订阅源需要")
            XCTAssertEqual(element("pass1").label,"阿里云盘")
            XCTAssertTrue(app.staticTexts["片库影片"].exists)
            XCTAssertFalse(app.staticTexts["已释放缓存"].exists)
        }
        visible()
        shot("12-ProfileDrives")
        tap("pass0")
        XCTAssertTrue(element("qrBox").waitForExistence(timeout:6))
        XCTAssertTrue(element("platformID").waitForExistence(timeout:5))
        XCTAssertFalse(element("qrImage").exists)
        tap("qrClose")
        XCTAssertTrue(gone("qrBox"))
        app.terminate()
        app.launch()
        XCTAssertTrue(element("heroTouch").waitForExistence(timeout:15))
        navigate(3)
        visible()
        navigate(1)
        let badge = element("savedSubscription")
        XCTAssertTrue(badge.waitForExistence(timeout:6))
        Thread.sleep(forTimeInterval:0.65)
        badge.press(forDuration:1.2)
        let remove = app.buttons["移除本机连接"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout:6))
        remove.tap()
        XCTAssertTrue(gone("savedSubscription"))
        navigate(3)
        hidden()
        navigate(1)
        tap("librarysnapshot-sintel")
        tap("detailPlay")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(element("controlHub").waitForExistence(timeout:15))
        if !element("controlHub").exists { app.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.45)).tap() }
        tap("controlHub")
        XCTAssertTrue(element("petal0").waitForExistence(timeout:5))
        XCTAssertGreaterThan(app.frame.width,app.frame.height)
        Thread.sleep(forTimeInterval:1.7)
        for i in 0..<5 { XCTAssertTrue(element("petal"+String(i)).isHittable) }
        XCTAssertEqual(element("petal0").label,"弹幕")
        XCTAssertEqual(element("petal1").label,"字幕")
        shot("06-Player")
        tap("petal0")
        XCTAssertTrue(element("panelClose").waitForExistence(timeout:5))
        shot("08-Comments")
        let scroll = element("panelScroll")
        XCTAssertTrue(scroll.isHittable)
        XCTAssertGreaterThanOrEqual(element("panelClose").frame.minY-element("dashboard").frame.maxY,14)
        for _ in 0..<4 {
            if element("blockBottom").isHittable { break }
            scroll.swipeUp()
        }
        XCTAssertTrue(element("blockBottom").isHittable)
        tap("blockBottom")
        XCTAssertEqual(element("blockBottom").value as? String,"开启")
        tap("panelClose")
        XCTAssertTrue(gone("panelClose"))
        tap("dashboard")
        Thread.sleep(forTimeInterval:1)
        let hud = element("dashboard")
        XCTAssertEqual(hud.frame.width,352,accuracy:1)
        XCTAssertEqual(hud.frame.height,192,accuracy:1)
        XCTAssertEqual(hud.value as? String,"已展开")
        shot("09-Dashboard")
        // The next live chart sample must not resize the hit target.
        XCTAssertEqual(hud.frame.width,352,accuracy:1)
        XCTAssertEqual(hud.frame.height,192,accuracy:1)
        hud.tap()
        Thread.sleep(forTimeInterval:1)
        XCTAssertLessThan(element("dashboard").frame.height,45)
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }
}
