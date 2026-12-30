import Foundation

/// What the V1 engine needs from outside the determination: the SMB record from pump history, and
/// whether this cycle may persist learned state (the ML ring buffer). A bolus-calculator preview runs
/// the determination repeatedly and must leave that state alone.
struct BoostV1CycleContext {
    var recentSmbVolume60Min: Double
    var timeSinceLastSmbMin: Double
    var persistState: Bool
    /// The newest pump event that names its insulin names Lyumjev. Trio's insulin curve folds Lyumjev and
    /// Fiasp into one ultra-rapid model; AAPS gives them different peaks.
    var lyumjev: Bool

    static let preview = BoostV1CycleContext(
        recentSmbVolume60Min: 0, timeSinceLastSmbMin: 720, persistState: false, lyumjev: false
    )

    /// AAPS recentSmbVolume60Min / timeSinceLastSmbMin: SMBs only, summed over the last 60 minutes,
    /// minutes since the latest capped at 720 (720 when there is none).
    static func from(pumpHistory: [PumpHistoryEvent], clock: Date, persistState: Bool) -> BoostV1CycleContext {
        let smbEvents = pumpHistory.filter { ($0.isSMB ?? false) && $0.timestamp <= clock }
        let sixtyMinAgo = clock.addingTimeInterval(-3600)
        let recent = smbEvents
            .filter { $0.timestamp >= sixtyMinAgo }
            .reduce(0.0) { $0 + (($1.amount ?? 0) as NSDecimalNumber).doubleValue }
        let since = smbEvents.map(\.timestamp).max()
            .map { min(720.0, clock.timeIntervalSince($0) / 60.0) } ?? 720.0
        let insulin = pumpHistory.filter { $0.insulinType != nil && $0.timestamp <= clock }.max { $0.timestamp < $1.timestamp }
        return BoostV1CycleContext(
            recentSmbVolume60Min: recent, timeSinceLastSmbMin: since, persistState: persistState,
            lyumjev: insulin?.insulinType == "lyumjev"
        )
    }
}

/// What the V1 engine computed that the V6 seam reads, carried on the Determination outside its
/// serialised form (as cobProjection is), so the stored and uploaded JSON is unchanged.
struct BoostV1Telemetry: Equatable {
    var tier: String
    var mlHypoRisk: Double?
    var mlMealLikely: Double?
    var mlRiskScale: Double?
    /// The target the engine was given, before its own autosens, hypo-prediction and high-BG
    /// adjustments. AAPS's V6 reads this (opb.target_bg), not V1's adjusted target.
    var inputTargetBg: Double
    /// min(Boost max IOB, max IOB), the IOB ceiling AAPS gives V6 and the confirm tranche.
    var v6MaxIob: Double
    var lgsThreshold: Double?
    /// Lowest glucose in the last 60 minutes (AAPS recentLowBG), 999 when there is none.
    var recentLowBg: Double
    var boostActive: Bool
    var sleepInActive: Bool
    var gateClosedBy: BoostLimit?
    var cumulativeCapReached: Bool
    var recentSmbVolume60Min: Double
    var timeSinceLastSmbMin: Double
    /// The current basal V1 was given (override and activity profile applied, AAPS current_basal), which the
    /// recovery-target cap on a high temp measures from.
    var currentBasal: Double
    /// AAPS's microBolusAllowed: false with SMBs switched off, in night mode, or inside the calibration block.
    /// The V6 engine's SMB pre-check and the override seam read it.
    var smbPermission: Bool
    var nightModeSuppressed: Bool
    var calibrationBlocked: Bool
}

/// Runs AAPS's V1 Boost engine (BoostV1Engine, a parity-checked port of DetermineBasalBoost) as the
/// Boost-active determination. Every input is assembled as OpenAPSBoostPlugin assembles it.
enum BoostV1Determination {
    private static func dbl(_ d: Decimal) -> Double { (d as NSDecimalNumber).doubleValue }
    private static func dbl(_ d: Decimal?) -> Double? { d.map { ($0 as NSDecimalNumber).doubleValue } }

