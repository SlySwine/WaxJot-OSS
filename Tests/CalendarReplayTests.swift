import Foundation
import Testing
@testable import WaxJotCore

@Suite("Calendar changes over six months")
struct CalendarReplayTests {
    private let days = 180
    private let booked = Date(timeIntervalSince1970: 1_830_124_800)

    // Stable operation choices and delivery order, independent of UUIDs, hashes
    // and the standard library's shuffle algorithm. IDs minted by edits stay opaque.
    private struct Replay {
        private var seed: UInt32 = 0x5741_584A
        mutating func pick(_ count: Int) -> Int {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Int(seed >> 8) % count
        }

        mutating func reorder(_ events: inout [Preset]) {
            for i in events.indices.reversed() where i > 0 {
                events.swapAt(i, pick(i + 1))
            }
        }
    }

    private func reload(_ index: LibraryIndex) throws -> LibraryIndex {
        try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
    }

    @Test func reorderedEditsConvergeAcrossLeapDayAndDaylightSavingTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let first = try #require(calendar.date(from: DateComponents(year: 2028, month: 1, day: 1, hour: 9)))
        var phone = LibraryIndex()
        var replay = Replay()
        var events = [Preset]()
        var expected = [Preset]()
        var dates = [Date]()

        // One phone writes two independent slots per day. Each receives a rename,
        // at most one move or source change, and possibly a cancellation.
        for day in 0..<days {
            let date = try #require(calendar.date(byAdding: .day, value: day, to: first))
            dates.append(date)
            for offset in [0, 5] {
                let start = date.addingTimeInterval(Double(offset * 3600))
                let original = Preset(title: "Draft", start: start, end: start.addingTimeInterval(1200),
                                      revision: booked, microphones: .watch, prepareEarly: true)
                _ = phone.merge(original)
                events.append(original)
                var draft = original
                draft.title = "Day \(day), slot \(offset)"
                // Repeated saves can share a timestamp, even after a clock correction.
                var current = phone.scheduleEdit(draft, at: booked.addingTimeInterval(-1)).saved
                try #require(current.id == original.id && current.revision > original.revision)
                _ = phone.merge(current)
                events.append(current)

                let edit = replay.pick(4)
                if edit != 0 {
                    draft = current
                    if edit == 1 {
                        draft.microphones = .phone
                    } else {
                        let shift: TimeInterval = edit == 2 ? 900 : -900
                        draft.start.addTimeInterval(shift)
                        draft.end.addTimeInterval(shift)
                    }
                    let move = phone.scheduleEdit(draft, at: booked)
                    let retired = try #require(move.cancelled)
                    try #require(retired.id == original.id && retired.cancelled && move.saved.id != original.id)
                    try #require(move.saved.start == draft.start && move.saved.end == draft.end &&
                                 move.saved.target == draft.target)
                    current = move.saved
                    _ = phone.merge(retired)
                    _ = phone.merge(current)
                    events += [retired, current]
                }
                if replay.pick(4) == 0 {
                    current.revision = phone.nextRevision(for: current.id, at: booked)
                    current.cancelled = true
                    _ = phone.merge(current)
                    events.append(current)
                } else {
                    expected.append(current)
                }
            }
        }

        // Replay every schedule payload twice, with a restart after each 128.
        // There are at most 360 slots × 5 revisions × 2 deliveries.
        var wire = events + events
        replay.reorder(&wire)
        var watch = LibraryIndex()
        for (i, preset) in wire.enumerated() {
            let data = try JSONEncoder().encode(PeerEvent.preset(preset))
            guard case .preset(var received) = try JSONDecoder().decode(PeerEvent.self, from: data) else {
                Issue.record("A calendar event changed type")
                return
            }
            received.acknowledged = true
            _ = watch.merge(received)
            if (i + 1).isMultiple(of: 128) { watch = try reload(watch) }
        }
        watch = try reload(watch)
        let phoneGrid = ScheduleCalendar(index: try reload(phone), now: booked, calendar: calendar)
        let watchGrid = ScheduleCalendar(index: watch, now: booked, calendar: calendar)
        for day in dates {
            let wanted = expected.filter { calendar.isDate($0.start, inSameDayAs: day) }
            try #require(phoneGrid.appointments(on: day) == wanted)
            var acknowledged = wanted
            for i in acknowledged.indices { acknowledged[i].acknowledged = true }
            try #require(watchGrid.appointments(on: day) == acknowledged)
        }

        // Check the original start instants too. No discarded draft may claim a mic.
        let latest = Dictionary(uniqueKeysWithValues: expected.map { ($0.id, $0.revision) })
        for packet in events {
            let valid = latest[packet.id] == packet.revision && packet.target == .watch
            let canStart = Admission.canStart(packet, at: packet.start, index: watch, automatic: true, device: .watch)
            try #require(canStart == valid)
            try #require(packet.watchMayPrepare(at: packet.start.addingTimeInterval(-60), in: watch) == valid)
        }
    }

    @Test func delayedBulkDeletesAndDuplicateTracksNeverConsumeAnotherDaysWake() throws {
        // Inject one on-time callback and one successful capture per day. Both
        // delivery and audio are simulated, only scheduling and storage run here.
        let plans = (1...days).map { day in
            let start = booked.addingTimeInterval(Double(day * 86_400))
            return Preset(title: "Meeting \(day)", start: start, end: start.addingTimeInterval(600),
                          revision: booked, acknowledged: true, microphones: .watch, prepareEarly: true)
        }
        var phone = LibraryIndex(presets: plans)
        var watch = LibraryIndex(presets: plans.reversed())
        var planner = WatchPreparation()
        var deleted = Set<UUID>()
        var batch = [Meeting]()
        for (i, plan) in plans.enumerated() {
            let previousEnd = i == 0 ? booked : plans[i - 1].end
            let submitted = planner.request(in: watch, at: previousEnd)
            let wake = try #require(submitted)
            try #require(wake.id == plan.id && wake.date == plan.start.addingTimeInterval(-3600))
            planner.consumed(in: watch, at: wake.date)

            // Replay the previous batch after the next wake is delivered but
            // before it claims the slot. Removal of a recording is distinct
            // from cancellation of a future appointment.
            if !batch.isEmpty {
                phone = try reload(phone)
                watch = try reload(watch)
                planner = WatchPreparation(restoring: planner.savedRefresh)
                let ids = Set(batch.map(\.id))
                try #require(phone.pendingPeerRemovals == ids)
                for row in batch {
                    let file = try #require(row.tracks.first)
                    for _ in 0..<2 {
                        watch.deleteMeeting(row.id)
                        phone.insert(file, in: row)
                    }
                    try #require(phone.audioRetired(for: row.id))
                    try #require(!watch.pending.contains(file.id))
                    try #require(!PeerEvent.remove(row.id).revokesStandby(plan))
                }
                phone.queuedPeerRemovals(ids)
                try #require(phone.pendingPeerRemovals.isEmpty)
                batch.removeAll()
            }

            let claimed = planner.claim(in: watch, at: wake.date)
            try #require(claimed == plan)
            try #require(planner.claim(in: watch, at: wake.date) == nil)
            let file = RecordingTrack(id: UUID(), mic: .watch, started: plan.start,
                                      duration: 600, fileName: "fixture.aac")
            let row = Meeting(id: plan.id, title: plan.title, started: plan.start, tracks: [file])
            watch.insert(file, in: row)
            watch.pending.insert(file.id)
            watch.finished.insert(plan.id)
            phone.insert(file, in: row)
            phone.finished.insert(plan.id)
            // Hold two receipts back out of each ten. Delete their phone rows
            // together before the disconnected Watch gets either confirmation.
            if i % 10 == 4 {
                let prior = try #require(phone.meetings.first { $0.id == plans[i - 1].id })
                batch = [prior, row]
                for item in batch {
                    phone.deleteMeeting(item.id, notifyPeer: true)
                    deleted.insert(item.id)
                }
            } else if i % 10 != 3 {
                watch.pending.remove(file.id)
            }
            watch.applyRetention(on: .watch, at: plan.end)
            phone.applyRetention(on: .phone, at: plan.end)
        }
        phone = try reload(phone)
        watch = try reload(watch)
        #expect(deleted.count == 36)
        #expect(phone.deleted == deleted && watch.deleted == deleted)
        #expect(phone.meetings.count == 144)
        #expect(phone.meetings.filter { !$0.audioRetired }.count == 24)
        #expect(!phone.meetings.contains { deleted.contains($0.id) })
        #expect(watch.meetings.isEmpty && watch.pending.isEmpty && watch.presets.isEmpty)
        #expect(planner.request(in: watch, at: booked.addingTimeInterval(181 * 86_400)) == nil)
    }
}
