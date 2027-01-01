import Foundation
import Testing
@testable import WaxJotCore

@Test func recordingBudgetPreservesSpaceToFinalizeTheSession() {
    let enough = RecordingBudget(available: 153_600_000)
    #expect(enough.canBegin)
    #expect(enough.fits(4 * 3600))
    #expect(!enough.fits(4 * 3600 + 1))
    let reserve = RecordingBudget(available: 24_000_000)
    #expect(!reserve.canBegin)
    #expect(reserve.mustFinish)
    let unknown = RecordingBudget(available: nil)
    #expect(unknown.canBegin)
    #expect(!unknown.mustFinish)
    #expect(unknown.seconds == nil)
    #expect(RecordingBudget(available: 0).seconds == 0)
}
