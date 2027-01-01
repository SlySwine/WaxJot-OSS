import Foundation
import Testing
@testable import WaxJotCore

@Suite("Text-only Files backups")
struct TextBackupTests {
    private func recorded() -> Meeting {
        let t = RecordingTrack(id: UUID(), mic: .watch, started: .now, duration: 30,
                               fileName: "DO_NOT_EXPORT.aac", originalID: UUID())
        var m = Meeting(title: "Team", tracks: [t], transcript: [
            Quote(offset: 2.5, text: "Petak", speaker: "Maja", originalText: "Petek")
        ], language: "bs-BA")
        m.notes.tasks = [NoteItem(text: "Send", offset: 2.5, owner: "Maja", due: "Friday", done: true)]
        m.myNotes = "Private notes"
        m.shortcutDraft = "Optional draft"
        m.status = "Transcribing…"
        m.pendingWork = .transcribe(t.id)
        m.sourceTrackID = t.id
        m.keepAudio = true
        return m
    }

    @Test func audioMetadataJobsAndSchedulesCanNeverBeRestored() throws {
        let source = recorded()
        let pending = Meeting(title: "Unfinished", tracks: source.tracks)
        let example = Meeting(title: "Fake", transcript: source.transcript, sample: true)
        let data = try TextBackup.encode([source, pending, example])
        let text = String(decoding: data, as: UTF8.self)
        for privateKey in ["DO_NOT_EXPORT", ".aac", "tracks", "sourceTrackID", "Transcribing", "pendingWork",
                           "keepAudio", "Unfinished", "Fake", source.tracks[0].id.uuidString] {
            #expect(!text.contains(privateKey))
        }
        var library = LibraryIndex()
        let entries = try TextBackup.read(data)
        let count = entries.merge(into: &library)
        #expect(count == 1)
        let restored = try #require(library.meetings.first)
        #expect(restored.id != source.id)
        #expect(restored.duration == 30)
        #expect(restored.tracks.isEmpty && restored.audioRetired && restored.workToResume == nil)
        #expect(restored.sourceTrackID == nil)
        #expect(restored.keepAudio == nil && restored.audioExpiry == nil)
        #expect(restored.notes == source.notes)
        #expect(restored.transcript == source.transcript)
        #expect(restored.myNotes == "Private notes")
        #expect(restored.shortcutDraft == "Optional draft")
        #expect(library.pending.isEmpty && library.presets.isEmpty)
    }

    @Test func restoreNeverReplacesNewerTextAndCanRecoverDeletedItems() throws {
        var meeting = recorded()
        let archive = try TextBackup.read(TextBackup.encode([meeting]))
        meeting.myNotes = "newer text"
        var index = LibraryIndex(meetings: [meeting])
        let first = archive.merge(into: &index)
        #expect(first == 0)
        #expect(index.meetings[0].myNotes == "newer text")
        index.deleteMeeting(meeting.id)
        let second = archive.merge(into: &index)
        #expect(second == 1)
        let again = archive.merge(into: &index)
        #expect(again == 0)
        #expect(index.meetings.count == 1)
        #expect(index.deleted.contains(meeting.id))
        #expect(!index.deleted.contains(index.meetings[0].id))
        let copy = try TextBackup.read(TextBackup.encode(index.meetings))
        #expect(copy.newCount(in: LibraryIndex(meetings: [meeting])) == 0)
    }

    @Test func lateWatchRecordingAndRestoredTextCanBothBeBackedUp() throws {
        let source = recorded()
        let backup = try TextBackup.read(TextBackup.encode([source]))
        var index = LibraryIndex()
        backup.merge(into: &index)
        let incoming = Meeting(id: source.id, title: "Watch", started: source.started, myNotes: "From the Watch")
        index.insert(source.tracks[0], in: incoming)

        for rows in [index.meetings, Array(index.meetings.reversed())] {
            let next = try TextBackup.read(TextBackup.encode(rows))
            #expect(next.newCount(in: index) == 0)
            var restored = LibraryIndex()
            #expect(next.merge(into: &restored) == 2)
            #expect(Set(restored.meetings.compactMap(\.myNotes)) == ["Private notes", "From the Watch"])
            #expect(restored.meetings.allSatisfy { $0.audioRetired && $0.tracks.isEmpty && $0.workToResume == nil })
            #expect(next.newCount(in: restored) == 0)
        }
    }

