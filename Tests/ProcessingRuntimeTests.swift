import Foundation
import Testing
@testable import WaxJotCore

@Suite("Screen lock and processing eligibility")
struct ProcessingRuntimeTests {
    let now = Date(timeIntervalSince1970: 1_000)
    let account = UUID()
    let site = UUID()

    private func setup(linked: Bool = true, auto: Bool = true) -> ProcessingSetup {
        ProcessingSetup(voice: .astra, notes: .plan,
            origin: URL(string: "https://test.example.chatgpt.site"),
            account: linked ? account : nil, automaticSince: auto ? now : nil, siteID: site)
    }

    private func fresh() -> Meeting {
        let track = RecordingTrack(id: UUID(), mic: .watch, started: now, duration: 95, fileName: "watch.aac")
        return Meeting(title: "Fixture", started: now, tracks: [track], pendingWork: .transcribe(nil))
    }

    @Test func watchTimingTestsStayLocalAcrossInstallVariantsEvenAfterLateDelivery() {
        let access = setup()
        var file = fresh()
        #expect(access.permits(file))
        for raw in ["A60D5176-7DFB-4452-88B8-FC386C7F8C82",  // pre-intent delivery
                    "A9AE16B6-466A-4179-B3C9-BD5D7F930FCB", "949E08F3-B381-42A3-8DAD-1BD45DCD52F6",
                    "B8605A55-E0ED-4F7D-856A-A3FDF135C34F"] {
            file.id = UUID(uuidString: raw)!
            #expect(!access.permits(file))
            #expect(!access.mayProcessOffscreen(file, activeAccount: account))
            #expect(!file.canStartCloudJob(setup: access.id, since: now))
        }
    }

    @Test func anUnlockedScreenAndAnOSWindowAreSeparatePermissions() {
        let access = setup()
        var audio = fresh()
        #expect(access.mayProcessOffscreen(audio, activeAccount: account))
        #expect(!access.mayProcessOffscreen(audio, activeAccount: nil))
        #expect(!access.mayProcessOffscreen(audio, activeAccount: UUID()))
        audio.remoteJob = RemoteJob(setup: access.id)
        #expect(!setup().mayProcessOffscreen(audio, activeAccount: account))
        audio.remoteJob?.waitingForReply = true
        #expect(!access.mayProcessOffscreen(audio, activeAccount: account))
        audio.remoteJob?.waitingForReply = false
        #expect(access.mayProcessOffscreen(audio, activeAccount: account))
        audio.pendingWork = nil
        #expect(!access.mayProcessOffscreen(audio, activeAccount: account))
    }

    @Test func pairingAloneNeverApprovesNotesOrManualRecordings() {
        let access = setup(linked: false, auto: false)
        var job = fresh()
        #expect(!access.mayProcessOffscreen(job, activeAccount: nil))
        job.remoteJob = RemoteJob(setup: access.id, automatic: false)
        #expect(access.mayProcessOffscreen(job, activeAccount: nil))
        job.tracks = []
        job.pendingWork = .notes
        job.transcript = [Quote(offset: 0, text: "Do not share without an account.")]
        #expect(!access.mayProcessOffscreen(job, activeAccount: nil))
        #expect(!access.mayProcessOffscreen(job, activeAccount: account))
        let linked = setup()
        #expect(!linked.mayProcessOffscreen(job, activeAccount: account))
        job.remoteJob = RemoteJob(setup: linked.id)
        #expect(linked.mayProcessOffscreen(job, activeAccount: account))
        job.remoteJob?.waitingForReply = true
        #expect(!linked.mayProcessOffscreen(job, activeAccount: account))
    }

    @Test func neverScheduleLocalAnalysisOrEmptyInput() {
        let local = ProcessingSetup(voice: .offline, notes: .offline)
        let access = setup()
        var job = fresh()
        #expect(!local.mayProcessOffscreen(job, activeAccount: nil))
        job.tracks = []
        #expect(!access.mayProcessOffscreen(job, activeAccount: account))
        job.remoteJob = RemoteJob(setup: access.id)
        job.pendingWork = .notes
        #expect(!access.mayProcessOffscreen(job, activeAccount: account))
    }

    @Test func upgradeKeepsExistingChoicesAndNeverAdoptsAnotherApproval() throws {
        let existing = setup()
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(existing)) as? [String: Any])
        fields.removeValue(forKey: "selection")
        let prior = try JSONDecoder().decode(ProcessingSetup.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(prior.valid && prior.id == existing.id)
        #expect(prior.automaticSince == now && prior.account == account && prior.siteID == site)
        #expect(prior.voice == .astra && prior.audioEffort == .low)
        #expect(prior.notes == .plan && prior.notesModel == AstraTransport.model && prior.notesEffort == .medium)
        let changed = ProcessingSetup(voice: .transcribe, notes: .plan, origin: prior.origin, account: account,
            automaticSince: now, siteID: site, automaticAstraHours: 12, audioEffort: .max,
            notesModel: "text-fixture", notesEffort: .high, notesDisplayName: "Fixture")
        let saved = try JSONDecoder().decode(ProcessingSetup.self, from: JSONEncoder().encode(changed))
        #expect(saved.valid && saved.id != prior.id && saved.automaticAstraHours == 12)
        #expect(saved.notesModelName == "Fixture" && saved.notesEffort == .high)
        #expect(saved.audioDescription == "GPT-Transcribe")
        var job = fresh()
        job.remoteJob = RemoteJob(setup: prior.id)
        #expect(!saved.permits(job))
        job.remoteJob = RemoteJob(setup: saved.id)
        job.transcript = [Quote(offset: 0, text: "Ready")]
        job.pendingWork = .notes
        #expect(saved.mayProcessOffscreen(job, activeAccount: account))
        job.remoteJob?.source = job.tracks.first?.id
        #expect(!saved.mayProcessOffscreen(job, activeAccount: account))
        let invalid = ProcessingSetup(voice: .astra, notes: .project, origin: prior.origin, siteID: site)
        #expect(!invalid.valid)
    }
}
