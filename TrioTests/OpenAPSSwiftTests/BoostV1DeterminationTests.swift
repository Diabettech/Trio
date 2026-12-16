import Foundation
import Testing
@testable import Trio

/// The Boost-active determination runs the V1 engine (BoostV1Engine, parity-checked against AAPS
/// DetermineBasalBoost in BoostV5Core). These tests cover Trio's side: that active mode reaches the
/// engine and the stock path does not, that the inputs it builds carry the values AAPS gives the
/// engine, and that the user's SMB-off lever still stands.
@Suite("Boost V1 determination") struct BoostV1DeterminationTests {
    private let now = Date(timeIntervalSince1970: 1_792_000_000) // 2026-10-14

    private func profile() -> Profile {
        var p = Profile()
        p.currentBasal = 1.0
        p.maxDailyBasal = 1.5
        p.maxBasal = 3.0
        p.minBg = 90
        p.maxBg = 160
        p.sens = 40
        p.carbRatio = 10
        p.thresholdSetting = 70
        p.maxIob = 6
        p.enableSMBAlways = true
        p.enableUAM = true
        p.bolusIncrement = 0.05
        p.smbInterval = 3
        return p
    }

    private func preferences(_ mode: BoostMode, boostMaxIOB: Decimal = 12, dynamicIsf: DynamicIsfState = .off) -> Preferences {
        var p = Preferences()
        p.useNewFormula = dynamicIsf != .off
        p.sigmoid = dynamicIsf == .sigmoid
        p.boostMaxIOB = boostMaxIOB
        p.curve = .rapidActing
        p.useCustomPeakTime = false
        p.boostMode = mode
        return p
    }

    private func tick(_ value: Decimal, _ k: Int) -> IobResult {
        let time = now.addingTimeInterval(Double(k) * 300)
        let zeroTemp = IobResult.IobWithZeroTemp(
            iob: value, activity: 0, basaliob: value, bolusiob: 0, netbasalinsulin: 0, bolusinsulin: 0, time: time
        )
        var result = IobResult(
            iob: value, activity: 0, basaliob: value, bolusiob: 0, netbasalinsulin: 0, bolusinsulin: 0,
            time: time, iobWithZeroTemp: zeroTemp, lastBolusTime: nil, lastTemp: nil
        )
        if k == 0 {
            result.lastBolusTime = UInt64(now.addingTimeInterval(-3600).timeIntervalSince1970 * 1000)
            let nowMs = UInt64(now.timeIntervalSince1970 * 1000)
            result.lastTemp = IobResult.LastTemp(rate: 0, timestamp: now, started_at: now, date: nowMs, duration: 30)
        }
        return result
    }

    private func iob(_ value: Decimal) -> [IobResult] {
        (0 ..< 48).map { tick(value, $0) }
    }

    private func variables(smbIsOff: Bool = false, tdd: Decimal = 0, override: Decimal? = nil) -> TrioCustomOrefVariables {
        TrioCustomOrefVariables(
            average_total_data: tdd, weightedAverage: tdd, currentTDD: tdd, past2hoursAverage: 0, date: now,
            overridePercentage: override ?? 100, useOverride: override != nil, duration: 0, unlimited: true,
            overrideTarget: 0,
            smbIsOff: smbIsOff, advancedSettings: false, isfAndCr: false, isf: override != nil, cr: false,
            smbIsScheduledOff: false, start: 0, end: 0, smbMinutes: 30, uamMinutes: 30
        )
    }

