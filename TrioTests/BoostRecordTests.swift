import Foundation
import Testing
@testable import Trio

/// The Nightscout record of a Boost cycle: which limit is named as deciding V6's dose, and the readable
/// summary built from the record (BoostPort/docs/NIGHTSCOUT_RECORD_PROPOSAL.md).
@Suite("BoostRecordTests") struct BoostRecordTests {
    private func limit(_ state: MealHypothesis, _ insulin: Double, _ r: GateReductions = GateReductions())
        -> (BoostLimit, String?, Double?)
    {
        let l = BoostRecord.engineLimit(
            state: state, insulinToDeliver: insulin, reductions: r, confirmedCapU: 2.5, committedCapU: 1.0
        )
        return (l.limit, l.brake, l.limitU)
    }

    @Test("A COMMITTED dose at the committed cap names the cap and its value") func committedCap() {
        #expect(limit(.committed, 1.0) == (.committedCap, nil, 1.0))
        #expect(limit(.committed, 0.6) == (.v6Sizing, nil, nil))
        #expect(limit(.confirmed, 2.5) == (.confirmedCap, nil, 2.5))
    }

    @Test("A later limit wins over an earlier one, in the order the engine applies them") func order() {
        var r = GateReductions(maxIobClampApplied: true, iobHeadroomBrake: 0.6)
        #expect(limit(.committed, 1.0, r) == (.v6Brake, "iob_headroom", nil))
        r = GateReductions(maxIobClampApplied: true)
        #expect(limit(.committed, 1.0, r) == (.maxIobHeadroom, nil, nil))
        r = GateReductions(iobHeadroomBrake: 0.6, dynamicSpikeCapped: true)
        #expect(limit(.idle, 0.5, r) == (.v6Brake, "spike_cap", nil))
        #expect(limit(.idle, 0.5, GateReductions(hardGateFired: "min_guard_bg")) == (.predictedLow, nil, nil))
        r = GateReductions(postActionRiskCheck: 0.5, decelerationBrake: 0.8, sensorQualityCheck: 0.5)
        #expect(limit(.idle, 0.5, r) == (.v6Brake, "post_action_risk,deceleration,sensor_quality", nil))
        #expect(limit(.idle, 0.5, GateReductions(hardGateFired: "max_delta")) == (.v6Brake, "hard_gate:max_delta", nil))
    }

    func record(
        smb: Double, v1: Double?, state: String, doser: String, limit: BoostLimit, limitU: Double? = nil,
        raises: [String] = [], activityPct: Double = 100
    ) -> BoostRecord {
        BoostRecord(
            version: "6.3.3", mode: "active",
            dose: .init(
                proposedSmbU: smb, v1SmbU: v1, v6SmbU: smb, tempRateUh: 3.5, tempMin: 30, doser: doser,
                limitedBy: limit.rawValue, limitU: limitU, raisedBy: raises
            ),
            meal: .init(state: state, score: 0.86, ageCycles: 5, announced: true),
            gate: .init(open: true, lieIn: false, postRescue: false),
            glucose: .init(bg: 195, delta: 15, eventual: 331, iobU: 5.126, cobG: 80.7),
            isf: .init(
                profile: 60, current: 42.4, dosing: 40.23, useTdd: true, tdd: 43.25, velocityPct: 100,
                autosens: 1, activityPct: activityPct
            ),
            limits: .init(maxIobU: 8, committedCapU: 1, confirmedCapU: 2.5, smb60mU: 2.25, cumulativeCapU: 10),
            debug: "boostV5[active]: state=COMMITTED"
        )
    }