    /// Boost's IOB limit: min(Boost max IOB, max IOB), read on every cycle, so at the 12 U default it
    /// follows a change to max IOB (up to 12) and is 0 in a dosing mode that sets max IOB to 0. Passed
    /// to V1 already reduced, as AAPS passes boost_maxIOB, so its tier guards see the operative limit.
    static func boostMaxIob(preferences: Preferences, profile: Profile) -> Double {
        min(dbl(preferences.boostMaxIOB), dbl(profile.maxIob))
    }

    /// Lowest glucose in the last 60 minutes (AAPS recentLowBG), 999 when there is no reading.
    static func recentLowBg60Min(_ glucose: [BloodGlucose], now: Date) -> Double {
        let cutoff = now.addingTimeInterval(-3600)
        let recent = glucose.filter { $0.dateString >= cutoff && $0.dateString <= now }.compactMap(\.sgv)
        return recent.min().map(Double.init) ?? 999
    }

    /// AAPS insulin peak for Boost: the insulin's peak in whole minutes, coerced to 30…75. AAPS's insulins
    /// peak at 75 (rapid-acting), 55 (Fiasp) and 45 (Lyumjev); until 16 December 2026 Trio gave Lyumjev 55.
    static func insulinPeakMinutes(profile: Profile, preferences: Preferences, lyumjev: Bool) -> Int {
        let peak: Double
        if preferences.useCustomPeakTime {
            peak = dbl(profile.insulinPeakTime)
        } else {
            switch profile.curve {
            case .ultraRapid: peak = lyumjev ? 45 : 55
            default: peak = 75
            }
        }
        return min(max(Int(peak.rounded()), 30), 75)
    }

    /// The engine's targets after AAPS's hard limits and the activity target, which applies only with no temp
    /// target set.
    static func engineTargets(
        minBg: Decimal, maxBg: Decimal, tempTargetSet: Bool, activityTargetMgdl: Double?
    ) -> (minBg: Decimal, maxBg: Decimal) {
        if !tempTargetSet, let raised = activityTargetMgdl { return (Decimal(raised), Decimal(raised)) }
        return (min(max(minBg, 72), 180), min(max(maxBg, 72), tempTargetSet ? 270 : 200))
    }

    /// AAPS's calibration SMB block: no SMB for 15 minutes after a finger-stick or sensor calibration. Trio
    /// stores a Dexcom G7 calibration and a manual glucose entry as a manual reading, which reaches the
    /// algorithm with no sensor value; a G6 calibration is not reported to Trio.
    static func calibrationBlocked(_ glucose: [BloodGlucose], now: Date) -> Bool {
        glucose.contains { $0.sgv == nil && $0.glucose != nil && $0.dateString > now - 900 && $0.dateString <= now }
    }

    /// AAPS LoopPlugin's "safety check for multiple SMBs", which runs after the APS has returned and
    /// zeroes whatever SMB it asked for while the newest bolus is younger than the SMB interval
    /// (ApsMaxSmbFrequency). It covers the V6 dose and V1's alike. V1 has its own check with six
    /// seconds of slack, so on a loop that runs a few seconds short of the interval V1 doses and this
    /// check withholds it. No bolus on record (lastBolusTime 0 or absent) never blocks.
    static func smbFrequencyExceeded(lastBolusTimeMs: UInt64?, now: Date, smbIntervalMin: Decimal) -> Bool {
        guard let last = lastBolusTimeMs, last != 0 else { return false }
        let intervalMs = Double(truncating: (smbIntervalMin * 60000) as NSDecimalNumber)
        return Double(last) + intervalMs > now.timeIntervalSince1970 * 1000
    }

