import XCTest
import UIKit

/// Run against a fresh, unpaired iPhone simulator. Interact only with the
/// sample, empty-library navigation and settings. Never authorize capture.
@MainActor
final class WaxJotUITests: XCTestCase {
    private let sample = "Explore a sample meeting"
    private let original = "I’ll send the $1,500 quote Thursday."
    private let hold = "Todavía no está aprobado. No hagan el pedido."
    private let correction = "Ispravka. Ponudu ću poslati u petak, ne u četvrtak."

    private let colors = ["Orange", "Gold", "Pink", "Red", "Green", "Blue", "Purple", "Teal"]

    func testSetupIsPrivateAndEstimatesAreLocal() {
        let app = launch()
        tap(app.buttons["Set up transcription"])
        expect(app.navigationBars["Transcription & notes"])
        capture(app, "Processing options")
        let estimate = app.buttons["Estimate monthly usage"]
        tap(estimate)
        expect(app.navigationBars["Monthly estimate"])
        expect(app.staticTexts["176 hours per month"])
        capture(app, "Monthly estimate")
        XCTAssertTrue(app.switches["Include Astra notes via API"].firstMatch.exists)
        app.navigationBars["Monthly estimate"].buttons.firstMatch.tap()
        let pair = app.secureTextFields["WaxJot pairing code"]
        if !pair.isHittable { app.swipeUp() }
        expect(pair)
        let verify = app.buttons["Verify and save"]
        if !verify.isHittable { app.swipeUp() }
        expect(verify)
        XCTAssertFalse(verify.isEnabled)
        capture(app, "Pairing off")
        app.terminate()
        app.launch()
        expect(app.buttons["Set up transcription"])
    }

    func testPairedSiteUsesAudioOnlyAndShowsLocalUsage() {
        let app = launch(["-WaxJotPairingPreview"])
        tap(app.buttons["Set up transcription"])
        expect(app.navigationBars["Transcription & notes"])
        expect(app.staticTexts["Private connection"])
        XCTAssertFalse(app.secureTextFields["WaxJot pairing code"].exists)
        capture(app, "Paired audio setup")
        tap(app.buttons["API audio usage"])
        expect(app.navigationBars["API audio usage"])
        let sections = app.descendants(matching: .any)["astraSections"].firstMatch
        expect(sections)
        XCTAssertEqual(sections.value as? String, "0 of 0")
        capture(app, "Private usage")
        tap(app.buttons["Estimate monthly usage"])
        expect(app.navigationBars["Monthly estimate"])
        XCTAssertFalse(app.switches["Include Astra notes via API"].exists)
        expect(app.staticTexts["176 hours per month"])
        capture(app, "Audio only estimate")
        app.navigationBars["Monthly estimate"].buttons.firstMatch.tap()
        app.navigationBars["API audio usage"].buttons.firstMatch.tap()
        let automatic = app.switches["Process new meetings automatically"].firstMatch
        for _ in 0..<4 where !automatic.isHittable { app.swipeUp() }
        expect(automatic)
        flip(automatic)
        let limit = app.switches["Limit automatic audio"].firstMatch
        if !limit.isHittable { app.swipeUp() }
        flip(limit)
        let stepper = app.steppers.firstMatch
        if !stepper.isHittable { app.swipeUp() }
        expect(stepper)
        capture(app, "Automatic review threshold")
        app.terminate()
        app.launch()
        expect(app.buttons["Set up transcription"])
    }