    @Test("The summary leads with what was given, the phase and V1's figure, as in user R's 13:53 cycle") func summaryR() {
        let s = record(smb: 1.0, v1: 2.0, state: "COMMITTED", doser: "v6", limit: .committedCap, limitU: 1.0)
            .summary(delivered: true, mmol: false)
        #expect(s.hasPrefix(
            "Gave 1.00 U now + 3.50 U/h for 30 min. Meal under way. The meal-dose limit of 1.00 U (setting: Meal dose cap, committed (U)) (standard dose would be 2.00 U)."
        ))
        #expect(s.contains("| Glucose: 195 ↑ +15/5min, heading to 331 |"))
        #expect(s.contains("| Insulin: IOB 5.1 U, COB 81 g |"))
        #expect(s.hasSuffix("| Sensitivity: ISF 42.4 (profile 60.0), dosing ISF 40.2")) // gate open: no Boost part
        #expect(!s.contains(";")) // injectTDD splits the uploaded reason at its first semicolon
    }

    @Test("Proposed, mmol/L, a safety limit and a raise read as such") func summaryVariants() {
        let s = record(
            smb: 0.05, v1: 0.4, state: "OBSERVING", doser: "v6", limit: .postRescue,
            raises: ["inactivity"], activityPct: 130
        ).summary(delivered: false, mmol: true)
        #expect(s.hasPrefix("Proposes 0.05 U now"))
        #expect(
            s
                .contains(
                    "Watching a rise. Held back after a recent low (standard dose would be 0.40 U). Raised to 130% for low activity (setting: Inactivity profile %)."
                )
        )
        #expect(s.contains("Glucose: 10.8 ↑ +0.8/5min, heading to 18.4"))
        #expect(!s.contains("Safety"))
    }

    @Test("The arrow uses the thresholds shared with AAPS") func arrows() {
        func arrow(_ delta: Double) -> String {
            var r = record(smb: 0, v1: nil, state: "IDLE", doser: "v6", limit: .v6Sizing)
            r.glucose.delta = delta
            let s = r.summary(delivered: true, mmol: false)
            guard let range = s.range(of: "Glucose: 195 ") else { return "" }
            return String(s[range.upperBound...].prefix(1))
        }
        #expect([6, 5, 3, 2, -2, -3, -5, -6].map(arrow) == ["↑", "↗", "↗", "→", "→", "↘", "↘", "↓"])
    }

    @Test("A closed gate is named; the tranche hold and release are stated in the headline") func gateAndTranche() {
        var r = record(smb: 0.3, v1: 0.3, state: "IDLE", doser: "v1", limit: .sleep)
        r.gate = .init(open: false, closedBy: "sleep", lieIn: false, postRescue: false)
        #expect(r.summary(delivered: true, mmol: false).hasSuffix(" | Boost off: asleep"))
        r.gate.closedBy = "night_window"
        #expect(r.summary(delivered: true, mmol: false).hasSuffix(" | Boost off: night window"))

        var hold = record(smb: 0.9, v1: 0.6, state: "CONFIRMED", doser: "v6", limit: .trancheHold)
        hold.dose.heldU = 1.35
        #expect(
            hold.summary(delivered: true, mmol: false)
                .contains("Meal confirmed. 1.35 U held to see if the rise continues (standard dose would be 0.60 U).")
        )
        var release = record(smb: 1.6, v1: 0.6, state: "COMMITTED", doser: "v6", limit: .committedCap, limitU: 1.0)
        release.dose.releasedU = 0.6
        #expect(release.summary(delivered: true, mmol: false).contains(" Includes 0.60 U released from the earlier hold."))
        var otherLimit = record(smb: 0.9, v1: 0.6, state: "COMMITTED", doser: "v6", limit: .v6Sizing)
        otherLimit.dose.heldU = 1.35 // an outstanding hold on a later cycle is not a new hold
        #expect(!otherLimit.summary(delivered: true, mmol: false).contains("U held to see"))
        #expect(BoostRecord.deliveredRelease(0.6, smbU: 0) == nil) // withheld later in the cycle
        #expect(BoostRecord.deliveredRelease(0.6, smbU: 0.4) == 0.4)
        #expect(BoostRecord.deliveredRelease(0.6, smbU: 1.6) == 0.6)
    }

    @Test("The uploaded reason drops Boost's tokens and keeps the algorithm's text") func uploadedReason() throws {
        let reason = "COB: 80, Dev: 126; Eventual BG 331 >= 110, insulinReq 2.87. Standard dose 2U. "
            + "boostV5[active]: state=COMMITTED score=0.86 wouldSMB=1.00U; tranche=1.000,1.000,held=0.000;"
        var det = try #require(Determination(from: #"{"reason":"x","deliverAt":"2026-11-30T14:53:20.000Z"}"#))
        det.reason = reason
        BoostRecordStore.shared.put(
            record(smb: 1, v1: 2, state: "COMMITTED", doser: "v6", limit: .v6Sizing), deliverAt: try #require(det.deliverAt)
        )
        let up = try #require(BoostRecord.withSummary(det, delivered: true, mmol: false)).reason
        #expect(up.hasPrefix("Gave 1.00 U now"))
        #expect(up.hasSuffix(" || COB: 80, Dev: 126; Eventual BG 331 >= 110, insulinReq 2.87. Standard dose 2U."))
        #expect(!up.contains("boostV5["))
        det.reason = "Eventual BG 120 >= 110. boostV5[active]: state=IDLE score=0.1 wouldSMB=0.00U;, TDD: 43.25 U"
        BoostRecordStore.shared.put(
            record(smb: 0, v1: 0, state: "IDLE", doser: "v6", limit: .v6Sizing), deliverAt: try #require(det.deliverAt)
        )
        #expect(
            try #require(BoostRecord.withSummary(det, delivered: true, mmol: false)).reason
                .hasSuffix(" || Eventual BG 120 >= 110., TDD: 43.25 U")
        ) // the uploader's TDD survives the cut
        let once = try #require(BoostRecord.withSummary(det, delivered: true, mmol: false))
        #expect(BoostRecord.withSummary(once, delivered: true, mmol: false)?.reason == once.reason) // once only
    }

    @Test("No SMB says why, and V1 dosing at night is not called a meal phase") func summaryNoSmb() {
        var night = record(smb: 0, v1: 0.3, state: "IDLE", doser: "v1", limit: .nightMode)
        night.gate = .init(open: false, closedBy: BoostLimit.nightWindow.rawValue, lieIn: false, postRescue: false)
        let s = night.summary(delivered: true, mmol: false)
        #expect(
            s
                .hasPrefix(
                    "No extra insulin + 3.50 U/h for 30 min: night mode (setting: Boost Night Mode). Night or sleep rules (standard dosing)."
                )
        )
        #expect(!s.contains("standard dose would be"))
    }

    @Test(
        "The phase names a closed gate, and a daytime V1 low suspend keeps the meal phase, as in user R's 11:04 cycle"
    ) func phaseFollowsGate() {
        let day = record(smb: 0, v1: 0, state: "IDLE", doser: "v1", limit: .lowSuspend)
            .summary(delivered: true, mmol: false)
        #expect(!day.contains("Night or sleep rules"))
        #expect(day.contains("No meal seen"))
        var highTarget = record(smb: 0, v1: 0, state: "IDLE", doser: "v1", limit: .v6Sizing)
        highTarget.gate = .init(open: false, closedBy: BoostLimit.highTt.rawValue, lieIn: false, postRescue: false)
        #expect(
            highTarget.summary(delivered: true, mmol: false)
                .contains("Boost off for a high temp or override target (standard dosing)")
        )
    }

    @Test("The store finds a record by deliverAt to the millisecond and keeps the newest 24") func store() {
        let store = BoostRecordStore()
        let t0 = Date(timeIntervalSince1970: 1_796_046_800.123)
        let r = record(smb: 1, v1: 2, state: "COMMITTED", doser: "v6", limit: .v6Sizing)
        for i in 0 ..< 30 { store.put(r, deliverAt: t0.addingTimeInterval(Double(i) * 300)) }
        #expect(store.record(deliverAt: t0) == nil)
        #expect(store.record(deliverAt: t0.addingTimeInterval(29 * 300 + 0.0001)) == r)
    }

    @Test("The gate's closed-by reason follows the gate's own order") func gateClosedBy() {
        #expect(BoostV1Determination.gateClosedBy(gateReason: .sleep, highTt: true, sleepIn: true) == .sleep)
        #expect(BoostV1Determination.gateClosedBy(gateReason: .nightWindow, highTt: true, sleepIn: true) == .nightWindow)
        #expect(BoostV1Determination.gateClosedBy(gateReason: nil, highTt: true, sleepIn: true) == .highTt)
        #expect(BoostV1Determination.gateClosedBy(gateReason: nil, highTt: false, sleepIn: true) == .lieIn)
        #expect(BoostV1Determination.gateClosedBy(gateReason: nil, highTt: false, sleepIn: false) == nil)
    }

    @Test("A high temp or override target closes the gate unless Boost is allowed with one") func highTempTargetGate() throws {
        var profile = Profile()
        profile.temptargetSet = true
        profile.minBg = 150
        profile.maxBg = 150
        var preferences = Preferences()
        preferences.boostDynIsfNormalTarget = 99
        // Midday, outside the default night window
        let noon = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        let noOverride = overrideVariables(useOverride: false, target: 0)
        func closedBy(_ vars: TrioCustomOrefVariables) -> BoostLimit? {
            BoostV1Determination.boostActive(
                profile: profile, preferences: preferences, trioCustomOrefVariables: vars, clock: noon
            ).closedBy
        }
        #expect(closedBy(noOverride) == .highTt)
        preferences.boostAllowWithHighTt = true
        #expect(closedBy(noOverride) != .highTt)

        // An override's target counts as a temp target when none is set.
        profile.temptargetSet = false
        profile.minBg = 99
        profile.maxBg = 99
        preferences.boostAllowWithHighTt = false
        #expect(closedBy(noOverride) != .highTt)
        #expect(closedBy(overrideVariables(useOverride: true, target: 150)) == .highTt)
        #expect(closedBy(overrideVariables(useOverride: true, target: 99)) != .highTt)
        #expect(closedBy(overrideVariables(useOverride: false, target: 150)) != .highTt)
        preferences.boostAllowWithHighTt = true
        #expect(closedBy(overrideVariables(useOverride: true, target: 150)) != .highTt)

        // A set temp target decides, as in the engine's targets: a low one with a high override stays open.
        profile.temptargetSet = true
        preferences.boostAllowWithHighTt = false
        #expect(closedBy(overrideVariables(useOverride: true, target: 150)) != .highTt)
    }

    @Test("Boost's own recovery target keeps Boost on and allows SMB; a target the person set does not") func recoveryTarget()
        throws
    {
        let noon = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        let startMs = (noon.timeIntervalSince1970 - 600) * 1000
        let saved = (BoostActivityStore.shared.snapshot, BoostActivityStore.boostRecoveryTtStartMs)
        defer {
            BoostActivityStore.shared.snapshot = saved.0
            BoostActivityStore.boostRecoveryTtStartMs = saved.1
        }
        var snap = BoostActivitySnapshot(
            steps30min: 500, steps60min: 1000, latestHeartRate: 0, restingHeartRate: 0,
            exerciseActive: false, inPostExerciseWindow: true, asleep: false,
            exerciseState: "normal", profilePercent: 100, targetBgMgdl: nil, updatedAt: noon
        )
        snap.recoveryState = RecoveryState(recoveryWindowEndMs: startMs + 7_200_000, activeRecoveryScale: 0.5)
        BoostActivityStore.shared.snapshot = snap
        BoostActivityStore.boostRecoveryTtStartMs = startMs

        var profile = Profile()
        profile.temptargetSet = true
        profile.minBg = 144
        profile.maxBg = 144
        profile.boostTempTargetStartMs = startMs
        var preferences = Preferences()
        preferences.boostDynIsfNormalTarget = 99
        preferences.boostPostExerciseEnabled = true
        let vars = overrideVariables(useOverride: false, target: 0)
        func closedBy() -> BoostLimit? {
            BoostV1Determination.boostActive(
                profile: profile, preferences: preferences, trioCustomOrefVariables: vars, clock: noon
            ).closedBy
        }
        #expect(BoostV1Determination.boostRecoveryTtActive(profile: profile, preferences: preferences, clock: noon))
        #expect(closedBy() != .highTt)
        // A target the person set later is theirs: it switches Boost off as before.
        profile.boostTempTargetStartMs = startMs + 300_000
        #expect(!BoostV1Determination.boostRecoveryTtActive(profile: profile, preferences: preferences, clock: noon))
        #expect(closedBy() == .highTt)
        // Recovery switched off: Boost's own target no longer counts either.
        profile.boostTempTargetStartMs = startMs
        preferences.boostPostExerciseEnabled = false
        #expect(closedBy() == .highTt)
    }

    @Test("The activity monitor reads the temp target the loop applies, an older one resurfacing included") func loopTempTarget() throws {
        let t0 = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10)))
        func target(_ minutesIn: Double, _ mgdl: Decimal?, duration: Decimal) -> TempTarget {
            TempTarget(
                name: nil, createdAt: t0.addingTimeInterval(minutesIn * 60), targetTop: mgdl, targetBottom: mgdl,
                duration: duration, enteredBy: nil, reason: nil, isPreset: nil, enabled: nil, halfBasalTarget: nil
            )
        }
        let schedule = BGTargets(
            units: .mgdL, userPreferredUnits: .mgdL, targets: [BGTargetEntry(low: 100, high: 100, start: "00:00:00", offset: 0)]
        )
        /// What the loop applies, from Targets.lookup, and what the monitor's reader says, for the same file.
        func both(_ targets: [TempTarget], at minutesIn: Double) throws -> (loop: Decimal?, monitor: Decimal?) {
            let now = t0.addingTimeInterval(minutesIn * 60)
            let (looked, index) = try Targets.lookup(targets: schedule, tempTargets: targets, profile: Profile(), now: now)
            let entry = looked.targets[index]
            return (entry.temptargetSet == true ? entry.low : nil, BoostV5Adapter.loopTempTarget(targets, now: now)?.targetBottom)
        }
        let first = target(0, 150, duration: 120) // 10:00, 150 mg/dL for two hours
        let second = target(30, 120, duration: 15) // 10:30, replaced by a remote command: no cancel written
        // While the second runs both see it; once it expires the loop applies the first again, and so must the monitor.
        #expect(try both([first, second], at: 40) == (120, 120))
        #expect(try both([first, second], at: 50) == (150, 150))
        #expect(try both([first, second], at: 130) == (nil, nil))
        // Replaced from the Adjustments screen, which writes a cancel a second before: nothing resurfaces.
        let cancel = TempTarget.cancel(at: t0.addingTimeInterval(30 * 60 - 1))
        #expect(try both([first, cancel, second], at: 50) == (nil, nil))
        // A target or a cancel dated ahead hides nothing.
        #expect(try both([first, target(90, 130, duration: 30)], at: 50) == (150, 150))
        #expect(try both([first, TempTarget.cancel(at: t0.addingTimeInterval(90 * 60))], at: 50) == (150, 150))
        // A malformed entry stops the search on both sides, even an expired one with a running target behind it.
        #expect(try both([first, target(30, nil, duration: 10)], at: 50) == (nil, nil))
        #expect(try both([], at: 50) == (nil, nil))
    }

    private func overrideVariables(useOverride: Bool, target: Decimal) -> TrioCustomOrefVariables {
        TrioCustomOrefVariables(
            average_total_data: 0, weightedAverage: 0, currentTDD: 0, past2hoursAverage: 0, date: Date(),
            overridePercentage: 100, useOverride: useOverride, duration: 0, unlimited: true, overrideTarget: target,
            smbIsOff: false, advancedSettings: false, isfAndCr: false, isf: false, cr: false,
            smbIsScheduledOff: false, start: 0, end: 0, smbMinutes: 30, uamMinutes: 30
        )
    }

    @Test("The gate's reason is nil exactly when BoostGate.isOpen, named in AAPS's order") func gateReason() {
        for bits in 0 ..< 16 {
            let (period, window, v6, sleeping) = (bits & 1 != 0, bits & 2 != 0, bits & 4 != 0, bits & 8 != 0)
            let reason = BoostV5Adapter.gateClosedReason(
                nightSleepPeriod: period, inNightWindow: window, v6Active: v6, detectorSleeping: sleeping
            )
            let open = BoostGate.isOpen(nightSleepPeriod: period, inNightWindow: window, v6Active: v6, detectorSleeping: sleeping)
            #expect((reason == nil) == open)
            if window {
                #expect(reason == .nightWindow)
            } else if period || (v6 && sleeping) {
                #expect(reason == .sleep)
            }
            #expect(reason != .nightMode) // night_mode means only that night mode turned the SMB off
        }
    }

    @Test("A tranche hold replaces only a limit from sizing V6's dose") func trancheHold() {
        func hold(_ limit: BoostLimit, fromDose: Bool = true) -> BoostLimit {
            BoostRecord.withTrancheHold(limit, fromDose: fromDose, trancheRan: true, confirmed: true, heldU: 0.5)
        }
        #expect(hold(.confirmedCap) == .trancheHold)
        #expect(hold(.smbOff, fromDose: false) == .smbOff) // SMB off by a temp target: the hold did not decide it
        #expect(hold(.nightMode) == .nightMode)
        #expect(hold(.smbInterval) == .smbInterval)
        #expect(hold(.recoveryTt) == .recoveryTt) // the recovery cap cut the dose after the hold, as AAPS names it
        #expect(BoostRecord.withTrancheHold(.v6Sizing, fromDose: true, trancheRan: true, confirmed: true, heldU: 0) == .v6Sizing)
        #expect(
            BoostRecord
                .withTrancheHold(.v6Sizing, fromDose: true, trancheRan: false, confirmed: true, heldU: 0.5) == .v6Sizing
        )
        #expect(
            BoostRecord
                .withTrancheHold(.v6Sizing, fromDose: true, trancheRan: true, confirmed: false, heldU: 0.5) == .v6Sizing
        )
    }

    @Test("A determination carries boost only when the record is set, so stored JSON is unchanged") func determinationJson()
        throws
    {
        var det = try #require(Determination(from: #"{"reason":"x","deliverAt":"2026-11-30T13:53:20.423Z"}"#))
        #expect(!det.rawJSON.contains("\"boost\""))
        det.boost = record(smb: 1, v1: 2, state: "COMMITTED", doser: "v6", limit: .v6Sizing)
        let json = det.rawJSON
        #expect(json.contains("\"boost\""))
        #expect(json.contains("\"limitedBy\""))
        #expect(Determination(from: json)?.boost?.dose.limitedBy == "v6_sizing")
    }

    @Test("The full settings travel once, then only on change or after a day") func settingsOnce() throws {
        func clear() {
            UserDefaults.standard.removeObject(forKey: "boost.ns.settingsHash")
            UserDefaults.standard.removeObject(forKey: "boost.ns.settingsSentAt")
        }
        clear()
        defer { clear() }
        let at = Date(timeIntervalSince1970: 1_796_046_800)
        var r = record(smb: 1, v1: 2, state: "COMMITTED", doser: "v6", limit: .v6Sizing)
        r.settingsHash = BoostRecord.settingsSnapshot(Preferences()).hash
        let det = try #require(Determination(from: #"{"reason":"x","deliverAt":"2026-11-30T13:53:20.000Z"}"#))
        BoostRecordStore.shared.put(r, deliverAt: try #require(det.deliverAt))
        let first = BoostRecord.forUpload(det, enacted: false, preferences: Preferences(), now: at)
        #expect(first?.settings != nil)
        BoostRecord.settingsSent([nil, first], now: at)
        #expect(BoostRecord.forUpload(det, enacted: false, preferences: Preferences(), now: at)?.settings == nil)
        let dayLater = BoostRecord.forUpload(det, enacted: false, preferences: Preferences(), now: at.addingTimeInterval(86401))
        #expect(dayLater?.settings != nil)
        var changed = Preferences()
        changed.boostDynIsfNormalTarget = 110
        #expect(BoostRecord.forUpload(det, enacted: false, preferences: changed, now: at)?.settings != nil)
    }

    @Test("A malformed boost record does not stop a determination decoding") func malformedBoost() {
        let det = Determination(from: #"{"reason":"x","deliverAt":"2026-11-30T13:53:20.000Z","boost":42}"#)
        #expect(det != nil && det?.boost == nil)
    }

    @Test("The settings snapshot holds the Boost settings and its hash changes with them") func settings() {
        var p = Preferences()
        let a = BoostRecord.settingsSnapshot(p)
        #expect(a.values["boostMode"] != nil && a.values["max_iob"] != nil && a.values["useNewFormula"] == nil)
        #expect(a.hash.count == 16)
        p.boostDynIsfNormalTarget = 110
        #expect(BoostRecord.settingsSnapshot(p).hash != a.hash)
    }

    @Test("Each limit a user can change names its setting by the title on Trio's settings screens") func settingNames() {
        #expect(
            BoostLimit.committedCap
                .words(limitU: 1) == "The meal-dose limit of 1.00 U (setting: Meal dose cap, committed (U))"
        )
        #expect(
            BoostLimit.confirmedCap
                .words(limitU: 2.5) == "The meal-dose limit of 2.50 U (setting: Meal dose cap, confirmed (U))"
        )
        #expect(
            BoostLimit.maxIobHeadroom.words(limitU: nil) ==
                "Insulin on board at Boost's limit (settings: Boost max IOB (U), or Maximum Insulin on Board (IOB) if lower)"
        )
        #expect(
            BoostLimit.cumulative60m.words(limitU: 8) ==
                "The hourly SMB limit of 8.00 U reached (setting: Cumulative SMB cap / 60 min (U))"
        )
        #expect(BoostLimit.nightMode.words(limitU: nil) == "Night mode (setting: Boost Night Mode)")
        #expect(
            BoostLimit.recoveryTt.words(limitU: 1.2) ==
                "The limit of 1.20 U under Boost's post-exercise recovery target (settings: SMB scale and Standard dose cap (U))"
        )
        #expect(
            BoostLimit.lgsThreshold.words(limitU: nil, lgsThreshold: "84") ==
                "Glucose below or predicted below the suspend level (setting: Minimum Safety Threshold, 84, or higher from the target)"
        )
        #expect(
            BoostRaise.inactivity
                .words(activityPct: 120) == "Raised to 120% for low activity (setting: Inactivity profile %)"
        )
        // No screen decides these, so they keep their wording.
        for limit in [BoostLimit.v6Brake, .trancheHold, .v6Sizing, .lowSuspend, .predictedLow, .nonMealCap] {
            #expect(limit.settingWords == nil)
            #expect(!limit.words(limitU: 1).contains("setting"))
        }
    }

    @Test("Only V1's below-threshold suspend is lgs_threshold; its other zero temps stay low_suspend") func lgsThreshold() {
        // V1's reason from the 3 Dec 2026 device log.
        let below = "minPredBG 108, minGuardBG 57 (UAM), IOBpredBG 57; minGuardBG 57 (UAM) < 84lowSuspend=1;  Boost V1 tier NONE"
        #expect(BoostRecord.lowSuspendLimit(reason: below) == .lgsThreshold)
        #expect(BoostRecord.lowSuspendLimit(reason: "minGuardBG 57 (UAM) < 84" + BoostV1Engine.lowSuspendTag) == .lgsThreshold)
        #expect(
            BoostRecord
                .lowSuspendLimit(reason: "minGuardBG -12.5 (COB+UAM) < 72.5" + BoostV1Engine.lowSuspendTag) == .lgsThreshold
        )
        let eventual =
            "minPredBG 70, minGuardBG 85 (IOB), IOBpredBG 90; Eventual BG 75 < 100, setting 30m zero temp. lowSuspend=1; "
        #expect(BoostRecord.lowSuspendLimit(reason: eventual) == .lowSuspend)
        #expect(BoostRecord.lowSuspendLimit(reason: "Eventual BG 30 < 100, naive_eventualBG < 40. lowSuspend=1; ") == .lowSuspend)

        var r = record(smb: 0, v1: 0, state: "IDLE", doser: "v1", limit: .lgsThreshold)
        r.dose.tempRateUh = 0
        r.limits.lgsThresholdMgdl = 84
        #expect(r.summary(delivered: true, mmol: false).hasPrefix(
            "Stopped insulin: glucose below or predicted below the suspend level (setting: Minimum Safety Threshold, 84 mg/dL, or higher from the target)."
        ))
        #expect(r.summary(delivered: true, mmol: true).contains("Minimum Safety Threshold, 4.7 mmol/L, or higher"))
        #expect(r.liveActivityLine(deliveredU: 0)?.dose == "No extra bolus · Low predicted")
    }

    @Test("A low suspend names its lowest forecast and suspend level, as AAPS 6.4.3 does") func suspendLevels() throws {
        let below = "minPredBG 108, minGuardBG 57 (UAM), IOBpredBG 57; minGuardBG 57 (UAM) < 84lowSuspend=1;  Boost V1 tier NONE"
        let levels = try #require(BoostRecord.suspendLevels(reason: below))
        #expect(levels.lowest == 57 && levels.level == 84)
        #expect(BoostRecord.suspendLevels(reason: "Eventual BG 75 < 100, setting 30m zero temp. lowSuspend=1; ") == nil)
        let negative = try #require(BoostRecord.suspendLevels(reason: "minGuardBG -12.5 (COB+UAM) < 72.5lowSuspend=1; "))
        #expect(negative.lowest == -12.5 && negative.level == 72.5)

        var r = record(smb: 0, v1: 0, state: "IDLE", doser: "v1", limit: .lgsThreshold)
        r.dose.tempRateUh = 0
        r.limits.lgsThresholdMgdl = 84
        // The level is the setting: its value is not repeated.
        #expect(r.summary(delivered: true, mmol: false, suspend: levels).hasPrefix(
            "Stopped insulin: glucose now or its lowest forecast (57 mg/dL) is below the suspend level 84 mg/dL (setting: Minimum Safety Threshold)."
        ))
        // A level from the target: the setting's value is named.
        #expect(r.summary(delivered: true, mmol: false, suspend: (57, 90)).contains(
            "below the suspend level 90 mg/dL (setting: Minimum Safety Threshold, 84 mg/dL, or the level from the target)"
        ))
        #expect(
            r.summary(delivered: true, mmol: true, suspend: levels)
                .contains("(3.2 mmol/L) is below the suspend level 4.7 mmol/L")
        )

        // The mmol/L upload converts the reason first, which rewrites the suspend line: the levels stored with
        // the record are used.
        var det = try #require(Determination(from: #"{"reason":"x","deliverAt":"2026-11-30T15:08:20.000Z"}"#))
        det.reason = "minGuardBG: 3.2 (UAM) < 84lowSuspend=1; "
        BoostRecordStore.shared.put(r, deliverAt: try #require(det.deliverAt), suspend: levels)
        #expect(BoostRecord.suspendLevels(reason: det.reason) == nil)
        #expect(BoostRecordStore.shared.suspendLevels(deliverAt: det.deliverAt)?.level == 84)
        #expect(
            try #require(BoostRecord.withSummary(det, delivered: true, mmol: true)).reason
                .contains("(3.2 mmol/L) is below the suspend level 4.7 mmol/L")
        )
    }

    @Test("The dosing ISF shows only where it differs, and the uploaded oref text drops its sentence") func dosingIsf() throws {
        var r = record(smb: 1, v1: 2, state: "COMMITTED", doser: "v6", limit: .v6Sizing)
        r.isf.dosing = 42.43
        #expect(!r.summary(delivered: true, mmol: false).contains("dosing ISF"))
        r.isf.dosing = 40.23
        #expect(r.summary(delivered: true, mmol: false).contains("dosing ISF 40.2"))

        var det = try #require(Determination(from: #"{"reason":"x","deliverAt":"2026-11-30T15:03:20.000Z"}"#))
        det.reason = "COB: 0, Dev: 12; Dosing sensitivity: 40.23 using current BG; Eventual BG 150 >= 110."
        BoostRecordStore.shared.put(r, deliverAt: try #require(det.deliverAt))
        let up = try #require(BoostRecord.withSummary(det, delivered: true, mmol: false)).reason
        #expect(up.hasSuffix(" || COB: 0, Dev: 12; Eventual BG 150 >= 110."))
    }

    @Test("The heart rate and steps lines say what the activity changed") func activityLines() {
        var snap = BoostActivitySnapshot(
            steps30min: 40, steps60min: 90, latestHeartRate: 71.6, restingHeartRate: 58,
            exerciseActive: false, inPostExerciseWindow: false, asleep: false,
            exerciseState: "inactive", profilePercent: 120, targetBgMgdl: nil, hrSource: "appleWatch",
            updatedAt: Date()
        )
        #expect(snap.displayLines(activityPct: 120, dosing: true) == [
            "Heart rate: 72 bpm, resting 58 (appleWatch)",
            "Steps: 40 in 30 min, 90 in 60 min",
            "Activity: inactive (few steps)",
            "Effect: insulin raised to 120% for low activity"
        ])
        // No record: the applied percentage is unknown, so no effect line.
        #expect(snap.displayLines(activityPct: nil, dosing: true).count == 3)
        #expect(snap.displayLines(activityPct: 100, dosing: true).last == "Effect: no change to insulin")
        snap.exerciseActive = true
        snap.exerciseState = "moderateAerobic"
        snap.stepsAvailable = false
        let lines = snap.displayLines(activityPct: 80, dosing: true)
        #expect(lines[1] == "Steps: unavailable (Health could not be read, usually a locked phone)")
        #expect(lines[2] == "Activity: moderate exercise")
        #expect(lines[3] == "Effect: insulin lowered to 80% for activity; meal detection held back while exercising")
        // In shadow the meal detector does not dose, so only the applied percentage is named.
        #expect(snap.displayLines(activityPct: 100, dosing: false).last == "Effect: no change to insulin")
    }
}