    /// The Boost gate (AAPS calculateBoostActivity's boostActive): closed in the night window or
    /// night/sleep period, while SLEEPING under V6, under a high temp target unless allowed, and in
    /// a step-confirmed morning lie-in. An override's target counts as a temp target here (a Trio
    /// addition, owner's decision 13 Dec 2026: AAPS has no override target), taking the temp
    /// target's place when no temp target is set, as it does for the engine's targets.
    static func boostActive(
        profile: Profile,
        preferences: Preferences,
        trioCustomOrefVariables: TrioCustomOrefVariables,
        clock: Date
    ) -> (active: Bool, sleepIn: Bool, closedBy: BoostLimit?) {
        let gateReason = BoostV5Adapter.boostGateClosedBy(preferences: preferences, clock: clock)
        var highTt = false
        if gateReason == nil {
            let overrideTarget: Decimal = trioCustomOrefVariables.overrideTarget
            let tempTargetSet = profile.temptargetSet ?? false
            let tempTarget: Decimal = ((profile.minBg ?? 100) + (profile.maxBg ?? profile.minBg ?? 100)) / 2
            let normalTarget: Decimal = preferences.boostDynIsfNormalTarget
            let overrideCounts = trioCustomOrefVariables.useOverride && overrideTarget != 0 && overrideTarget != 6
            highTt = BoostGate.highTargetClosesBoost(
                allowWithHighTt: preferences.boostAllowWithHighTt,
                tempTargetMgdl: tempTargetSet ? (tempTarget as NSDecimalNumber).doubleValue : nil,
                overrideTargetMgdl: overrideCounts ? (overrideTarget as NSDecimalNumber).doubleValue : nil,
                normalTargetMgdl: (normalTarget as NSDecimalNumber).doubleValue,
                // Boost's own recovery target keeps Boost on (AAPS 6.4.0 highTtSwitchesBoostOff).
                boostRecoveryTt: tempTargetSet
                    && boostRecoveryTtActive(profile: profile, preferences: preferences, clock: clock)
            )
        }
        let sleepIn = BoostV5Adapter.sleepInActive(preferences: preferences, clock: clock)
        let closedBy = gateClosedBy(gateReason: gateReason, highTt: highTt, sleepIn: sleepIn)
        return (closedBy == nil, sleepIn, closedBy)
    }

    /// Whether Boost's own post-exercise recovery target is the running temp target, inside its window (AAPS 6.4.0
    /// boostRecoveryTtActive). While it is, Boost stays on, SMB is allowed while the gate is open, and every SMB and
    /// high temp is held to the recovery scale (OpenAPS); the inactivity raise stays closed (BoostActivityMonitor).
    static func boostRecoveryTtActive(profile: Profile, preferences: Preferences, clock: Date) -> Bool {
        RecoveryTarget.boostOwnActive(
            recoveryEnabled: preferences.boostPostExerciseEnabled,
            nowMs: clock.timeIntervalSince1970 * 1000,
            windowEndMs: BoostActivityStore.shared.snapshot?.recoveryState?.recoveryWindowEndMs ?? 0,
            activeTtStartMs: (profile.temptargetSet ?? false) ? profile.boostTempTargetStartMs : nil,
            boostTtStartMs: BoostActivityStore.boostRecoveryTtStartMs
        )
    }

    /// What closed the Boost gate, named in the order AAPS names it: the night window or sleep (`gateReason`),
    /// then a high temp target, then the morning lie-in. Nil when it is open.
    static func gateClosedBy(gateReason: BoostLimit?, highTt: Bool, sleepIn: Bool) -> BoostLimit? {
        if let gateReason { return gateReason }
        if highTt { return .highTt }
        return sleepIn ? .lieIn : nil
    }

