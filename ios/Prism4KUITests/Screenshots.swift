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
            target.tap()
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
        tap("detailBack")
        tap("orbit")
        shot("07-Orbit")
        tap("star1")
        XCTAssertTrue(element("tvbox").waitForExistence(timeout:8))
        shot("03-Library")
        navigate(2)
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout:8))
        shot("04-Search")
        navigate(3)
        XCTAssertTrue(app.buttons["绑定网盘"].waitForExistence(timeout:8))
        shot("05-Profile")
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
        shot("06-Player")
        tap("petal0")
        shot("08-Comments")
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }
}
