import Foundation
import Testing
@testable import WaxJotCore

@Suite("Watch calendar with five-minute standby")
struct WatchLocalCalendarTests {
    private let booked = Date(timeIntervalSinceReferenceDate: 832_000_000)

    private func slot(day: Int, laterBy minutes: Int = 0) -> Preset {
        let start = booked.addingTimeInterval(Double(day * 86_400 + minutes * 60))
        return Preset(title: "Meeting", start: start, end: start.addingTimeInterval(1800),
                      revision: booked, acknowledged: true, microphones: .watch,
                      prepareEarly: true, fiveMinuteWatchStandby: true)
    }

    @Test func sixMonthsOfLocalWakesAvoidEarlyClaimsAcrossFortyFiveMinuteGaps() throws {
        // Two half-hour meetings every other day. Inject the scheduled callback,
        // leaving a 45-minute gap between meetings and no further phone delivery.
        let calendar = stride(from: 2, through: 180, by: 2).flatMap { day in
            [slot(day: day), slot(day: day, laterBy: 75)]
        }
        var index = LibraryIndex(presets: calendar.reversed())
        var planner = WatchPreparation()
        var wake = planner.request(in: index, at: booked)
        for (i, meeting) in calendar.enumerated() {
            let boundary = meeting.start.addingTimeInterval(-300)
            try #require(wake == WatchPreparation.Wake(id: meeting.id, revision: meeting.revision, date: boundary))
            let early = boundary.addingTimeInterval(-0.01)
            #expect(planner.request(in: index, at: early) == nil)
            #expect(planner.claim(in: index, at: early) == nil)
            #expect(!planner.hasAttempted(meeting))

            let delivered = boundary.addingTimeInterval(2)
            planner.consumed(in: index, at: delivered)
            if i.isMultiple(of: 15) {
                // The process can restart while the delivery queue settles.
                index = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
                let spent = try #require(planner.savedRefresh)
                planner = WatchPreparation(restoring: spent)
            }
            try #require(planner.claim(in: index, at: delivered) == meeting)
            #expect(planner.claim(in: index, at: delivered) == nil)
            wake = planner.request(in: index, occupiedUntil: meeting.end, at: delivered)
            index.finished.insert(meeting.id)
            #expect(index.followingWatchTimer(after: meeting.id, endedAt: meeting.end, now: meeting.end) == nil)
            index.applyRetention(on: .watch, at: meeting.end)
            #expect(planner.request(in: index, at: meeting.end) == nil)
        }
        #expect(wake == nil)
        #expect(index.presets.isEmpty)
        #expect(index.finished.count == 180)
    }

    @Test func movingAndCancellingTheNextDatesSurvivesStaleCallbacksAndReload() throws {
        let original = slot(day: 10), second = slot(day: 32), last = slot(day: 172)
        var index = LibraryIndex(presets: [second, original, last])
        var planner = WatchPreparation()
        #expect(planner.request(in: index, at: booked)?.id == original.id)
        var draft = original
        draft.start.addTimeInterval(90 * 86_400)
        draft.end.addTimeInterval(90 * 86_400)
        let edit = index.scheduleEdit(draft, at: booked.addingTimeInterval(1))
        let retired = try #require(edit.cancelled)
        let oldRemoved = index.merge(retired)
        let newSaved = index.merge(edit.saved)
        #expect(oldRemoved && newSaved)
        #expect(planner.request(in: index, at: edit.saved.revision)?.id == second.id)
        var cancelled = second
        cancelled.cancelled = true
        cancelled.revision = booked.addingTimeInterval(2)
        let cancellationSaved = index.merge(cancelled)
        #expect(cancellationSaved)
        #expect(planner.request(in: index, at: cancelled.revision)?.id == edit.saved.id)

        index = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        planner = WatchPreparation()
        for stale in [original, second] {
            let callback = stale.watchStandbyStart
            let replayed = index.merge(stale)
            #expect(!replayed)
            planner.consumed(in: index, at: callback)
            #expect(planner.claim(in: index, at: callback) == nil)
            #expect(planner.request(in: index, at: callback)?.date == edit.saved.start.addingTimeInterval(-300))
        }
        let due = edit.saved.watchStandbyStart
        planner.consumed(in: index, at: due)
        #expect(planner.claim(in: index, at: due) == edit.saved)
        #expect(planner.request(in: index, occupiedUntil: edit.saved.end, at: due)?.id == last.id)
    }
}
