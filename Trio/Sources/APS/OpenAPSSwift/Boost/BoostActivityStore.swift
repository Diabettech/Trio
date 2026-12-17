import Foundation

/// Latest activity/sleep reading derived from HealthKit, written by `BoostActivityMonitor`
/// and read at decision time by `BoostV5Adapter`. Decoupled via a small persisted snapshot
/// so the (synchronous) determine-basal path never blocks on an async HealthKit query.
/// Carries the derived V5 context (exercise / post-exercise / asleep) plus the sleep and
/// post-exercise machine states so the monitor can advance them cycle-to-cycle.
struct BoostActivitySnapshot: Codable, Sendable {
    var steps30min: Double
    // 60-min step total — the steps-based sleep-in (lie-in) backstop reads this (2026-07-02). Optional
    // so snapshots persisted before this field decode (missing → nil, treated as no step data).
    var steps60min: Double? = nil
    var latestHeartRate: Double // most recent HR sample (bpm), 0 if none
    var restingHeartRate: Double // Apple's resting HR baseline (bpm), 0 if unavailable

    // Derived V5 context
    var exerciseActive: Bool
    var inPostExerciseWindow: Bool
    var asleep: Bool
    var exerciseState: String // ExerciseState rawValue (telemetry)
    var profilePercent: Double // would-apply profile % from activity classification
    var targetBgMgdl: Double? // would-apply activity target (nil = no change)

    var lastExerciseAt: Date?

    // Persisted machine states (advanced by the monitor each refresh)
    var sleepState: SleepDetectorState?
    var recoveryState: RecoveryState?

    // Activity-load source abstraction (2026-06-28, SHADOW telemetry — not applied to dosing).
    // All optional so older persisted snapshots decode (missing keys → nil).
    var stepSource: String? = nil // auto-resolved active step source: appleWatch|garmin|hk:x|iphone
    var stepSourceStates: String? = nil // per-source freshness+coverage, best-trust first: "src(f,Nd)"
    var activityBaselineSteps: Double? = nil // bridged-window median (in active source's units)
    var activityRatio: Double? = nil // decay-weighted recent load ÷ baseline
    var activityWouldDeltaIsfPct: Double? = nil // signed: + raise ISF (activity) / − lower (inactivity)
    var activityIntradayDeltaIsfPct: Double? = nil // raise-only would-ΔISF from intraday pace
    var activityBridge: String? = nil // donors bridging the baseline window (+"(raw)" if uncalibrated)
    var hrSource: String? = nil // live HR source: appleWatch|garmin|hk:x, nil if feed died
    var hrSourceStates: String? = nil // per-source "src(fresh,count,ageMin)"

    // When the sleep detector last left SLEEPING by its clock boundary (wakeReason "boundary"),
    // epoch-ms. Read through `BoostGate.sleepSignals` to hold the sleep exclusions for one
    // hysteresis period (AAPS a33752c9aa #18). Optional so older snapshots decode; nil = no hold,
    // which is the behaviour before 2026-10-08.
    var lastSleepBoundaryExitMs: Double? = nil
    // The detector's effective (learned, later-only) night end in minutes of day; the lie-in window
    // starts here (AAPS Boost 6.3.0). nil in older snapshots, which fall back to the configured end.
    var effectiveNightEndMin: Int? = nil
    // Whether this refresh read the steps (AAPS StepFeed.available). False on a locked iPhone, where
    // 0 steps is not evidence of lying in. nil in older snapshots, read as available.
    var stepsAvailable: Bool?
    // Which source fed the sleep detector's watch series ("watch" or "health"), so a change of source
    // can start its samples empty. nil in older snapshots, which never reset.
    var detectorWatchSeries: String?

    var updatedAt: Date

    /// Whether the snapshot says anything about `now`: written within 30 minutes of it, either side. One dated well
    /// after `now` is no more evidence than an old one. Before 15 December 2026 only age was checked, so any
    /// snapshot dated after the clock counted as fresh: the hosted tests, which run on a fixed earlier clock, read
    /// the simulator's own SLEEPING snapshot at night and failed (REVIEW.md). The loop refreshes the snapshot
    /// before each determination and waits up to 5 s for it, so there it is seconds old under either rule
    /// unless refreshes have been failing to finish.
    func isFresh(at now: Date) -> Bool {
        abs(now.timeIntervalSince(updatedAt)) <= 1800
    }
}

