import Foundation
import HealthKit
import os
import Swinject

/// Reads step + heart-rate activity from HealthKit and publishes a `BoostActivitySnapshot`
/// for the Boost V5 engine's context (exercise / post-exercise / asleep). The loop refreshes it
/// once per cycle, as AAPS runs its detector on each loop, and an initial refresh runs at launch.
/// Inert until the user grants Health read access (queries silently return nothing).
///
/// Until 17 December 2026 HealthKit observer queries on steps and heart rate also called `refresh`.
/// In a tester's log of 16 December they called it 3,273 times in two minutes while the iPhone was
/// locked, and a loop waiting behind queued refreshes took 255 s (REVIEW.md).
///
/// Each refresh runs the ported sensing modules: ActivityClassifier (step buckets + HR),
/// SleepStateDetector, and PostExerciseRecovery — advancing the latter two machines from the
/// previous snapshot's persisted state. Thresholds/windows use AAPS defaults until the Boost
/// settings tree lands. Sleep + post-exercise are enabled here (they steer V5 conservatively:
/// no fast-carb overnight, reduced budget post-exercise); both become user settings later.
protocol BoostActivityMonitor {
    /// Returns when the snapshot is written. A caller that must not wait bounds it with `answer(within:else:_:)`.
    func refresh() async
    func requestAuthorization()
}

final class BaseBoostActivityMonitor: BoostActivityMonitor, Injectable {
    @Injected() private var healthKitStore: HKHealthStore!
    @Injected() private var storage: FileStorage!
    @Injected() private var watchActivityStorage: WatchActivityStorage! // swiftlint:disable:this implicitly_unwrapped_optional - Swinject @Injected, as every injected property here
    @Injected() private var tempTargetsStorage: TempTargetsStorage! // swiftlint:disable:this implicitly_unwrapped_optional - Swinject @Injected, as every injected property here
    @Injected() private var overrideStorage: OverrideStorage! // swiftlint:disable:this implicitly_unwrapped_optional - Swinject @Injected, as every injected property here

    /// Watch steps whose newest minute is older than this are unavailable, as a locked iPhone is for
    /// Health. The G7 sensor wakes the watch about every 5 minutes and the newest complete minute is up
    /// to 1 minute old then, so this allows one missed wake.
    static let watchMaxStepAge: TimeInterval = 10 * 60
    /// How long the watch keeps the sleep detector's watch series and counts for the lie-in after its
    /// newest minute (AAPS WearStepSource.RESOLVE_GRACE_MS and StepFeed.availableForLieIn).
    static let watchResolveGrace: TimeInterval = 30 * 60

    /// Seconds one HealthKit or pedometer read may take before it counts as failed, which the refresh already
    /// handles as it does a locked iPhone. Refreshes run one at a time, so a read that never answered would
    /// hold every later refresh. A modelling choice: reads took under 0.1 s in the logs seen so far. A refresh
    /// in which every read times out takes up to about 36 s, since the pedometer's five reads run in turn.
    static let readLimit: TimeInterval = 3

    // Serialize refreshes. The launch, Health-permission and loop refreshes each
    // call refresh() on their own Task; without serialization two concurrent runs read the
    // same previous snapshot, advance the sleep/recovery state machines independently, and
    // the last writer wins — silently dropping a machine transition. Chaining each refresh
    // after the previous one makes the prev-read → step → snapshot-write atomic. The lock
    // only guards the brief chain swap, never an `await`.
    private let refreshLock = NSLock()
    private var refreshChain: Task<Void, Never>?
    // Whether any valid HR arrived in the last day (AAPS Boost 6.3.3). Touched only inside the
    // serialized performRefresh; the day's query runs at most every 30 min.
    private var hrFeedCheckedAt: Date = .distantPast
    private var hrFeedPresentCached = true

    /// Whether the phone pedometer, the Apple Watch and the Garmin face reach dosing (steps and heart rate).
    static let extraStepFeedsDose = true

    private var stepType: HKQuantityType? { HKObjectType.quantityType(forIdentifier: .stepCount) }
    private var hrType: HKQuantityType? { HKObjectType.quantityType(forIdentifier: .heartRate) }
    private var restingHRType: HKQuantityType? { HKObjectType.quantityType(forIdentifier: .restingHeartRate) }
    private var bpmUnit: HKUnit { HKUnit.count().unitDivided(by: .minute()) }

    private func d(_ v: Decimal) -> Double { (v as NSDecimalNumber).doubleValue }

    /// Clamp a learned minute-of-day to within the band around the configured minute-of-day.
    /// Delegates to `SleepHistoryTracker`, which owns the learned aggregate and is where the
    /// behaviour is unit-tested.
    static func clampToConfiguredBand(
        _ learned: Int?,
        _ configured: Int,
        bandMin: Int = SleepHistoryTracker.learnedWindowBandMin,
        allowEarlier: Bool = true
    ) -> Int {
        SleepHistoryTracker.clampToConfiguredBand(
            learned: learned, configured: configured, bandMin: bandMin, allowEarlier: allowEarlier
        )
    }

    init(resolver: Resolver) {
        injectServices(resolver)
        guard HKHealthStore.isHealthDataAvailable() else { return }
        // Builds before 17 December 2026 registered hourly background delivery for the observers; it persists
        // across launches until disabled.
        for type in [stepType, hrType].compactMap({ $0 }) {
            healthKitStore.disableBackgroundDelivery(for: type) { _, _ in }
        }
        Task { await refresh() }
        debug(.healthKit, "BoostActivityMonitor did create")
    }

    /// The running override's target in mg/dL, as the loop reads it (the newest enabled override; 0 and 6 mean it
    /// sets no target), or nil. A failed read gives nil, which leaves the raise to the other rules.
    private func activeOverrideTargetMgdl() async -> Double? {
        guard let id = (try? await overrideStorage.fetchLatestActiveOverride()) ?? nil else { return nil }
        let context = CoreDataStack.shared.newTaskContext()
        return await context.perform {
            guard let override = try? context.existingObject(with: id) as? OverrideStored, override.enabled,
                  let target = override.target?.doubleValue, target != 0, target != 6 else { return nil }
            return target
        }
    }

