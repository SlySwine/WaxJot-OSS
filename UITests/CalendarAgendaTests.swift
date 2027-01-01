#if targetEnvironment(simulator)
import XCTest

/// The fixture is built only by scripts/check-calendar-ui.py, using an
/// isolated, unpaired iPhone. No microphone, account or real data is involved.
@MainActor
final class CalendarAgendaTests: XCTestCase {
    func testSelectedDayAgendaAndAnotherBooking() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "WaxJot Calendar Agenda")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        func tap(_ button: XCUIElement, line: UInt = #line) {
            XCTAssertTrue(button.waitForExistence(timeout: 6), line: line)
            if !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 4), line: line)
            button.tap()
        }
        func event(_ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        func checkPast(_ title: String, status: String, line: UInt = #line) {
            let match = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", title, status)
            let row = app.descendants(matching: .any).matching(match).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), line: line)
            XCTAssertFalse(row.label.contains("Saved in Library"), line: line)
        }
        func photo(_ name: String) {
            let file = XCTAttachment(screenshot: app.screenshot())
            file.name = name
            file.lifetime = .keepAlways
            add(file)
        }

        tap(app.buttons["Schedule"])
        XCTAssertFalse(app.staticTexts["Past schedules"].exists)
        XCTAssertFalse(app.staticTexts["Winter review"].exists)
        photo("Open month")
        tap(app.buttons["Previous month"])
        let past = app.buttons["calendarDay14"]
        XCTAssertEqual(past.value as? String, "1 past appointment")
        tap(past)
        checkPast("Winter review", status: "No recording received yet")
        XCTAssertFalse(app.buttons["Schedule recording"].exists)
        tap(app.buttons["calendarDay15"])
        checkPast("Archived review", status: "Transcript saved in Library. Audio unavailable.")
        tap(app.buttons["calendarDay16"])
        checkPast("Expired review", status: "No audio available in Library.")
        tap(app.buttons["Today"])
        tap(app.buttons["Next month"])
        let booked = app.buttons["calendarDay14"]
        XCTAssertTrue(booked.waitForExistence(timeout: 3))
        XCTAssertEqual(booked.value as? String, "2 scheduled recordings")
        tap(booked)
        let morning = event("Design review")
        let afternoon = event("Studio check-in")
        XCTAssertTrue(morning.waitForExistence(timeout: 4))
        XCTAssertTrue(afternoon.waitForExistence(timeout: 4))
        XCTAssertLessThan(morning.frame.minY, afternoon.frame.minY)
        XCTAssertFalse(event("Budget planning").exists)
        XCTAssertFalse(event("Cancelled meeting").exists)
        photo("Planned recordings")
        tap(morning)
        XCTAssertTrue(app.textFields["Meeting title"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["Meeting title"].value as? String, "Design review")
        tap(app.buttons["Close"])
        let followOn = app.buttons.matching(identifier: "nextWatchMeeting").firstMatch
        tap(followOn)
        XCTAssertTrue(app.textFields["Meeting title"].waitForExistence(timeout: 4))
        XCTAssertNotEqual(app.textFields["Meeting title"].value as? String, "Design review")
        let phoneBackup = app.switches["schedulePhoneBackup"].firstMatch
        XCTAssertTrue(phoneBackup.waitForExistence(timeout: 4))
        XCTAssertEqual(phoneBackup.value as? String, "0")
        XCTAssertEqual(app.switches["schedulePrepareEarly"].firstMatch.value as? String, "1")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        tap(app.buttons["Close"])
        XCTAssertEqual(booked.value as? String, "2 scheduled recordings")
        tap(app.buttons["Schedule recording"])
        let title = app.textFields["Meeting title"]
        tap(title)
        title.typeText("Afternoon planning")
        let save = app.buttons["Save"]
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        tap(save)
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if system.alerts.firstMatch.waitForExistence(timeout: 3) {
            let button = system.alerts.firstMatch.buttons["Allow"]
            if button.isHittable { button.tap() }
        }
        XCTAssertTrue(booked.waitForExistence(timeout: 5))
        XCTAssertEqual(booked.value as? String, "3 scheduled recordings")
        XCTAssertTrue(event("Afternoon planning").exists)
        // Ordinary Add used 10:00. Only Studio check-in can still offer
        // a follow-on. Saving it must preserve all three other recordings.
        tap(followOn)
        tap(title)
        title.typeText("Follow-on meeting")
        tap(save)
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        // Adding the last row can leave the month grid above the visible agenda.
        if !booked.exists { app.swipeDown() }
        XCTAssertTrue(booked.waitForExistence(timeout: 5))
        XCTAssertEqual(booked.value as? String, "4 scheduled recordings")
        app.terminate()
        app.launch()
        tap(app.buttons["Schedule"])
        tap(app.buttons["Next month"])
        tap(booked)
        XCTAssertTrue(event("Afternoon planning").waitForExistence(timeout: 4))
        if !event("Follow-on meeting").exists { app.swipeUp() }
        XCTAssertTrue(event("Follow-on meeting").waitForExistence(timeout: 4))
    }
}
#endif
