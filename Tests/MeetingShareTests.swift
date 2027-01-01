import Foundation
import Testing
@testable import WaxJotCore

@Suite("Meeting sharing and cited topics")
struct MeetingShareTests {
    private let first = Quote(offset: 9.75, text: "El pedido no está aprobado.", speaker: "Álex",
                              originalText: "Uncorrected private words")
    private let last = Quote(offset: 3661.875, text: "Ponudu ću poslati u petak.", speaker: "Dina")

    private func fixture() -> Meeting {
        let track = RecordingTrack(id: UUID(), mic: .watch, started: .now, duration: 3700, fileName: "private.aac")
        let notes = MeetingNotes(
            summary: "The order is pending.",
            decisions: [NoteItem(text: "Wait for approval.", offset: first.offset)],
            tasks: [NoteItem(text: "Send the quote", offset: last.offset, owner: "Maja", due: "Friday"),
                    NoteItem(text: "Review prices", done: true)],
            questions: ["Who can approve it?", "What happens next?"],
            summarySources: [first.offset], questionSources: [first.offset, nil],
            topics: [NoteItem(text: "Order status", offset: first.offset),
                     NoteItem(text: "Supplier quote", offset: last.offset)]
        )
        return Meeting(title: "Supplier review", tracks: [track], transcript: [first, last], notes: notes,
                       status: "Internal status", sourceTrackID: track.id, sourceReason: "Private routing",
                       shortcutDraft: "Unaccepted draft", myNotes: "Personal reminder",
                       transcriptProvider: "Private provider", notesProvider: "Private account")
    }

    @Test func shareFormatsExposeOnlyTheirChosenContent() {
        let meeting = fixture()
        #expect(MeetingShare.choices(for: meeting) == [.notes, .transcript, .both])
        for format in MeetingShare.allCases {
            let output = format.text(for: meeting)
            #expect(output.hasPrefix("Supplier review\n"))
            for omitted in ["Uncorrected private words", "Personal reminder", "Unaccepted draft", "private.aac",
                            "Private provider", "Private account", "Internal status", "Private routing",
                            meeting.id.uuidString, meeting.tracks[0].id.uuidString, first.id.uuidString] {
                #expect(!output.contains(omitted))
            }
            for text in ["The order is pending.", "Order status", "Supplier quote", "Wait for approval.",
                         "[ ] Send the quote · Maja · Friday", "[x] Review prices", "Who can approve it?"] {
                #expect(output.contains(text) == (format != .transcript))
            }
            for text in ["[00:09]  Álex  El pedido no está aprobado.", "[1:01:01]  Dina  Ponudu ću poslati u petak."] {
                #expect(output.contains(text) == (format != .notes))
            }
        }
        let notes = MeetingShare.notes.text(for: meeting)
        #expect(!notes.contains("[00:09]") && !notes.contains("[1:01:01]"))
        #expect(!notes.contains(first.text) && !notes.contains(last.text))
        let both = MeetingShare.both.text(for: meeting)
        #expect(both.contains("Supplier quote [1:01:01]"))
        #expect(both.contains("Who can approve it? [00:09]"))
        #expect(!both.contains("What happens next? ["))
    }

    @Test func combinedShareOmitsAbsentAndAmbiguousCitations() {
        var meeting = fixture()
        meeting.notes.tasks[0].offset = 23
        meeting.notes.summarySources = [23, first.offset, last.offset]
        meeting.transcript.append(Quote(offset: first.offset, text: "Overlapping words"))
        let output = MeetingShare.both.text(for: meeting)
        let notes = output.components(separatedBy: "\nTranscript\n")[0]
        #expect(!notes.contains("[00:23]"))
        #expect(!notes.contains("[00:09]"))
        #expect(notes.contains("[1:01:01]"))
        #expect(output.contains("[00:09]  Overlapping words"))
    }

