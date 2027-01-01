#if targetEnvironment(simulator)
import XCTest

@MainActor
final class ScheduleCalendarUITests: XCTestCase {
    private func tap(_ button: XCUIElement, line: UInt = #line) {
        if button.waitForExistence(timeout: 3) {
            let app = XCUIApplication()
            if button.label == "Schedule recording" {
                if !button.isHittable || button.frame.maxY > app.buttons["Schedule"].frame.minY - 10 {
                    app.swipeUp()
                }
            } else if !button.isHittable { app.swipeDown() }
        }
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5), line: line)
        button.tap()
    }

    private func capture(_ name: String) {
        let file = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        file.name = name
        file.lifetime = .keepAlways
        add(file)
    }

    func testBrowseAndDraftOnSelectedDay() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        tap(app.buttons["Schedule"])
        let calendar = Calendar.current
        let month = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date())?.start)
        let next = try XCTUnwrap(calendar.date(byAdding: .month, value: 1, to: month))
        XCTAssertFalse(app.staticTexts["Past schedules"].exists)
        XCTAssertTrue(app.staticTexts["calendarMonth"].waitForExistence(timeout: 5))
        let original = app.staticTexts["calendarMonth"].label
        tap(app.buttons["Next month"])
        let heading = app.staticTexts["calendarMonth"]
        XCTAssertTrue(heading.label.contains(next.formatted(.dateTime.month(.wide))))
        let date = app.buttons["calendarDay14"]
        tap(date)
        XCTAssertTrue(date.isSelected)
        capture("Selected date")
        tap(app.buttons["Schedule recording"])
        XCTAssertTrue(app.textFields["Meeting title"].waitForExistence(timeout: 5))
        let day = try XCTUnwrap(calendar.date(byAdding: .day, value: 13, to: next))
        let label = day.formatted(.dateTime.month(.abbreviated).day().year())
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", label, label)).firstMatch.exists ||
                      app.staticTexts[label].exists, "Draft date should be " + label)
        tap(app.buttons["Close"])
        XCTAssertTrue(date.waitForExistence(timeout: 4))
        XCTAssertTrue(date.isSelected)
        tap(app.buttons["Previous month"])
        XCTAssertEqual(heading.label, original)
        tap(app.buttons["Previous month"])
        tap(app.buttons["calendarDay14"])
        XCTAssertFalse(app.buttons["Schedule recording"].exists)
        tap(app.buttons["Today"])
        XCTAssertEqual(heading.label, original)
    }

    func testCalendarSupportsAccessibilityText() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraLarge.rawValue]
        app.launch()
        defer { app.terminate() }
        tap(app.buttons["Schedule"])
        tap(app.buttons["Next month"])
        let selected = app.buttons["calendarDay14"]
        tap(selected)
        XCTAssertTrue(selected.isSelected)
        XCTAssertTrue(selected.label.contains("14"))
        capture("Larger text")
        tap(app.buttons["Schedule recording"])
        XCTAssertTrue(app.textFields["Meeting title"].waitForExistence(timeout: 4))
        tap(app.buttons["Close"])
        XCTAssertTrue(selected.isSelected)
    }
}
#endif
