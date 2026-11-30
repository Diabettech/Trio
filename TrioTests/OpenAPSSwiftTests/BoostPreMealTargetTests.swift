import Foundation
import Testing
@testable import Trio

/// What the determination passes to the pre-meal target's block (C13 in the AAPS case series). The
/// rule itself is MealTimeLearner.preMealTargetBlock in BoostV5Core; these tests check that Trio
/// hands it an override target and the post-exercise recovery window, which it did not before
/// 30 November 2026, so a person's override target was replaced by 72 mg/dL and the target applied
/// during recovery, where AAPS withholds it.
@Suite("Boost pre-meal target inputs", .serialized) struct BoostPreMealTargetTests {
    /// 12:00 local on a fixed day, 50 minutes before a meal learned at 12:50 on the six days before.
    private let now: Date = {
        let day = Date(timeIntervalSince1970: 1_792_000_000)
        // a day with no clock change, so local noon is twelve hours after midnight
        return Calendar.current.startOfDay(for: day).addingTimeInterval(12 * 3600)
    }()

    private func stores() throws -> (BoostActivityStore, BoostMealTimeStore) {
        // one fixed suite, cleared before each test, so runs leave nothing behind but the last
        let suite = "BoostPreMealTargetTests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let meals = BoostMealTimeStore(defaults: defaults)
        for day in 1 ... 6 {
            meals.recordConfirmed(at: now.addingTimeInterval(Double(-day * 86400 + 50 * 60)))
        }
        return (BoostActivityStore(defaults: defaults), meals)
    }

    private func preferences(postExercise: Bool = false) -> Preferences {
        var p = Preferences()
        p.boostMode = .active
        p.boostV6PreMealEnabled = true
        p.boostPostExerciseEnabled = postExercise
        return p
    }

    private func variables(useOverride: Bool, overrideTarget: Decimal) -> TrioCustomOrefVariables {
        TrioCustomOrefVariables(
            average_total_data: 0, weightedAverage: 0, currentTDD: 0, past2hoursAverage: 0, date: now,
            overridePercentage: 100, useOverride: useOverride, duration: 0, unlimited: true,
            overrideTarget: overrideTarget, smbIsOff: false, advancedSettings: false, isfAndCr: false, isf: false,
            cr: false, smbIsScheduledOff: false, start: 0, end: 0, smbMinutes: 30, uamMinutes: 30
        )
    }

    private func snapshot(recoveryEndMs: Double) -> BoostActivitySnapshot {
        BoostActivitySnapshot(
            steps30min: 0, latestHeartRate: 0, restingHeartRate: 0, exerciseActive: false,
            inPostExerciseWindow: true, asleep: false, exerciseState: "normal", profilePercent: 100,
            targetBgMgdl: nil, lastExerciseAt: nil, sleepState: nil,
            recoveryState: RecoveryState(recoveryWindowEndMs: recoveryEndMs), updatedAt: now
        )
    }

    private func run(
        _ prefs: Preferences,
        _ vars: TrioCustomOrefVariables,
        activity: BoostActivityStore,
        meals: BoostMealTimeStore
    ) -> (target: Decimal?, note: String?) {
        var profile = Profile()
        profile.minBg = 100
        profile.maxBg = 100
        return DeterminationGenerator.boostPreMealTarget(
            preferences: prefs, profile: profile, trioCustomOrefVariables: vars, currentTargetGlucose: 100,
            recentLowBg45Min: 150, currentTime: now, activityStore: activity, mealTimeStore: meals
        )
    }

    @Test("Without an override or recovery the learned meal lowers the target to 72") func appliesByDefault() throws {
        let (activity, meals) = try stores()
        let r = run(preferences(), variables(useOverride: false, overrideTarget: 0), activity: activity, meals: meals)
        #expect(r.target == 72)
    }

    @Test("An override with its own target keeps that target") func overrideTargetBlocks() throws {
        let (activity, meals) = try stores()
        let r = run(preferences(), variables(useOverride: true, overrideTarget: 140), activity: activity, meals: meals)
        #expect(r.target == nil)
        #expect(r.note?.contains("override target") == true)
    }

    @Test("An override without a target does not block") func overrideWithoutTarget() throws {
        let (activity, meals) = try stores()
        let r = run(preferences(), variables(useOverride: true, overrideTarget: 0), activity: activity, meals: meals)
        #expect(r.target == 72)
    }

    @Test("Inside the post-exercise recovery window the target is withheld") func recoveryBlocks() throws {
        let (activity, meals) = try stores()
        activity.snapshot = snapshot(recoveryEndMs: now.timeIntervalSince1970 * 1000 + 3_600_000)
        let r = run(
            preferences(postExercise: true),
            variables(useOverride: false, overrideTarget: 0),
            activity: activity,
            meals: meals
        )
        #expect(r.target == nil)
        #expect(r.note?.contains("recovery") == true)
    }

    @Test("After the recovery window, or with recovery switched off, the target applies") func recoveryOver() throws {
        let (activity, meals) = try stores()
        activity.snapshot = snapshot(recoveryEndMs: now.timeIntervalSince1970 * 1000 - 60000)
        #expect(
            run(
                preferences(postExercise: true),
                variables(useOverride: false, overrideTarget: 0),
                activity: activity,
                meals: meals
            )
            .target == 72
        )
        activity.snapshot = snapshot(recoveryEndMs: now.timeIntervalSince1970 * 1000 + 3_600_000)
        #expect(
            run(
                preferences(postExercise: false),
                variables(useOverride: false, overrideTarget: 0),
                activity: activity,
                meals: meals
            )
            .target == 72
        )
    }
}
