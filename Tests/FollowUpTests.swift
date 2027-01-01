import Foundation
import Testing
@testable import WaxJotCore

@Suite("Local meeting follow-up drafts")
struct FollowUpTests {
    @Test func acceptedNotesBecomeAnEditablePlainTextEmail() throws {
        let notes = MeetingNotes(
            summary: "Maja will send the $1,500 quote on Friday instead of Thursday.",
            decisions: [NoteItem(text: "Hold the order until approval.", offset: 400)],
            tasks: [NoteItem(text: "Send the quote", offset: 2642, owner: "Maja", due: "Friday")],
            questions: ["Who can approve the order?"],
            summarySources: [18, 2642], questionSources: [678]
        )
        let draft = try #require(FollowUp(notes: notes))
        #expect(draft.canShare)
        #expect(draft.mailSubject == "Meeting follow-up")
        #expect(draft.plainText == """
        Subject: Meeting follow-up

        Hello,

        Maja will send the $1,500 quote on Friday instead of Thursday.

        Decisions
        • Hold the order until approval.

        Open action items
        • Send the quote (Maja, due Friday)

        Open questions
        • Who can approve the order?

        Please let me know if I missed anything.

        Thanks!
        """)
    }

    @Test func emptyAndCompletedOnlyMeetingsHaveNothingToShare() {
        #expect(FollowUp(notes: MeetingNotes()) == nil)
        let notes = MeetingNotes(
            summary: "\t\n ",
            decisions: [NoteItem(text: "  ")],
            tasks: [NoteItem(text: "Paid", owner: "Luis", due: "Thursday", done: true),
                    NoteItem(text: "\n", owner: "Maja", due: "Friday")],
            questions: ["\r\n "],
            summarySources: [10], questionSources: [20]
        )
        #expect(FollowUp(notes: notes) == nil)
    }

    @Test func omitEmptySectionsAndKeepOwnerAndDueIndependent() throws {
        let notes = MeetingNotes(tasks: [
            NoteItem(text: "  Check quantities  ", owner: " Núria ", due: " "),
            NoteItem(text: "Remove me", owner: "Hidden owner", due: "Thursday", done: true),
            NoteItem(text: "Confirm delivery", due: "Monday, 9 a.m."),
            NoteItem(text: "Check\n  receipts", owner: " "),
            NoteItem(text: "  ", due: "Never")
        ])
        let draft = try #require(FollowUp(notes: notes))
        #expect(draft.body.contains("""
        Open action items
        • Check quantities (Núria)
        • Confirm delivery (due Monday, 9 a.m.)
        • Check receipts
        """))
        for hidden in ["Remove me", "Hidden owner", "Thursday", "Never", "Decisions", "Open questions"] {
            #expect(!draft.body.contains(hidden))
        }
    }

    @Test func extraMeetingFieldsAndLaterChangesDoNotAlterTheDraft() throws {
        var meeting = Meeting(
            title: "Confidential project",
            transcript: [Quote(offset: 65, text: "Sensitive words", speaker: "Ana", originalText: "Before correction")],
            notes: MeetingNotes(summary: "The shipment is on hold.", summarySources: [65]),
            shortcutDraft: "Unaudited suggestion",
            myNotes: "Private reminder"
        )
        var draft = try #require(FollowUp(notes: meeting.notes))
        meeting.notes.summary = "A later summary."
        #expect(draft.body.contains("The shipment is on hold."))
        for hidden in [meeting.title, "Sensitive words", "Ana", "Before correction", "Unaudited suggestion",
                       "Private reminder", "65", meeting.id.uuidString, "A later summary."] {
            #expect(!draft.plainText.contains(hidden))
        }
        draft.subject = "Revised subject"
        draft.body = "Just this text."
        #expect(draft.plainText == "Subject: Revised subject\n\nJust this text.")
        #expect(meeting.notes.summary == "A later summary.")
    }

    @Test func pastedSubjectStaysOnOneLineAndBlankBodyDisablesSharing() throws {
        var draft = try #require(FollowUp(notes: MeetingNotes(questions: ["Can we proceed?"])))
        draft.subject = "  Shipping\r\nupdate\u{2028}for Friday  "
        #expect(draft.mailSubject == "Shipping update for Friday")
        draft.subject = " \n "
        #expect(draft.mailSubject == nil)
        #expect(draft.plainText == draft.body)
        draft.body = "\t\n  "
        #expect(!draft.canShare)
    }
}
