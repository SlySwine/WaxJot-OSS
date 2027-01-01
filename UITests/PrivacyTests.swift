import XCTest
import UIKit

/// A new installation must explain the choices before the user grants access.
/// Stay in WaxJot. No account, microphone, cloud request or web browser needed.
@MainActor
final class PrivacyTests: XCTestCase {
    func testPolicyAvailableBeforeSetup() {
        let app = openPolicy()
        defer { app.terminate() }

        let summary = app.staticTexts["privacySummary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("your devices"))
        XCTAssertTrue(summary.label.contains("OpenAI"))

        let retention = app.staticTexts["privacyRetention"]
        reveal(retention, in: app)
        XCTAssertTrue(retention.label.contains("30 days"))
        XCTAssertTrue(retention.label.contains("Keep audio"))
        XCTAssertEqual(app.alerts.count, 0)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Privacy before setup"
        image.lifetime = .keepAlways
        add(image)
    }

    func testScheduleAndSignInDisclosuresAreAvailableOffline() {
        let app = openPolicy()
        defer { app.terminate() }
        let recording = app.buttons["Recording & storage"]
        reveal(recording, in: app)
        recording.tap()
        let schedule = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "booking title")).firstMatch
        reveal(schedule, in: app)
        XCTAssertTrue(schedule.label.contains("confirmation"))
        XCTAssertTrue(schedule.label.contains("scheduled end"))
        app.navigationBars["Recording & storage"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Privacy & data"].waitForExistence(timeout: 5))
        let permissions = app.buttons["Permissions & accounts"]
        reveal(permissions, in: app)
        permissions.tap()
        let signIn = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "random ID")).firstMatch
        reveal(signIn, in: app)
        XCTAssertTrue(signIn.label.contains("OpenAI"))
        XCTAssertTrue(signIn.label.contains("shares no meeting"))
        XCTAssertEqual(app.alerts.count, 0)
    }

    func testLargeTextReachesDeletionAndContact() {
        let app = openPolicy(["-UIPreferredContentSizeCategoryName",
                              UIContentSizeCategory.accessibilityExtraLarge.rawValue])
        defer { app.terminate() }

        let deletion = app.buttons["Delete, export & share"]
        reveal(deletion, in: app)
        deletion.tap()
        let guidance = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Delete audio")).firstMatch
        XCTAssertTrue(guidance.waitForExistence(timeout: 5))
        XCTAssertTrue(guidance.label.contains("Delete meeting"))
        app.navigationBars["Delete, export & share"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Privacy & data"].waitForExistence(timeout: 5))

        let requests = app.buttons["Privacy requests"]
        reveal(requests, in: app)
        requests.tap()
        XCTAssertTrue(app.navigationBars["Privacy requests"].waitForExistence(timeout: 5))
        let project = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "WaxJot project on GitHub")).firstMatch
        reveal(project, in: app)
        XCTAssertGreaterThanOrEqual(project.frame.height, 44)
        XCTAssertEqual(app.alerts.count, 0)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Privacy requests at accessibility text size"
        image.lifetime = .keepAlways
        add(image)
    }

    private func openPolicy(_ arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let row = app.buttons["privacyAndData"]
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("Privacy"))
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        row.tap()
        XCTAssertTrue(app.navigationBars["Privacy & data"].waitForExistence(timeout: 5))
        return app
    }

    private func reveal(_ item: XCUIElement, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<6 {
            if item.exists && item.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(item.exists && item.isHittable, "Could not reach \(item)", file: file, line: line)
    }
}
