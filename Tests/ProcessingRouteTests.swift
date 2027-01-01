import Foundation
import Testing
@testable import WaxJotCore

@Suite("Processing approval and private Site pairing")
struct ProcessingRouteTests {
    let site = UUID()
    let origin = URL(string: "https://audio.example.chatgpt.site")!

    @Test func pairingBlocksLegacyAutomaticRelayAndPlanOnlyRoutes() {
        let relay = URL(string: "https://relay.invalid")!
        let token = "wj_" + String(repeating: "A", count: 43)
        let approved = [
            ProcessingSetup(voice: .astra, notes: .project, origin: relay, pairingToken: token,
                            automaticSince: .now),
            ProcessingSetup(voice: .offline, notes: .project, origin: relay, pairingToken: token,
                            automaticSince: .now),
            ProcessingSetup(voice: .transcribe, notes: .plan, origin: relay, pairingToken: token,
                            account: UUID(), automaticSince: .now),
            ProcessingSetup(voice: .offline, notes: .plan, account: UUID(), automaticSince: .now)
        ]
        for setup in approved {
            #expect(setup.valid && setup.automatic)
            #expect(setup.matchesRoute(pairedID: nil, pairedOrigin: nil))
            #expect(!setup.matchesRoute(pairedID: site, pairedOrigin: origin))
            #expect(!setup.matchesRoute(pairedID: site, pairedOrigin: nil))
            #expect(!setup.matchesRoute(pairedID: nil, pairedOrigin: origin))
        }
    }

    @Test func onlyTheApprovedSiteAndPairingMatchAfterRelaunch() throws {
        for account in [UUID(), nil] {
            let setup = ProcessingSetup(voice: .astra, notes: .plan, origin: origin, account: account,
                                        automaticSince: .now, siteID: site)
            let restored = try JSONDecoder().decode(ProcessingSetup.self, from: JSONEncoder().encode(setup))
            #expect(restored.valid && restored.id == setup.id)
            #expect(restored.matchesRoute(pairedID: site, pairedOrigin: origin))
            #expect(!restored.matchesRoute(pairedID: UUID(), pairedOrigin: origin))
            #expect(!restored.matchesRoute(pairedID: site, pairedOrigin: URL(string: "https://new.example.chatgpt.site")))
            #expect(!restored.matchesRoute(pairedID: nil, pairedOrigin: nil))
        }
    }

    @Test func entirelyLocalProcessingMayContinueAfterPairing() {
        let offline = ProcessingSetup(voice: .offline, notes: .offline)
        #expect(offline.matchesRoute(pairedID: nil, pairedOrigin: nil))
        #expect(offline.matchesRoute(pairedID: site, pairedOrigin: origin))
    }

    @Test func turningOffAutomaticProcessingKeepsTheConnectionAndWithdrawsOldApprovals() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let track = RecordingTrack(id: UUID(), mic: .watch, started: start, duration: 30, fileName: "watch.aac")
        let recording = Meeting(title: "Local test", started: start, tracks: [track], pendingWork: .transcribe(nil))
        let approvals = [
            ProcessingSetup(voice: .astra, notes: .plan, origin: origin, account: UUID(),
                            automaticSince: start, siteID: site, automaticAstraHours: 20, audioEffort: .high,
                            notesModel: "custom-text", notesEffort: .high, notesDisplayName: "Test model"),
            ProcessingSetup(voice: .transcribe, notes: .plan, origin: origin, automaticSince: start, siteID: site),
            ProcessingSetup(voice: .astra, notes: .project, origin: URL(string: "https://relay.invalid"),
                            pairingToken: "wj_" + String(repeating: "A", count: 43), automaticSince: start),
            ProcessingSetup(voice: .offline, notes: .plan, account: UUID(), automaticSince: start)
        ]
        for current in approvals {
            #expect(current.permits(recording))
            let updated = try #require(current.requiringConfirmation())
            let saved = try JSONDecoder().decode(ProcessingSetup.self, from: JSONEncoder().encode(updated))
            #expect(saved.id != current.id && saved.valid && !saved.automatic && saved.automaticAstraHours == nil)
            #expect(saved.origin == current.origin && saved.siteID == current.siteID && saved.account == current.account)
            #expect(saved.pairingToken == current.pairingToken && saved.voice == current.voice && saved.notes == current.notes)
            #expect(saved.audioDescription == current.audioDescription && saved.notesDescription == current.notesDescription)
            #expect(saved.notesModel == current.notesModel)
            #expect(!saved.permits(recording))
            #expect(saved.requiringConfirmation() == nil)
            var pending = recording
            pending.remoteJob = RemoteJob(setup: current.id, automatic: true)
            #expect(!saved.permits(pending))
            pending.transcript = [Quote(offset: 1, text: "Do not send")]
            pending.pendingWork = .notes
            #expect(!saved.permits(pending))
            #expect(!saved.mayProcessOffscreen(pending, activeAccount: current.account))
            var manual = recording
            manual.remoteJob = RemoteJob(setup: saved.id, automatic: false)
            #expect(saved.permits(manual))
        }
    }
}
