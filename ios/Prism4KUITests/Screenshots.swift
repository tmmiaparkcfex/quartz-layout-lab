import XCTest
import UIKit

final class Screenshots: XCTestCase {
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
        func shot(_ name: String) {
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
        }
        func navigate(_ index: Int) {
            tap("orbit")
            tap("star\(index)")
        }
        XCTAssertTrue(element("details").waitForExistence(timeout:15))
        shot("01-Home")
        tap("details")
        XCTAssertTrue(element("detailBack").waitForExistence(timeout:8))
        shot("02-Detail")
        tap("detailPlay")
        XCTAssertTrue(element("guideService").waitForExistence(timeout:5))
        XCTAssertTrue(element("guideLibrary").exists)
        tap("guideClose")
        XCTAssertTrue(element("detailBack").waitForExistence(timeout:5))
        tap("detailBack")
        tap("orbit")
        XCTAssertEqual(element("orbit").label,"收起导航")
        shot("07-Orbit")
        tap("orbit")
        XCTAssertTrue(gone("star1"))
        navigate(1)
        XCTAssertTrue(element("tvbox").waitForExistence(timeout:8))
        shot("03-Library")
        navigate(2)
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout:8))
        shot("04-Search")
        navigate(3)
        XCTAssertTrue(app.buttons["绑定网盘"].waitForExistence(timeout:8))
        XCTAssertFalse(element("client115").exists)
        shot("05-Profile")
        app.buttons["绑定网盘"].tap()
        for i in 0..<4 { XCTAssertTrue(element("drive"+String(i)).waitForExistence(timeout:5)) }
        shot("10-BindCard")
        tap("drive3")
        XCTAssertTrue(element("client115").waitForExistence(timeout:5))
        XCTAssertTrue(gone("bindClose"))
        tap("bindBack")
        XCTAssertTrue(gone("client115"))
        tap("bindClose")
        XCTAssertTrue(gone("drive3"))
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
        shot("09-Dashboard")
        hud.tap()
        Thread.sleep(forTimeInterval:1)
        XCTAssertLessThan(element("dashboard").frame.height,45)
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }
}
