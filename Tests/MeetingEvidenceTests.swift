import Foundation
import Testing
@testable import WaxJotCore

@Suite("Meeting citations")
struct MeetingEvidenceTests {
    private let request = Quote(offset: 18.25, text: "I will send the $1,500 quote Thursday.", speaker: "Maja")
    private let change = Quote(offset: 4572.85, text: "Ispravka. Ponudu ću poslati u petak, ne u četvrtak.", speaker: "Maja")

    @Test func exactSource() {
        let page = [request, change]
        let phrase = "ponudu ću poslati"
        #expect(MeetingEvidence.source(line: 2, evidence: phrase, in: page)?.id == change.id)
        for invalid in [-1, 0, 1, 3, Int.max] {
            #expect(MeetingEvidence.source(line: invalid, evidence: phrase, in: page) == nil)
        }
        for weak in ["", "u", "ću poslati", "u ... !!!", "ponudu poslati petak", "on Friday"] {
            #expect(MeetingEvidence.source(line: 2, evidence: weak, in: page) == nil)
        }
    }

    @Test func anchorsMoneyToOneLine() {
        #expect(MeetingEvidence.supports("The quote is $1,500.", source: request.text))
        for claim in ["The quote is $500.", "The quote is €1,500.", "The quote is $1,500.00.",
                      "The $1,500 quote arrives at 3.", "The quote.\nOther claim."] {
            #expect(!MeetingEvidence.supports(claim, source: request.text))
        }
        #expect(!MeetingEvidence.supports("Send the $1,500 quote Friday.", source: change.text))
    }

    @Test func preserveApprovalAndWeekdayPolarity() {
        for hold in ["The order has not been approved.", "El pedido todavía no está aprobado.",
                     "Narudžba nije odobrena."] {
            #expect(MeetingEvidence.supports("The order is not approved.", source: hold))
            #expect(!MeetingEvidence.supports("The order was approved.", source: hold))
        }
        #expect(!MeetingEvidence.supports("The order was approved.", source: "We proposed the order."))
        #expect(!MeetingEvidence.supports("The order was approved.", source: "Report that the order was approved."))
        #expect(!MeetingEvidence.supports("The order was approved.", source: "If the order is approved, call back."))
        for source in [change.text, "Corrección. El viernes, no el jueves.", "Friday instead of Thursday."] {
            #expect(MeetingEvidence.isCorrection(source))
            #expect(MeetingEvidence.supports("Friday, not Thursday.", source: source))
            #expect(!MeetingEvidence.supports("Thursday, not Friday.", source: source))
            #expect(!MeetingEvidence.supports("Tuesday.", source: source))
        }
    }

    @Test func unrelatedDeadlinesSurvive() {
        let corrected = "Send the quote Friday, not Thursday."
        let otherTopic = Quote(offset: 2, text: "The report is due Thursday.", speaker: "Maja")
        #expect(MeetingEvidence.replaces(request, claim: "Send the quote Thursday.", with: change, correction: corrected))
        #expect(!MeetingEvidence.replaces(otherTopic, claim: "Send the report Thursday.", with: change, correction: corrected))
        #expect(!MeetingEvidence.replaces(request, claim: "Send the quote Monday.", with: change, correction: corrected))
        var other = request
        other.speaker = "Luis"
        #expect(!MeetingEvidence.replaces(other, claim: "Send the quote Thursday.", with: change, correction: corrected))
    }

    @Test func sameSecondAndAmbiguousOffsets() {
        let earlier = Quote(offset: 4572.15, text: "Another question.")
        let duplicate = Quote(offset: change.offset, text: "A different sentence.")
        #expect(MeetingEvidence.uniqueOffsets(in: [earlier, change]) == Set([4572.15, 4572.85]))
        #expect(MeetingEvidence.uniqueOffsets(in: [earlier, change, duplicate]) == Set([4572.15]))
    }
}
