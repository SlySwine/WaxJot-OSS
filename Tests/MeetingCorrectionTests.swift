import Foundation
import Testing
@testable import WaxJotCore

@Suite("Translated and corrected meeting deadlines")
struct MeetingCorrectionTests {
    private let original = Quote(offset: 18, text: "I’ll send the $1,500 quote Thursday.", speaker: "Maja")
    private let corrected = Quote(offset: 2642, text: "Ispravka. Ponudu ću poslati u petak, ne u četvrtak.", speaker: "Maja")

    @Test func englishWeekdayCanLiveOnlyInTheDueField() {
        let weekdays = [
            ("Monday", "lunes", "ponedjeljka"), ("Tuesday", "martes", "utorka"),
            ("Wednesday", "miércoles", "srijede"), ("Thursday", "jueves", "četvrtka"),
            ("Friday", "viernes", "petka"), ("Saturday", "sábado", "subote"),
            ("Sunday", "domingo", "nedjelje")
        ]
        for (day, spanish, bosnian) in weekdays {
            for source in ["Enviaré la cotización el \(spanish).", "Ponudu ću poslati do \(bosnian)."] {
                for (candidate, _, _) in weekdays {
                    let allowed = MeetingEvidence.supportsDeadline(candidate, source: source, claim: "Send the quote.")
                    #expect(allowed == (candidate == day))
                }
                // Names and verbatim evidence must still match the original language.
                #expect(!MeetingEvidence.cites(day, in: source))
            }
        }
    }

    @Test func onlyExplicitlySupportedDeadlinesSurvive() {
        let task = "Send the quote."
        #expect(MeetingEvidence.supportsDeadline("Friday", source: corrected.text, claim: task))
        for due in ["Thursday", "not Thursday", "Friday morning", "next Friday", "Friday at 9", "Friday\n"] {
            #expect(!MeetingEvidence.supportsDeadline(due, source: corrected.text, claim: task))
        }
        for source in ["¿El viernes?", "El jueves o el viernes.", "U petak ili u subotu.", "Thursday or Friday.", "No date was set."] {
            #expect(!MeetingEvidence.supportsDeadline("Friday", source: source, claim: task))
        }
        #expect(!MeetingEvidence.supportsDeadline("Friday", source: corrected.text, claim: "Send the quote Thursday."))
        #expect(!MeetingEvidence.supportsDeadline("tomorrow", source: "Send the quote.", claim: "Send the quote tomorrow."))
        #expect(MeetingEvidence.supportsDeadline("March 12", source: "Send by March 12.", claim: task))
    }

    @Test func correctionsDistinguishWithdrawnDatesFromIntervals() {
        let changes = [
            "Friday rather than Thursday.", "Moved from Thursday to Friday.",
            "El viernes en lugar del jueves.", "El viernes en vez del jueves.",
            "El viernes, no para el jueves.", "Se cambió del jueves al viernes.",
            "U petak umjesto četvrtka.", "Rok je pomjeren sa četvrtka na petak.",
            "Do petka, ne do četvrtka."
        ]
        for source in changes {
            #expect(MeetingEvidence.isCorrection(source), "\(source)")
            #expect(MeetingEvidence.supports("Friday, not Thursday.", source: source), "\(source)")
            #expect(!MeetingEvidence.supports("The deadline is Thursday.", source: source), "\(source)")
        }
        for span in ["Open from Thursday to Friday.", "Del jueves al viernes.", "Od četvrtka do petka."] {
            #expect(!MeetingEvidence.isCorrection(span))
            #expect(MeetingEvidence.supports("Thursday to Friday.", source: span))
        }
    }

    @Test func correctionIndexUsesOriginalWordsAcrossLanguagesWithoutLosingThePrice() {
        let spanish = Quote(offset: 24, text: "Enviaré la cotización el jueves.", speaker: "Maja")
        let index = MeetingEvidence.Corrections([corrected, original, spanish])
        for line in [original, spanish] {
            #expect(index.supersedes("The quote is due Thursday.", source: line))
            #expect(index.supersedes("Thursday", source: line))
        }
        #expect(!index.supersedes("The quote is $1,500.", source: original))
        #expect(!index.supersedes("Friday", source: corrected))
        #expect(!index.supersedes("Thursday", source: corrected))
        let local = MeetingEvidence.replaces(original, claim: "Send it Thursday.", with: corrected,
                                             correction: "The quote is due Friday instead of Thursday.")
        #expect(local)
    }

