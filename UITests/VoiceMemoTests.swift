#if targetEnvironment(simulator)
import XCTest

/// Only scripts/check-memo-ui.py creates this dedicated simulator and fixture.
@MainActor
final class VoiceMemoTests: XCTestCase {
    private func expect(_ element: XCUIElement, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 6), "Expected \(element)", line: line)
    }

    private func tap(_ element: XCUIElement, line: UInt = #line) {
        expect(element, line: line)
        element.tap()
    }

    private func capture(_ app: XCUIApplication, _ title: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = title
        image.lifetime = .keepAlways
        add(image)
    }

    private func dismissConfirmation(_ app: XCUIApplication) {
        if app.buttons["Cancel"].exists {
            tap(app.buttons["Cancel"])
        } else {
            let outside = app.otherElements["PopoverDismissRegion"]
            expect(outside)
            outside.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.15)).tap()
        }
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 4))
    }

    func testSavedTranscriptOffersNotesRetryOnAskWithoutAudio() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "WaxJot Memo UI")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Workshop recap")).firstMatch
        expect(row)
        XCTAssertTrue(row.label.contains("Recording interrupted"))
        tap(row)
        tap(app.buttons["Ask"])
        expect(app.staticTexts["Last notes attempt failed. Your transcript is saved. Retry notes without sending audio again."])
        expect(app.buttons["Generate notes"])
        XCTAssertFalse(app.buttons["Play audio"].exists)
        XCTAssertFalse(app.buttons["Transcribe automatically"].exists)
        capture(app, "Ask with a saved transcript and no remaining audio")
        // This fixture has no account. Never submit the request.
        tap(app.buttons["Transcript"])
        expect(app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "The workshop is on Monday.")).firstMatch)
    }

    func testLibrarySearchRevealsTheWordsWithoutAudio() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "WaxJot Memo UI")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let field = app.textFields["Search meetings"]
        tap(field)
        field.typeText("monday\n")
        let words = "The workshop is on Monday."
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                    "Workshop recap", words)).firstMatch
        expect(row)
        capture(app, "Library result in its spoken context")
        tap(row)
        let quote = app.staticTexts[words]
        expect(quote)
        XCTAssertTrue(quote.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(quote.isHittable)
        XCTAssertFalse(app.buttons["Play audio"].exists)
        tap(app.buttons["Back to library"])
        expect(row)
        tap(app.buttons["Clear search"])
        expect(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Studio review")).firstMatch)
    }

    func testDateLimitedTextBackupBeforeChoosingAnyDestination() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "WaxJot Memo UI")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        tap(app.buttons["Settings"])
        let backup = app.buttons["Back up & restore"]
        for _ in 0..<4 {
            if backup.exists && backup.isHittable { break }
            app.swipeUp()
        }
        tap(backup)
        expect(app.staticTexts["3 meetings with text"])
        let toggle = app.switches["Limit by date"].firstMatch
        expect(toggle)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        expect(app.staticTexts["2 meetings with text"])
        capture(app, "Text backup limited to recent meetings")
        tap(app.buttons["Save text backup"])
        expect(app.buttons["Choose where to save"])
        expect(app.staticTexts["Back up text from 2 meetings?"])
        dismissConfirmation(app)
        expect(app.staticTexts["2 meetings with text"])
        XCTAssertFalse(app.staticTexts["Text backup saved. No audio included."].exists)
    }

    func testKeepUndoAndRemoveOnlyAudio() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "WaxJot Memo UI")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        let duration = app.staticTexts["memoDuration"]
        let position = app.descendants(matching: .any)["memoPosition"]
        func open(_ title: String) {
            app.launch()
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            tap(row)
            expect(app.buttons["Back to library"])
        }
        func verifyText() {
            expect(app.staticTexts["No audio stored on iPhone"])
            XCTAssertFalse(app.buttons["Play audio"].exists)
            XCTAssertFalse(duration.exists)
            XCTAssertFalse(position.exists)
            XCTAssertFalse(app.buttons["Keep audio"].exists)
            XCTAssertFalse(app.buttons["Undo Keep"].exists)
            tap(app.buttons["Transcript"])
            expect(app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS %@", "The samples arrive on Friday.")).firstMatch)
        }
        open("Studio review")
        let play = app.buttons["Play audio"]
        expect(play)
        XCTAssertTrue(play.isEnabled)
        // This synthetic 14-second variable-rate file yields a ~34-second
        // AVAudioPlayer estimate. Scrub in silence without starting playback.
        expect(duration)
        XCTAssertEqual(duration.label, "00:14")
        expect(position)
        XCTAssertEqual(position.value as? String, "00:00")
        position.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.5)).tap()
        XCTAssertEqual(position.value as? String, "00:07")
        XCTAssertTrue(play.isEnabled)
        capture(app, "Memo with deadline")
        tap(app.buttons["Keep audio"])
        expect(app.buttons["Undo Keep"])
        app.terminate()
        open("Studio review")
        expect(app.buttons["Undo Keep"])
        XCTAssertEqual(duration.label, "00:14")
        XCTAssertEqual(position.value as? String, "00:00")
        capture(app, "Kept after relaunch")
        tap(app.buttons["Undo Keep"])
        tap(app.buttons["Restore 30-day limit"])
        expect(app.buttons["Keep audio"])
        tap(app.buttons["More actions"])
        tap(app.buttons["Delete audio"])
        expect(app.staticTexts["Delete all audio for this meeting?"])
        dismissConfirmation(app)
        expect(play)
        tap(app.buttons["More actions"])
        tap(app.buttons["Delete audio"])
        expect(app.staticTexts["Delete all audio for this meeting?"])
        tap(app.buttons["Delete audio"])
        verifyText()
        capture(app, "Transcript after deleting audio")
        app.terminate()
        open("Saved briefing")
        tap(app.buttons["Undo Keep"])
        expect(app.buttons["Delete audio now"])
        capture(app, "Confirmation after the original deadline")
        dismissConfirmation(app)
        expect(app.buttons["Undo Keep"])
        tap(app.buttons["Undo Keep"])
        tap(app.buttons["Delete audio now"])
        verifyText()
        app.terminate()
    }
}
#endif
