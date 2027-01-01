import Foundation
import Testing
@testable import WaxJotCore

@Suite("Watch first, iPhone backup")
struct PhoneBackupTests {
    let now = Date(timeIntervalSinceReferenceDate: 831_000_000)

    func appointment(lead: TimeInterval = 900) -> Preset {
        Preset(title: "Review", start: now.addingTimeInterval(lead), end: now.addingTimeInterval(lead + 600),
               revision: now.addingTimeInterval(-120), acknowledged: true, microphones: .watch,
               prepareEarly: true, iPhoneBackup: true)
    }

    @Test func failureIsNecessaryEvenForAnAcknowledgedBooking() throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        #expect(plan.watchMayPrepare(at: now, in: index))
        #expect(!plan.mayPrepare(on: .phone, at: now, in: index))
        #expect(!Admission.canStart(plan, at: plan.start, index: index, automatic: true, device: .phone))
        let unavailable = PeerEvent.prepared(plan.id, plan.revision, false, now)
        _ = index.applyStandbyReport(unavailable, at: now)
        #expect(!plan.mayPrepare(on: .phone, at: now, in: index))
        let failure = PeerEvent.prepared(plan.id, plan.revision, false, now.addingTimeInterval(1),
                                         failure: .timerRefused)
        let wire = try JSONEncoder().encode(failure)
        let decoded = try JSONDecoder().decode(PeerEvent.self, from: wire)
        let accepted = index.applyStandbyReport(decoded, at: now.addingTimeInterval(1))
        #expect(accepted)
        #expect(plan.mayPrepare(on: .phone, at: now.addingTimeInterval(2), in: index))
        #expect(Admission.canStart(plan, at: plan.start, index: index, automatic: true, device: .phone))
        #expect(!Admission.acceptsCompanion(id: plan.id, sent: plan.start, end: plan.end,
                                           now: plan.start, index: index))
    }

    @Test func everyFourReportDeliveryOrderHonorsTheLatestRecoveryAfterRelaunch() throws {
        let p = appointment()
        enum Status: CaseIterable { case unknown, failed, ready }
        let received = now.addingTimeInterval(4)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var completed = 0
        // All 81 timelines, each in 24 orders. A generic reply can make us
        // uncertain. It may never authorize a recording on its own.
        var timelines = [[Status]()]
        for _ in 0..<4 {
            timelines = timelines.flatMap { prefix in Status.allCases.map { prefix + [$0] } }
        }
        for timeline in timelines {
            let events = timeline.enumerated().map { i, value in
                PeerEvent.prepared(p.id, p.revision, value == .ready, now.addingTimeInterval(Double(i)),
                                   failure: value == .failed ? .timerRefused : nil)
            }
            func deliver(_ pending: [Int], index: LibraryIndex) throws {
                guard !pending.isEmpty else {
                    let saved = try decoder.decode(LibraryIndex.self, from: encoder.encode(index))
                    let permitted = p.mayPrepare(on: .phone, at: received, in: saved)
                    let latestDecision = timeline.last { $0 != .unknown }
                    if permitted && latestDecision != .failed {
                        Issue.record("Backup authorized without an outstanding refusal in \(timeline)")
                    }
                    if timeline.last == .failed && !permitted {
                        Issue.record("Fresh latest refusal was lost in \(timeline)")
                    }
                    completed += 1
                    return
                }
                for position in pending {
                    var next = index
                    next.applyStandbyReport(events[position], at: received)
                    try deliver(pending.filter { $0 != position }, index: next)
                }
            }
            try deliver(Array(events.indices), index: LibraryIndex(presets: [p]))
        }
        #expect(completed == 1_944)
    }

    @Test func noOvernightActivityAndOnlyOneEligibleWindow() throws {
        let plan = appointment(lead: 12 * 3600)
        var index = LibraryIndex(presets: [plan])
        let early = plan.start.addingTimeInterval(-3601)
        let refused = plan.start.addingTimeInterval(-3560)
        #expect(!plan.mayPrepare(on: .phone, at: now, in: index))
        #expect(!plan.mayPrepare(on: .watch, at: now, in: index))
        let rejected = index.applyStandbyReport(.prepared(plan.id, plan.revision, false, early,
                                                          failure: .timerRefused), at: early)
        #expect(!rejected)
        #expect(index.nextShortcutBackup(at: early) == nil)
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, refused,
                                           failure: .timerRefused), at: refused)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        #expect(restored.nextShortcutBackup(at: refused) == nil)
        let trigger = plan.start.addingTimeInterval(-900)
        #expect(restored.nextShortcutBackup(at: trigger) == plan)
        #expect(restored.nextShortcutBackup(at: plan.start) == nil)
        let earlyMeeting = appointment(lead: 12 * 3600 - 30)
        var earlierPhone = earlyMeeting
        earlierPhone.microphones = .phone
        _ = index.merge(earlierPhone)
        #expect(index.nextShortcutBackup(at: trigger) == nil)
    }

    @Test func nearbyRefusalsSelectOnlyTheFirstFreeTimeSlot() {
        let first = appointment(lead: 120)
        let second = appointment(lead: 840)
        for plans in [[first, second], [second, first]] {
            var index = LibraryIndex(presets: plans)
            for plan in plans {
                index.applyStandbyReport(.prepared(plan.id, plan.revision, false, now, failure: .timerRefused), at: now)
            }
            #expect(index.nextShortcutBackup(at: now)?.id == first.id)
            let claimed = index.claimShortcut(for: first, at: now)
            #expect(claimed)
            #expect(index.nextShortcutBackup(at: now) == nil)
            #expect(index.nextShortcutBackup(at: first.start.addingTimeInterval(1)) == nil)
            #expect(index.nextShortcutBackup(at: first.end.addingTimeInterval(5))?.id == second.id)
        }
        // An overlapping or malformed imported booking must never be chosen by order.
        for lead in [120.0, 719.0] {
            let overlap = appointment(lead: lead)
            var index = LibraryIndex(presets: [first, overlap])
            for plan in index.presets {
                index.applyStandbyReport(.prepared(plan.id, plan.revision, false, now, failure: .timerRefused), at: now)
            }
            #expect(index.nextShortcutBackup(at: now) == nil)
        }
    }

    @Test func laterWatchRecoveryRevokesAndLateMessagesCannotRearm() throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        let first = PeerEvent.prepared(plan.id, plan.revision, false, now, failure: .timerRefused)
        index.applyStandbyReport(first, at: now)
        let ready = now.addingTimeInterval(6)
        index.applyStandbyReport(.prepared(plan.id, plan.revision, true, ready), at: ready)
        index.applyStandbyReport(first, at: ready)
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, ready.addingTimeInterval(1)),
                                 at: ready.addingTimeInterval(1))
        #expect(index.nextShortcutBackup(at: ready.addingTimeInterval(2)) == nil)
        let late = now.addingTimeInterval(12)
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, late, failure: .interrupted), at: late)
        #expect(index.nextShortcutBackup(at: late) == plan)
        // If the Watch then confirms real audio, no new phone timer can
        // start, including after a cold launch or a second reordered failure.
        index.noteBackup(.watchRecording, for: plan.id, at: late)
        let next = late.addingTimeInterval(1)
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, next, failure: .timerRefused), at: next)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        #expect(restored.nextShortcutBackup(at: next) == nil)
        #expect(!Admission.canStart(plan, at: plan.start, index: restored, automatic: false, device: .phone))
    }

    @Test func editCancellationAndOldVersionsCannotInheritFailure() throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        let report = PeerEvent.prepared(plan.id, plan.revision, false, now, failure: .timerRefused)
        index.applyStandbyReport(report, at: now)
        var edited = plan
        edited.revision = now.addingTimeInterval(1)
        edited.title = "New title"
        _ = index.merge(edited)
        let later = now.addingTimeInterval(3)
        index.applyStandbyReport(report, at: later)
        #expect(index.nextShortcutBackup(at: later) == nil)
        #expect(!plan.mayPrepare(on: .phone, at: later, in: index))
        index.applyStandbyReport(.prepared(edited.id, edited.revision, false, later,
                                           failure: .interrupted), at: later)
        #expect(index.nextShortcutBackup(at: later) == edited)
        var cancelled = edited
        cancelled.cancelled = true
        cancelled.revision = now.addingTimeInterval(5)
        _ = index.merge(cancelled)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        #expect(restored.backupHistory?[plan.id] == nil)
        #expect(restored.nextShortcutBackup(at: plan.start.addingTimeInterval(-1)) == nil)

        for option in [false, nil] as [Bool?] {
            var old = plan
            old.iPhoneBackup = option
            var previous = LibraryIndex(presets: [old])
            previous.applyStandbyReport(report, at: now)
            #expect(!old.includesRecorder(.phone))
            #expect(!old.mayPrepare(on: .phone, at: now, in: previous))
        }
    }

    @Test func watchCleansHistoryAfterTransferAndPhoneRetainsUntilDelete() throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        index.noteBackup(.watchReady, for: plan.id, at: now)
        index.finished.insert(plan.id)
        var phone = index
        index.applyRetention(on: .watch, at: plan.end)
        #expect(index.presets.isEmpty)
        #expect(index.backupHistory?[plan.id] == nil)
        phone.applyRetention(on: .phone, at: plan.end)
        #expect(phone.backupHistory?[plan.id]?.entries.count == 1)
        phone.deleteMeeting(plan.id)
        #expect(phone.backupHistory?[plan.id] == nil)
    }

    @Test func failureMustComeFromThisRevisionAndWithinTheWindow() {
        let plan = appointment()
        for sent in [now.addingTimeInterval(-11), now.addingTimeInterval(4)] {
            var index = LibraryIndex(presets: [plan])
            index.applyStandbyReport(.prepared(plan.id, plan.revision, false, sent,
                                               failure: .inputUnavailable), at: now)
            #expect(index.watchFailure(for: plan, at: now) == nil)
        }
        var fresh = plan
        fresh.revision = now
        var index = LibraryIndex(presets: [fresh])
        index.applyStandbyReport(.prepared(fresh.id, fresh.revision, false, now.addingTimeInterval(-7),
                                           failure: .timerRefused), at: now)
        #expect(index.nextShortcutBackup(at: now) == nil)
        var oldConsent = plan
        oldConsent.iPhoneBackup = nil
        oldConsent.revision = now
        #expect(!oldConsent.keepsReservation(of: plan))
    }

    @Test func restoredWatchDoesNotReclaimDelegatedTimer() throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, now, failure: .timerRefused), at: now)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        var retry = WatchPreparation()
        #expect(retry.request(in: restored, at: now) == nil)
        #expect(retry.claim(in: restored, at: now) == nil)
        // A deliberate foreground retry or a newly edited booking remains possible.
        #expect(plan.watchMayPrepare(at: now, in: restored))
        var change = plan
        change.revision = now.addingTimeInterval(1)
        _ = index.merge(change)
        #expect(retry.claim(in: index, at: change.revision) == change)
    }

    @Test func anOldQueuedDecisionCanWithdrawButCannotGrantStandby() throws {
        let plan = appointment()
        let delayed = now.addingTimeInterval(35)
        let failure = PeerEvent.standbyUpdate(plan.id, plan.revision, now, .timerRefused)
        let received = try JSONDecoder().decode(PeerEvent.self, from: JSONEncoder().encode(failure))
        #expect(received.replayable)
        #expect(!PeerEvent.prepared(plan.id, plan.revision, false, now).replayable)
        var index = LibraryIndex(presets: [plan])
        var cold = index
        cold.applyStandbyReport(received, at: delayed)
        #expect(cold.nextShortcutBackup(at: delayed) == nil)
        let accepted = index.applyStandbyReport(received, at: now)
        #expect(accepted)
        #expect(index.nextShortcutBackup(at: now) == plan)
        let recovery = PeerEvent.standbyUpdate(plan.id, plan.revision, now.addingTimeInterval(3), nil)
        index.applyStandbyReport(recovery, at: delayed)
        #expect(index.nextShortcutBackup(at: delayed) == nil)
        #expect(index.backupHistory?[plan.id]?.entries.last?.event == .watchUnavailable)
        // A later failure cannot be superseded by an older delayed recovery.
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, delayed, failure: .interrupted), at: delayed)
        index.applyStandbyReport(recovery, at: delayed)
        #expect(index.nextShortcutBackup(at: delayed) == plan)
    }

    @Test(arguments: [6.0, 35.0]) func queuedRecoverySurvivesANewerGenericStatus(delay: TimeInterval) throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, now, failure: .timerRefused), at: now)
        let status = now.addingTimeInterval(5)
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, status), at: status)
        #expect(index.nextShortcutBackup(at: status) == plan)
        let recovery = PeerEvent.standbyUpdate(plan.id, plan.revision, now.addingTimeInterval(3), nil)
        let delivery = now.addingTimeInterval(delay)
        index.applyStandbyReport(recovery, at: delivery)
        var reopened = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        // Delivery of the original decision under a different failure label
        // cannot reopen the withdrawn timer, even while still fresh.
        reopened.applyStandbyReport(.standbyUpdate(plan.id, plan.revision, now, .lowStorage), at: delivery)
        reopened.applyStandbyReport(recovery, at: delivery)
        #expect(reopened.nextShortcutBackup(at: delivery) == nil)
        #expect(!Admission.canStart(plan, at: plan.start, index: reopened, automatic: true, device: .phone))
        #expect(reopened.backupHistory?[plan.id]?.entries.last?.event == .watchUnavailable)
    }

    @Test(arguments: [7.0, 35.0], [true, false])
    func upgradeCannotMaskQueuedRecovery(delay: TimeInterval, statusBeforeUpgrade: Bool) throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, now, failure: .timerRefused), at: now)
        if statusBeforeUpgrade {
            let status = now.addingTimeInterval(5)
            index.applyStandbyReport(.prepared(plan.id, plan.revision, false, status), at: status)
        }
        // Build 21 kept the most recent report but no separate refusal timestamp.
        let data = try JSONEncoder().encode(index.backupHistory?[plan.id])
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["failureSent"] = nil
        index.backupHistory?[plan.id] = try JSONDecoder().decode(BackupHistory.self,
            from: JSONSerialization.data(withJSONObject: old))
        let check = now.addingTimeInterval(6)
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, check), at: check)
        // Earlier than any refusal the previous app could have accepted.
        index.applyStandbyReport(.standbyUpdate(plan.id, plan.revision, now.addingTimeInterval(-11), nil), at: check)
        #expect(index.nextShortcutBackup(at: check) == plan)
        let recovery = PeerEvent.standbyUpdate(plan.id, plan.revision, now.addingTimeInterval(3), nil)
        let delivered = now.addingTimeInterval(delay)
        var repeated = index
        repeated.applyStandbyReport(.standbyUpdate(plan.id, plan.revision, now.addingTimeInterval(4), .interrupted), at: check)
        repeated.applyStandbyReport(recovery, at: delivered)
        #expect(repeated.nextShortcutBackup(at: delivered) == plan)
        index.applyStandbyReport(recovery, at: delivered)
        var saved = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        saved.applyStandbyReport(.standbyUpdate(plan.id, plan.revision, now, .lowStorage), at: delivered)
        #expect(saved.nextShortcutBackup(at: delivered) == nil)
        #expect(!Admission.canStart(plan, at: plan.start, index: saved, automatic: true, device: .phone))
    }

    @Test func aNewerRepeatRefusalWinsEvenWhenAGenericReplyArrivesFirst() throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, now, failure: .timerRefused), at: now)
        let status = now.addingTimeInterval(5)
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, status), at: status)
        let refusal = PeerEvent.standbyUpdate(plan.id, plan.revision, now.addingTimeInterval(4), .timerRefused)
        index.applyStandbyReport(refusal, at: status)
        var reopened = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        let delayed = now.addingTimeInterval(30)
        let recovery = PeerEvent.standbyUpdate(plan.id, plan.revision, now.addingTimeInterval(3), nil)
        reopened.applyStandbyReport(recovery, at: delayed)
        #expect(reopened.nextShortcutBackup(at: delayed) == plan)
        #expect(reopened.watchFailure(for: plan, at: delayed)?.at == now)
    }

    @Test func delayedRecoveryCannotRewriteAClosedBooking() {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, now, failure: .timerRefused), at: now)
        let recovery = PeerEvent.standbyUpdate(plan.id, plan.revision, now.addingTimeInterval(3), nil)
        var closed = index
        closed.finished.insert(plan.id)
        let finishedChange = closed.applyStandbyReport(recovery, at: now.addingTimeInterval(30))
        let expiredChange = index.applyStandbyReport(recovery, at: plan.end)
        #expect(!finishedChange)
        #expect(!expiredChange)
    }

    @Test func shortcutCanReserveOnlyOnceForEachReportedFailure() throws {
        let plan = appointment()
        var index = LibraryIndex(presets: [plan])
        index.applyStandbyReport(.prepared(plan.id, plan.revision, false, now, failure: .timerRefused), at: now)
        var edited = plan
        edited.revision = now
        let stale = index.claimShortcut(for: edited, at: now)
        #expect(!stale)
        let accepted = index.claimShortcut(for: plan, at: now)
        #expect(accepted)
        index.noteBackup(.interrupted, for: plan.id, at: now)
        var restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        let later = now.addingTimeInterval(1)
        restored.applyStandbyReport(.prepared(plan.id, plan.revision, false, later, failure: .timerRefused), at: later)
        #expect(restored.nextShortcutBackup(at: later) == nil)
        #expect(plan.mayPrepare(on: .phone, at: later, in: restored))
        let ready = later.addingTimeInterval(1)
        restored.applyStandbyReport(.prepared(plan.id, plan.revision, true, ready), at: ready)
        let lost = ready.addingTimeInterval(1)
        restored.applyStandbyReport(.prepared(plan.id, plan.revision, false, lost, failure: .interrupted), at: lost)
        #expect(restored.nextShortcutBackup(at: lost) == plan)
    }

    @Test func micOffProbeIsSeparateFromSchedulingAndSurvivesColdActivation() throws {
        var index = LibraryIndex()
        #expect(index.allowsBackupProbe(at: now))
        let later = appointment(lead: 43_200)
        index.presets = [later]
        #expect(index.allowsBackupProbe(at: now))
        let busy = appointment(lead: 3610)
        index.presets.append(busy)
        #expect(!index.allowsBackupProbe(at: now))
        index.finished.insert(busy.id)
        #expect(index.allowsBackupProbe(at: now))

        let start = now.addingTimeInterval(20)
        var pending = BackupProbe(fire: start)
        #expect(pending.blocksRecording(at: now))
        pending.observeAction(at: now)
        #expect(pending.received == nil)
        var restored = try JSONDecoder().decode(BackupProbe.self, from: JSONEncoder().encode(pending))
        #expect(restored.notificationID == pending.notificationID)
        #expect(restored.notificationID != BackupProbe(fire: start.addingTimeInterval(1)).notificationID)
        let triggered = start.addingTimeInterval(1)
        restored.observeAction(at: triggered)
        restored.observeAction(at: triggered.addingTimeInterval(1))
        #expect(restored.received == triggered)
        #expect(restored.blocksRecording(at: triggered.addingTimeInterval(2)))
        #expect(!restored.blocksRecording(at: start.addingTimeInterval(61)))
        pending.observeAction(at: start.addingTimeInterval(61))
        #expect(pending.received == nil)
    }

    private func track(_ mic: Mic, in plan: Preset, repaired: Bool = false) -> RecordingTrack {
        let id = UUID()
        return RecordingTrack(id: id, mic: mic, started: plan.start, duration: mic == .watch ? 600 : 3,
                              fileName: "\(id).aac", originalID: repaired ? UUID() : nil)
    }

    @Test func silentBackupKeepsItsOriginalButCannotResumeOrUpload() throws {
        let plan = appointment()
        let phone = track(.phone, in: plan, repaired: true)
        var index = LibraryIndex(presets: [plan])
        let row = Meeting(id: plan.id, title: plan.title, started: plan.start, status: "Waiting to process",
                          pendingWork: .transcribe(nil), keepAudio: true)
        index.insert(phone, in: row)
        index.noteBackup(.phoneSaved, for: plan.id, at: plan.end)
        #expect(index.uncheckedAudioTracks(for: plan.id, onLaunch: true).first == phone)
        index.recordAudioSignals([(phone, false)], in: plan.id)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        var saved = try #require(restored.meetings.first)
        #expect(saved.hasSilentPhoneTrack && saved.hasOnlySilentAudio)
        #expect(saved.status == saved.silentAudioStatus)
        #expect(saved.workToResume == nil && saved.pendingWork == nil)
        #expect(saved.tracks.first?.originalID == phone.originalID && saved.keepAudio == true)
        #expect(!saved.audioRetired && saved.candidates.isEmpty)
        #expect(restored.uncheckedAudioTracks(for: plan.id, onLaunch: true).first == nil)
        saved.status = "Transcribing…"
        #expect(saved.workToResume == nil)
        saved.pendingWork = .wordsOnly(phone.id)
        #expect(!saved.canStartCloudJob(setup: UUID(), since: .distantPast))
    }

    @Test func silentPhoneAllowsIndependentWatchBeforeOrAfterSignalCheck() throws {
        let plan = appointment()
        let phone = track(.phone, in: plan)
        let watch = track(.watch, in: plan)
        for late in [false, true] {
            var index = LibraryIndex(presets: [plan])
            let row = Meeting(id: plan.id, title: plan.title, started: plan.start, pendingWork: .transcribe(nil))
            index.insert(phone, in: row)
            index.noteBackup(.watchRecording, for: plan.id, at: plan.start)
            if !late { index.insert(watch, in: row) }
            index.recordAudioSignals([(phone, false)], in: plan.id)
            if late { index.insert(watch, in: row) }
            var saved = try #require(index.meetings.first)
            #expect(saved.hasSilentPhoneTrack && !saved.hasOnlySilentAudio)
            #expect(saved.candidates == [watch])
            #expect(saved.workToResume == .transcribe(watch.id))
            #expect(!saved.canStartCloudJob(setup: UUID(), since: nil))
            #expect(saved.canStartCloudJob(setup: UUID(), since: .distantPast))
            saved.pendingWork = .transcribe(phone.id)
            #expect(saved.candidates.isEmpty && saved.workToResume == nil)
        }
    }

    @Test func silentBackupAndWatchFileWithoutALiveWatchReportSurviveRelaunch() throws {
        let plan = appointment()
        let phone = track(.phone, in: plan)
        let watch = track(.watch, in: plan)
        var index = LibraryIndex(presets: [plan])
        let row = Meeting(id: plan.id, title: plan.title, started: plan.start,
                          notes: MeetingNotes(summary: "Keep my notes"), pendingWork: .wordsOnly(nil))
        index.insert(phone, in: row)
        index.noteBackup(.phoneSaved, for: plan.id, at: plan.end)
        index.recordAudioSignals([(phone, false)], in: plan.id)
        index.insert(watch, in: row)
        index.noteBackup(.watchSaved, for: plan.id, at: plan.end)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        let saved = try #require(restored.meetings.first)
        #expect(saved.candidates == [watch] && saved.workToResume == .wordsOnly(watch.id))
        #expect(saved.notes == row.notes)
        #expect(!saved.canStartCloudJob(setup: UUID(), since: nil))
    }

    @Test func signalCheckIgnoresUnrelatedRowsStaleResultsAndCompletedTranscripts() {
        let plan = appointment()
        let phone = track(.phone, in: plan)
        let row = Meeting(id: plan.id, title: plan.title, started: plan.start, tracks: [phone])
        var index = LibraryIndex(meetings: [row])
        #expect(index.uncheckedAudioTracks(for: plan.id, onLaunch: true).first == nil)
        #expect(index.uncheckedAudioTracks(for: plan.id).first == phone)
        var replacement = phone
        replacement.duration += 1
        index.meetings[0].tracks = [replacement]
        index.recordAudioSignals([(phone, false)], in: plan.id)
        #expect(index.meetings[0].tracks == [replacement])
        index.meetings[0].transcript = [Quote(offset: 0, text: "Saved")]
        let saved = index
        index.recordAudioSignals([(replacement, false)], in: plan.id)
        #expect(index == saved)
        #expect(index.uncheckedAudioTracks(for: plan.id).first == nil)
    }

    @Test func scheduledWatchSilenceRemainsLocalAcrossRelaunchAndDuplicateReceipt() throws {
        var plan = appointment()
        plan.iPhoneBackup = false
        let watch = track(.watch, in: plan)
        let row = Meeting(id: plan.id, title: plan.title, started: plan.start, status: "Waiting to process",
                          pendingWork: .transcribe(nil), keepAudio: true)
        var index = LibraryIndex(presets: [plan])
        index.insert(watch, in: row)
        #expect(index.uncheckedAudioTracks(for: plan.id, onLaunch: true) == [watch])
        index.recordAudioSignals([(watch, false)], in: plan.id)
        index.insert(watch, in: row)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        let saved = try #require(restored.meetings.first)
        #expect(saved.hasSilentWatchTrack && !saved.hasSilentPhoneTrack && saved.hasOnlySilentAudio)
        #expect(saved.status.contains("Watch") && !saved.status.contains("iPhone"))
        #expect(!saved.needsSignalCheck && saved.candidates.isEmpty && saved.workToResume == nil)
        #expect(saved.tracks.count == 1 && saved.tracks.first?.id == watch.id && saved.keepAudio == true)
        #expect(!saved.canStartCloudJob(setup: UUID(), since: .distantPast))
        #expect(restored.uncheckedAudioTracks(for: plan.id).isEmpty)
    }

    @Test func handoffCanUseVerifiedPhoneIfWatchIsSilentOrUnreadableInEitherOrder() throws {
        let plan = appointment()
        let phone = track(.phone, in: plan)
        let watch = track(.watch, in: plan)
        let row = Meeting(id: plan.id, title: plan.title, started: plan.start,
                          notes: MeetingNotes(summary: "Typed"), pendingWork: .wordsOnly(nil))
        for order in [[watch, phone], [phone, watch]] {
            for signal: Bool? in [false, nil] {
                var index = LibraryIndex(presets: [plan])
                index.noteBackup(.watchRecording, for: plan.id, at: plan.start)
                index.noteBackup(.watchResumed, for: plan.id, at: plan.start.addingTimeInterval(3))
                for track in order { index.insert(track, in: row) }
                #expect(index.meetings[0].workToResume == .wordsOnly(watch.id))
                index.recordAudioSignals([(watch, signal), (phone, true)], in: plan.id)
                let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
                let saved = try #require(restored.meetings.first)
                #expect(saved.hasSilentWatchTrack == (signal == false))
                #expect(saved.interrupted == true)
                #expect(saved.notes == row.notes && saved.tracks.count == 2)
                #expect(saved.workToResume == .wordsOnly(phone.id))
                #expect(saved.candidates.map(\.id) == [phone.id] && !saved.needsSignalCheck)
                #expect(!saved.canStartCloudJob(setup: UUID(), since: nil))
                #expect(saved.canStartCloudJob(setup: UUID(), since: .distantPast))
            }
        }
    }

    @Test func unreadableIsRetryableButNeverSilenceOrAnInfiniteRetry() {
        let plan = appointment()
        let phone = track(.phone, in: plan)
        let watch = track(.watch, in: plan)
        let row = Meeting(id: plan.id, title: plan.title, started: plan.start, tracks: [phone, watch],
                          pendingWork: .transcribe(nil))
        var index = LibraryIndex(meetings: [row])
        index.recordAudioSignals([(watch, nil), (phone, nil)], in: plan.id)
        let held = index.meetings[0]
        #expect(held.workToResume == nil && held.tracks == row.tracks && !held.hasSilentAudio)
        #expect(held.status.contains("Watch") && held.status.contains("iPhone"))
        #expect(!held.canStartCloudJob(setup: UUID(), since: .distantPast))
        index.meetings[0].pendingWork = .transcribe(nil)
        index.recordAudioSignals([(watch, true), (phone, nil)], in: plan.id)
        let ready = index.meetings[0]
        #expect(ready.workToResume == .transcribe(watch.id) && !ready.needsSignalCheck)
        #expect(ready.candidates.map(\.id) == [watch.id])
        #expect(index.uncheckedAudioTracks(for: plan.id) == [phone])
    }

    @Test func manualChoiceNeverChangesToAnotherMicAndBothSilentRemainBlocked() {
        let plan = appointment()
        let phone = track(.phone, in: plan)
        let watch = track(.watch, in: plan)
        let row = Meeting(id: plan.id, title: plan.title, started: plan.start, tracks: [phone, watch],
                          pendingWork: .transcribe(watch.id))
        for signal: Bool? in [false, nil] {
            var index = LibraryIndex(meetings: [row])
            index.recordAudioSignals([(phone, true), (watch, signal)], in: plan.id)
            #expect(index.meetings[0].workToResume == nil)
            #expect(index.meetings[0].status.contains("Watch"))
            #expect(!index.meetings[0].canStartCloudJob(setup: UUID(), since: .distantPast))
        }
        var both = LibraryIndex(meetings: [row])
        both.recordAudioSignals([(watch, false), (phone, false)], in: plan.id)
        let held = both.meetings[0]
        #expect(held.hasOnlySilentAudio && held.candidates.isEmpty && held.workToResume == nil)
        #expect(held.status.contains("Watch") && held.status.contains("iPhone"))
    }

    @Test func repairedPhoneSegmentWaitsForWatchFileAcrossStopAndRelaunch() throws {
        let plan = appointment()
        let phone = track(.phone, in: plan, repaired: true)
        let watch = track(.watch, in: plan)
        var index = LibraryIndex(presets: [plan])
        index.noteBackup(.watchRecording, for: plan.id, at: plan.start)
        let interrupted = Meeting(id: plan.id, title: plan.title, started: plan.start,
                                  status: "Recovered audio. Check the ending.", pendingWork: .transcribe(nil),
                                  interrupted: true, watchTransferDeadline: plan.end)
        index.insert(phone, in: interrupted)
        index.finished.insert(plan.id)
        var restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        let held = try #require(restored.meetings.first)
        #expect(held.tracks == [phone])
        #expect(held.workToResume == nil)
        #expect(held.pendingWork == nil)
        #expect(held.watchTransferDeadline == nil)
        #expect(restored.waitingForPrimaryWatch(held))
        #expect(!held.canStartCloudJob(setup: UUID(), since: .distantPast))

        let full = Meeting(id: plan.id, title: plan.title, started: plan.start, pendingWork: .transcribe(nil))
        restored.insert(watch, in: full)
        restored.noteBackup(.watchSaved, for: plan.id, at: plan.end)
        restored.insert(watch, in: full)
        let saved = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(restored))
        let row = try #require(saved.meetings.first)
        #expect(saved.meetings.count == 1)
        #expect(row.tracks == [phone, watch])
        #expect(!saved.waitingForPrimaryWatch(row))
        #expect(row.workToResume == .transcribe(watch.id))
        #expect(row.candidates == [watch])
        #expect(!row.canStartCloudJob(setup: UUID(), since: nil))
    }

    @Test func cleanHandoffPinsWatchForEitherFileOrder() throws {
        let plan = appointment()
        let phone = track(.phone, in: plan)
        let watch = track(.watch, in: plan)
        for order in [[phone, watch], [watch, phone]] {
            var index = LibraryIndex(presets: [plan])
            index.noteBackup(.watchRecording, for: plan.id, at: plan.start)
            for track in order {
                let row = Meeting(id: plan.id, title: plan.title, started: plan.start,
                                  pendingWork: track.mic == .phone ? nil : .transcribe(nil))
                index.insert(track, in: row)
                index.noteBackup(track.mic == .phone ? .watchResumed : .watchSaved, for: plan.id, at: plan.end)
            }
            let saved = try #require(index.meetings.first)
            #expect(saved.tracks == order)
            #expect(saved.workToResume == .transcribe(watch.id))
            #expect(saved.candidates == [watch])
        }
    }

    @Test func watchArrivalPreservesUserChoiceAndProcessingCheckpoints() throws {
        let plan = appointment()
        let phone = track(.phone, in: plan)
        let watch = track(.watch, in: plan)
        var base = LibraryIndex(presets: [plan])
        base.noteBackup(.watchRecording, for: plan.id, at: plan.start)
        let row = Meeting(id: plan.id, title: plan.title, started: plan.start)
        base.insert(phone, in: row)
        var selected = base
        selected.meetings[0].pendingWork = .transcribe(phone.id)
        selected.insert(watch, in: row)
        #expect(selected.meetings[0].candidates == [phone])

        var started = base
        let job = RemoteJob(setup: UUID(), automatic: false, source: phone.id)
        started.meetings[0].remoteJob = job
        started.meetings[0].pendingWork = .transcribe(nil)
        started.insert(watch, in: row)
        #expect(started.meetings[0].remoteJob == job)
        #expect(started.meetings[0].pendingWork == .transcribe(nil))

        var completed = base
        completed.meetings[0].transcript = [Quote(offset: 0, text: "Keep")]
        completed.insert(watch, in: row)
        #expect(completed.meetings[0].workToResume == nil)
        #expect(completed.meetings[0].transcript.first?.text == "Keep")

        var edited = base
        edited.meetings[0].notes.summary = "User summary"
        edited.insert(watch, in: row)
        #expect(edited.meetings[0].workToResume == .wordsOnly(watch.id))
    }

    @Test func manualAndBothAndUnconfirmedStandbyKeepNormalSourceSelection() throws {
        let plan = appointment()
        var dual = plan
        dual.microphones = .both
        let phone = track(.phone, in: plan, repaired: true)
        let watch = track(.watch, in: plan)
        for presets in [[], [dual], [plan]] {
            var index = LibraryIndex(presets: presets)
            index.noteBackup(.watchReady, for: plan.id, at: now)
            let meeting = Meeting(id: plan.id, title: plan.title, started: plan.start,
                                  pendingWork: .transcribe(nil), interrupted: true)
            index.insert(phone, in: meeting)
            let saved = try #require(index.meetings.first)
            #expect(!index.waitingForPrimaryWatch(saved))
            #expect(saved.workToResume == .transcribe(nil))
            index.insert(watch, in: meeting)
            #expect(index.meetings[0].candidates == [phone, watch])
        }
    }
}
