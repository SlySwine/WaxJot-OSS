#if targetEnvironment(simulator)
import UIKit
import XCTest

/// This gesture and the sampled switcher area are specific to the dedicated
/// iPhone 17 simulator in docs/UITests.md. Never capture other apps on a device.
@MainActor
final class PrivacyCoverTests: XCTestCase {
    func testMeetingAndSheetAreCoveredAndKeepTheirState() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "WaxJot Privacy UI")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let sample = app.buttons["Explore a sample meeting"]
        XCTAssertTrue(sample.wait(for: \.isHittable, toEqual: true, timeout: 15))
        sample.tap()
        let decision = app.staticTexts["Hold the order until approval."]
        XCTAssertTrue(decision.waitForExistence(timeout: 10))
        try checkSwitcher(app, label: "Meeting")
        XCTAssertTrue(decision.waitForExistence(timeout: 10))
        app.buttons["Find in transcript"].tap()
        let field = app.textFields["Words or speaker"]
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 10))
        field.tap()
        field.typeText("Maja")
        XCTAssertTrue(app.staticTexts["2 passages"].waitForExistence(timeout: 10))
        try checkSwitcher(app, label: "Presented search")
        XCTAssertTrue(app.staticTexts["2 passages"].waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "Maja")
    }

    private func checkSwitcher(_ app: XCUIApplication, label: String) throws {
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.999))
        let target = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.47))
        origin.press(forDuration: 0.05, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 1.2)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 4)
        let screen = XCUIScreen.main.screenshot()
        let evidence = XCTAttachment(screenshot: screen)
        evidence.name = label + " in the app switcher"
        evidence.lifetime = .keepAlways
        add(evidence)
        // Inspect inside the app card above the keyboard. Expect the colored
        // seal on black. Bright text or a plain blank snapshot must fail.
        let image = try XCTUnwrap(screen.image.cgImage)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let box = CGRect(x: width * 0.23, y: height * 0.21, width: width * 0.54, height: height * 0.33)
        let detail = try XCTUnwrap(image.cropping(to: box))
        let context = try XCTUnwrap(CGContext(data: nil, width: 100, height: 120, bitsPerComponent: 8,
                                              bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(detail, in: CGRect(x: 0, y: 0, width: 100, height: 120))
        let rgb = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var seal = 0, light = 0
        for i in stride(from: 0, to: 400 * 120, by: 4) {
            if rgb[i] > 180 && rgb[i + 1] < 150 && rgb[i + 2] < 100 { seal += 1 }
            if rgb[i + 1] > 150 && rgb[i + 2] > 150 { light += 1 }
        }
        XCTAssertGreaterThan(seal, 40)
        XCTAssertLessThan(light, 8)
        app.activate()
    }
}
#endif