    /// The Determination for Boost active mode. Nil inputs the stock path checks are checked here too.
    static func determine(
        profile: Profile,
        preferences: Preferences,
        currentTemp: TempBasal,
        iobData: [IobResult],
        mealData: ComputedCarbs,
        trioSensitivity: Decimal,
        basalRatio: Decimal,
        glucoseStatus: GlucoseStatus,
        glucose: [BloodGlucose],
        microBolusAllowed: Bool,
        trioCustomOrefVariables: TrioCustomOrefVariables,
        currentTime: Date,
        context: BoostV1CycleContext
    ) throws -> Determination {
        guard let currentIob = iobData.first else { throw DeterminationError.missingIob }

        // AAPS's profileSwitch: the activity profile % from the classifier snapshot, fresh-guarded
        // (`isFresh`), and 100 while an override percentage runs. 100 means none.
        let freshSnap = BoostActivityStore.shared.snapshot.flatMap { $0.isFresh(at: currentTime) ? $0 : nil }
        let profilePercent = BoostActivityStore.activityProfilePercent(freshSnap, trioCustomOrefVariables)
        let profileScale = profilePercent / 100.0

        // Targets: the profile's (a temp target is already in them), an override target in its place
        // when one is set, then the V6 pre-meal target, lower only.
        var minBg = profile.minBg ?? 100
        var maxBg = profile.maxBg ?? minBg
        let profileTarget = (minBg + maxBg) / 2 // before the activity and pre-meal targets
        let overrideTarget = trioCustomOrefVariables.overrideTarget
        var tempTargetSet = profile.temptargetSet ?? false
        if trioCustomOrefVariables.useOverride, overrideTarget != 0, overrideTarget != 6, !tempTargetSet {
            minBg = overrideTarget
            maxBg = overrideTarget
            tempTargetSet = true // an override's target stands for a temp target (13 December 2026)
        }
        // AAPS's hard limits on the targets (BOOST_LIMIT_MIN_BG 72 to 180, MAX_BG 72 to 200, a temp target's
        // maximum 72 to 270), then the activity classifier's target (150 exercising, 160 for resistance) when
        // no temp target is set. Until 16 December 2026 Trio applied neither.
        (minBg, maxBg) = Self.engineTargets(
            minBg: minBg, maxBg: maxBg, tempTargetSet: tempTargetSet, activityTargetMgdl: freshSnap?.targetBgMgdl
        )
        let recentLow45 = BoostV5Adapter.recentLowBg45Min(glucose, now: currentTime)
        let preMeal = DeterminationGenerator.boostPreMealTarget(
            preferences: preferences,
            profile: profile,
            trioCustomOrefVariables: trioCustomOrefVariables,
            currentTargetGlucose: (minBg + maxBg) / 2,
            recentLowBg45Min: recentLow45,
            currentTime: currentTime
        )
        if let pre = preMeal.target {
            minBg = min(minBg, pre)
            maxBg = min(maxBg, pre)
        }

        // Sensitivity: Trio's ISF as stock oref presents it (`trioSensitivity`: override, autosens, Trio's
        // dynamic ISF or a temp target already in it), scaled by the activity profile % as an AAPS
        // percentage profile switch scales the profile. Boost's own dynamic ISF was removed on 8 December
        // 2026, so the engine's ISF at target is this value and BG impact on ISF (velocity) is 0: its
        // forecast ISF and `future_sens` then return it unchanged at every BG.
        let profileSens = trioCustomOrefVariables.override(sensitivity: profile.sens ?? profile.sensitivityFor(time: currentTime))
        let boostSens = profilePercent > 0 ? (dbl(trioSensitivity) * 100 / profilePercent * 10)
            .rounded() / 10 : dbl(trioSensitivity)
        let sensitivityRatio = dbl(basalRatio) // the ratio stock oref applies to basal

        let pumpBasal = dbl(profile.currentBasal ?? profile.basalFor(time: currentTime)) *
            dbl(trioCustomOrefVariables.overrideFactor())
        let currentBasal = profilePercent != 100 ? pumpBasal * profileScale : pumpBasal

        let profileCarbRatio = profile.carbRatio ?? profile.carbRatioFor(time: currentTime)
        let carbRatio: Decimal = trioCustomOrefVariables
            .useOverride && (trioCustomOrefVariables.cr || trioCustomOrefVariables.isfAndCr)
            ? profileCarbRatio / (trioCustomOrefVariables.overridePercentage / 100)
            : profileCarbRatio

        var smbMinutes = profile.maxSMBBasalMinutes
        var uamMinutes = profile.maxUAMSMBBasalMinutes
        if trioCustomOrefVariables.useOverride, trioCustomOrefVariables.advancedSettings {
            smbMinutes = trioCustomOrefVariables.smbMinutes
            uamMinutes = trioCustomOrefVariables.uamMinutes
        }

        let gate = boostActive(
            profile: profile,
            preferences: preferences,
            trioCustomOrefVariables: trioCustomOrefVariables,
            clock: currentTime
        )

        // Post-exercise recovery scales the bolus cap and the boost scale (AAPS boost_bolus and
        // boost_scale while now < recoveryWindowEnd).
        var recoveryScale = 1.0
        if preferences.boostPostExerciseEnabled,
           let recovery = BoostActivityStore.shared.snapshot?.recoveryState,
           currentTime.timeIntervalSince1970 * 1000 < recovery.recoveryWindowEndMs
        {
            recoveryScale = recovery.activeRecoveryScale
        }

        let insulinPeak = insulinPeakMinutes(profile: profile, preferences: preferences, lyumjev: context.lyumjev)
        let insulinDivisor = insulinPeak < 60 ? (90 - insulinPeak) + 30 : (90 - insulinPeak) + 40
        let recentLow60 = recentLowBg60Min(glucose, now: currentTime)

        let v1Profile = V1Profile(
            maxIob: dbl(profile.maxIob),
            maxDailyBasal: dbl(profile.maxDailyBasal ?? 0),
            maxBasal: dbl(profile.maxBasal ?? 0),
            minBg: dbl(minBg),
            maxBg: dbl(maxBg),
            carbRatio: dbl(carbRatio),
            sens: dbl(profileSens),
            maxDailySafetyMultiplier: dbl(profile.maxDailySafetyMultiplier),
            currentBasalSafetyMultiplier: dbl(profile.currentBasalSafetyMultiplier),
            sensitivityRaisesTarget: true,
            resistanceLowersTarget: true,
            advTargetAdjustments: true,
            halfBasalExerciseTarget: 160,
            skipNeutralTemps: profile.skipNeutralTemps,
            remainingCarbsCap: Int(dbl(profile.remainingCarbsCap)),
            enableUAM: profile.enableUAM,
            smbInterval: Int(dbl(profile.smbInterval)),
            enableSMBWithCOB: profile.enableSMBWithCOB,
            enableSMBWithTemptarget: profile.enableSMBWithTemptarget,
            // Boost's own recovery target allows SMB, only while the gate is open (AAPS smbAllowedWithHighTt).
            allowSMBWithHighTemptarget: profile.allowSMBWithHighTemptarget
                || (gate.active && boostRecoveryTtActive(profile: profile, preferences: preferences, clock: currentTime)),
            enableSMBAlways: profile.enableSMBAlways,
            enableSMBAfterCarbs: profile.enableSMBAfterCarbs,
            maxSMBBasalMinutes: Int(dbl(smbMinutes)),
            maxUAMSMBBasalMinutes: Int(dbl(uamMinutes)),
            bolusIncrement: dbl(profile.bolusIncrement),
            carbsReqThreshold: Int(dbl(profile.carbsReqThreshold)),
            currentBasal: currentBasal,
            temptargetSet: profile.temptargetSet ?? false,
            autosensMax: dbl(profile.autosensMax),
            lgsThreshold: Int(dbl(profile.thresholdSetting)),
            variableSens: boostSens,
            insulinDivisor: insulinDivisor,
            tdd: 0, // as AAPS gives the engine (and its ML models) without TDD-based ISF
            // With velocity 0 the BG cap and normal target do not change the ISF.
            dynISFBgCap: 210,
            dynISFBgCapped: dbl(glucoseStatus.glucose),
            sensNormalTarget: boostSens,
            normalTarget: dbl(preferences.boostDynIsfNormalTarget),
            dynISFvelocity: 0,
            insulinPeak: insulinPeak,
            boostActive: gate.active,
            profileSwitch: Int(profilePercent.rounded()),
            boostBolus: dbl(preferences.boostBolus) * recoveryScale,
            boostMaxIOB: boostMaxIob(preferences: preferences, profile: profile),
            boostInsulinReq: dbl(preferences.boostInsulinReqPct),
            boostScale: dbl(preferences.boostScale) * recoveryScale,
            boostPercentScale: dbl(preferences.boostPercentScale),
            enableBoostPercentScale: preferences.boostEnablePercentScale,
            enableCircadianISF: false, // removed in AAPS 6.4.0 (a558eb1d0f); the engine port keeps the field
            recentLowBG: recentLow60,
            dynIsfMode: true
        )

        let lastBolusMs = currentIob.lastBolusTime.map(Double.init) ?? 0
        let ticks = iobData.enumerated().map { index, tick in
            V1IobTick(
                iob: dbl(tick.iob),
                activity: dbl(tick.activity),
                basaliob: dbl(tick.basaliob),
                netbasalinsulin: dbl(tick.netbasalinsulin),
                lastBolusTime: index == 0 ? lastBolusMs : 0,
                zeroTempActivity: dbl(tick.iobWithZeroTemp.activity)
            )
        }

        let ml = BoostV1MlBridge(persist: context.persistState, clock: currentTime)
        let cumulativeCap = dbl(preferences.boostCumulativeSmbCap60Min)

        // The user's explicit SMB-off levers (master switch, scheduled off-window) stand in Boost too,
        // so the engine sees no microbolus permission while they hold.
        let leversOff = (try? DosingEngine.smbHardDisabledByUserLevers(
            profile: profile,
            adjustedTargetGlucose: (minBg + maxBg) / 2,
            trioCustomOrefVariables: trioCustomOrefVariables,
            clock: currentTime
        )) ?? false

        // AAPS's microbolus permission, which both engines read: off with the SMB setting off (Trio's master
        // switch and scheduled off-window), in night mode, and for 15 minutes after a finger-stick or
        // calibration. AAPS removes it before the engine runs, so V1 takes its no-SMB path and sets its temp
        // basal from the insulin required; until 16 December 2026 Trio let V1 size an SMB in night mode and
        // removed the units afterwards, and had no calibration block.
        let smbSwitchedOff = (try? DosingEngine.smbSwitchedOff(
            trioCustomOrefVariables: trioCustomOrefVariables, clock: currentTime
        )) ?? false
        let calibrationBlocked = Self.calibrationBlocked(glucose, now: currentTime)
        let night = BoostV5Adapter.nightMode(
            bg: dbl(glucoseStatus.glucose),
            cob: dbl(mealData.mealCOB),
            preferences: preferences,
            baseProfileTargetMgdl: dbl(profile.boostBaseTargetMgdl ?? profileTarget),
            activeTempTargetMgdl: (profile.temptargetSet ?? false) ? profile.minBg.map { min(200, max(72, dbl($0))) } : nil,
            sleepInActive: gate.sleepIn,
            clock: currentTime
        )
        let smbPermission = microBolusAllowed && !smbSwitchedOff && !night.suppress && !calibrationBlocked

        let input = V1Inputs(
            glucoseStatus: V1GlucoseStatus(
                glucose: dbl(glucoseStatus.glucose),
                noise: Double(glucoseStatus.noise),
                delta: dbl(glucoseStatus.delta),
                shortAvgDelta: dbl(glucoseStatus.shortAvgDelta),
                longAvgDelta: dbl(glucoseStatus.longAvgDelta),
                date: glucoseStatus.date.timeIntervalSince1970 * 1000
            ),
            currentTemp: V1CurrentTemp(duration: Int(currentTemp.duration), rate: dbl(currentTemp.rate)),
            iobArray: ticks,
            profile: v1Profile,
            autosensRatio: sensitivityRatio,
            meal: V1MealData(
                carbs: dbl(mealData.carbs),
                mealCOB: dbl(mealData.mealCOB),
                lastCarbTime: mealData.lastCarbTime,
                slopeFromMaxDeviation: dbl(mealData.slopeFromMaxDeviation),
                slopeFromMinDeviation: dbl(mealData.slopeFromMinDeviation)
            ),
            microBolusAllowed: smbPermission && !leversOff,
            currentTime: currentTime.timeIntervalSince1970 * 1000,
            flatBGsDetected: false,
            ml: V1MlModels(hypoRisk: ml.hypoRisk, mealLikely: ml.mealLikely),
            recentSmbVolume60Min: context.recentSmbVolume60Min,
            cumulativeSmbCap60Min: cumulativeCap,
            recentLowBG45Min: recentLow45,
            timeSinceLastSmbMin: context.timeSinceLastSmbMin
        )

        let rT = try BoostV1Engine.determineBasal(input)
        if context.persistState { // a real cycle, not a bolus-calculator preview
            BoostActivityStore.shared.loopSignals = (
                rT.mlMealLikely,
                SleepStateConstants.cadenceMinutes(
                    timestampsMsNewestFirst: glucose.filter { $0.sgv != nil }
                        .map { $0.dateString.timeIntervalSince1970 * 1000 }.sorted(by: >)
                )
            )
        }
        ml.persistIfNeeded()

        var reason =
            "Autosens ratio: \(fmt(sensitivityRatio)), ISF: \(profileSens.jsRounded())→\(fmt(rT.variableSens ?? boostSens)), "
        reason += rT.reason
        reason += " Boost V1 tier \(rT.boostTier)" + (gate.active ? "" : " (Boost inactive)") + ";"
        if leversOff { reason += " SMB off (user lever);" }
        if let note = preMeal.note { reason += " " + note }

        var determination = Determination(
            id: UUID(),
            reason: reason,
            units: rT.units.map { Decimal($0) },
            insulinReq: rT.insulinReq.map { Decimal($0) },
            eventualBG: rT.eventualBG.map { Int($0.rounded()) },
            sensitivityRatio: rT.sensitivityRatio.map { Decimal($0) },
            rate: rT.rate.map { Decimal($0) },
            duration: rT.duration.map { Decimal($0) },
            iob: currentIob.iob,
            cob: mealData.mealCOB.jsRounded(),
            predictions: rT.predIOB == nil ? nil : Predictions(
                iob: rT.predIOB,
                zt: rT.predZT,
                cob: rT.predCOB,
                uam: rT.predUAM
            ),
            deliverAt: currentTime,
            carbsReq: rT.carbsReq.map { Decimal($0) },
            temp: rT.rate == nil ? nil : .absolute,
            bg: glucoseStatus.glucose,
            reservoir: nil,
            isf: rT.variableSens.map { Decimal($0) },
            timestamp: currentTime,
            tdd: nil,
            current_target: rT.targetBG.map { Decimal($0) },
            minDelta: rT.minDelta.map { Decimal($0) },
            expectedDelta: rT.expectedDelta.map { Decimal($0) },
            minGuardBG: rT.minGuardBG.map { Decimal($0) },
            minPredBG: rT.minPredBG.map { Decimal($0) },
            threshold: rT.threshold.map { Decimal($0) },
            carbRatio: carbRatio.jsRounded(scale: 1),
            received: false
        )
        determination.boostV1 = BoostV1Telemetry(
            tier: rT.boostTier,
            mlHypoRisk: rT.mlHypoRisk,
            mlMealLikely: rT.mlMealLikely,
            mlRiskScale: rT.mlRiskScale,
            inputTargetBg: dbl((minBg + maxBg) / 2),
            v6MaxIob: boostMaxIob(preferences: preferences, profile: profile),
            lgsThreshold: dbl(profile.thresholdSetting),
            recentLowBg: recentLow60,
            boostActive: gate.active,
            sleepInActive: gate.sleepIn,
            gateClosedBy: gate.closedBy,
            cumulativeCapReached: cumulativeCap > 0 && context.recentSmbVolume60Min >= cumulativeCap,
            recentSmbVolume60Min: context.recentSmbVolume60Min,
            timeSinceLastSmbMin: context.timeSinceLastSmbMin,
            currentBasal: currentBasal,
            smbPermission: smbPermission,
            nightModeSuppressed: night.suppress,
            calibrationBlocked: calibrationBlocked
        )
        debug(
            .algorithm,
            "Boost V1: tier=\(rT.boostTier) units=\(rT.units.map { fmt($0) } ?? "-") rate=\(rT.rate.map { fmt($0) } ?? "-") " +
                "duration=\(rT.duration.map(String.init) ?? "-") insulinReq=\(rT.insulinReq.map { fmt($0) } ?? "-") " +
                "boostActive=\(gate.active) console: \(rT.console.joined(separator: " | "))"
        )
        return determination
    }