    @Test func privateFieldsAloneNeverEnableSharing() {
        var meeting = Meeting(title: "Only private notes", shortcutDraft: "Draft", myNotes: "Personal")
        #expect(MeetingShare.choices(for: meeting).isEmpty)
        for format in MeetingShare.allCases { #expect(format.text(for: meeting).isEmpty) }
        meeting.transcript = [first]
        #expect(MeetingShare.choices(for: meeting) == [.transcript])
        #expect(MeetingShare.both.text(for: meeting).isEmpty)
        meeting.transcript = []
        meeting.notes.summary = "A written summary."
        #expect(MeetingShare.choices(for: meeting) == [.notes])
        #expect(MeetingShare.transcript.text(for: meeting).isEmpty)
        meeting.sample = true
        #expect(MeetingShare.notes.text(for: meeting).contains("WaxJot sample meeting"))
    }

    @Test func invalidTimesAndMismatchedQuestionSourcesNeverCreateTimestamps() {
        var meeting = fixture()
        meeting.notes.questionSources = [last.offset]
        for invalid in [Double.nan, .infinity, -1, Double(Int32.max)] {
            meeting.notes.decisions[0].offset = invalid
            let text = MeetingShare.both.text(for: meeting)
            #expect(text.contains("Wait for approval."))
            #expect(!text.contains("Wait for approval. ["))
            #expect(!text.contains("Who can approve it? ["))
        }
    }

    @Test func topicsUseDistinctVerifiedSourcesAndChronologicalFractionalOffsets() throws {
        let long = String(repeating: "a", count: 81)
        let response = """
        {"items":[
          {"kind":"topic","line":2,"quote":"Ponudu ću poslati","text":"Supplier quote"},
          {"kind":"summary","line":1,"quote":"pedido no está aprobado","text":"The order is not approved."},
          {"kind":"topic","line":1,"quote":"El pedido no","text":"Order status"},
          {"kind":"topic","line":1,"quote":"El pedido no","text":"ORDER STATUS"},
          {"kind":"topic","line":1,"quote":"Uncorrected private words","text":"Stale evidence"},
          {"kind":"topic","line":1,"quote":"El pedido no","text":"\(long)"},
          {"kind":"topic","line":2,"quote":"Ponudu ću poslati","text":"Thursday delivery"},
          {"kind":"topic","line":3,"quote":"El pedido no","text":"Missing line"}
        ]}
        """
        let notes = try AstraOutput.notes(response, transcript: [first, last])
        let topics = try #require(notes.topics)
        #expect(topics.map(\.text) == ["Order status", "Supplier quote"])
        #expect(topics.compactMap(\.offset) == [first.offset, last.offset])
        var overlapping = last
        overlapping.offset = first.offset
        let ambiguous = try AstraOutput.notes(response, transcript: [first, overlapping])
        #expect(ambiguous.topics == nil)
        #expect(ambiguous.summary == notes.summary)
        let onlyTopic = #"{"items":[{"kind":"topic","line":1,"quote":"El pedido no","text":"Order status"}]}"#
        #expect(throws: AstraOutput.Failure.self) { try AstraOutput.notes(onlyTopic, transcript: [first]) }
    }

    @Test func retainTheFirstSixVerifiedTopicsByMeetingTime() throws {
        let transcript = (1...7).map { Quote(offset: Double($0), text: "Discuss project \($0) today.") }
        let topics = (1...7).reversed().map { number in
            #"{"kind":"topic","line":\#(number),"quote":"Discuss project \#(number)","text":"Project \#(number)"}"#
        }
        let summary = #"{"kind":"summary","line":1,"quote":"Discuss project 1","text":"Discuss project 1."}"#
        let items = (topics + [summary]).joined(separator: ",")
        let notes = try AstraOutput.notes(#"{"items":[\#(items)]}"#, transcript: transcript)
        #expect(notes.topics?.compactMap(\.offset) == [1, 2, 3, 4, 5, 6])
    }

    @Test func backupPreservesTopicsAndEditingDetachesOnlyTheAffectedTopic() throws {
        let meeting = fixture()
        let document = try TextBackup.read(TextBackup.encode([meeting]))
        var index = LibraryIndex()
        #expect(document.merge(into: &index) == 1)
        var restored = try #require(index.meetings.first)
        #expect(restored.notes.topics == meeting.notes.topics)
        #expect(restored.myNotes == meeting.myNotes)
        #expect(!MeetingShare.both.text(for: restored).contains("Personal reminder"))
        restored.notes.clearCitation(at: first.offset)
        #expect(restored.notes.topics?.map(\.text) == ["Supplier quote"])
        #expect(restored.notes.topics?.first?.offset == last.offset)
        restored.notes.clearCitation(at: last.offset)
        #expect(restored.notes.topics == nil)
    }

    @Test func rejectMissingStaleOrAmbiguousTopicLinksOnExportAndImport() throws {
        var meeting = Meeting(title: "Topics", transcript: [first, last])
        for offset: TimeInterval? in [nil, -1, 9, 3661.8] {
            meeting.notes.topics = [NoteItem(text: "Order status", offset: offset)]
            #expect(throws: TextBackup.Failure.self) { try TextBackup.encode([meeting]) }
        }
        meeting.notes.topics = [NoteItem(text: "Order status", offset: first.offset)]
        let data = try TextBackup.encode([meeting])
        meeting.transcript.append(Quote(offset: first.offset, text: "A different speaker."))
        #expect(throws: TextBackup.Failure.self) { try TextBackup.encode([meeting]) }

        // Change only the topic's anchor in an otherwise valid external document.
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var entries = try #require(json["entries"] as? [[String: Any]])
        var notes = try #require(entries[0]["notes"] as? [String: Any])
        var topics = try #require(notes["topics"] as? [[String: Any]])
        topics[0]["offset"] = 999
        notes["topics"] = topics
        entries[0]["notes"] = notes
        json["entries"] = entries
        let altered = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: TextBackup.Failure.self) { try TextBackup.read(altered) }
    }
}