    /// Sets Boost's post-exercise recovery temp target through the same store and file the Adjustments screen uses,
    /// and stores its start so the loop can tell it from one the person sets later.
    private func setBoostRecoveryTarget(startMs: Double, endMs: Double, targetMgdl: Double) async {
        let overrideRunning = ((try? await overrideStorage.fetchLatestActiveOverride()) ?? nil) != nil
        guard RecoveryTarget.shouldSet(
            tempTargetRunning: BoostV5Adapter.loopTempTarget(tempTargetsStorage.recent(), now: Date()) != nil,
            overrideRunning: overrideRunning
        ) else {
            debug(.healthKit, "Boost post-exercise: a temp target or override is running, so Boost sets none")
            return
        }
        let start = Date(timeIntervalSince1970: (startMs / 1000).rounded(.down))
        let target = TempTarget(
            name: "Boost recovery",
            createdAt: start,
            targetTop: Decimal(targetMgdl.rounded()),
            targetBottom: Decimal(targetMgdl.rounded()),
            duration: Decimal(((endMs - startMs) / 60000).rounded()),
            enteredBy: TempTarget.local,
            reason: "Boost recovery",
            isPreset: false,
            enabled: true,
            halfBasalTarget: nil
        )
        do {
            try await tempTargetsStorage.storeTempTarget(tempTarget: target)
            tempTargetsStorage.saveTempTargetsToStorage([target])
            BoostActivityStore.boostRecoveryTtStartMs = start.timeIntervalSince1970 * 1000
            debug(
                .healthKit,
                "Boost post-exercise: recovery temp target \(Int(targetMgdl.rounded())) mg/dL for \(target.duration) min"
            )
        } catch {
            debug(.healthKit, "Boost post-exercise: failed to set the recovery temp target: \(error)")
        }
    }

