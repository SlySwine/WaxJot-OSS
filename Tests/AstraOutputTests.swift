import Foundation
import Testing
@testable import WaxJotCore

@Suite("Astra audio and meeting evidence")
struct AstraOutputTests {
    let first = Quote(offset: 0.3, text: "El pedido todavía no está aprobado.")
    let second = Quote(offset: 242.5, text: "Maja će poslati ponudu u petak, ne u četvrtak.")
    let third = Quote(offset: 4_032, text: "The estimate is $1,500.")
    let sample = """
    {"part":2,"complete":true,"silent":false,"lines":[
      {"start":0.25,"voice":1,"text":"  El pedido todavía no está aprobado.  "},
      {"start":2.5,"voice":null,"text":"Maja će poslati ponudu u petak, ne u četvrtak."}]}
    """

    @Test func originalWordsAndTimesArePreserved() throws {
        let lines = try AstraOutput.transcript(sample, part: 2, start: 240, duration: 6)
        #expect(lines.map(\.text) == [first.text, second.text])
        #expect(lines.map(\.offset) == [240.25, 242.5])
        #expect(lines[0].speaker == "Voice 1 · Part 2")
        #expect(lines[1].speaker == nil)
        #expect(try AstraOutput.transcript(#"{"part":1,"complete":true,"silent":true,"lines":[]}"#,
                                            part: 1, start: 0, duration: 1).isEmpty)
    }

    @Test func rejectGapsBeforeRetiringAudio() {
        let mistakes = [
            ("0.25", "-1"), ("2.5", "6"), ("2.5", "0.20"), ("true", "false"),
            ("false", "true"), ("\"part\":2", "\"part\":1"), (second.text, "  "),
            ("\"voice\":1", "\"voice\":0"), ("\"complete\":true,", "")
        ]
        for (original, replacement) in mistakes {
            let invalid = sample.replacingOccurrences(of: original, with: replacement)
            #expect(throws: AstraOutput.Failure.self) {
                try AstraOutput.transcript(invalid, part: 2, start: 240, duration: 6)
            }
        }
        for bad in ["", "{}", String(sample.dropLast()), "I can’t process that.", sample + sample] {
            #expect(throws: AstraOutput.Failure.self) {
                try AstraOutput.transcript(bad, part: 2, start: 240, duration: 6)
            }
        }
    }

    @Test func englishNotesUseOriginalEvidence() throws {
        let reply = """
        {"items":[
         {"kind":"summary","line":1,"quote":"todavía no está aprobado","text":"The order has not been approved."},
         {"kind":"task","line":2,"quote":"Maja će poslati ponudu u petak","text":"Maja will send the offer on Friday.","owner":"Maja","due":"Friday"},
         {"kind":"task","line":2,"quote":"Maja će poslati ponudu","text":"Maja will send the offer on Friday."},
         {"kind":"decision","line":1,"quote":"todavía no está aprobado","text":"The order was approved."},
         {"kind":"decision","line":3,"quote":"The estimate is","text":"The estimate is $15,000."},
         {"kind":"question","line":37,"quote":"Can we approve it?","text":"Can we approve it?"}]}
        """
        let notes = try AstraOutput.notes(reply, transcript: [first, second, third])
        #expect(notes.summary == "The order has not been approved.")
        #expect(notes.tasks.count == 1)
        #expect(notes.tasks.first?.owner == "Maja")
        #expect(notes.tasks.first?.due == "Friday")
        #expect(notes.tasks.first?.offset == second.offset)
        #expect(notes.decisions.isEmpty)
        #expect(notes.questions.isEmpty)
    }

    @Test func unsubstantiatedOwnersAndDatesAreRemoved() throws {
        let reply = """
        {"items":[{"kind":"task","line":1,"quote":"Maja će poslati ponudu",
        "text":"Send the offer on Friday.","owner":"Alexander","due":"Thursday"}]}
        """
        let notes = try AstraOutput.notes(reply, transcript: [second])
        #expect(notes.tasks.count == 1)
        #expect(notes.tasks[0].owner == nil)
        #expect(notes.tasks[0].due == nil)
    }

    @Test func answerNeedsAnExactQuote() throws {
        let reply = """
        {"items":[
        {"kind":"answer","line":1,"quote":"The estimate is","text":"The estimate is $1,500."},
        {"kind":"answer","line":1,"quote":"An incorrect attribution","text":"The estimate is $1,500."}]}
        """
        let answers = try AstraOutput.answers(reply, transcript: [third])
        #expect(answers.count == 1)
        #expect(answers.first?.offset == third.offset)
        #expect(try AstraOutput.answers(#"{"items":[]}"#, transcript: [first]).isEmpty)
        #expect(throws: AstraOutput.Failure.self) {
            try AstraOutput.notes(reply, transcript: [third])
        }
    }

    @Test(arguments: ["a", "¿", "č", "🎙"])
    func questionsAtTheByteLimitArePreservedAndLongerOnesAreExplained(_ character: String) throws {
        let exact = String(repeating: character, count: 8_192 / character.utf8.count)
        #expect(AstraOutput.questionIssue(exact) == nil)
        #expect(AstraOutput.questionIssue(exact + "?") == .questionTooLong)
        let prompt = try AstraOutput.textPrompt([first], question: exact)
        let sent = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any]
        #expect(sent?["question"] as? String == exact)
        do {
            _ = try AstraOutput.textPrompt([first], question: exact + "?")
            Issue.record("An oversized question must not produce a request")
        } catch let error as AstraOutput.Failure {
            #expect(error == .questionTooLong)
            #expect(error.localizedDescription == "Shorten your question before sending.")
        }
    }

    @Test func onlySelectedDataGoesIntoPrompts() throws {
        let quote = Quote(offset: 122, text: "Keep this line. \n {\"line\":12}", speaker: "Jo",
                          originalText: "This old version should never leave the device.")
        let prompt = try AstraOutput.textPrompt([quote], question: "What did Jo say?")
        #expect(prompt.contains("Keep this line."))
        #expect(prompt.contains("What did Jo say?"))
        #expect(!prompt.contains("old version"))
        #expect(!prompt.contains(quote.id.uuidString))
        #expect(try JSONSerialization.jsonObject(with: Data(prompt.utf8)) is [String: Any])
        #expect(throws: AstraOutput.Failure.self) { try AstraOutput.textPrompt([], question: nil) }
    }
}