    private static func fmt(_ v: Double) -> String {
        String(format: "%.2f", v)
    }
}

/// The ML models as the V1 engine consults them, mirroring AAPS DetermineBasalBoost: the v12 hypo model
/// on its 53-feature vector built from the engine's own values and the persisted six-cycle ring buffer,
/// or the legacy 8-feature path when that is what is loaded; the meal model on its 8 features. The ring
/// buffer is pushed only when the engine reaches the dosing section, as in AAPS, and saved only when
/// the cycle may persist state.
final class BoostV1MlBridge {
    private var ring: BoostMlFeatureBuilder.RingBuffer?
    private let persist: Bool
    private let hour: Double

    init(persist: Bool, clock: Date) {
        self.persist = persist
        hour = Double(Calendar.current.component(.hour, from: clock))
    }

    private func features8(_ m: V1MlInputs) -> BoostMLModels.Features {
        BoostMLModels.Features(
            cgmMgdl: m.bg,
            iobTotal: m.iob,
            iobBasal: m.basaliob,
            bgAboveTarget: m.bg - m.targetBg,
            directionNum: m.directionNum,
            hour: hour,
            iobActivity: m.activity,
            insulinReq: m.insulinReq
        )
    }

    lazy var hypoRisk: (V1MlInputs) -> Double? = { [unowned self] m in
        guard let names = BoostMLModels.hypoFeatureNames(), names.count != 8 else {
            return BoostMLModels.hypoRisk(self.features8(m))
        }
        let statics: [String: Double] = [
            "cgm_mgdl": m.bg,
            "iob_iob": m.iob,
            "iob_basaliob": m.basaliob,
            "bg_above_target": m.bg - m.targetBg,
            "direction_num": m.directionNum,
            "hour": self.hour,
            "iob_activity": m.activity,
            "sug_insulinReq": m.insulinReq,
            "sug_COB": m.cob,
            "sug_eventualBG": m.eventualBG,
            "sug_expectedDelta": m.expectedDelta,
            "sug_minDelta": m.minDelta,
            "sug_TDD": m.tdd,
            "iob_bolusiob": max(0.0, m.iob - m.basaliob),
            "iob_netbasalinsulin": m.netbasalinsulin,
            "recent_smb_units_60m": m.recentSmbVolume60Min,
            "time_since_last_smb_min": m.timeSinceLastSmbMin
        ]
        let snapshot = BoostMlFeatureBuilder.CycleSnapshot(
            ts: m.currentTime,
            cgmMgdl: m.bg,
            iobIob: m.iob,
            iobActivity: m.activity,
            sugEventualBG: m.eventualBG,
            recentSmbUnits60m: m.recentSmbVolume60Min,
            sugMinDelta: m.minDelta
        )
        var ring = BoostMlRingBufferStore.load()
        ring.push(snapshot)
        self.ring = ring
        let vector = BoostMlFeatureBuilder.build(featureNames: names, current: snapshot, ring: ring, staticValues: statics)
        return BoostMLModels.hypoRisk(vector: vector)
    }

    lazy var mealLikely: (V1MlInputs) -> Double? = { [unowned self] m in
        BoostMLModels.mealLikely(self.features8(m))
    }

    func persistIfNeeded() {
        guard persist, let ring else { return }
        BoostMlRingBufferStore.save(ring)
    }
}