    @Test func audioOnlyHandoffDoesNotPreventRestoringTextOrAdoptItsContents() throws {
        let source = recorded()
        let backup = try TextBackup.read(TextBackup.encode([source]))
        var index = LibraryIndex()
        let incoming = Meeting(id: source.id, title: "Watch", started: source.started,
                               pendingWork: .transcribe(nil), remoteJob: RemoteJob(setup: UUID()))
        index.insert(source.tracks[0], in: incoming)
        let before = try #require(index.meetings.first)
        #expect(backup.newCount(in: index) == 1)
        #expect(backup.merge(into: &index) == 1)
        var existing = try #require(index.meetings.first { $0.id == source.id })
        #expect(existing.textExportID != nil)
        existing.textExportID = nil
        #expect(existing == before)
        let restored = try #require(index.meetings.first { $0.id != source.id })
        #expect(restored.transcript == source.transcript)
        #expect(restored.tracks.isEmpty && restored.audioRetired)
        #expect(restored.workToResume == nil && restored.remoteJob == nil)
        #expect(backup.newCount(in: index) == 0)
        let exported = try TextBackup.read(TextBackup.encode(index.meetings))
        #expect(exported.newCount(in: LibraryIndex(meetings: [source])) == 0)
    }

    @Test func restoreJustTheMissingCopyAfterEitherOneIsDeleted() throws {
        let source = recorded()
        let original = try TextBackup.read(TextBackup.encode([source]))
        for restoreFirst in [true, false] {
            var index = LibraryIndex()
            if restoreFirst { original.merge(into: &index) }
            let incoming = Meeting(id: source.id, title: "Incoming track", started: source.started)
            index.insert(source.tracks[0], in: incoming)
            if !restoreFirst { original.merge(into: &index) }
            let position = try #require(index.meetings.firstIndex { $0.id == incoming.id })
            index.meetings[position].myNotes = "On the new recording"
            let snapshot = try TextBackup.read(TextBackup.encode(index.meetings))
            for deleted in index.meetings {
                var current = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
                current.deleteMeeting(deleted.id)
                let survivor = try #require(current.meetings.first)
                #expect(snapshot.newCount(in: current) == 1)
                #expect(snapshot.merge(into: &current) == 1)
                #expect(current.meetings.contains(survivor))
                #expect(Set(current.meetings.compactMap(\.myNotes)) == ["On the new recording", "Private notes"])
                #expect(original.newCount(in: current) == 0)
                #expect(snapshot.newCount(in: current) == 0)
                let again = try TextBackup.read(TextBackup.encode(current.meetings))
                #expect(again.count == 2)
                #expect(again.newCount(in: index) == 0)
            }
        }
    }