final class BoostActivityStore: @unchecked Sendable {
    static let shared = BoostActivityStore()

    /// When the person last got up: steps that cleared the lie-in, or a wake the detector confirmed on steps
    /// or HR plus steps. Stored, as AAPS 6.4.3 stores boost_last_genuine_wake_ms, so a restart after the
    /// wake does not bring the morning lie-in back.
    private static let lastGenuineWakeKey = "boost.lastGenuineWakeMs"
    static var lastGenuineWakeMs: Double {
        get { UserDefaults.standard.double(forKey: lastGenuineWakeKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastGenuineWakeKey) }
    }

    /// When Boost last set its own post-exercise recovery temp target, in ms (AAPS boostRecoveryTtStartMs). Stored,
    /// by the owner's decision of 15 December 2026, where AAPS keeps it in memory: iOS restarts the app far more
    /// often, and a restart would otherwise read Boost's own target as the person's and switch Boost off.
    private static let recoveryTtStartKey = "boost.recoveryTtStartMs"
    static var boostRecoveryTtStartMs: Double {
        get { UserDefaults.standard.double(forKey: recoveryTtStartKey) }
        set { UserDefaults.standard.set(newValue, forKey: recoveryTtStartKey) }
    }

    /// The wakes that end a lie-in (AAPS StepFeed GENUINE_STEP_WAKES). A resume burst alone does not
    /// count: a burst with no steps is the false awake the failsafe exists for.
    static let genuineStepWakes: Set<String> = ["steps", "hr_steps", "pw_steps", "pw_hr_steps"]

    private let key = "boost_activity_snapshot_v2"
    private let lock = NSLock()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// What the last real loop cycle gave the sleep detector's next evaluation: V1's meal-model score (AAPS
    /// lastMlMealLikely, which holds off sleep at 0.30 or above) and the glucose cadence in minutes. In
    /// memory only, so both are nil after a restart, as in AAPS.
    private var loopSignalsValue: (mlMealLikely: Double?, cadenceMinutes: Double?) = (nil, nil)
    var loopSignals: (mlMealLikely: Double?, cadenceMinutes: Double?) {
        get {
            lock.lock()
            defer { lock.unlock() }
            return loopSignalsValue
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            loopSignalsValue = newValue
        }
    }

    var snapshot: BoostActivitySnapshot? {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = defaults.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(BoostActivitySnapshot.self, from: data)
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            if let value = newValue, let data = try? JSONEncoder().encode(value) {
                defaults.set(data, forKey: key)
            } else if newValue == nil {
                // nil clears it; before, nil was ignored and a stored snapshot could not be removed.
                defaults.removeObject(forKey: key)
            }
        }
    }

    /// The classifier's activity profile %, which applies only while no override percentage other than 100
    /// runs: AAPS's classifier changes the profile only with the profile switch at 100%, and an override's
    /// percentage is Trio's profile switch. Until 16 December 2026 Trio stacked the two. `snapshot` is the
    /// fresh snapshot, or nil.
    static func activityProfilePercent(_ snapshot: BoostActivitySnapshot?, _ variables: TrioCustomOrefVariables) -> Double {
        if variables.useOverride, variables.overridePercentage != 100 { return 100 }
        return snapshot?.profilePercent ?? 100
    }

    /// AAPS's profileSwitch, the percentage Boost applies on top of the profile it is given: the override's
    /// percentage while one other than 100 runs, else the activity percentage. The profile Boost reads is
    /// already scaled by the override, so the percentage bites twice on ISF and basal (a 50% override gives
    /// the engine a quarter of the profile basal) and it scales Boost Scale and the percent scale. This is
    /// deliberate in AAPS (the owner's decision of 8 November 2026): the percentage says the person is more
    /// or less resistant, and Boost's own rules follow it. Until 16 December 2026 Trio applied it once.
    static func dosingProfilePercent(_ snapshot: BoostActivitySnapshot?, _ variables: TrioCustomOrefVariables) -> Double {
        if variables.useOverride, variables.overridePercentage != 100 {
            return Double(truncating: variables.overridePercentage as NSNumber)
        }
        return snapshot?.profilePercent ?? 100
    }

    /// V5 context flags for the adapter, guarding on freshness (`isFresh`). Stale → all false.
    func flags(now: Date) -> (exerciseActive: Bool, inPostExerciseWindow: Bool, asleep: Bool) {
        guard let snap = snapshot, snap.isFresh(at: now) else {
            return (false, false, false)
        }
        return (snap.exerciseActive, snap.inPostExerciseWindow, snap.asleep)
    }

    /// The detector's state from a fresh (`isFresh`) snapshot, and the last boundary exit. Stale or
    /// missing → AWAKE and no exit, the same staleness convention as `flags(now:)`.
    func sleep(now: Date) -> (state: SleepState, lastBoundaryExitMs: Double?) {
        guard let snap = snapshot, snap.isFresh(at: now) else { return (.awake, nil) }
        return (snap.sleepState?.state ?? .awake, snap.lastSleepBoundaryExitMs)
    }
}