    func testPairedModelsAndReasoningAreIndependent() {
        // Neither simulator preview supplies a service token or a ChatGPT grant.
        let app = launch(["-WaxJotPairingPreview", "-WaxJotCatalogPreview"])
        tap(app.buttons["Set up transcription"])
        expect(app.navigationBars["Transcription & notes"])
        let audio = app.buttons["audioModel"]
        let audioLevel = app.buttons["audioReasoning"]
        let notes = app.buttons["notesModel"]
        let notesLevel = app.buttons["notesReasoning"]

        func selected(_ picker: XCUIElement, _ value: String, line: UInt = #line) {
            expect(picker, line: line)
            // The iOS menu picker can include the selection in its spoken
            // label and leave the accessibility value empty.
            let label = picker.label
            let visible = label.hasSuffix(", " + value) || label == value ||
                picker.value as? String == value || picker.staticTexts[value].exists
            XCTAssertTrue(visible, "Expected \(value) in \(picker.debugDescription)", line: line)
        }

        func expectReasoningLabel(_ text: String, line: UInt = #line) {
            let content = NSPredicate(format: "label CONTAINS %@ OR value == %@", text, text)
            expect(app.staticTexts.matching(content).firstMatch, line: line)
        }

        func choose(_ picker: XCUIElement, _ value: String, line: UInt = #line) {
            tap(picker, line: line)
            tap(app.buttons[value].firstMatch, line: line)
            selected(picker, value, line: line)
        }

        func captureMenu(_ name: String, selecting choice: String) {
            let item = app.buttons[choice].firstMatch
            XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 4))
            // iOS can expose the menu to VoiceOver before its appearance
            // animation finishes. Allow that animation in the retained image.
            Thread.sleep(forTimeInterval: 0.8)
            capture(app, name)
            tap(item)
        }

        selected(audio, "GPT-6.3 Astra")
        selected(audioLevel, "Low")
        tap(audioLevel)
        for level in ["Low", "Medium", "High", "Extra high", "Max"] {
            expect(app.buttons[level].firstMatch)
        }
        captureMenu("API reasoning options", selecting: "Extra high")
        selected(audioLevel, "Extra high")
        choose(audio, "GPT-Transcribe")
        XCTAssertTrue(audioLevel.waitForNonExistence(timeout: 3))
        expectReasoningLabel("Not supported")
        capture(app, "GPT-Transcribe without reasoning")
        // Both calculator links should use the current unsaved choice.
        for viaUsage in [false, true] {
            if viaUsage { tap(app.buttons["API audio usage"]) }
            tap(app.buttons["Estimate monthly usage"])
            expect(app.navigationBars["Monthly estimate"])
            expect(app.staticTexts["176 hours per month"])
            expect(app.staticTexts["GPT-Transcribe"].firstMatch)
            expect(app.staticTexts["$47.52"])
            XCTAssertFalse(app.switches["Include Astra notes via API"].exists)
            if !viaUsage { capture(app, "GPT-Transcribe estimate") }
            app.navigationBars["Monthly estimate"].buttons.firstMatch.tap()
            if viaUsage { app.navigationBars["API audio usage"].buttons.firstMatch.tap() }
        }
        choose(audio, "GPT-6.3 Astra")
        selected(audioLevel, "Extra high")

        for _ in 0..<4 where !notesLevel.isHittable { app.swipeUp() }
        selected(notes, "GPT-6.3 Astra")
        selected(notesLevel, "Medium")
        choose(notes, "Demo Fast")
        selected(notesLevel, "Low")
        tap(notesLevel)
        expect(app.buttons["Low"].firstMatch)
        expect(app.buttons["High"].firstMatch)
        for unsupported in ["Medium", "Extra high", "Max"] {
            XCTAssertFalse(app.buttons[unsupported].exists)
        }
        captureMenu("ChatGPT reasoning for Demo Fast", selecting: "High")
        selected(notesLevel, "High")
        choose(notes, "Demo Simple")
        XCTAssertTrue(notesLevel.waitForNonExistence(timeout: 3))
        expectReasoningLabel("Model default")
        capture(app, "ChatGPT with model default")
        choose(notes, "Demo Fast")
        selected(notesLevel, "Low")
        choose(notesLevel, "High")
        choose(notes, "GPT-6.3 Astra")
        selected(notesLevel, "High")
        for _ in 0..<4 where !audio.isHittable { app.swipeDown() }
        selected(audio, "GPT-6.3 Astra")
        selected(audioLevel, "Extra high")
        // Reveal both settings groups on compact screens for the test report.
        if !notesLevel.isHittable {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.74))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.39))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        capture(app, "Independent API and plan choices")

        // The preview edits were never approved for processing.
        app.terminate()
        app.launch()
        tap(app.buttons["Set up transcription"])
        selected(audioLevel, "Low")
        for _ in 0..<4 where !notesLevel.isHittable { app.swipeUp() }
        selected(notesLevel, "Medium")

        // The same model may stop offering the previously approved level.
        // Its new default must be a deliberate choice, even if it is the only one.
        app.terminate()
        app.launchArguments.append("-WaxJotWithdrawnEffortPreview")
        app.launch()
        tap(app.buttons["Set up transcription"])
        for _ in 0..<4 where !notesLevel.isHittable { app.swipeUp() }
        selected(notes, "Demo Simple")
        selected(notesLevel, "Choose a level")
        let warning = app.staticTexts["Choose a model and reasoning level available on this ChatGPT account."]
        expect(warning)
        capture(app, "Saved effort no longer available")
        tap(notesLevel)
        tap(app.buttons["Model default"].firstMatch)
        XCTAssertTrue(notesLevel.waitForNonExistence(timeout: 3))
        XCTAssertTrue(warning.waitForNonExistence(timeout: 3))
        expectReasoningLabel("Model default")
        selected(notes, "Demo Simple")
    }

    private func flip(_ item: XCUIElement) {
        XCTAssertTrue(item.waitForExistence(timeout: 4))
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50)).tap()
    }

    func testOpenAccountSettingsWithoutSharing() {
        let app = launch()
        tap(app.buttons["Settings"])
        let account = app.buttons["chatGPTAccount"]
        if !account.isHittable { app.swipeUp() }
        tap(account)
        expect(app.navigationBars["ChatGPT account"])
        capture(app, "ChatGPT account")
        XCTAssertEqual(app.alerts.count, 0)
    }

    func testPalettePreviewsDoNotApplyOnDismiss() {
        let app = launch()
        tap(app.buttons["Settings"])
        let current = selectedAccent(in: app)
        let apply = app.buttons["applyAccent"]
        XCTAssertFalse(apply.exists)
        for name in [current] + colors.filter({ $0 != current }) {
            let swatch = app.buttons["accent." + name.lowercased()]
            tap(swatch)
            XCTAssertEqual(swatch.label, name)
            XCTAssertGreaterThanOrEqual(swatch.frame.width, 44)
            XCTAssertGreaterThanOrEqual(swatch.frame.height, 44)
            XCTAssertEqual(selectedAccent(in: app), name)
            expect(app.staticTexts[name])
            XCTAssertEqual(apply.exists, name != current)
        }
        capture(app, "Preview without applying")
        tap(app.buttons["Done"])
        tap(app.buttons["Settings"])
        XCTAssertEqual(selectedAccent(in: app), current)
        XCTAssertFalse(apply.exists)
        tap(app.buttons["Done"])
    }

    func testProcessingTintUpdatesForEveryColorInOpenSettings() throws {
        let app = launch()
        tap(app.buttons["Settings"])
        let original = selectedAccent(in: app)
        let language = app.buttons["processingSetup"]
        let initialLanguage = language.label
        for name in colors.filter({ $0 != original }) + [original] {
            try XCTContext.runActivity(named: "Apply \(name) in place") { _ in
                applyAccent(name, in: app)
                XCTAssertEqual(language.label, initialLanguage)
                XCTAssertTrue(language.isHittable, "Applying a color must keep the current Settings position.")
                try checkTint(of: language, against: app.buttons["accent." + name.lowercased()], name: name)
            }
        }
        tap(app.buttons["Done"])
    }

    func testApplyEveryAccentAndRestoreAfterRelaunch() throws {
        let app = launch()
        tap(app.buttons["Settings"])
        let original = selectedAccent(in: app)
        // Visit every alternate icon, then restore the simulator's starting choice.
        for name in colors.filter({ $0 != original }) + [original] {
            try XCTContext.runActivity(named: "Apply and reopen \(name)") { _ in
                applyAccent(name, in: app)
                let selected = app.buttons["accent." + name.lowercased()]
                let shot = selected.screenshot()
                let reference = XCTAttachment(screenshot: shot)
                reference.name = "\(name) selected swatch"
                reference.lifetime = .keepAlways
                add(reference)
                let swatch = try vividPixel(in: shot)
                if name == "Teal" { captureAppliedColor(in: app) }
                try verifyHomeIcon(name: name, swatch: swatch)
                app.terminate()
                app.launch()
                tap(app.buttons["Settings"])
                XCTAssertEqual(selectedAccent(in: app), name, "The applied icon must survive a cold launch.")
                XCTAssertFalse(app.buttons["applyAccent"].exists)
                if name == "Teal" { capture(app, "Teal settings after relaunch") }
            }
        }
        tap(app.buttons["Done"])
    }

    func testShareStartsWithNotesOnlyAndPreviewReflectsChoice() {
        let app = launch()
        openSample(app)
        tap(app.buttons["Share meeting text"])
        expect(app.navigationBars["Share meeting text"])
        let preview = app.staticTexts["meetingShare.preview"].firstMatch
        expect(preview)
        XCTAssertTrue(preview.label.contains("Maja will send"))
        XCTAssertFalse(preview.label.contains("Todavía"))
        capture(app, "Share only notes")
        let scope = app.segmentedControls["meetingShare.scope"]
        tap(scope.buttons["Transcript"])
        XCTAssertTrue(preview.label.contains("Todavía"))
        XCTAssertFalse(preview.label.contains("Maja will send"))
        tap(scope.buttons["Both"])
        XCTAssertTrue(preview.label.contains("Todavía"))
        XCTAssertTrue(preview.label.contains("Maja will send"))
        tap(app.buttons["Close"])
        expect(app.staticTexts["Hold the order until approval."])
    }

    func testShareAndFindAtLargeTextSizes() {
        let app = launch(["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraLarge.rawValue])
        openSample(app)
        let find = app.buttons["Find in transcript"]
        expect(find)
        XCTAssertTrue(find.isHittable)
        tap(app.buttons["Share meeting text"])
        let scope = app.buttons["meetingShare.scope"]
        expect(scope)
        let action = app.buttons["meetingShare.action"]
        expect(action)
        XCTAssertTrue(action.isHittable)
        XCTAssertTrue(app.frame.contains(action.frame))
        capture(app, "Notes preview at Accessibility Extra Large")
        tap(scope)
        tap(app.buttons["Both"])
        expect(action)
        XCTAssertTrue(action.isHittable)
        XCTAssertTrue(app.frame.contains(action.frame))
        let preview = app.staticTexts["meetingShare.preview"].firstMatch
        expect(preview)
        XCTAssertTrue(preview.label.contains("Todavía"))
        tap(app.buttons["Close"])
        tap(find)
        let input = app.textFields["Words or speaker"]
        expect(input)
        XCTAssertTrue(input.isHittable)
        tap(app.buttons["Close"])
    }

    func testJumpByTopic() {
        let app = launch()
        openSample(app)
        tap(button(in: app, starting: "Topics"))
        let deadline = button(in: app, starting: "Show topic Revised deadline")
        if !deadline.isHittable { app.swipeUp() }
        tap(deadline)
        verifySelected(correction, in: app)
    }

    func testPrepareAndDiscardLocalFollowUp() {
        let app = launch()
        openSample(app)
        tap(app.buttons["More actions"])
        tap(app.buttons["Draft follow-up"])
        expect(app.navigationBars["Follow-up draft"])
        let body = app.textViews["followUp.editor"]
        expect(body)
        let original = body.value as? String ?? ""
        XCTAssertTrue(original.contains("Maja, due Friday"))
        XCTAssertTrue(original.contains("Who can approve the order?"))
        XCTAssertFalse(original.contains("Todavía"))
        XCTAssertFalse(original.contains("Ispravka"))
        capture(app, "Local follow-up")
        tap(body)
        body.typeText(" Edits")
        let keyboard = app.buttons["followUp.hideKeyboard"]
        expect(keyboard)
        capture(app, "Editing local draft")
        tap(keyboard)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 4))
        tap(app.buttons["followUp.done"])
        tap(app.buttons["Keep editing"])
        XCTAssertTrue((body.value as? String ?? "").contains("Edits"))
        tap(app.buttons["followUp.done"])
        tap(app.buttons["Discard changes"])
        expect(app.staticTexts["Hold the order until approval."])
        tap(app.buttons["More actions"])
        tap(app.buttons["Draft follow-up"])
        expect(body)
        XCTAssertEqual(body.value as? String, original)
        tap(app.buttons["followUp.done"])
    }

    func testFindSpokenWordsOrSpeakersWithoutAccents() {
        let app = launch()
        openSample(app)
        tap(app.buttons["Find in transcript"])
        let input = app.textFields["Words or speaker"]
        tap(input)
        input.typeText("cetvrtak")
        expect(app.staticTexts["1 passage"])
        let row = app.buttons["transcriptHit"].firstMatch
        expect(row)
        capture(app, "Search in Bosnian")
        tap(row)
        verifySelected(correction, in: app)
        tap(app.buttons["Back to Notes"])
        tap(app.buttons["Find in transcript"])
        tap(app.buttons["Clear transcript search"])
        tap(input)
        input.typeText("Maja")
        expect(app.staticTexts["2 passages"])
        tap(row)
        verifySelected("I’ll send the $1,500 quote Thursday.", in: app)
        XCTAssertFalse(app.buttons["Play audio"].exists)
    }

    func testSummaryAndQuestionSourcesSurviveWithoutAudio() {
        let app = launch()
        openSample(app)
        let sources = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Show summary source at"))
        XCTAssertEqual(sources.count, 2)
        tap(sources.element(boundBy: 1))
        verifySelected(correction, in: app)
        tap(app.buttons["Back to Notes"])
        let question = button(in: app, starting: "Show question source at")
        if !question.isHittable { app.swipeUp() }
        tap(question)
        verifySelected("Who can approve the order?", in: app)
        XCTAssertFalse(app.buttons["Play audio"].exists)
        tap(app.buttons["Back to Notes"])
        if !app.buttons["Edit Summary"].isHittable { app.swipeDown() }
        tap(app.buttons["Edit Summary"])
        replace(app.textViews["Summary"], with: "Manual summary")
        tap(app.buttons["Save"])
        expect(app.staticTexts["Manual summary"])
        XCTAssertEqual(sources.count, 0)
        XCTAssertTrue(question.exists)
    }

    func testSourceJumpsAndEnglishTranslations() {
        let app = launch()
        openSample(app)
        XCTAssertFalse(app.buttons["Play audio"].exists)
        let decision = source(in: app, minutes: 6, seconds: 40)
        let action = source(in: app, minutes: 44, seconds: 2)
        XCTAssertEqual(decision.value as? String, "Decision “Hold the order until approval.”")
        XCTAssertEqual(action.value as? String, "Action item “Send the quote”")
        for link in [decision, action] {
            XCTAssertGreaterThanOrEqual(link.frame.width, 44)
            XCTAssertGreaterThanOrEqual(link.frame.height, 44)
        }
        tap(decision)
        verifySelected(hold, in: app)
        XCTAssertFalse(app.buttons["Play audio"].exists)
        let translations = app.switches["Show English translations"].firstMatch
        tap(translations)
        expect(app.staticTexts["English translation. It hasn’t been approved yet. Don’t place the order."])
        expect(app.staticTexts[hold])
        tap(app.buttons["Back to Notes"])
        tap(action)
        verifySelected(correction, in: app)
        expect(app.staticTexts["English translation. Correction. I’ll send the quote on Friday, not Thursday."])
        tap(app.buttons["Back to Notes"])
        expect(app.staticTexts["Hold the order until approval."])
        tap(app.buttons["More actions"])
        expect(app.buttons["Rename"])
        let audioShare = NSPredicate(format: "label BEGINSWITH[c] 'Share' AND label CONTAINS[c] 'audio'")
        XCTAssertEqual(app.buttons.matching(audioShare).count, 0)
    }

    func testAskChecksBothDeadlinesAndOtherAnswers() {
        let app = launch()
        openSample(app)
        tap(app.segmentedControls.buttons["Ask"])
        tap(button(in: app, starting: "Did the deadline change?"))
        let answer = "Yes. Maja first said Thursday, then corrected the deadline to Friday."
        expect(app.staticTexts[answer])
        tap(source(in: app, minutes: 0, seconds: 18))
        verifySelected(original, in: app)
        tap(app.buttons["Back to Ask"])
        expect(app.staticTexts[answer])
        tap(source(in: app, minutes: 44, seconds: 2))
        verifySelected(correction, in: app)
        tap(app.buttons["Back to Ask"])
        tap(button(in: app, starting: "Can we place the order?"))
        expect(app.staticTexts["No. Luis said approval was still pending and asked the team to hold the order."])
        tap(source(in: app, minutes: 6, seconds: 40))
        verifySelected(hold, in: app)
        tap(app.buttons["Back to Ask"])
        tap(button(in: app, starting: "How much is the quote?"))
        expect(app.staticTexts["Maja quoted $1,500."])
        expect(source(in: app, minutes: 0, seconds: 18))
        XCTAssertFalse(source(in: app, minutes: 6, seconds: 40).exists)
    }

    func testEditCompleteAndRemoveActionWithoutLosingSource() {
        let app = launch()
        openSample(app)
        tap(app.buttons["Complete Send the quote"])
        tap(app.buttons["Reopen Send the quote"])
        tap(button(in: app, starting: "Send the quote"))
        expect(app.navigationBars["Edit action item"])
        XCTAssertEqual(app.textFields["edit.task"].label, "Action item")
        XCTAssertEqual(app.textFields["edit.owner"].label, "Owner")
        XCTAssertEqual(app.textFields["edit.due"].label, "Due date")
        replace(app.textFields["edit.task"], with: "Check quote")
        replace(app.textFields["edit.owner"], with: "Luis")
        replace(app.textFields["edit.due"], with: "Friday noon")
        let completion = app.switches["Completed"].firstMatch
        tap(completion.switches.firstMatch)
        XCTAssertEqual(completion.value as? String, "1")
        tap(app.buttons["Save"])
        expect(app.buttons["Reopen Check quote"])
        let edited = button(in: app, starting: "Check quote")
        XCTAssertTrue(edited.label.contains("Luis"))
        XCTAssertTrue(edited.label.contains("Friday noon"))
        let citation = source(in: app, minutes: 44, seconds: 2)
        XCTAssertEqual(citation.value as? String, "Action item “Check quote”")
        tap(citation)
        verifySelected(correction, in: app)
        tap(app.buttons["Back to Notes"])
        tap(edited)
        tap(app.buttons["Remove action item"])
        tap(app.buttons["Remove"])
        expect(app.buttons["Add an action item"])
        XCTAssertFalse(edited.exists)
        tap(app.buttons["Add an action item"])
        replace(app.textFields["edit.task"], with: "Review proposal")
        tap(app.buttons["Save"])
        expect(app.buttons["Complete Review proposal"])
        XCTAssertFalse(source(in: app, minutes: 44, seconds: 2).exists, "A manual action has no source.")
    }

    func testSummaryEditsAreTemporaryAndDiscardWorks() {
        let app = launch()
        openSample(app)
        let summary = app.textViews["Summary"]
        tap(app.buttons["Edit Summary"])
        replace(summary, with: "Discard this")
        tap(app.buttons["Cancel"])
        tap(app.buttons["Discard changes"])
        let initial = app.staticTexts["Maja will send the $1,500 quote on Friday instead of Thursday."]
        expect(initial)
        tap(app.buttons["Edit Summary"])
        replace(summary, with: "Ask Maja")
        tap(app.buttons["Save"])
        expect(app.staticTexts["Ask Maja"])
        app.terminate()
        app.launch()
        openSample(app)
        expect(initial)
        XCTAssertFalse(app.staticTexts["Ask Maja"].exists)
    }

    func testSearchClearsAndNeverIndexesTheSample() {
        let app = launch()
        openSample(app)
        tap(app.buttons["Back to library"])
        let search = app.textFields["Search meetings"]
        tap(search)
        search.typeText("Supplier")
        expect(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'No Results'")).firstMatch)
        XCTAssertFalse(app.buttons[sample].exists)
        XCTAssertFalse(app.buttons["record"].exists)
        tap(app.buttons["Clear search"])
        expect(app.buttons[sample])
        expect(app.buttons["record"])
        XCTAssertFalse(app.buttons["Clear search"].exists)
    }

    func testScheduleTitleValidationAndCancel() {
        let app = launch()
        tap(app.buttons["Schedule"])
        expect(app.staticTexts["No scheduled recordings"])
        tap(app.buttons["Schedule recording"])
        let field = app.textFields["Meeting title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        expect(app.staticTexts["Starts"])
        expect(app.staticTexts["Ends"])
        let save = app.buttons["Save"]
        expect(save)
        XCTAssertFalse(save.isEnabled)
        capture(app, "Unsaved schedule")
        tap(field)
        field.typeText("  ")
        XCTAssertFalse(save.isEnabled)
        field.typeText("Supplier review")
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        // Do not save the draft. Saving could request notification permission.
        tap(app.buttons["Close"])
        expect(app.staticTexts["No scheduled recordings"])
        tap(app.buttons["Library"])
        expect(app.buttons[sample])
        XCTAssertFalse(app.staticTexts["Supplier review"].exists)
    }

    private func assertTouchTarget(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // A 44 pt button can measure 43.99999999999994. Account only for
        // floating-point rounding at each edge of the screen-space frame.
        let frame = control.frame
        let minimum: CGFloat = 44
        let widthError = frame.minX.ulp + frame.maxX.ulp
        let heightError = frame.minY.ulp + frame.maxY.ulp
        XCTAssertGreaterThanOrEqual(frame.width, minimum - widthError, control.label, file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.height, minimum - heightError, control.label, file: file, line: line)
    }

    func testLibraryLabelsAndTouchTargets() throws {
        let app = launch()
        let record = app.buttons["record"]
        XCTAssertEqual(record.label, "Record on iPhone")
        for control in [record, app.buttons["Library"], app.buttons["Settings"], app.buttons["Schedule"], app.buttons[sample]] {
            expect(control)
            XCTAssertTrue(control.isHittable)
            assertTouchTarget(control)
        }
        XCTAssertTrue(app.buttons["Library"].isSelected)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .textClipped])
    }

    func testAccessibilityTextScalesAndUsesMenuNavigation() {
        let app = launch()
        let title = app.staticTexts["Your meetings"]
        expect(title)
        let baseline = title.frame.height
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraLarge.rawValue]
        app.launch()
        expect(title)
        XCTAssertGreaterThan(title.frame.height, baseline)
        // The bottom inset can finish laying out after the enlarged title appears.
        XCTAssertTrue(app.buttons["record"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture(app, "Library at Accessibility Extra Large")
        openSample(app)
        XCTAssertFalse(app.segmentedControls.firstMatch.exists)
        let menu = button(in: app, starting: "Meeting view")
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        for name in ["Back to library", "Share meeting text", "More actions"] {
            let control = app.buttons[name]
            XCTAssertTrue(control.isHittable)
            assertTouchTarget(control)
            XCTAssertTrue(app.frame.contains(control.frame), "\(name) extends off the screen.")
        }
        capture(app, "Supplier review at Accessibility Extra Large")
        tap(menu)
        tap(app.buttons["Transcript"])
        expect(app.switches["Show English translations"].firstMatch)
        tap(app.buttons["Back to library"])
        expect(app.buttons["Settings"])
    }

    // MARK: - Screen interactions

    private func selectedAccent(in app: XCUIApplication) -> String {
        expect(app.buttons["accent.orange"])
        let checked = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'accent.' AND selected == true"))
        XCTAssertEqual(checked.count, 1)
        let name = checked.firstMatch.label
        XCTAssertTrue(colors.contains(name))
        return name
    }

    private func applyAccent(_ name: String, in app: XCUIApplication) {
        tap(app.buttons["accent." + name.lowercased()])
        let apply = app.buttons["applyAccent"]
        expect(apply)
        XCTAssertEqual(apply.label, "Apply color")
        tap(apply)
        dismissIconNotice(color: name)
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5))
        XCTAssertEqual(selectedAccent(in: app), name)
    }

    private func dismissIconNotice(color: String) {
        // Wait for the OS to present its own sheet. Never match an arbitrary OK button.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notice = springboard.alerts.firstMatch
        guard notice.waitForExistence(timeout: 15) else {
            XCTFail("Missing the system icon-change notice.")
            return
        }
        let message = ([notice.label] + notice.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
        guard message.contains("WaxJot"), message.localizedCaseInsensitiveContains("changed the icon"),
              notice.buttons.count == 1, notice.buttons["OK"].exists else {
            XCTFail("Unexpected alert. Left untouched. \(message)")
            return
        }
        if color == "Teal" { capture(XCUIScreen.main, "Teal icon confirmation") }
        notice.buttons["OK"].tap()
    }

    /// Keep one matched set for visual review. Screenshots stay in the local test report.
    private func captureAppliedColor(in app: XCUIApplication) {
        capture(app, "Teal settings before relaunch")
        tap(app.buttons["Done"])
        openSample(app)
        expect(app.staticTexts["Hold the order until approval."])
        capture(app, "Teal supplier review")
    }

    private func verifyHomeIcon(name: String, swatch: [Int]) throws {
        XCUIDevice.shared.press(.home)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let icon = home.icons["WaxJot"]
        guard icon.waitForExistence(timeout: 6), icon.isHittable else {
            XCTFail("Keep the WaxJot icon on the dedicated simulator’s first Home Screen.")
            return
        }
        // Ignore the wallpaper and label. The middle of the seal has a
        // broad solid area, even when iOS adds a system highlight or shadow.
        let threshold = 0.06
        let deadline = Date().addingTimeInterval(6)
        var coverage = 0.0
        repeat {
            let image = try XCTUnwrap(icon.screenshot().image.cgImage)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                                  bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            coverage = try withExtendedLifetime(context) {
                let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                let side = min(image.width, image.height)
                var sampled = 0, matched = 0
                for y in (side / 5)..<(side * 4 / 5) {
                    for x in (side / 5)..<(side * 4 / 5) {
                        // The bitmap's first row is the top of the capture.
                        // The extra height below the square is the app name.
                        // Flipping over that label sampled the dark lower rim
                        // instead of the seal on iOS 26.
                        let base = (y * image.width + x) * 4
                        if (0..<3).allSatisfy({ abs(Int(pixels[base + $0]) - swatch[$0]) <= 32 }) { matched += 1 }
                        sampled += 1
                    }
                }
                return Double(matched) / Double(max(1, sampled))
            }
        } while coverage < threshold && Date() < deadline
        capture(icon, "\(name) Home Screen icon")
        XCTAssertGreaterThan(coverage, threshold, "\(name) app icon does not match the in-app swatch \(swatch).")
    }

    private func capture(_ source: XCUIScreenshotProviding, _ name: String) {
        let attachment = XCTAttachment(screenshot: source.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Compare the visible row with the visible swatch before the settings sheet closes.
    /// A selected checkmark alone can't detect a picker retaining the previous tint.
    private func checkTint(of row: XCUIElement, against swatch: XCUIElement, name: String) throws {
        let shot = row.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(name) processing before relaunch"
        attachment.lifetime = .keepAlways
        add(attachment)
        let expected = try vividPixel(in: swatch.screenshot())
        let actual = try vividPixel(in: shot)
        for (left, right) in zip(actual, expected) {
            XCTAssertLessThanOrEqual(abs(left - right), 12,
                                     "\(name) processing tint \(actual) differs from the selected swatch \(expected).")
        }
    }

    /// The row and swatch have neutral backgrounds. The strongest chroma
    /// comes from the solid fill, away from antialiased glyph edges.
    private func vividPixel(in screenshot: XCUIScreenshot) throws -> [Int] {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                              bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try withExtendedLifetime(context) {
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            var result = [Int]()
            var strongest = 0
            for index in stride(from: 0, to: image.width * image.height * 4, by: 4) {
                let red = Int(pixels[index]), green = Int(pixels[index + 1]), blue = Int(pixels[index + 2])
                let chroma = max(red, green, blue) - min(red, green, blue)
                if chroma > strongest {
                    strongest = chroma
                    result = [red, green, blue]
                }
            }
            XCTAssertGreaterThan(strongest, 40, "Missing visible accent color.")
            return result
        }
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        expect(app.buttons[sample])
        XCTAssertEqual(app.alerts.count, 0)
        return app
    }

    private func openSample(_ app: XCUIApplication) {
        let entry = app.buttons[sample]
        expect(entry)
        let dock = app.buttons["record"]
        if !entry.isHittable || entry.frame.maxY >= dock.frame.minY {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertLessThan(entry.frame.maxY, dock.frame.minY)
        tap(entry)
        expect(app.staticTexts["Supplier review"])
        expect(app.buttons["Back to library"])
    }

    private func button(in app: XCUIApplication, starting label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    private func source(in app: XCUIApplication, minutes: Int, seconds: Int) -> XCUIElement {
        let duration: Duration = .seconds(minutes * 60 + seconds)
        return app.buttons["Show source at " + duration.formatted(.units(width: .wide))]
    }

    private func verifySelected(_ words: String, in app: XCUIApplication,
                                file: StaticString = #filePath, line: UInt = #line) {
        let quote = app.staticTexts[words]
        expect(quote, file: file, line: line)
        XCTAssertTrue(quote.wait(for: \.isSelected, toEqual: true, timeout: 3), file: file, line: line)
        XCTAssertTrue(quote.isHittable, "A source jump must reveal its words.", file: file, line: line)
    }

    private func expect(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: 5), "Missing \(element)", file: file, line: line)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        expect(element, file: file, line: line)
        element.tap()
    }

    private func replace(_ field: XCUIElement, with text: String,
                         file: StaticString = #filePath, line: UInt = #line) {
        tap(field, file: file, line: line)
        // The simulator may still be moving focus when the sheet first opens.
        // Verify deletion before typing so replacement never becomes insertion.
        func empty() -> Bool {
            let value = field.value as? String ?? ""
            return value.isEmpty || value == field.placeholderValue
        }
        for _ in 0..<2 where !empty() {
            field.typeKey("a", modifierFlags: .command)
            field.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        guard empty() else {
            XCTFail("Couldn’t clear \(field.label) for editing.", file: file, line: line)
            return
        }
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text, file: file, line: line)
    }
}
