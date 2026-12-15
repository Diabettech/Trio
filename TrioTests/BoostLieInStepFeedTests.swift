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

    @Test("A snapshot is fresh within 30 minutes either side of the clock, and nil clears it") func freshness() throws {
        // A store of its own, so the host app's monitor and other suites cannot write between a set and a read.
        let suite = "BoostLieInStepFeedTests.freshness"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoostActivityStore(defaults: defaults)
        let now = Date()
        var snap = snapshot(now: now, stepsAvailable: true)
        snap.asleep = true
        func asleep(writtenAt offset: TimeInterval) -> Bool {
            snap.updatedAt = now.addingTimeInterval(offset)
            store.snapshot = snap
            return store.flags(now: now).asleep
        }
        #expect(asleep(writtenAt: -29 * 60))
        #expect(!asleep(writtenAt: -31 * 60))
        // The hosted tests run on a fixed earlier clock: the simulator's own snapshot, dated after it, is not fresh.
        #expect(asleep(writtenAt: 29 * 60))
        #expect(!asleep(writtenAt: 31 * 60))
        store.snapshot = nil
        #expect(store.snapshot == nil)
    }
}
