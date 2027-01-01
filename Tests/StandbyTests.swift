import Foundation
import Testing
@testable import WaxJotCore

@Test func preparationUsesExplicitPermissionAndTheSelectedMicrophones() throws {
    let now = Date(timeIntervalSinceReferenceDate: 825_000_000)
    let start = now.addingTimeInterval(2 * 3600)
    let normal = start.addingTimeInterval(-3600)
    var preset = Preset(title: "Afternoon", start: start, end: start.addingTimeInterval(900))
    let legacy = try JSONDecoder().decode(Preset.self, from: JSONEncoder().encode(preset))
    #expect(legacy.prepareEarly == nil && legacy.reserveOnSave == nil)
    #expect(legacy.preparationStart(on: .phone) == nil)
    #expect(legacy.preparationStart(on: .watch) == start.addingTimeInterval(-90))
    for target in ScheduledMics.allCases {
        preset.microphones = target
        preset.prepareEarly = true
        preset.reserveOnSave = nil
        let ordinary = LibraryIndex(presets: [preset])
        for device in [Mic.phone, .watch] {
            #expect(!preset.mayPrepare(on: device, at: now, in: ordinary))
            #expect(preset.mayPrepare(on: device, at: normal, in: ordinary) == target.includes(device))
        }
        preset.reserveOnSave = true
        let stored = try JSONEncoder().encode(LibraryIndex(presets: [preset]))
        let extended = try JSONDecoder().decode(LibraryIndex.self, from: stored)
        for device in [Mic.phone, .watch] {
            #expect(!preset.mayPrepare(on: device, at: now, in: ordinary))
            #expect(preset.mayPrepare(on: device, at: now, in: extended) == target.includes(device))
            #expect(!preset.mayPrepare(on: device, at: start, in: extended))
        }
        preset.prepareEarly = false
        let disabled = LibraryIndex(presets: [preset])
        #expect(!preset.mayPrepare(on: .phone, at: start.addingTimeInterval(-5), in: disabled))
        #expect(!preset.mayPrepare(on: .watch, at: normal, in: disabled))
    }
}

@Test func reschedulingRevokesOldWatchTimeEvenWithReorderedDelivery() throws {
    let now = Date(timeIntervalSinceReferenceDate: 825_000_000)
    let old = Preset(title: "Original", start: now.addingTimeInterval(20), end: now.addingTimeInterval(100),
                     revision: now.addingTimeInterval(1), acknowledged: true,
                     microphones: .both, prepareEarly: true)
    let initial = LibraryIndex(presets: [old])
    var edit = old
    edit.title = "Updated"
    let rename = initial.scheduleEdit(edit, at: now)
    #expect(rename.saved.id == old.id && rename.cancelled == nil)
    #expect(rename.saved.keepsReservation(of: old))
    #expect(!old.keepsReservation(of: rename.saved))
    var revoked = rename.saved
    revoked.prepareEarly = false
    #expect(!revoked.keepsReservation(of: old))
    revoked = rename.saved
    revoked.cancelled = true
    #expect(!revoked.keepsReservation(of: old))
    #expect(rename.saved.revision > old.revision && !rename.saved.acknowledged)
    for field in ["start", "end", "microphones"] {
        var draft = old
        if field == "start" { draft.start.addTimeInterval(10) }
        if field == "end" { draft.end.addTimeInterval(-10) }
        if field == "microphones" { draft.microphones = .phone }
        let update = initial.scheduleEdit(draft, at: now)
        draft.revision = old.revision.addingTimeInterval(1)
        #expect(!draft.keepsReservation(of: old))
        let cancelled = try #require(update.cancelled)
        #expect(cancelled.id == old.id && cancelled.cancelled && !cancelled.acknowledged)
        #expect(cancelled.revision > old.revision)
        #expect(update.saved.id != old.id && !update.saved.acknowledged)
        for delivery in [[cancelled, update.saved, old], [update.saved, old, cancelled]] {
            var watch = initial
            for received in delivery { _ = watch.merge(received) }
            #expect(!old.watchMayPrepare(at: now, in: watch))
            #expect(!Admission.canStart(old, at: old.start, index: watch, automatic: true, device: .watch))
            watch.finished.insert(old.id)
            #expect(update.saved.watchMayPrepare(at: now, in: watch) == draft.target.includes(.watch))
            #expect(update.saved.mayPrepare(on: .phone, at: now, in: watch))
        }
    }
}

