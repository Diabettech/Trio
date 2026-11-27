import Foundation
import Testing
@testable import Trio

/// The step-based lie-in reads 0 steps in the last hour as a person still in bed. A locked iPhone
/// also reads 0, so the lie-in needs the steps to have been read (AAPS StepFeed.sleepInActive).
@Suite("BoostLieInStepFeedTests", .serialized) struct BoostLieInStepFeedTests {
    /// A snapshot 10 minutes into the lie-in with no steps in the last hour.
    private func snapshot(now: Date, stepsAvailable: Bool?) -> BoostActivitySnapshot {
        let minute = Calendar.current.component(.hour, from: now) * 60 + Calendar.current.component(.minute, from: now)
        return BoostActivitySnapshot(
            steps30min: 0, steps60min: 0, latestHeartRate: 0, restingHeartRate: 0,
            exerciseActive: false, inPostExerciseWindow: false, asleep: false,
            exerciseState: "normal", profilePercent: 100, targetBgMgdl: nil,
            effectiveNightEndMin: (minute - 10 + 1440) % 1440,
            stepsAvailable: stepsAvailable,
            updatedAt: now
        )
    }

    private func lieIn(stepsAvailable: Bool?) -> Bool {
        let now = Date()
        let saved = BoostActivityStore.shared.snapshot
        let savedWake = BoostActivityStore.lastGenuineWakeMs
        defer {
            BoostActivityStore.shared.snapshot = saved
            BoostActivityStore.lastGenuineWakeMs = savedWake
        }
        BoostActivityStore.lastGenuineWakeMs = 0
        BoostActivityStore.shared.snapshot = snapshot(now: now, stepsAvailable: stepsAvailable)
        return BoostV5Adapter.sleepInActive(preferences: Preferences(), clock: now)
    }

    @Test("No steps read in the lie-in window is a lie-in") func readStepsLieIn() {
        #expect(lieIn(stepsAvailable: true))
    }

    @Test("Unread steps are not a lie-in") func unreadStepsAreNotALieIn() {
        #expect(!lieIn(stepsAvailable: false))
    }

    @Test("A snapshot from before the field reads as available") func olderSnapshot() {
        #expect(lieIn(stepsAvailable: nil))
    }
}