/// Persists the 28-day `SleepHistoryTracker.History` (AAPS `StringKey.ApsBoostSleepHistory`).
/// `BoostActivityMonitor` records sleep/wake transitions into it and reads the learned
/// aggregate (night window + resting HR) to feed the sleep detector. UserDefaults-backed,
/// lock-guarded; stored as the serialized JSON string.
enum BoostSleepHistoryStore {
    private static let key = "boost_sleep_history_v1"
    private static let lock = NSLock()
    private static let defaults = UserDefaults.standard

    static func load() -> SleepHistoryTracker.History {
        lock.lock()
        defer { lock.unlock() }
        return SleepHistoryTracker.deserialize(defaults.string(forKey: key) ?? "")
    }

    static func save(_ history: SleepHistoryTracker.History) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(SleepHistoryTracker.serialize(history), forKey: key)
    }
}

extension BoostActivitySnapshot {
    /// The heart rate and steps Boost last read and what they changed, one line each, for the loop-status
    /// sheet. `activityPct` is the percentage the cycle applied (its record's `isf.activityPct`), nil without one;
    /// `dosing` is whether that cycle was in active mode, since in shadow the meal detector does not dose.
    func displayLines(activityPct: Double?, dosing: Bool) -> [String] {
        let hr = latestHeartRate > 0 ? "\(Int(latestHeartRate.rounded())) bpm" : "no recent reading"
        let resting = restingHeartRate > 0 ? ", resting \(Int(restingHeartRate.rounded()))" : ""
        var lines = ["Heart rate: \(hr)\(resting)" + (hrSource.map { " (\($0))" } ?? "")]
        if stepsAvailable == false {
            lines.append("Steps: unavailable (Health could not be read, usually a locked phone)")
        } else {
            let last60 = steps60min.map { ", \(Int($0)) in 60 min" } ?? ""
            lines.append("Steps: \(Int(steps30min)) in 30 min\(last60)" + (stepSource.map { " (\($0))" } ?? ""))
        }

        var state: String
        switch exerciseState {
        case "active": state = "active"
        case "inactive": state = "inactive (few steps)"
        case "vigorousAerobic": state = "vigorous exercise"
        case "moderateAerobic": state = "moderate exercise"
        case "lightAerobic": state = "light exercise"
        case "resistance": state = "resistance exercise"
        case "stress": state = "stress (heart rate up without exercise)"
        case "resting": state = "resting"
        case "hrElevated": state = "heart rate up with few steps"
        case "hrUnavailable": state = "no usable heart rate"
        case "stepsUnknown": state = "steps unknown"
        default: state = "normal"
        }
        if asleep { state += ", asleep" }
        if inPostExerciseWindow, !exerciseActive { state += ", after exercise" }
        lines.append("Activity: \(state)")

        var effects: [String] = []
        if let pct = activityPct, abs(pct - 100) >= 0.5 {
            let shown = Int(pct.rounded())
            effects
                .append(pct > 100 ? "insulin raised to \(shown)% for low activity" : "insulin lowered to \(shown)% for activity")
        }
        // MealHypothesis drops the not-exercising term and the fast confirm while exercising.
        if exerciseActive, dosing { effects.append("meal detection held back while exercising") }
        // Without the cycle's record the applied percentage is unknown, so say nothing rather than "no change".
        if activityPct != nil || !effects.isEmpty {
            lines.append("Effect: " + (effects.isEmpty ? "no change to insulin" : effects.joined(separator: "; ")))
        }
        return lines
    }
}
