#if targetEnvironment(simulator)
import XCTest

/// Exercise setup and unsaved drafts on the empty simulator. No permission
/// requests, scheduled notifications or microphone use are needed.
@MainActor
final class SchedulePreparationTests: XCTestCase {
    private func tap(_ element: XCUIElement, line: UInt = #line) {
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5), line: line)
        element.tap()
    }

    private func expectChoice(_ name: String, picker: XCUIElement, line: UInt = #line) {
        XCTAssertTrue(picker.waitForExistence(timeout: 5), line: line)
        XCTAssertTrue(picker.label.contains(name) || picker.value as? String == name ||
                      picker.staticTexts[name].exists, "\(name) microphone was not selected", line: line)
    }

    private func select(_ name: String, in app: XCUIApplication, picker: XCUIElement, line: UInt = #line) {
        if !picker.waitForExistence(timeout: 3) || !picker.isHittable ||
            picker.frame.midY < app.buttons["Save"].frame.maxY + 16 {
            app.swipeDown()
        }
        tap(picker, line: line)
        let option = app.buttons[name].firstMatch
        let other = app.buttons[name == "Both" ? "Watch" : "Both"].firstMatch
        tap(option, line: line)
        // On SE the first synthesized tap can leave the menu open.
        // Retry the requested label only while the menu is still visible.
        if !other.waitForNonExistence(timeout: 2), option.isHittable, !option.isSelected {
            option.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.5)).tap()
        }
        XCTAssertTrue(other.waitForNonExistence(timeout: 4), "Microphone menu stayed open", line: line)
        expectChoice(name, picker: picker, line: line)
    }

    private func schedule(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        app.launch()
        tap(app.buttons["Schedule"])
        return app
    }

    private func draft(_ arguments: [String] = []) -> XCUIApplication {
        let app = schedule(arguments)
        tap(app.buttons["Schedule recording"])
        return app
    }

    func testCalendarOffersMicOffTestWithoutAMeeting() {
        let app = schedule(["-automaticBackupChecks", "NO"])
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["No scheduled recordings"].waitForExistence(timeout: 5))
        let setup = app.buttons["calendarBackupSetup"].firstMatch
        if !setup.isHittable || setup.frame.maxY > app.buttons["Schedule"].frame.minY - 4 {
            app.swipeUp()
        }
        tap(setup)
        let checks = app.switches["automaticBackupChecks"].firstMatch
        XCTAssertTrue(checks.waitForExistence(timeout: 5))
        XCTAssertEqual(checks.value as? String, "0")
        let test = app.buttons["backupProbeTest"].firstMatch
        XCTAssertTrue(test.waitForExistence(timeout: 5))
        XCTAssertFalse(test.isEnabled)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testWatchBackupRequiresReportedFailureAndShortcutChecksAreOptIn() {
        let app = draft(["-dual", "NO"])
        defer { app.terminate() }
        expectChoice("Watch", picker: app.buttons["scheduleMicrophones"])
        let backup = app.switches["schedulePhoneBackup"].firstMatch
        if !backup.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(backup.waitForExistence(timeout: 3))
        XCTAssertEqual(backup.value as? String, "1")
        let consent = NSPredicate(format: "label CONTAINS %@", "No reply leaves the iPhone mic off")
        XCTAssertTrue(app.descendants(matching: .any).matching(consent).firstMatch.waitForExistence(timeout: 3))
        let setup = app.buttons["scheduleBackupSetup"].firstMatch
        if !setup.isHittable { app.swipeUp() }
        tap(setup)
        let checks = app.switches["automaticBackupChecks"].firstMatch
        XCTAssertTrue(checks.waitForExistence(timeout: 5))
        XCTAssertEqual(checks.value as? String, "0")
        let title = app.staticTexts["WaxJot backup check"]
        for _ in 0..<3 {
            if title.waitForExistence(timeout: 1) { break }
            app.swipeUp()
        }
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testDualCapturePreferenceKeepsBothAndDoesNotOptIntoBackup() {
        let app = draft(["-dual", "YES"])
        defer { app.terminate() }
        let picker = app.buttons["scheduleMicrophones"]
        expectChoice("Both", picker: picker)
        XCTAssertFalse(app.switches["schedulePhoneBackup"].firstMatch.exists)
        select("Watch", in: app, picker: picker)
        let backup = app.switches["schedulePhoneBackup"].firstMatch
        if !backup.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(backup.waitForExistence(timeout: 3))
        XCTAssertEqual(backup.value as? String, "0")
        XCTAssertFalse(app.buttons["scheduleBackupSetup"].exists)
    }

    func testCalendarStartStaysOffUntilShortcutChecksEnabled() {
        let app = draft(["-automaticBackupChecks", "NO", "-dual", "NO"])
        defer { app.terminate() }
        select("iPhone", in: app, picker: app.buttons["scheduleMicrophones"])
        let atStart = app.switches["scheduleCalendarStart"].firstMatch
        if !atStart.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(atStart.waitForExistence(timeout: 3))
        XCTAssertEqual(atStart.value as? String, "0")
        XCTAssertFalse(atStart.isEnabled)
        let setup = app.buttons["scheduleBackupSetup"].firstMatch
        if !setup.isHittable || setup.frame.maxY > app.frame.maxY - 12 { app.swipeUp() }
        tap(setup)
        let checks = app.switches["automaticBackupChecks"].firstMatch
        XCTAssertTrue(checks.waitForExistence(timeout: 5))
        XCTAssertEqual(checks.value as? String, "0")
        let hint = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Start at meeting time")).firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 3))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testPreparationIsVisibleAndCanBeTurnedOffPerMeeting() {
        let app = draft()
        defer { app.terminate() }

        func guidance(_ text: String, line: UInt = #line) {
            let hint = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            if !hint.waitForExistence(timeout: 2) { app.swipeUp() }
            XCTAssertTrue(hint.waitForExistence(timeout: 3), text, line: line)
        }
        let mic = app.buttons["scheduleMicrophones"]
        select("iPhone", in: app, picker: mic)
        XCTAssertFalse(app.switches["schedulePhoneBackup"].firstMatch.exists)
        let toggle = app.switches["schedulePrepareEarly"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(app.switches["scheduleLongStandby"].firstMatch.exists)
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        XCTAssertFalse(save.isEnabled)
        guidance("No audio is saved before the start")
        if !toggle.isHittable { app.swipeDown() }
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertEqual(save.label, "Save")
        guidance("Keep WaxJot open on iPhone through the start")

        select("Watch", in: app, picker: mic)
        guidance("last 90 seconds")
        if !toggle.isHittable { app.swipeDown() }
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertEqual(app.switches["schedulePhoneBackup"].firstMatch.value as? String, "0")
        guidance("Tap Get ready on your Watch")
        guidance("Wait for Ready before lowering your wrist")
        guidance("open WaxJot on your Watch and wait for Ready")
        guidance("Watch can prepare the next timer")
        guidance("No audio is saved between meetings")
        XCTAssertEqual(save.label, "Save")
        tap(app.buttons["Close"])
        XCTAssertTrue(app.staticTexts["No scheduled recordings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    #if DEBUG
    func testCalendarStartRequiresExplicitPhoneChoiceAndNeverReservesStandby() {
        let app = draft(["-WaxJotLongStandbyPreview", "-dual", "NO", "-automaticBackupChecks", "YES"])
        defer { app.terminate() }
        let picker = app.buttons["scheduleMicrophones"]
        let atStart = app.switches["scheduleCalendarStart"].firstMatch
        let early = app.switches["schedulePrepareEarly"].firstMatch
        let long = app.switches["scheduleLongStandby"].firstMatch
        XCTAssertFalse(atStart.exists)
        select("iPhone", in: app, picker: picker)
        if !atStart.waitForExistence(timeout: 2) || atStart.frame.maxY > app.frame.maxY - 12 {
            app.swipeUp()
        }
        XCTAssertTrue(atStart.waitForExistence(timeout: 3))
        XCTAssertEqual(atStart.value as? String, "0")
        atStart.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50)).tap()
        XCTAssertEqual(atStart.value as? String, "1")
        XCTAssertTrue(early.waitForNonExistence(timeout: 3))
        XCTAssertFalse(long.exists)
        XCTAssertFalse(app.switches["schedulePhoneBackup"].firstMatch.exists)
        XCTAssertEqual(app.buttons["Save"].label, "Save")
        select("Both", in: app, picker: picker)
        XCTAssertFalse(atStart.exists)
        select("iPhone", in: app, picker: picker)
        XCTAssertTrue(atStart.waitForExistence(timeout: 3))
        XCTAssertEqual(atStart.value as? String, "0")
        tap(app.buttons["Close"])
        XCTAssertTrue(app.staticTexts["No scheduled recordings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testLongPhoneTimerRequiresExplicitChoiceBeforeSaving() {
        let app = draft(["-WaxJotLongStandbyPreview", "-dual", "NO"])
        defer { app.terminate() }
        let timer = app.buttons["choosePhoneTimer"].firstMatch
        let mic = app.buttons["scheduleMicrophones"]
        let long = app.switches["scheduleLongStandby"].firstMatch
        func reveal(_ element: XCUIElement, goingDown: Bool) {
            for _ in 0..<4 {
                if element.exists && element.isHittable &&
                    element.frame.minY > app.buttons["Close"].frame.maxY && element.frame.maxY < app.frame.maxY - 12 {
                    return
                }
                if goingDown { app.swipeUp() } else { app.swipeDown() }
            }
        }
        reveal(timer, goingDown: true)
        tap(timer)
        tap(app.buttons["Cancel"].firstMatch)
        XCTAssertFalse(long.exists)
        reveal(mic, goingDown: false)
        expectChoice("Watch", picker: mic)
        reveal(timer, goingDown: true)
        tap(timer)
        tap(app.buttons["Use iPhone only"].firstMatch)
        reveal(mic, goingDown: false)
        expectChoice("iPhone", picker: mic)
        XCTAssertFalse(app.switches["schedulePhoneBackup"].firstMatch.exists)
        reveal(long, goingDown: true)
        XCTAssertEqual(long.value as? String, "1")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        tap(app.buttons["Close"])
        XCTAssertTrue(app.staticTexts["No scheduled recordings"].waitForExistence(timeout: 5))
    }

    func testLongStandbyIsOffUntilSelectedAndResetsForOtherMicrophones() {
        let app = draft(["-WaxJotLongStandbyPreview", "-dual", "NO"])
        defer { app.terminate() }
        let long = app.switches["scheduleLongStandby"].firstMatch
        let early = app.switches["schedulePrepareEarly"].firstMatch
        let mic = app.buttons["scheduleMicrophones"]
        let backup = app.switches["schedulePhoneBackup"].firstMatch
        let save = app.buttons["Save"]

        func flip(_ control: XCUIElement, line: UInt = #line) {
            // XCTest can hit the top of a partly visible Form row while the
            // actual switch is below the SE screen. Reveal the switch first.
            let top = save.frame.maxY + 4
            let bottom = app.frame.maxY - 12
            if control.exists && control.frame.minY < top {
                app.swipeDown()
            } else if !control.exists || !control.isHittable || control.frame.maxY > bottom {
                app.swipeUp()
            }
            func failure(_ detail: String) {
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "Schedule controls – \(detail)"
                shot.lifetime = .keepAlways
                add(shot)
                XCTFail("\(detail) at \(control.frame), visible y \(top)...\(bottom)", line: line)
            }
            guard control.wait(for: \.isHittable, toEqual: true, timeout: 4),
                  control.frame.minY >= top, control.frame.maxY <= bottom else {
                return failure("Switch is clipped or unavailable")
            }
            let expected = control.value as? String == "1" ? "0" : "1"
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50)).tap()
            // A single tap must change the value. Allow the Form to finish
            // inserting or removing its dependent rows before reading it.
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected),
                                                    object: control)
            if XCTWaiter.wait(for: [changed], timeout: 4) != .completed {
                failure("Switch did not change to \(expected) after one tap")
            }
        }
        XCTAssertTrue(early.waitForExistence(timeout: 5))
        XCTAssertEqual(early.value as? String, "1")
        if !backup.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(backup.waitForExistence(timeout: 3))
        XCTAssertEqual(backup.value as? String, "1")
        XCTAssertFalse(long.exists)
        flip(backup)
        XCTAssertEqual(backup.value as? String, "0")
        if !long.exists { app.swipeUp() }
        XCTAssertTrue(long.waitForExistence(timeout: 3))
        XCTAssertEqual(long.value as? String, "0")
        XCTAssertEqual(save.label, "Save")
        flip(long)
        XCTAssertEqual(long.value as? String, "1")
        select("iPhone", in: app, picker: mic)
        XCTAssertFalse(backup.exists)
        XCTAssertEqual(long.value as? String, "0")
        flip(long)
        XCTAssertEqual(long.value as? String, "1")
        flip(early)
        XCTAssertTrue(long.waitForNonExistence(timeout: 3))
        flip(early)
        XCTAssertTrue(long.waitForExistence(timeout: 3))
        XCTAssertEqual(long.value as? String, "0")
        XCTAssertEqual(save.label, "Save")
        tap(app.buttons["Close"])
        XCTAssertTrue(app.staticTexts["No scheduled recordings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }
    #endif
}
#endif