    private func run(
        _ mode: BoostMode,
        smbIsOff: Bool = false,
        glucose: Decimal = 190,
        delta: Decimal = 6,
        boostMaxIOB: Decimal = 12,
        dynamicIsf: DynamicIsfState = .off,
        tdd: Decimal = 0,
        autosens: Decimal = 1.0,
        override: Decimal? = nil
    ) throws -> Determination? {
        let readingTime = now.addingTimeInterval(-1800)
        let readings = [BloodGlucose(
            sgv: 120, date: Decimal(readingTime.timeIntervalSince1970 * 1000), dateString: readingTime, glucose: 120
        )]
        return try DeterminationGenerator.determineBasal(
            profile: profile(),
            preferences: preferences(mode, boostMaxIOB: boostMaxIOB, dynamicIsf: dynamicIsf),
            currentTemp: TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: now),
            iobData: iob(0.2),
            mealData: ComputedCarbs(
                carbs: 0, mealCOB: 0, currentDeviation: 0, maxDeviation: 0, minDeviation: 0,
                slopeFromMaxDeviation: 0, slopeFromMinDeviation: 0, allDeviations: [0, 0, 0, 0, 0], lastCarbTime: 0
            ),
            autosensData: Autosens(ratio: autosens, newisf: nil),
            glucoseStatus: GlucoseStatus(
                delta: delta, glucose: glucose, noise: 0, shortAvgDelta: 4, longAvgDelta: 3, date: now,
                lastCalIndex: nil, device: "test"
            ),
            microBolusAllowed: true,
            trioCustomOrefVariables: variables(smbIsOff: smbIsOff, tdd: tdd, override: override),
            currentTime: now,
            boostV1Context: mode == .active ? .preview : nil,
            boostGlucose: readings
        )
    }

    @Test("Boost active uses the ISF Trio presents, whatever Trio's Dynamic ISF setting") func trioIsf() throws {
        // Boost scales Trio's ISF by its activity profile %, read from a fresh snapshot. The host app's live one
        // is dated after this test's October clock, so it is not fresh (REVIEW.md) and the scale is 100%.
        let snap = BoostActivityStore.shared.snapshot
        let percent = snap.map { $0.isFresh(at: now) ? Decimal($0.profilePercent) : 100 } ?? 100
        // Stock oref reports its ISF rounded to a whole number, the V1 engine to 0.1.
        func boostMatches(_ v1: Decimal?, stock: Decimal?) -> Bool {
            guard let v1, let stock else { return false }
            return abs(v1 - stock * 100 / percent) <= 50 / percent + 0.05 // stock's ±0.5, scaled, plus V1's 0.05
        }
        // Dynamic ISF off: the profile ISF of 40, divided by autosens when it moves, as in stock.
        for ratio: Decimal in [1.0, 1.3] {
            let stock = try #require(try run(.off, tdd: 40, autosens: ratio)?.isf)
            #expect(stock == (40 / ratio).jsRounded())
            #expect(boostMatches(try run(.active, tdd: 40, autosens: ratio)?.isf, stock: stock))
        }
        for state in [DynamicIsfState.logrithmic, .sigmoid] {
            let stock = try #require(try run(.off, dynamicIsf: state, tdd: 40)?.isf)
            #expect(abs(stock - 40) > 1) // Trio's dynamic ISF moved it
            #expect(boostMatches(try run(.active, dynamicIsf: state, tdd: 40)?.isf, stock: stock))
        }
    }

    @Test("Active mode runs the V1 engine and carries its telemetry") func activeRunsV1() throws {
        let det = try #require(try run(.active))
        let v1 = try #require(det.boostV1)
        #expect(det.reason.contains("Boost V1 tier \(v1.tier)"))
        // The engine's inputs: profile target midpoint, the 12 U default Boost max IOB reduced to max IOB 6
        // (at the old hidden 1.0 U every daytime SMB stopped once IOB reached 1 U), the LGS threshold, and
        // the 60-minute low from the one reading.
        #expect(v1.inputTargetBg == 125)
        #expect(v1.v6MaxIob == 6.0)
        #expect(v1.lgsThreshold == 70)
        #expect(v1.recentLowBg == 120)
    }

    @Test("The V1 tiers see the set Boost max IOB") func v1TiersSeeBoostMaxIob() throws {
        // IOB 0.2 U: at the default the UAM tier fires; a limit of 0.3 leaves it 0.1 U of headroom, and
        // a limit of 0.1, below IOB, locks every Boost tier out so the engine falls to enhanced oref1.
        let open = try #require(try run(.active))
        #expect(open.boostV1?.tier == "UAM_HIGH_BOOST")
        let clamped = try #require(try run(.active, boostMaxIOB: 0.3))
        #expect(clamped.boostV1?.tier == "UAM_HIGH_BOOST")
        #expect((clamped.units ?? 0) < (open.units ?? 0))
        let locked = try #require(try run(.active, boostMaxIOB: 0.1))
        #expect(locked.boostV1?.tier != "UAM_HIGH_BOOST")
        // The 12 U default survives a save and reload unchanged.
        let reloaded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(Preferences()))
        #expect(reloaded.boostMaxIOB == 12)
    }

    @Test("A set Boost max IOB is a lower limit; max IOB still caps it") func setBoostMaxIobIsALimit() throws {
        let lower = try #require(try run(.active, boostMaxIOB: 2)?.boostV1)
        #expect(lower.v6MaxIob == 2.0)
        let higher = try #require(try run(.active, boostMaxIOB: 10)?.boostV1)
        #expect(higher.v6MaxIob == 6.0)
        var prefs = Preferences()
        var profile = profile()
        #expect(BoostV1Determination.boostMaxIob(preferences: prefs, profile: profile) == 6.0)
        profile.maxIob = 9 // the default follows a change to max IOB on the next cycle
        #expect(BoostV1Determination.boostMaxIob(preferences: prefs, profile: profile) == 9.0)
        profile.maxIob = 15 // but no further than the setting's own 12 U maximum
        #expect(BoostV1Determination.boostMaxIob(preferences: prefs, profile: profile) == 12.0)
        prefs.boostMaxIOB = 3
        #expect(BoostV1Determination.boostMaxIob(preferences: prefs, profile: profile) == 3.0)
    }

    @Test("A file from before the 12 U default migrates once; a saved value survives") func boostMaxIobMigration() throws {
        func decode(_ json: String) throws -> Preferences {
            try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        }
        // The hidden setting was the factory 1.0 or an auto-config copy, never a choice.
        #expect(try decode(#"{"boostMaxIOB": 1.0}"#).boostMaxIOB == 12)
        #expect(try decode(#"{"boostMaxIOB": 8.0}"#).boostMaxIOB == 12)
        #expect(try decode(#"{"boostMaxIOB": 3.0, "boostMaxIOBMigrated": true}"#).boostMaxIOB == 3)
        #expect(try decode(#"{"boostMaxIOB": 30, "boostMaxIOBMigrated": true}"#).boostMaxIOB == 12)
        #expect(try decode(#"{"boostMaxIOB": 0, "boostMaxIOBMigrated": true}"#).boostMaxIOB == 0.1)
        var set = Preferences()
        set.boostMaxIOB = 4
        let roundTrip = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(set))
        #expect(roundTrip.boostMaxIOB == 4)
    }

    @Test("Shadow and off keep the stock determination") func stockPathUnchanged() throws {
        for mode in [BoostMode.off, .shadow] {
            let det = try #require(try run(mode))
            #expect(det.boostV1 == nil)
            #expect(!det.reason.contains("Boost V1"))
        }
    }

    @Test("The SMB-off lever stands in Boost") func smbOffLever() throws {
        let det = try #require(try run(.active, smbIsOff: true))
        #expect(det.units == nil)
        #expect(det.reason.contains("SMB off (user lever)"))
    }

    @Test("No reading in the last hour gives AAPS's 999") func recentLowDefault() {
        #expect(BoostV1Determination.recentLowBg60Min([], now: now) == 999)
    }

    @Test("The loop's SMB interval check has no slack, as in AAPS LoopPlugin") func smbFrequency() {
        let nowMs = UInt64(now.timeIntervalSince1970 * 1000)
        // 4 min 59 s since the last bolus with a 5-minute interval: V1's own check (6 s slack)
        // would dose; the loop check withholds it.
        #expect(BoostV1Determination.smbFrequencyExceeded(
            lastBolusTimeMs: nowMs - 299_000, now: now, smbIntervalMin: 5
        ))
        // At exactly the interval AAPS allows it (last + interval > now is false).
        #expect(!BoostV1Determination.smbFrequencyExceeded(
            lastBolusTimeMs: nowMs - 300_000, now: now, smbIntervalMin: 5
        ))
        #expect(!BoostV1Determination.smbFrequencyExceeded(
            lastBolusTimeMs: nowMs - 301_000, now: now, smbIntervalMin: 5
        ))
        // No bolus on record never blocks.
        #expect(!BoostV1Determination.smbFrequencyExceeded(lastBolusTimeMs: 0, now: now, smbIntervalMin: 5))
        #expect(!BoostV1Determination.smbFrequencyExceeded(lastBolusTimeMs: nil, now: now, smbIntervalMin: 5))
    }

    @Test("Insulin peak as AAPS coerces it") func insulinPeak() {
        var prefs = Preferences()
        var p = Profile()
        p.curve = .ultraRapid
        prefs.useCustomPeakTime = true
        p.insulinPeakTime = 38
        #expect(BoostV1Determination.insulinPeakMinutes(profile: p, preferences: prefs, lyumjev: false) == 38)
        p.insulinPeakTime = 20
        #expect(BoostV1Determination.insulinPeakMinutes(profile: p, preferences: prefs, lyumjev: false) == 30)
        prefs.useCustomPeakTime = false
        #expect(BoostV1Determination.insulinPeakMinutes(profile: p, preferences: prefs, lyumjev: false) == 55)
        #expect(BoostV1Determination.insulinPeakMinutes(profile: p, preferences: prefs, lyumjev: true) == 45)
        p.curve = .rapidActing
        #expect(BoostV1Determination.insulinPeakMinutes(profile: p, preferences: prefs, lyumjev: false) == 75)
    }

    @Test("A manual reading in the last 15 minutes blocks SMBs, as AAPS's calibration block does") func calibrationBlock() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        func reading(_ minutesAgo: Double, manual: Bool) -> BloodGlucose {
            let date = now.addingTimeInterval(-minutesAgo * 60)
            return BloodGlucose(
                sgv: manual ? nil : 120, date: Decimal(date.timeIntervalSince1970 * 1000), dateString: date,
                glucose: manual ? 120 : nil
            )
        }
        #expect(BoostV1Determination.calibrationBlocked([reading(5, manual: true)], now: now))
        #expect(!BoostV1Determination.calibrationBlocked([reading(16, manual: true)], now: now))
        #expect(!BoostV1Determination.calibrationBlocked([reading(5, manual: false)], now: now))
        #expect(!BoostV1Determination.calibrationBlocked([reading(-1, manual: true)], now: now))
    }

    @Test("The activity profile % applies only with no override percentage running") func activityPercentAtOverride() {
        let snap = BoostActivitySnapshot(
            steps30min: 0, steps60min: 0, latestHeartRate: 0, restingHeartRate: 0,
            exerciseActive: true, inPostExerciseWindow: false, asleep: false,
            exerciseState: "active", profilePercent: 80, targetBgMgdl: 150, updatedAt: now
        )
        var v = variables()
        #expect(BoostActivityStore.dosingProfilePercent(snap, v) == 80)
        #expect(BoostActivityStore.dosingProfilePercent(nil, v) == 100)
        v.useOverride = true
        v.overridePercentage = 100
        #expect(BoostActivityStore.dosingProfilePercent(snap, v) == 80)
        v.overridePercentage = 50
        #expect(BoostActivityStore.activityProfilePercent(snap, v) == 100)
        // AAPS's profileSwitch: the override's percentage takes the activity percentage's place.
        #expect(BoostActivityStore.dosingProfilePercent(snap, v) == 50)
        #expect(BoostActivityStore.dosingProfilePercent(nil, v) == 50)
        v.useOverride = false
        #expect(BoostActivityStore.dosingProfilePercent(snap, v) == 80)
    }

    @Test("Targets are held to AAPS's limits, and the activity target applies only with no temp target") func targets() {
        typealias D = BoostV1Determination
        #expect(D.engineTargets(minBg: 60, maxBg: 250, tempTargetSet: false, activityTargetMgdl: nil) == (72, 200))
        #expect(D.engineTargets(minBg: 190, maxBg: 300, tempTargetSet: true, activityTargetMgdl: nil) == (180, 270))
        #expect(D.engineTargets(minBg: 100, maxBg: 100, tempTargetSet: false, activityTargetMgdl: 150) == (150, 150))
        #expect(D.engineTargets(minBg: 120, maxBg: 120, tempTargetSet: true, activityTargetMgdl: 150) == (120, 120))
    }

    @Test("The cycle context reads Lyumjev from the newest bolus that names its insulin") func lyumjevFromHistory() {
        func bolus(_ minutesAgo: Double, _ insulin: String?) -> PumpHistoryEvent {
            PumpHistoryEvent(
                id: UUID().uuidString, type: .bolus, timestamp: now.addingTimeInterval(-minutesAgo * 60), amount: 0.5,
                isSMB: true, insulinType: insulin
            )
        }
        func lyumjev(_ history: [PumpHistoryEvent]) -> Bool {
            BoostV1CycleContext.from(pumpHistory: history, clock: now, persistState: false).lyumjev
        }
        #expect(lyumjev([bolus(5, "lyumjev"), bolus(60, "novolog")]))
        #expect(!lyumjev([bolus(5, "fiasp"), bolus(60, "lyumjev")]))
        #expect(lyumjev([bolus(5, nil), bolus(60, "lyumjev")])) // an event that names no insulin is passed over
        #expect(!lyumjev([]))
    }

    @Test("An override's percentage reaches V1 twice, as an AAPS profile switch percentage does") func overridePercentTwice() throws {
        let base = try #require(try run(.active, tdd: 40))
        let baseBasal = try #require(base.boostV1?.currentBasal)
        let baseIsf = try #require(base.isf)
        // 50%: the override halves the basal and doubles the ISF, and Boost applies the percentage again.
        let half = try #require(try run(.active, tdd: 40, override: 50))
        #expect(abs(try #require(half.boostV1?.currentBasal) - baseBasal * 0.25) < 1E-9)
        #expect(abs(try #require(half.isf) - baseIsf * 4) <= 0.2)
        // 120%: 1.44 times the basal, the ISF divided by 1.44.
        let raised = try #require(try run(.active, tdd: 40, override: 120))
        #expect(abs(try #require(raised.boostV1?.currentBasal) - baseBasal * 1.44) < 1E-9)
        #expect(abs(try #require(raised.isf) - baseIsf / 1.44) <= 0.2)
    }
}