    @Test func unrelatedSpeakersProjectsAndAmbiguousChangesDoNotWithdrawDeadlines() {
        let old = Quote(offset: 2, text: "The Project Atlas report is due Thursday.", speaker: "Maja")
        let same = "Correction. The Project Atlas report is due Friday, not Thursday."
        let change = Quote(offset: 7, text: same, speaker: "Maja")
        let index = MeetingEvidence.Corrections([change])
        #expect(index.supersedes("Thursday", source: old))
        for line in [
            Quote(offset: 2, text: old.text, speaker: "Luis"),
            Quote(offset: 2, text: old.text),
            Quote(offset: 2, text: "The Project Vega report is due Thursday.", speaker: "Maja"),
            Quote(offset: 2, text: "The Project Atlas quote is due Thursday.", speaker: "Maja"),
            Quote(offset: 7, text: old.text, speaker: "Maja"),
            Quote(offset: 8, text: old.text, speaker: "Maja")
        ] {
            #expect(!index.supersedes("Thursday", source: line))
        }
        for text in ["Friday, not Thursday.", "Is the quote due Friday, not Thursday?",
                     "The quote is due Friday or Saturday, not Thursday.", "The quote is due Friday."] {
            let candidate = Quote(offset: 2800, text: text, speaker: "Maja")
            #expect(!MeetingEvidence.Corrections([candidate]).supersedes("Thursday", source: original))
        }
        for (first, second) in [("A", "S"), ("1", "2"), ("Delta", "Echo")] {
            let early = Quote(offset: 1, text: "Project \(first) quote Thursday.", speaker: "Maja")
            let later = Quote(offset: 2, text: "Project \(second) quote Friday, not Thursday.", speaker: "Maja")
            #expect(!MeetingEvidence.Corrections([later]).supersedes("Thursday", source: early))
        }
    }

    @Test func staleTaskAndAnswerCannotHideTheSupportedCorrection() throws {
        let transcript = [original, corrected]
        let notes = try AstraOutput.notes("""
        {"items":[
          {"kind":"summary","line":1,"quote":"the $1,500 quote","text":"The quote is $1,500."},
          {"kind":"task","line":1,"quote":"the $1,500 quote","text":"Send the quote.","due":"Thursday"},
          {"kind":"task","line":2,"quote":"Ponudu ću poslati","text":"Send the quote.","due":"Friday"}
        ]}
        """, transcript: transcript)
        #expect(notes.summary == "The quote is $1,500.")
        #expect(notes.tasks.count == 1)
        #expect(notes.tasks.first?.offset == corrected.offset)
        #expect(notes.tasks.first?.due == "Friday")
        let answers = try AstraOutput.answers("""
        {"items":[
          {"kind":"answer","line":1,"quote":"the $1,500 quote","text":"The quote is due Thursday."},
          {"kind":"answer","line":2,"quote":"Ponudu ću poslati","text":"The quote is due Friday."}
        ]}
        """, transcript: transcript)
        #expect(answers.map(\.text) == ["The quote is due Friday."])
        #expect(answers.first?.offset == corrected.offset)
    }

    @Test func translatedQuestionsAndConditionalApprovalsCannotAuthorizeAPurchase() {
        for source in ["¿Está aprobado el pedido? Hay que comprobarlo.", "Si está aprobado, llámame.",
                       "Je li odobreno?", "Ako bude odobreno, nazovi me."] {
            #expect(!MeetingEvidence.supports("The purchase was approved.", source: source))
        }
        #expect(MeetingEvidence.supports("The purchase was approved.", source: "El pedido está aprobado."))
        #expect(MeetingEvidence.supports("The purchase was not approved.", source: "Narudžba nije odobrena."))
    }
}
