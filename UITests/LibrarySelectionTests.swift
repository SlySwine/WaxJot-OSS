#if targetEnvironment(simulator)
import XCTest

@MainActor
final class LibraryRefreshTests: XCTestCase {
    func testPendingSearchNeverDropsOrExpandsTheSelection() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "WaxJot Search UI")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let select = app.buttons["Select"]
        XCTAssertTrue(select.waitForExistence(timeout: 10))
        select.tap()
        let field = app.textFields["Search meetings"]
        field.tap()
        field.typeText("review\n")
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Client review")).firstMatch
        let expired = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Audio expired.")).firstMatch
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 10))
        first.tap()
        XCTAssertTrue(app.staticTexts["1 selected"].waitForExistence(timeout: 5))
        XCTAssertFalse(expired.exists)
        // A real expiry changes the saved library without changing this search.
        XCTAssertTrue(expired.waitForExistence(timeout: 100))
        XCTAssertTrue(first.isSelected)
        XCTAssertFalse(expired.isSelected)
        XCTAssertTrue(app.staticTexts["1 selected"].exists)
        XCTAssertTrue(app.buttons["Delete"].isEnabled)
        app.buttons["Cancel"].tap()
    }
}

/// Destructive checks are restricted to scripts/check-memo-ui.py --bulk.
@MainActor
final class LibrarySelectionTests: XCTestCase {
    func testDeleteOnlySelectedMeetings() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "WaxJot Bulk UI")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        func row(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        }
        func expect(_ element: XCUIElement, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 6), "Expected \(element)", line: line)
        }
        func tap(_ element: XCUIElement, line: UInt = #line) {
            expect(element, line: line)
            element.tap()
        }
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let first = row("Client review")
        let kept = row("Weekly huddle")
        let sample = row("Sample review")
        let stopping = row("Review awaiting Watch")
        let waiting = row("Phone track")
        let second = row("Design review")
        let delete = app.buttons["Delete"]
        let search = app.textFields["Search meetings"]
        let alert = app.alerts["Delete 2 meetings?"]
        expect(first)
        expect(second)
        expect(kept)
        expect(sample)
        expect(stopping)
        expect(waiting)
        capture("Library with Select")
        tap(app.buttons["Select"])
        expect(delete)
        XCTAssertFalse(delete.isEnabled)
        XCTAssertFalse(sample.isEnabled)
        XCTAssertFalse(stopping.isEnabled)
        XCTAssertTrue(first.isEnabled)
        XCTAssertFalse(waiting.isEnabled)
        tap(app.buttons["Select All"])
        expect(app.staticTexts["3 selected"])
        XCTAssertFalse(waiting.isSelected)
        capture("Raw phone track protected during Watch transfer")
        // No taps, filter changes or relaunches to drive a view refresh.
        // The deadline must release only the awaiting-file lock and must
        // never add the newly eligible meeting to an existing selection.
        XCTAssertTrue(waiting.wait(for: \.isEnabled, toEqual: true, timeout: 100))
        XCTAssertFalse(waiting.isSelected)
        XCTAssertFalse(stopping.isEnabled)
        expect(app.staticTexts["3 selected"])
        capture("Transfer deadline expired without changing the selection")
        tap(app.buttons["Select All"])
        expect(app.staticTexts["4 selected"])
        XCTAssertTrue(waiting.isSelected)
        tap(app.buttons["Deselect All"])
        XCTAssertFalse(delete.isEnabled)

        // Hit the checkbox itself, then the body of the next row.
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5)).tap()
        expect(app.staticTexts["1 selected"])
        XCTAssertTrue(first.isSelected)
        tap(second)
        expect(app.staticTexts["2 selected"])
        XCTAssertTrue(second.isSelected)
        XCTAssertFalse(kept.isSelected)
        capture("Two checked meetings and protected sample")
        tap(delete)
        expect(alert)
        capture("Confirmation with selected count")
        tap(alert.buttons["Cancel"])
        expect(app.staticTexts["2 selected"])
        tap(app.buttons["Cancel"])
        tap(app.buttons["Select"])
        XCTAssertFalse(delete.isEnabled)
        tap(kept)
        tap(delete)
        tap(app.alerts["Delete 1 meeting?"].buttons["Cancel"])
        expect(app.staticTexts["1 selected"])
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 6) || app.state == .runningBackgroundSuspended)
        app.activate()
        tap(app.buttons["Select"])
        XCTAssertFalse(delete.isEnabled)

        // A filter change must drop a previously checked, now-hidden survivor.
        tap(kept)
        tap(search)
        search.typeText("review\n")
        XCTAssertTrue(kept.waitForNonExistence(timeout: 4))
        expect(app.staticTexts["0 selected"])
        XCTAssertFalse(delete.isEnabled)
        tap(app.buttons["Select Results"])
        expect(app.staticTexts["2 selected"])
        XCTAssertTrue(first.isSelected)
        XCTAssertTrue(second.isSelected)
        XCTAssertFalse(sample.isSelected)
        XCTAssertFalse(stopping.isSelected)
        capture("Only eligible matching meetings selected")
        tap(delete)
        expect(alert)
        tap(alert.buttons["Delete 2 meetings"])
        expect(app.buttons["Select"])
        tap(app.buttons["Clear search"])
        expect(kept)
        expect(sample)
        expect(stopping)
        expect(waiting)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(second.exists)
        app.terminate()
        app.launch()
        expect(app.buttons["Select"])
        expect(kept)
        expect(sample)
        expect(stopping)
        expect(waiting)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(second.exists)
        XCTAssertFalse(delete.exists)
        capture("Unselected meetings after relaunch")
    }
}
#endif