@Test func hardwareStandbyDetectsClockJumpsInEitherDirection() {
    let now = Date(timeIntervalSinceReferenceDate: 825_000_000)
    let tick = ContinuousClock.now
    let clock = PreparationClock(date: now, instant: tick)
    let afterSleep = tick.advanced(by: .seconds(3600))
    #expect(clock.matches(date: now.addingTimeInterval(3600), instant: afterSleep))
    #expect(clock.matches(date: now.addingTimeInterval(3600.2), instant: afterSleep))
    #expect(!clock.matches(date: now.addingTimeInterval(3570), instant: afterSleep))
    #expect(!clock.matches(date: now.addingTimeInterval(3630), instant: afterSleep))
}

@Test func onlyAnExplicitEarlyPresetCanPrepareFarFromStart() throws {
    let start = Date(timeIntervalSinceReferenceDate: 825_000_000)
    let early = start.addingTimeInterval(-3600)
    var preset = Preset(title: "Review", start: start, end: start.addingTimeInterval(900), microphones: .both)
    let original = LibraryIndex(presets: [preset])
    #expect(!preset.watchMayPrepare(at: early, in: original))
    preset.prepareEarly = true
    #expect(!preset.watchMayPrepare(at: early, in: original))
    let approved = LibraryIndex(presets: [preset])
    #expect(preset.watchMayPrepare(at: early, in: approved))
    #expect(!preset.watchMayPrepare(at: early.addingTimeInterval(-1), in: approved))
    #expect(!preset.watchMayPrepare(at: start, in: approved))
}

@Test func lateEarlierMeetingCannotRearmAStaleFutureStart() throws {
    let now = Date(timeIntervalSinceReferenceDate: 825_000_000)
    let original = Preset(title: "Future", start: now.addingTimeInterval(45),
                          end: now.addingTimeInterval(165), revision: now.addingTimeInterval(-900))
    var replacement = original
    replacement.start = now.addingTimeInterval(-240)
    replacement.end = now.addingTimeInterval(-120)
    replacement.revision = now.addingTimeInterval(-300)
    replacement.cancelled = true
    var index = LibraryIndex(presets: [original])
    #expect(original.watchMayPrepare(at: now, in: index))
    index.retireSchedule(replacement)
    let encoded = try JSONEncoder().encode(index)
    #expect(!String(decoding: encoded, as: UTF8.self).contains(original.title))
    var reopened = try JSONDecoder().decode(LibraryIndex.self, from: encoded)
    #expect(reopened.presets.isEmpty)
    let replayed = reopened.merge(original)
    #expect(!replayed)
    #expect(!original.watchMayPrepare(at: now, in: reopened))
    #expect(reopened.revision(for: original.id) == replacement.revision)
    var later = original
    later.revision = now
    let accepted = reopened.merge(later)
    #expect(accepted)
    reopened.retireSchedule(replacement)
    #expect(later.watchMayPrepare(at: now, in: reopened))
    #expect(reopened.expiredRevisions?[original.id] == nil)
}

@Test func watchRetirementKeepsOrderingAndClockSkewDoesNotPreventCancel() throws {
    let now = Date(timeIntervalSinceReferenceDate: 825_000_000)
    let remote = Preset(title: "Review", start: now.addingTimeInterval(20),
                        end: now.addingTimeInterval(120), revision: now.addingTimeInterval(2))
    var local = remote
    var index = LibraryIndex(presets: [remote])
    local.revision = index.nextRevision(for: local.id, at: now)
    local.cancelled = true
    let cancelled = index.merge(local)
    #expect(cancelled)
    #expect(!remote.watchMayPrepare(at: now, in: index))
    index.applyRetention(on: .watch, at: local.end)
    #expect(index.presets.isEmpty)
    let replayed = index.merge(remote)
    #expect(!replayed)
    #expect(index.revision(for: local.id) == local.revision)
    index.deleteMeeting(local.id)
    #expect(index.expiredRevisions?[local.id] == nil)
}