    /// Request HealthKit READ access for Boost's activity inputs (steps, heart rate, resting HR).
    /// The reads return nothing until read access is granted, and the
    /// app otherwise only requests Health access via the separate Apple Health integration toggle —
    /// so without this, enabling Boost leaves activity / sleep / post-exercise sensing silently off.
    /// Called when the user enables Boost. Idempotent: iOS shows the prompt only until the user has
    /// made a choice, then calls back immediately. Refreshes on completion so sensing engages.
    func requestAuthorization() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        // Asks for Motion & Fitness while the app is in front, where the prompt can show.
        Task { _ = await PhonePedometerFeed.shared.read() }
        let readTypes = Set([stepType, hrType, restingHRType].compactMap { $0 })
        guard !readTypes.isEmpty else { return }
        healthKitStore.requestAuthorization(toShare: [], read: readTypes) { [weak self] success, _ in
            guard success else { return }
            Task { await self?.refresh() }
        }
    }

    func refresh() async {
        refreshLock.lock()
        let previous = refreshChain
        let task = Task { [weak self] in
            await previous?.value
            await self?.performRefresh()
        }
        refreshChain = task
        refreshLock.unlock()
        await task.value
    }

    private func performRefresh() async {
        let now = Date()
        let nowMs = now.timeIntervalSince1970 * 1000.0
        let prefs = storage.retrieve(OpenAPS.Settings.preferences, as: Preferences.self) ?? Preferences()
        // Minutes of heart rate averaged for exercise classification (AAPS ApsBoostHrWindowMinutes); AAPS
        // fetches 30 minutes for the sleep detector, and the fetch here covers whichever is longer.
        let hrWindow = Int(d(prefs.boostHrWindowMinutes))
        let hrFetchMin = Double(max(30, hrWindow))

        async let steps5Task = sumSteps(since: now.addingTimeInterval(-300), now: now)
        async let steps15Task = sumSteps(since: now.addingTimeInterval(-900), now: now)
        async let steps30Task = sumSteps(since: now.addingTimeInterval(-1800), now: now)
        async let steps60Task = sumSteps(since: now.addingTimeInterval(-3600), now: now)
        async let latestHrTask = latestQuantity(hrType, unit: bpmUnit, since: now.addingTimeInterval(-900), now: now)
        async let restingTask = latestQuantity(restingHRType, unit: bpmUnit, since: now.addingTimeInterval(-7 * 86400), now: now)
        // Raw HR samples, 30 minutes as AAPS fetches or the averaging window where that is longer: the sleep
        // detector computes its own average and freshness from them, and the exercise classifier's average
        // is the duration-weighted mean over the averaging window of the same samples (AAPS
        // HrActivityCalculator; a HealthKit statistics average until 16 December 2026).
        async let hrReadingsTask = fetchHrReadings(since: now.addingTimeInterval(-hrFetchMin * 60), now: now)

        let stepSums = await [steps5Task, steps15Task, steps30Task, steps60Task]
        // A failed read is what HealthKit returns while the iPhone is locked. The windows then read 0,
        // which is not evidence of rest, so the inactivity raise is withheld (AAPS StepFeed).
        let healthRead = !stepSums.contains(nil)
        // Three step sources, blended as AAPS blends its phone and wear feeds: each window is the largest
        // of them, so a source can only add movement, and the steps count as available when any of them
        // was read (StepFeed). Health is locked whenever the iPhone is; the iPhone's motion chip (AAPS
        // StepService) and the watch's own data, sent on each G7 sensor wake, are readable then.
        // The extra feeds dose since the 3 Dec 2026 device log: the pedometer read on all 53 locked refreshes
        // and, where Health was also read, usually agreed with it (largest gaps 65 against 47 and 176 against
        // 699, Health's coarse samples falling across the window edge). That log had no watch or Garmin data.
        let extraFeedsDose = Self.extraStepFeedsDose
        let pedometer = await PhonePedometerFeed.shared.read(now: now)
        let pedo = pedometer.windows
        // Watch windows end at its newest minute, since the minutes since the last wake are still on the
        // watch and would read as 0; a window with a missing minute or an old newest minute is nil.
        let watch: [Int?] = [5, 15, 30, 60].map {
            watchActivityStorage.stepCount(minutesEndingAtNewest: $0, now: now, maxAge: Self.watchMaxStepAge)
        }
        // Counted from the motion chip, the watch's steps are current; from its Health store (Motion &
        // Fitness off there) or an unknown source, the newest minutes can read low. They then still detect
        // activity but do not make the steps available, so a low count never raises insulin for inactivity.
        // Worn as well: a watch on its charger still wakes for the sensor and counts 0 steps.
        let watchWorn = watchActivityStorage.heartRates(since: now.addingTimeInterval(-12 * 60)).contains { $0.date <= now }
        let watchReliable = !watch.contains(nil) && watchWorn && watchActivityStorage.latestStatus()?.stepSource == "motion"
        // The Boost Garmin face, which wakes every 5 minutes whatever the iPhone does. Its steps count once
        // it is live, worn and has covered the whole hour (GarminActivityStore).
        let garmin = GarminActivityStore.shared
        let garminWindows: [Double?] = [5, 15, 30, 60].map { garmin.steps(lastMinutes: $0, nowMs: nowMs) }
        let garminUsable = !garminWindows.contains(nil)
        let blend = Self.blendSteps(
            health: stepSums, pedometer: pedo.map { $0.map(Double.init) }, watch: watch.map { $0.map(Double.init) },
            garmin: garminWindows, extraFeedsDose: extraFeedsDose,
            pedometerLive: pedometer.live, watchReliable: watchReliable, garminUsable: garminUsable
        )
        let stepsAvailable = blend.available
        let steps5 = Int(blend.windows[0])
        let steps15 = Int(blend.windows[1])
        let steps30 = blend.windows[2]
        let steps60 = Int(blend.windows[3])
        var latestHr = await latestHrTask ?? 0
        var restingHr = await restingTask ?? 0
        var hrReadings = await hrReadingsTask
        // Heart rate from the watch while Health has none (locked): each sample carries the time the
        // watch measured it, so stale values leave the windows by themselves.
        let watchHr = watchActivityStorage.heartRates(since: now.addingTimeInterval(-hrFetchMin * 60)).filter { $0.date <= now }
        // Health counts as dark with nothing in the last 30 minutes, whatever the averaging window, so an
        // older sample from a longer fetch does not stand in the way of the watch.
        let healthHrDark = !hrReadings.contains { $0.timestampMs >= nowMs - 30 * 60000 }
        if extraFeedsDose, healthHrDark, !watchHr.isEmpty {
            latestHr = watchHr.last { $0.date >= now.addingTimeInterval(-900) }?.bpm ?? 0
            hrReadings = watchHr.map {
                SleepHrReading(timestampMs: $0.date.timeIntervalSince1970 * 1000.0, beatsPerMinute: $0.bpm, durationMs: 1000.0)
            }
        }
        let garminHr = garmin.heartRate(sinceMs: nowMs - hrFetchMin * 60000, nowMs: nowMs)
        if extraFeedsDose, healthHrDark, watchHr.isEmpty, !garminHr.isEmpty {
            latestHr = garminHr.last { $0.endMs >= nowMs - 900_000 }?.value ?? 0
            hrReadings = garminHr.map { SleepHrReading(timestampMs: $0.endMs, beatsPerMinute: $0.value, durationMs: 1000.0) }
        }
        if extraFeedsDose, restingHr == 0, let watchResting = watchActivityStorage.latestRestingHeartRate(),
           now.timeIntervalSince(watchResting.date) <= 7 * 86400
        {
            restingHr = watchResting.bpm
        }
        let avgHr = SleepStateDetector.averageHr(hrReadings, nowMs: nowMs, windowMinutes: hrWindow) ?? 0

        let prev = BoostActivityStore.shared.snapshot

        // Learned sleep and heart rate (AAPS SleepHistoryTracker.aggregate), read ahead of both uses.
        let history = BoostSleepHistoryStore.load()
        let agg = SleepHistoryTracker.aggregate(history, offsetAt: { ms in
            Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: ms / 1000))) * 1000.0
        })
        // 1) Activity classification — thresholds from user settings. Resting HR is the learned daytime
        // value, else the setting, as in AAPS (hrLearnedDaytimeBpmCached ?: hrRestingBpm). Until 16 December
        // 2026 Trio took Apple Health's measured resting HR first; that value is now shown only.
        let resting = agg.daytimeHrBpm.map(Double.init) ?? d(prefs.boostHrRestingBpm)
        let thresholds = ActivityThresholds(
            steps5: Int(d(prefs.boostActivitySteps5)),
            steps15: Int(d(prefs.boostActivitySteps15)),
            steps30: Int(d(prefs.boostActivitySteps30)),
            steps60: Int(d(prefs.boostActivitySteps60)),
            activityPct: d(prefs.boostActivityPct),
            inactivitySteps: Int(d(prefs.boostInactivitySteps)),
            inactivityPct: d(prefs.boostInactivityPct),
            hrMaxBpm: Int(d(prefs.boostHrMaxBpm)),
            hrRestingBpm: Int(resting),
            hrStressDetection: prefs.boostHrStressDetection,
            hrIntegrationEnabled: prefs.boostHrIntegrationEnabled
        )
        // 2) Sleep state machine — uses the LEARNED night window + resting HR once enough
        // sessions exist (AAPS SleepHistoryTracker.aggregate → effective values feed the
        // detector; the night-mode clock window itself stays configured). Below the learning
        // threshold these fall back to the configured night window and resting HR setting.
        let configNightStart = prefs.boostNightStartMinute
        let configNightEnd = prefs.boostNightEndMinute
        // The learned window may only nudge the configured night start/end by ±BAND, and the wake
        // side trains on genuine wakes only (see SleepHistoryTracker). Together these anchor the
        // hard sleep/wake bounds to the configured times and cap how far learning can move them —
        // preventing the self-reinforcing earlier-every-night collapse. No/insufficient data →
        // effective == configured.
        // Without an HR feed the learned start may move later but not earlier: those sessions began on
        // the clock fallback, about 80 min before the configured start (AAPS Boost 6.3.3).
        let hrFeed = await hrFeedPresent(now: now, recent: hrReadings)
        let effectiveNightStart = SleepHistoryTracker.effectiveNightStartMin(
            learned: agg.sleepStartMinAvg, configured: configNightStart, hrFeedPresent: hrFeed
        )
        // Wake side is one-sided: learning may push the night end later than configured, never
        // earlier, so protection is never lifted before the configured wake. See the clamp's note.
        let effectiveNightEnd = Self.clampToConfiguredBand(agg.wakeMinAvg, configNightEnd, allowEarlier: false)
        let effectiveResting = agg.restingHrBpm.map(Double.init) ?? d(prefs.boostHrRestingBpm)

        let nowMinute = Calendar.current.component(.hour, from: now) * 60
            + Calendar.current.component(.minute, from: now)
        // Per-source step history + today's cumulative counts. Fetched here (ahead of the sleep
        // detector) so the lump-tolerant genuine-wake evidence (2026-07-03, AAPS 5f7a481f28) can see
        // today's cumulative steps; also reused by the activity-load section below.
        let (multi, todayBySource, todayIndex) = await fetchStepsBySource(
            days: ActivityLoadTracker.Const.windowDays, now: now
        )
        // stepsToday = highest cumulative today count across all sources (AAPS: max(wear, phone)) —
        // -1 when no source reported, so the detector falls back to the legacy 15-min bucket.
        let stepsTodayCumulative = todayBySource.values.max() ?? -1
        // The pedometer counts for the lie-in for 30 minutes after a full read, so one failed query
        // cannot end the hold for good (AAPS phoneLive is live once per boot); the watch while its newest
        // minute is within 30 minutes, as AAPS's wear rows do.
        let pedometerRecentlyRead = PhonePedometerFeed.shared.lastLiveAt.map { now.timeIntervalSince($0) <= 30 * 60 } ?? false
        let watchToday = watchActivityStorage.stepsToday(now: now, maxAge: Self.watchResolveGrace)
        // The detector's watch series has one source at a time: the Apple Watch's day total while it is
        // recent, else the Garmin face's daily counter, else Health's. When the source changes its trailing samples start empty, so a jump between two
        // running totals never reads as movement.
        let garminToday = garmin.dayTotal(nowMs: nowMs, maxAgeMs: Self.watchResolveGrace * 1000)
        let watchSeries = !extraFeedsDose ? "health" : watchToday != nil ? "watch" : garminToday != nil ? "garmin" : "health"
        var prevSleep = prev?.sleepState ?? SleepDetectorState(state: .awake, enteredAtMs: nowMs)
        // A snapshot from before the field held Health's samples.
        if (prev?.detectorWatchSeries ?? "health") != watchSeries { prevSleep.stepSamples = [] }
        let sleep = SleepStateDetector.step(
            SleepDetectorInputs(
                hrReadings: hrReadings,
                hrWindowMinutes: 5,
                restingHeartRate: effectiveResting,
                steps15min: steps15,
                nowMinuteOfDay: nowMinute,
                nightStartMinute: effectiveNightStart,
                nightEndMinute: effectiveNightEnd,
                preSleepLeadMin: Int(d(prefs.boostPreSleepLeadMin)),
                sleepHysteresisMin: Int(d(prefs.boostSleepHysteresisMin)),
                wakeHrHysteresisMin: Int(d(prefs.boostWakeHrHysteresisMin)),
                mlMealLikely: BoostActivityStore.shared.loopSignals.mlMealLikely,
                nowMs: nowMs,
                autoBySleep: prefs.boostNightModeAutoBySleep,
                // The watch's own day total (AAPS passes the wear total here), else Health's.
                stepsToday: watchSeries == "watch" ? watchToday ?? -1
                    : watchSeries == "garmin" ? garminToday ?? -1 : stepsTodayCumulative,
                stepsTodayPhone: extraFeedsDose ? pedometer.today ?? -1 : -1,
                // The lie-in hold, as AAPS passes it since Boost 6.3.2.
                sleepInStepsThreshold: Int(d(prefs.boostSleepInSteps)),
                sleepInWindowMin: Int(d(prefs.boostSleepInHours) * 60),
                hrFeedPresent: hrFeed,
                // As AAPS StepFeed.availableForLieIn (bb8c3305ea): a feed counts for 30 minutes after its
                // last read here, since sleep cannot restart after night end, so one dark cycle would end
                // the lie-in for good. With Health alone a locked cycle ends it, which is intended: a hold
                // that only steps can end has nothing that can end it on a locked phone.
                stepsAvailable: healthRead ||
                    (extraFeedsDose && (pedometerRecentlyRead || watchToday != nil || garminToday != nil)),
                cycleSpacingMinutes: BoostActivityStore.shared.loopSignals.cadenceMinutes
            ),
            prevSleep
        )
        let asleep = sleep.state == .sleeping
        if sleep.resumeBurstIgnored {
            // AAPS 5a1c852a57: a batched-upload burst after a drought, with no steps, in the core night.
            debug(.healthKit, "Boost sleep: resume-burst-ignored (no steps)")
        }
        // A boundary exit this refresh starts the hold; otherwise carry the last one forward.
        let lastBoundaryExitMs: Double? = sleep.wakeReason == "boundary" ? nowMs : prev?.lastSleepBoundaryExitMs
        if let reason = sleep.wakeReason, BoostActivityStore.genuineStepWakes.contains(reason) {
            BoostActivityStore.lastGenuineWakeMs = nowMs
        }

        // Activity classification runs AFTER the sleep detector because its inactivity branch is
        // excluded during sleep (AAPS 37a79aac83 / 483d2fec20) and needs this cycle's state. The
        // exclusions use the CONFIGURED night window rather than the learned one, matching the
        // Kotlin, and read it whether or not night mode is enabled. `inBed` here is SLEEPING or
        // PRE_SLEEP (the person is in bed for both), held for one hysteresis period after the
        // detector leaves SLEEPING by its clock boundary (AAPS a33752c9aa #18).
        let inNightWindow = NightMode.minuteInWindow(
            now: nowMinute, start: configNightStart, end: configNightEnd
        )
        let sleepSignals = BoostGate.sleepSignals(
            state: sleep.state,
            nightSleepPeriodRaw: BoostV5Adapter.nightSleepPeriod(
                preferences: prefs, minuteOfDay: nowMinute, sleepState: sleep.state
            ),
            nightModeEnabled: prefs.boostNightModeEnabled,
            autoBySleep: prefs.boostNightModeAutoBySleep,
            nowMs: nowMs,
            lastBoundaryExitMs: lastBoundaryExitMs,
            holdMin: BoostV5Adapter.sleepBoundaryHoldMin(prefs)
        )
        let inBed = sleepSignals.detectorAsleep
        // Morning lie-in, computed locally from this cycle's steps rather than from the stored
        // snapshot (which is the previous cycle's). The window runs from the configured night end to
        // sleepInHours after the learned one (AAPS 6.4.1, LieIn.window).
        let lieInWindow = LieIn.window(
            configuredEnd: configNightEnd, learnedEnd: effectiveNightEnd, sleepInMin: Int(d(prefs.boostSleepInHours) * 60)
        )
        // Steps taken inside the window that reach the lie-in setting end the failsafe for the morning
        // (AAPS 6.4.1). Each source is judged at the time its windows end: Health and the pedometer now,
        // the Garmin face at its newest counter reading (up to 12 min old), the watch at its newest minute.
        var lieInCounts = [LieIn.StepCount(
            endMs: nowMs,
            steps15: max(stepSums[1] ?? 0, extraFeedsDose ? Double(pedo[1] ?? 0) : 0),
            steps60: max(stepSums[3] ?? 0, extraFeedsDose ? Double(pedo[3] ?? 0) : 0)
        )]
        if extraFeedsDose, let age = garmin.ageMs(nowMs: nowMs) {
            // The face's own clock stamps its readings, so a clock ahead of the phone can shift the windows later
            // by up to that error (isLive bounds it at 12 min); capping at now keeps them out of the future.
            lieInCounts.append(LieIn.StepCount(
                endMs: min(nowMs, nowMs - age), steps15: garminWindows[1] ?? 0, steps60: garminWindows[3] ?? 0
            ))
        }
        if extraFeedsDose, let watchEnd = watchActivityStorage.lastStepUpdate() {
            lieInCounts.append(LieIn.StepCount(
                endMs: watchEnd.timeIntervalSince1970 * 1000, steps15: Double(watch[1] ?? 0), steps60: Double(watch[3] ?? 0)
            ))
        }
        // The first steps that clear it set the wake time; later steps do not move it (AAPS 6.4.3).
        if !LieIn.wokeThisMorning(
            nowMs: nowMs, nowMinuteOfDay: nowMinute, learnedEnd: effectiveNightEnd,
            lastWakeMs: BoostActivityStore.lastGenuineWakeMs
        ), LieIn.clearedBySteps(
            stepsAvailable: stepsAvailable, nowMs: nowMs, nowMinuteOfDay: nowMinute, window: lieInWindow,
            sleepInSteps: d(prefs.boostSleepInSteps), counts: lieInCounts
        ) {
            BoostActivityStore.lastGenuineWakeMs = nowMs
        }
        // The lie-in as the inactivity hold reads it, ended by a genuine wake as for the gate (AAPS 6.4.3).
        let lieIn = LieIn.active(
            stepsAvailable: stepsAvailable, nowMs: nowMs, nowMinuteOfDay: nowMinute, window: lieInWindow,
            learnedEnd: effectiveNightEnd, steps60: Double(steps60), sleepInSteps: d(prefs.boostSleepInSteps),
            lastWakeMs: BoostActivityStore.lastGenuineWakeMs
        )
        // Frozen-HR guard (AAPS 220d747d4d). A run of bit-identical readings across the
        // averaging window is a stuck sensor value, not a heartbeat. Trusting a stuck elevated value
        // mis-fires resistance every cycle. Pass 0, which the classifier reads as no HR signal: no
        // HR-driven modifier, and with HR integration on the inactivity raise is withheld, since a
        // stuck value is not evidence of rest (AAPS a33752c9aa #12).
        let hrFrozen = ActivityClassifier.isHrWindowFrozen(
            readings: hrReadings, nowMs: nowMs, windowMinutes: hrWindow
        )
        if hrFrozen {
            debug(.healthKit, "Boost activity: HR window frozen at \(avgHr) bpm — treating HR as unavailable")
        }
        // The Boost gate as the loop will see it (AAPS a33752c9aa #11). Classification runs whatever
        // it says; only the inactivity raise, which adds insulin, needs it open.
        // The raise stays closed under Boost's own recovery target (AAPS 6.4.0) and, since 6.4.4, for the whole
        // recovery window and on the cycle an exercise bout ends, read from the last cycle's state.
        // The target as the loop applies it, which can be an older one that was replaced without a cancel
        // (loopTempTarget). Read on the clock of this moment, not the refresh's start: a target set while the
        // HealthKit reads above were in flight must count, as it will for the determination that follows.
        let runningTempTarget = BoostV5Adapter.loopTempTarget(tempTargetsStorage.recent(), now: Date())
        let ownRecoveryTt = RecoveryTarget.boostOwnActive(
            recoveryEnabled: prefs.boostPostExerciseEnabled, nowMs: nowMs,
            windowEndMs: prev?.recoveryState?.recoveryWindowEndMs ?? 0,
            activeTtStartMs: runningTempTarget.map { $0.createdAt.timeIntervalSince1970 * 1000 },
            boostTtStartMs: BoostActivityStore.boostRecoveryTtStartMs
        )
        // A high temp or override target switches Boost off, and with it the raise, as AAPS closes boostActive
        // before the classifier. Until 15 December 2026 the monitor did not apply the high-target rule, so the
        // raise could apply under a person's own high target while Boost's tiers were off.
        let overrideTargetMgdl = await activeOverrideTargetMgdl()
        let highTarget = BoostGate.highTargetClosesBoost(
            allowWithHighTt: prefs.boostAllowWithHighTt,
            tempTargetMgdl: runningTempTarget.flatMap { tt in
                tt.targetTop.map { d(($0 + (tt.targetBottom ?? $0)) / 2) }
            },
            overrideTargetMgdl: overrideTargetMgdl,
            normalTargetMgdl: d(prefs.boostDynIsfNormalTarget),
            boostRecoveryTt: ownRecoveryTt
        )
        let raiseGateOpen = RecoveryTarget.inactivityRaiseGateOpen(
            boostActive: BoostGate.isOpen(
                nightSleepPeriod: sleepSignals.nightSleepPeriod,
                inNightWindow: inNightWindow,
                v6Active: prefs.boostMode == .active,
                detectorSleeping: sleepSignals.detectorSleeping
            ) && !lieIn && !highTarget,
            boostRecoveryTt: ownRecoveryTt,
            recoveryEnabled: prefs.boostPostExerciseEnabled,
            recoveryWindowEndMs: prev?.recoveryState?.recoveryWindowEndMs ?? 0,
            boutRunning: prev?.recoveryState?.wasExerciseActive ?? false,
            nowMs: nowMs
        )
        let activity = ActivityClassifier.classify(ActivityInputs(
            steps5: steps5, steps15: steps15, steps30: Int(steps30), steps60: steps60,
            avgHeartRate: hrFrozen ? 0 : avgHr,
            inNightWindow: inNightWindow, asleep: inBed, sleepInActive: lieIn,
            raiseGateOpen: raiseGateOpen,
            stepsAvailable: stepsAvailable,
            thresholds: thresholds
        ))

        // Record sleep/wake transitions into the rolling history (AAPS: onSleepStart on any
        // non-SLEEPING→SLEEPING; onWake on SLEEPING→non-SLEEPING, with HR p10 over the sleep
        // period + the preceding awake period). The learned aggregate then shapes future cycles.
        let prevSleepState = prev?.sleepState?.state ?? .awake
        if prevSleepState != .sleeping, sleep.state == .sleeping {
            BoostSleepHistoryStore.save(SleepHistoryTracker.onSleepStart(history, sleepStartMs: nowMs))
        } else if prevSleepState == .sleeping, sleep.state != .sleeping, let openStart = history.openSleepStartMs {
            let sleepHr = await fetchHrBpms(since: Date(timeIntervalSince1970: openStart / 1000.0), to: now)
            let daytimeHr: [Double]
            if let lastWake = SleepHistoryTracker.lastWakeMs(history), lastWake < openStart {
                daytimeHr = await fetchHrBpms(
                    since: Date(timeIntervalSince1970: lastWake / 1000.0),
                    to: Date(timeIntervalSince1970: openStart / 1000.0)
                )
            } else {
                daytimeHr = []
            }
            BoostSleepHistoryStore.save(SleepHistoryTracker.onWake(
                history, wakeMs: nowMs, sleepHrBpms: sleepHr, daytimeHrBpms: daytimeHr,
                wakeReason: sleep.wakeReason
            ))
        }

        // 3) Post-exercise recovery — config from settings.
        let recovery = PostExerciseRecovery.step(
            nowMs: nowMs,
            exerciseActive: activity.exerciseActive,
            // On the cycle exercise ends the state is no longer an exercise state, so the type that sizes the
            // window, scale and target offset is the last active one (AAPS lastExerciseStateAtTransition).
            exerciseType: activity.exerciseActive ? activity.state.rawValue : prev?.exerciseState ?? activity.state.rawValue,
            config: PostExerciseConfig(
                recoveryHours: d(prefs.boostPostExerciseHours),
                recoveryTargetMgdl: d(prefs.boostPostExerciseTarget),
                recoveryScale: d(prefs.boostPostExerciseScale),
                minDurationMin: Int(d(prefs.boostPostExerciseMinDuration)),
                enabled: prefs.boostPostExerciseEnabled
            ),
            state: prev?.recoveryState ?? RecoveryState()
        )

        // 3b) Boost's own recovery temp target (AAPS 6.4.0), set when a recovery window opens, unless the person
        // has a temp target or an override running: their decision overrides Boost's (owner, 15 Dec 2026).
        // The previous snapshot must be recent: after the app was killed mid-exercise, the first refresh hours
        // later reads the stored "was exercising" flag and opens a window, and a target set then is not for
        // exercise that has just ended.
        if prefs.boostMode == .active, prev?.isFresh(at: now) ?? false,
           recovery.newState.recoveryWindowEndMs > (prev?.recoveryState?.recoveryWindowEndMs ?? 0),
           recovery.newState.recoveryWindowEndMs > nowMs
        {
            await setBoostRecoveryTarget(
                startMs: nowMs, endMs: recovery.newState.recoveryWindowEndMs,
                targetMgdl: d(prefs.boostPostExerciseTarget) + recovery.newState.activeRecoveryTargetOffset
            )
        }

        // 4) Activity-load source abstraction (SHADOW): pick the active step source across ALL
        // HealthKit writers (Apple Watch > Garmin > other > iPhone), build the per-source history,
        // and compute the bridged baseline + would-ΔISF. Telemetry only — not applied to dosing.
        // (multi/todayBySource/todayIndex fetched above, ahead of the sleep detector.)
        let freshSources = await freshStepSources(minutes: 20, now: now)
        let candidateSources = Set(multi.sources.keys).union(todayBySource.keys)
        let states = candidateSources.map { src in
            StepSourceResolver.SourceState(
                source: src,
                fresh: freshSources.contains(src),
                coverageDays: multi.sources[src]?.days.count ?? 0,
                stepsToday: todayBySource[src] ?? 0
            )
        }
        let stepRes = StepSourceResolver.resolve(states)
        // Baseline from the PHONE-ANCHORED rolling window — the iPhone runs continuously across watch
        // SWAPS (one watch ceases as the next starts → they never overlap), so it is the calibration
        // frame; worn sources are scaled into phone units. Replaces watch-to-watch bridging, which
        // could never calibrate a swap. (2026-07-02, AAPS a3bb4afc2a.)
        let bridged = ActivityLoadTracker.phoneAnchoredWindow(multi, todayIndex: todayIndex)
        let load = ActivityLoadTracker.compute(bridged.history, todayIndex: todayIndex)
        // Intraday "running hot?" — today's count converted to PHONE units so it matches the
        // phone-anchored baseline (worn-source today × phone/worn calibration).
        let stepsTodayPhone = ActivityLoadTracker.toPhoneUnits(
            steps: stepRes.stepsToday, activeSource: stepRes.active, multi: multi
        )
        let intraday = ActivityLoadTracker.intradayLoad(
            stepsToday: stepsTodayPhone,
            baseline: load.baselineSteps,
            hourOfDay: Calendar.current.component(.hour, from: now)
        )
        let bridgeNote = bridged.donorsUsed.isEmpty
            ? "phone"
            : "phone<-" + bridged.donorsUsed.joined(separator: "+") + (bridged.calibrated ? "" : "(raw)")

        // 5) HR source visibility (SHADOW) — which device feeds HR + silent-death detection.
        let hrSourceReadings = await fetchHrSourceReadings(since: now.addingTimeInterval(-16 * 60), now: now)
        let hrRes = HrSourceResolver.resolve(hrSourceReadings, now: now)

        let snap = BoostActivitySnapshot(
            steps30min: steps30,
            steps60min: Double(steps60),
            latestHeartRate: latestHr,
            restingHeartRate: restingHr,
            exerciseActive: activity.exerciseActive,
            inPostExerciseWindow: recovery.inRecoveryWindow,
            asleep: asleep,
            exerciseState: activity.state.rawValue,
            profilePercent: activity.profilePercent,
            targetBgMgdl: activity.targetBgMgdl,
            lastExerciseAt: activity.exerciseActive ? now : prev?.lastExerciseAt,
            sleepState: sleep,
            recoveryState: recovery.newState,
            stepSource: stepRes.active,
            stepSourceStates: stepRes.note,
            activityBaselineSteps: load.baselineSteps,
            activityRatio: load.ratio,
            activityWouldDeltaIsfPct: load.wouldDeltaIsfPct,
            activityIntradayDeltaIsfPct: intraday,
            activityBridge: bridgeNote,
            hrSource: hrRes.active,
            hrSourceStates: hrRes.note,
            lastSleepBoundaryExitMs: lastBoundaryExitMs,
            effectiveNightEndMin: effectiveNightEnd,
            stepsAvailable: stepsAvailable,
            detectorWatchSeries: watchSeries,
            updatedAt: now
        )
        BoostActivityStore.shared.snapshot = snap

        debug(
            .healthKit,
            "BoostActivityMonitor: steps5/15/30/60=\(steps5)/\(steps15)/\(Int(steps30))/\(steps60) hr=\(Int(latestHr)) rhr=\(Int(restingHr)) state=\(activity.state.rawValue) asleep=\(asleep) postEx=\(recovery.inRecoveryWindow) gate=\(raiseGateOpen)\(sleepSignals.boundaryHold ? " boundaryHold" : "")\(stepsAvailable ? "" : " steps:UNAVAILABLE") health=\(healthRead ? "read" : "locked") feeds=\(extraFeedsDose ? "dose" : "shadow") pedometer=\(PhonePedometerFeed.authorization),\(pedometer.live ? "read" : "failed")\(pedometer.error.map { ",err=\($0)" } ?? "") p60=\(pedo[3].map(String.init) ?? "-") hk60=\(stepSums[3].map { String(Int($0)) } ?? "-") w60=\(watch[3].map(String.init) ?? "-")\(watchReliable ? "" : "(activityOnly)") whr=\(watchHr.count) g60=\(garminWindows[3].map { String(Int($0)) } ?? "-") ghr=\(garminHr.count)"
        )
        debug(
            .healthKit,
            "BoostActivitySource: step=\(stepRes.active ?? "none") [\(stepRes.note)] base=\(load.baselineSteps.map { String(Int($0)) } ?? "nil") ratio=\(load.ratio.map { String(format: "%.2f", $0) } ?? "nil") wouldΔISF=\(load.wouldDeltaIsfPct.map { String(format: "%.1f", $0) } ?? "nil")% bridge=\(bridgeNote) hr=\(hrRes.active ?? "none") [\(hrRes.note)]"
        )
    }

    /// The step windows Boost reads (5, 15, 30, 60 min) blended from its sources as AAPS blends phone and
    /// wear: each the largest of them, so a source can only add movement; a window a source could not read
    /// adds nothing. The steps are available, which allows the inactivity raise, when Health was read whole
    /// or, with the extra feeds dosing, the pedometer was read, the watch is current and worn on its motion
    /// chip, or the Garmin face is usable. Pure, so the rule is tested without HealthKit.
    static func blendSteps(
        health: [Double?], pedometer: [Double?], watch: [Double?], garmin: [Double?], extraFeedsDose: Bool,
        pedometerLive: Bool, watchReliable: Bool, garminUsable: Bool
    ) -> (windows: [Double], available: Bool) {
        let windows = (0 ..< 4).map { i in
            max(
                health[i] ?? 0,
                extraFeedsDose ? (pedometer[i] ?? 0) : 0,
                extraFeedsDose ? (watch[i] ?? 0) : 0,
                extraFeedsDose ? (garmin[i] ?? 0) : 0
            )
        }
        let healthRead = !health.contains(nil)
        return (windows, healthRead || (extraFeedsDose && (pedometerLive || watchReliable || garminUsable)))
    }

    /// Any error but `errorNoData`, which is how HealthKit reports a window with no samples (0 steps).
    /// A locked iPhone gives `errorDatabaseInaccessible`. `HealthKit.` because Trio has its own HKError.
    static func stepReadFailed(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        return error.domain != HKErrorDomain || error.code != HealthKit.HKError.Code.errorNoData.rawValue
    }

    /// nil when the read failed.
    private func sumSteps(since: Date, now: Date) async -> Double? {
        guard let stepType else { return 0 }
        return await answer(within: Self.readLimit, else: nil) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let query = HKStatisticsQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, stats, error in
                if Self.stepReadFailed(error) {
                    finish(nil)
                } else {
                    finish(stats?.sumQuantity()?.doubleValue(for: .count()) ?? 0)
                }
            }
            healthKitStore.execute(query)
        }
    }

    /// Any valid HR in the last `SleepStateConstants.hrFeedLookbackHours`. A failed query, which is
    /// what HealthKit returns while the phone is locked, keeps the cached answer.
    private func hrFeedPresent(now: Date, recent: [SleepHrReading]) async -> Bool {
        if recent.contains(where: \.isValid) {
            hrFeedPresentCached = true
            hrFeedCheckedAt = now
        } else if now.timeIntervalSince(hrFeedCheckedAt) >= 30 * 60,
                  let any = await anyHrSample(
                      since: now.addingTimeInterval(-Double(SleepStateConstants.hrFeedLookbackHours) * 3600),
                      now: now
                  )
        {
            hrFeedPresentCached = any
            hrFeedCheckedAt = now
        }
        return hrFeedPresentCached
    }

    /// Whether HealthKit holds at least one HR sample in [since, now]; nil when the query failed.
    private func anyHrSample(since: Date, now: Date) async -> Bool? {
        guard let hrType else { return false }
        return await answer(within: Self.readLimit, else: nil) { finish in
            let query = HKSampleQuery(
                sampleType: hrType,
                predicate: HKQuery.predicateForSamples(withStart: since, end: now),
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                finish(error == nil ? !(samples ?? []).isEmpty : nil)
            }
            healthKitStore.execute(query)
        }
    }

    /// Raw HR samples in the window, mapped to `SleepHrReading` for the sleep detector. Each
    /// sample's `timestampMs` is its end date; `durationMs` is the sample span floored at a 1 s
    /// nominal so HealthKit's (typically instantaneous) samples make the detector's duration-
    /// weighted average degrade to a simple mean rather than divide-by-zero.
    private func fetchHrReadings(since: Date, now: Date) async -> [SleepHrReading] {
        guard let hrType else { return [] }
        return await answer(within: Self.readLimit, else: []) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: true)
            let query = HKSampleQuery(
                sampleType: hrType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let readings = (samples as? [HKQuantitySample] ?? []).map { s in
                    SleepHrReading(
                        timestampMs: s.endDate.timeIntervalSince1970 * 1000.0,
                        beatsPerMinute: s.quantity.doubleValue(for: self.bpmUnit),
                        durationMs: max(s.endDate.timeIntervalSince(s.startDate) * 1000.0, 1000.0),
                        isValid: true
                    )
                }
                finish(readings)
            }
            healthKitStore.execute(query)
        }
    }

    /// HR sample BPM values over an arbitrary [since, to] window — used at a SLEEPING→AWAKE
    /// transition to summarise the just-ended sleep period (and the preceding awake period) into
    /// p10s for SleepHistoryTracker. Empty if no HR access / no samples.
    private func fetchHrBpms(since: Date, to: Date) async -> [Double] {
        guard let hrType, to > since else { return [] }
        return await answer(within: Self.readLimit, else: []) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: to)
            let query = HKSampleQuery(
                sampleType: hrType, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, _ in
                let bpms = (samples as? [HKQuantitySample] ?? []).map { $0.quantity.doubleValue(for: self.bpmUnit) }
                finish(bpms)
            }
            healthKitStore.execute(query)
        }
    }

    private func latestQuantity(_ type: HKQuantityType?, unit: HKUnit, since: Date, now: Date) async -> Double? {
        guard let type else { return nil }
        return await answer(within: Self.readLimit, else: nil) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let value = (samples?.first as? HKQuantitySample)?.quantity.doubleValue(for: unit)
                finish(value)
            }
            healthKitStore.execute(query)
        }
    }

    // MARK: - Activity-load source abstraction (2026-06-28, SHADOW)

    /// Local epoch-day index — mirrors AAPS `DailyStepHistoryTracker.dayIndex`.
    private func dayIndex(_ date: Date, _ offsetMs: Double) -> Int {
        Int((date.timeIntervalSince1970 * 1000.0 + offsetMs) / 86_400_000.0)
    }

    /// Canonical source id for an `HKSource` — prefer its name (Apple Watch / iPhone carry the device
    /// name; Garmin's name "Garmin Connect" and bundle both contain "garmin").
    private func canonicalId(_ source: HKSource) -> String {
        StepSourceResolver.canonical(source.name.isEmpty ? source.bundleIdentifier : source.name)
    }

    /// Per-source COMPLETED-day step totals over `days` days + today-by-source, via one
    /// statistics-collection query split by source. HealthKit is the persistent per-source store, so
    /// the multi-source history is rebuilt each refresh (no app-side persistence needed).
    private func fetchStepsBySource(days: Int, now: Date)
    async -> (multi: ActivityLoadTracker.MultiSourceHistory, todayBySource: [String: Int], todayIndex: Int)
    {
        guard let stepType else { return (.init(), [:], 0) }
        let cal = Calendar.current
        let offsetMs = Double(cal.timeZone.secondsFromGMT(for: now)) * 1000.0
        let todayIndex = dayIndex(now, offsetMs)
        let anchor = cal.startOfDay(for: now)
        let start = cal.date(byAdding: .day, value: -days, to: anchor) ?? anchor
        var interval = DateComponents()
        interval.day = 1
        return await answer(within: Self.readLimit, else: (.init(), [:], todayIndex)) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
            let query = HKStatisticsCollectionQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: [.cumulativeSum, .separateBySource],
                anchorDate: anchor,
                intervalComponents: interval
            )
            query.initialResultsHandler = { _, collection, _ in
                var perSource: [String: [ActivityLoadTracker.DailyStepTotal]] = [:]
                var todayBySource: [String: Int] = [:]
                collection?.enumerateStatistics(from: start, to: now) { stats, _ in
                    let di = self.dayIndex(stats.startDate, offsetMs)
                    for src in stats.sources ?? [] {
                        guard let qty = stats.sumQuantity(for: src) else { continue }
                        let steps = Int(qty.doubleValue(for: .count()))
                        if steps <= 0 { continue }
                        let canon = self.canonicalId(src)
                        if di < todayIndex {
                            perSource[canon, default: []].append(.init(dayIndex: di, steps: steps, source: canon))
                        } else {
                            todayBySource[canon, default: 0] += steps
                        }
                    }
                }
                var multi = ActivityLoadTracker.MultiSourceHistory()
                for (src, totals) in perSource {
                    multi = ActivityLoadTracker.mergeSource(multi, source: src, totals: totals, todayIndex: todayIndex)
                }
                finish((multi, todayBySource, todayIndex))
            }
            healthKitStore.execute(query)
        }
    }

    /// Canonical step sources that produced steps in the last `minutes` minutes — the "fresh" set.
    private func freshStepSources(minutes: Double, now: Date) async -> Set<String> {
        guard let stepType else { return [] }
        return await answer(within: Self.readLimit, else: []) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-minutes * 60), end: now)
            let query = HKStatisticsQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: [.cumulativeSum, .separateBySource]
            ) { _, stats, _ in
                var fresh = Set<String>()
                for src in stats?.sources ?? [] {
                    if let qty = stats?.sumQuantity(for: src), qty.doubleValue(for: .count()) > 0 {
                        fresh.insert(self.canonicalId(src))
                    }
                }
                finish(fresh)
            }
            healthKitStore.execute(query)
        }
    }

    /// Recent HR samples tagged with their source, for `HrSourceResolver` (visibility only).
    private func fetchHrSourceReadings(since: Date, now: Date) async -> [HrSourceResolver.Reading] {
        guard let hrType else { return [] }
        return await answer(within: Self.readLimit, else: []) { finish in
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let query = HKSampleQuery(
                sampleType: hrType, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, _ in
                let readings = (samples as? [HKQuantitySample] ?? []).map { s in
                    HrSourceResolver.Reading(device: s.sourceRevision.source.name, timestamp: s.endDate)
                }
                finish(readings)
            }
            healthKitStore.execute(query)
        }
    }
}

/// Runs `start`, which answers through its callback, and returns `fallback` when no answer came within `limit`
/// seconds. A later answer is dropped. HealthKit, CoreMotion and an awaited task have no time limit of their own.
// shortcut: a read that outlives the limit is left running, stop the query once a log shows them piling up.
func answer<T>(within limit: TimeInterval, else fallback: T, _ start: (@escaping (T) -> Void) -> Void) async -> T {
    let answered = OSAllocatedUnfairLock(initialState: false)
    return await withCheckedContinuation { continuation in
        let finish: (T) -> Void = { value in
            let first = answered.withLock { done in
                defer { done = true }
                return !done
            }
            if first { continuation.resume(returning: value) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) { finish(fallback) }
        start(finish)
    }
}