    @Test func build21RestoreAndLaterWatchRecordingStayIndependentAfterUpgrade() throws {
        let source = recorded()
        let firstExport = try TextBackup.read(TextBackup.encode([source]))
        var legacy = LibraryIndex()
        firstExport.merge(into: &legacy)
        let restoredID = try #require(legacy.meetings.first?.id)
        var incoming = source
        incoming.myNotes = "New attendee list"
        // Build 21 could hold these two rows with the same export key.
        legacy.meetings.append(incoming)
        var index = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(legacy))
        index.separateRestoredText()
        let migrated = index
        let secondExport = try TextBackup.read(TextBackup.encode(index.meetings))
        index = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        index.separateRestoredText()
        #expect(index == migrated)
        #expect(secondExport.newCount(in: index) == 0)
        index.deleteMeeting(restoredID)
        #expect(firstExport.merge(into: &index) == 1)
        #expect(secondExport.merge(into: &index) == 0)
        #expect(index.meetings.first(where: { $0.id == source.id })?.tracks == source.tracks)
        index.deleteMeeting(source.id)
        #expect(firstExport.merge(into: &index) == 0)
        #expect(secondExport.merge(into: &index) == 1)
        #expect(Set(index.meetings.compactMap(\.myNotes)) == ["Private notes", "New attendee list"])
        #expect(index.meetings.allSatisfy { $0.tracks.isEmpty && $0.workToResume == nil })
    }

    @Test func malformedOrUnsafeTextIsRejectedWithoutOpeningAnything() throws {
        let meeting = recorded()
        let data = try TextBackup.encode([meeting])
        #expect(throws: (any Error).self) { try TextBackup.read(Data(data.dropLast(1))) }
        #expect(throws: (any Error).self) { try TextBackup.read(Data("{}".utf8)) }
        #expect(throws: (any Error).self) { try TextBackup.encode([meeting, meeting]) }
        var invalid = meeting
        invalid.transcript[0].offset = 1e32
        #expect(throws: (any Error).self) { try TextBackup.encode([invalid]) }
        invalid = meeting
        invalid.transcript.append(invalid.transcript[0])
        #expect(throws: (any Error).self) { try TextBackup.encode([invalid]) }
        #expect(throws: (any Error).self) { try TextBackup.encode([Meeting(title: "No words")]) }
    }

    @Test func datedExportsRespectBothLocalMidnightsAndContainOnlyTheSelectedText() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "America/Denver"))
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            let noon = try #require(cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
            let start = cal.startOfDay(for: noon)
            let end = start.addingTimeInterval(Double(hours * 3600))
            let days = TextBackup.Days(from: noon, through: noon, calendar: cal)
            let rows = [
                Meeting(title: "Hidden before", started: start.addingTimeInterval(-1), myNotes: "Hidden"),
                Meeting(title: "Inside", started: start, myNotes: "First"),
                Meeting(title: "Inside", started: end.addingTimeInterval(-0.5), myNotes: "Last"),
                Meeting(title: "Hidden at midnight", started: end, myNotes: "Hidden"),
                Meeting(title: "Hidden sample", started: noon, sample: true, myNotes: "Hidden"),
                Meeting(title: "Hidden audio only", started: noon)
            ]
            #expect(TextBackup.count(in: rows, days: days) == 2)
            let data = try TextBackup.encode(rows, days: days)
            #expect(!String(decoding: data, as: UTF8.self).contains("Hidden"))
            var library = LibraryIndex()
            let part = try TextBackup.read(data)
            #expect(part.merge(into: &library) == 2)
            #expect(library.meetings.compactMap(\.myNotes) == ["Last", "First"])
            let whole = try TextBackup.read(TextBackup.encode(rows))
            #expect(whole.merge(into: &library) == 2)
            #expect(part.newCount(in: library) == 0)
            let reversed = TextBackup.Days(from: end, through: start, calendar: cal)
            #expect(TextBackup.count(in: rows, days: reversed) == 0)
            #expect(throws: TextBackup.Failure.noText) { try TextBackup.encode(rows, days: reversed) }
        }
    }

    @Test func splitBackupsUseTheSameKeysAsAWholeLibraryExport() throws {
        let original = recorded()
        var index = LibraryIndex()
        let originalFile = try TextBackup.read(TextBackup.encode([original]))
        originalFile.merge(into: &index)
        let second = Meeting(id: original.id, title: "Later arrival",
                             started: original.started.addingTimeInterval(3 * 86_400), myNotes: "Later")
        index.insert(original.tracks[0], in: second)
        let all = try TextBackup.read(TextBackup.encode(index.meetings))
        var split = LibraryIndex()
        for date in [original.started, second.started] {
            let days = TextBackup.Days(from: date, through: date)
            let file = try TextBackup.read(TextBackup.encode(index.meetings, days: days))
            #expect(file.merge(into: &split) == 1)
        }
        #expect(all.newCount(in: split) == 0)
        #expect(Set(split.meetings.compactMap(\.myNotes)) == ["Private notes", "Later"])
    }
}
