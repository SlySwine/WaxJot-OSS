import Foundation
import Testing
@testable import WaxJotCore

@Test func stopIsRetriedAfterRelaunchAndOnlyClearedByMatchingConfirmation() throws {
    let id = UUID()
    var index = LibraryIndex()
    index.requestStop(id)
    index.requestStop(id)
    var restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
    #expect(restored.pendingStops == [id])
    restored.confirmStop(UUID())
    #expect(restored.pendingStops == [id])
    restored.confirmStop(id)
    #expect(restored.pendingStops.isEmpty)
    #expect(!Admission.acceptsCompanion(id: id, sent: .now, end: nil, now: .now, index: restored))
}

@Test func scheduleOnlyArmsTheMicrophonesSelectedForThisMeeting() {
    let now = Date()
    var saved = LibraryIndex()
    var p = Preset(title: "Voice review", start: now, end: now.addingTimeInterval(1800))
    p.microphones = .watch
    _ = saved.merge(p)
    #expect(saved.scheduled(for: .watch).presets == [p])
    #expect(saved.scheduled(for: .phone).presets.isEmpty)
    #expect(!Admission.canStart(p, at: now, index: saved, automatic: true, device: .phone))
    var mutated = p
    mutated.microphones = .both
    #expect(!Admission.canStart(mutated, at: now, index: saved, automatic: true, device: .phone))
    p.microphones = .both
    p.revision = p.revision.addingTimeInterval(1)
    _ = saved.merge(p)
    #expect(Admission.canStart(p, at: now, index: saved, automatic: true, device: .phone))
    #expect(Admission.canStart(p, at: now, index: saved, automatic: true, device: .watch))
    #expect(!Admission.canStart(p, at: now.addingTimeInterval(30), index: saved, automatic: true, device: .phone))
    #expect(!Admission.canStart(p, at: p.end, index: saved, automatic: false, device: .watch))
    saved.finished.insert(p.id)
    #expect(!Admission.canStart(p, at: now, index: saved, automatic: false, device: .watch))
}

@Test func onlyConfirmedMicrophonesShowAsRecordingOrPaused() {
    let local = UUID()
    let second = UUID()
    let both = MicStatus(device: .phone, session: local, confirmed: true, paused: true,
                         other: local, otherPaused: nil, requested: true)
    #expect(both.localLabel == "iPhone paused")
    #expect(both.peerLabel == "Check Watch")
    var status = both
    status.otherPaused = false
    #expect(status.peerLabel == "Watch recording")
    status.otherPaused = true
    #expect(status.peerLabel == "Watch paused")
    status.other = second
    #expect(status.peerLabel == "Separate Watch session")
    status.confirmed = false
    status.paused = false
    #expect(status.localLabel == "Starting iPhone…")
}