@Test func watchPreparesOnlyTheSavedRevisionForTheLastNinetySeconds() throws {
    let start = Date(timeIntervalSinceReferenceDate: 825_000_000)
    let plan = Preset(title: "Review", start: start, end: start.addingTimeInterval(120), microphones: .both)
    var index = LibraryIndex(presets: [plan])
    let near = start.addingTimeInterval(-55)
    #expect(plan.watchMayPrepare(at: plan.watchStandbyStart, in: index))
    #expect(!plan.watchMayPrepare(at: plan.watchStandbyStart.addingTimeInterval(-0.01), in: index))
    #expect(plan.watchMayPrepare(at: near, in: index))
    #expect(!plan.watchMayPrepare(at: start, in: index))
    #expect(!plan.watchMayPrepare(at: plan.end, in: index))
    index.presets[0].revision.addTimeInterval(1)
    #expect(!plan.watchMayPrepare(at: near, in: index))
    index.presets = [plan]
    index.finished.insert(plan.id)
    #expect(!plan.watchMayPrepare(at: near, in: index))
    index.finished = []
    index.deleted.insert(plan.id)
    #expect(!plan.watchMayPrepare(at: near, in: index))
    index.deleted = []
    index.presets[0].cancelled = true
    #expect(!plan.watchMayPrepare(at: near, in: index))
    var phone = plan
    phone.microphones = .phone
    #expect(!phone.watchMayPrepare(at: near, in: LibraryIndex(presets: [phone])))
    let state = PeerEvent.prepared(plan.id, plan.revision, true, near)
    #expect(!state.replayable)
    let copy = try JSONDecoder().decode(PeerEvent.self, from: JSONEncoder().encode(state))
    #expect(!copy.replayable)
}

@Test func standbyOnlyKeepsVisiblePhoneCountdownAwake() {
    let now = Date()
    var p = Preset(title: "Briefing", start: now, end: now.addingTimeInterval(1200), microphones: .both)
    #expect(p.standbyStart == now.addingTimeInterval(-60))
    #expect(!p.showCountdown(at: now.addingTimeInterval(-61), device: .phone))
    #expect(p.showCountdown(at: now.addingTimeInterval(-60), device: .phone))
    #expect(p.showCountdown(at: now.addingTimeInterval(-0.1), device: .phone))
    #expect(!p.showCountdown(at: now, device: .phone))
    #expect(!p.showCountdown(at: now.addingTimeInterval(-20), device: .watch))
    p.microphones = .watch
    #expect(!p.showCountdown(at: now.addingTimeInterval(-20), device: .phone))
    p.microphones = .phone
    p.cancelled = true
    #expect(!p.showCountdown(at: now.addingTimeInterval(-20), device: .phone))
}

@Test func editedPresetReplacesStaleAlertWithoutTouchingLiveEnd() throws {
    let now = Date()
    var p = Preset(title: "Review", start: now.addingTimeInterval(60), end: now.addingTimeInterval(800))
    let old = try #require(ReminderAlert(preset: p))
    p.revision = p.revision.addingTimeInterval(1)
    p.start = p.start.addingTimeInterval(65)
    let next = try #require(ReminderAlert(preset: p))
    let index = LibraryIndex(presets: [p])
    #expect(ReminderAlert.reconcile(index, keeping: [p.id: old], enabled: true, at: now)[p.id] == next)
    let live = try #require(ReminderAlert(recording: p.id, end: p.end, now: now))
    #expect(ReminderAlert.reconcile(index, keeping: [p.id: live], enabled: true, at: now)[p.id] == live)
}
