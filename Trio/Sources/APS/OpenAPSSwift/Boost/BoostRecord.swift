import CryptoKit
import Foundation

/// One Boost cycle as uploaded to Nightscout at `openaps.suggested.boost` and `openaps.enacted.boost` (schema 1), with the same keys as Boost in
/// AAPS, so a cycle reads the same in either app. The readable summary at the start of the uploaded reason is
/// built from it. Glucose is stored in mg/dL and converted only for display. Absent values are left out.
/// Spec: BoostPort/docs/NIGHTSCOUT_RECORD_PROPOSAL.md.
struct BoostRecord: JSON, Equatable {
    var schema = 1
    var app = "trio"
    var version: String
    var mode: String
    var dose: Dose
    var meal: Meal?
    var gate: Gate
    var glucose: Glucose
    var isf: Isf
    var limits: Limits
    var ml: Ml?
    var steps: Steps?
    var settingsHash: String?
    /// The full Boost settings, sent once a day and whenever the hash changes; set by the uploader.
    var settings: [String: AnyCodableValue]?
    var debug: String

    struct Dose: JSON, Equatable {
        var proposedSmbU: Double
        var deliveredSmbU: Double?
        var v1SmbU: Double?
        var v6SmbU: Double?
        var tempRateUh: Double?
        var tempMin: Double?
        var doser: String
        var limitedBy: String
        var limitU: Double?
        var brake: String?
        var raisedBy: [String]
        var heldU: Double?
        var releasedU: Double?
    }

    struct Meal: JSON, Equatable {
        var state: String
        var score: Double
        var ageCycles: Int
        var announced: Bool
    }

    struct Gate: JSON, Equatable {
        var open: Bool
        var closedBy: String?
        var sleepState: String?
        var lieIn: Bool
        var postRescue: Bool
    }

    struct Glucose: JSON, Equatable {
        var bg: Double?
        var delta: Double?
        var eventual: Double?
        var iobU: Double?
        var cobG: Double?
    }

    struct Isf: JSON, Equatable {
        var profile: Double?
        var current: Double?
        var dosing: Double?
        var useTdd: Bool
        var tdd: Double?
        var velocityPct: Double
        var autosens: Double?
        var activityPct: Double
    }

    struct Limits: JSON, Equatable {
        var maxIobU: Double
        var boostMaxIobU: Double?
        var committedCapU: Double
        var confirmedCapU: Double
        var smb60mU: Double
        var cumulativeCapU: Double
        /// The Minimum Safety Threshold setting; V1 suspends at it or higher from the target.
        var lgsThresholdMgdl: Double?
    }

    struct Ml: JSON, Equatable {
        var hypoRisk: Double?
        var mealLikely: Double?
    }

    struct Steps: JSON, Equatable {
        var available: Bool?
        var last60: Int?
    }
}

/// The limits that can decide a dose, shared with AAPS. Raw values are the uploaded strings.
enum BoostLimit: String, CaseIterable {
    case none
    case v6Sizing = "v6_sizing"
    case nonMealCap = "non_meal_cap"
    case committedCap = "committed_cap"
    case confirmedCap = "confirmed_cap"
    case postRescue = "post_rescue"
    case maxIobHeadroom = "max_iob_headroom"
    case cumulative60m = "cumulative_60m"
    case trancheHold = "tranche_hold"
    case lowSuspend = "low_suspend"
    case lgsThreshold = "lgs_threshold"
    case predictedLow = "predicted_low"
    case v6Brake = "v6_brake"
    case sleep
    case nightWindow = "night_window"
    case lieIn = "lie_in"
    case highTt = "high_tt"
    case smbOff = "smb_off"
    case nightMode = "night_mode"
    case smbInterval = "smb_interval"
    /// The SMB cap under Boost's own post-exercise recovery target (AAPS 6.4.0 recovery_tt).
    case recoveryTt = "recovery_tt"

    /// What closed the Boost gate, for "Boost off: …".
    var gateWords: String {
        switch self {
        case .nightWindow: return "night window"
        case .sleep: return "asleep"
        case .lieIn: return "lie-in"
        case .highTt: return "high temp or override target"
        default: return rawValue.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// The settings that decide this limit, by their titles on Trio's settings screens. Only limits a user can
    /// change on a screen are named, so brakes, the confirm hold and meal sizing have none.
    var settingWords: String? {
        switch self {
        case .committedCap: return "setting: Meal dose cap, committed (U)"
        case .confirmedCap: return "setting: Meal dose cap, confirmed (U)"
        // V6's IOB ceiling is min(Boost max IOB, Max IOB), so either can be the one that binds.
        case .maxIobHeadroom: return "settings: Boost max IOB (U), or Maximum Insulin on Board (IOB) if lower"
        case .cumulative60m: return "setting: Cumulative SMB cap / 60 min (U)"
        case .nightMode: return "setting: Boost Night Mode"
        case .recoveryTt: return "settings: SMB scale and Standard dose cap (U)"
        default: return nil
        }
    }

    /// Words for the headline. `lgsThreshold` is the Minimum Safety Threshold as the reader's units show it, and
    /// `suspend` the lowest forecast and the suspend level from V1's suspend line, formatted the same way.
    func words(limitU: Double?, lgsThreshold: String? = nil, suspend: (lowest: String, level: String)? = nil) -> String {
        let u = limitU.map { " of " + BoostRecordText.units($0) + " U" } ?? ""
        if self == .lgsThreshold {
            // V1 suspends at the higher of the setting and min_bg - 0.5 * (min_bg - 40), on glucose now as well as
            // on its lowest forecast, so the text names both, and the setting's value only where the level differs.
            if let suspend {
                let fromTarget = lgsThreshold.map { $0 != suspend.level } ?? false
                return "Glucose now or its lowest forecast (\(suspend.lowest)) is below the suspend level \(suspend.level) " +
                    "(setting: Minimum Safety Threshold\(fromTarget ? ", \(lgsThreshold ?? ""), or the level from the target" : ""))"
            }
            let value = lgsThreshold.map { ", " + $0 } ?? ""
            return "Glucose below or predicted below the suspend level (setting: Minimum Safety Threshold\(value), or higher from the target)"
        }
        return base(u) + (settingWords.map { " (" + $0 + ")" } ?? "")
    }

    private func base(_ u: String) -> String {
        switch self {
        case .none: return "The full calculated amount"
        case .v6Sizing: return "Boost's meal sizing"
        case .nonMealCap: return "No more than the standard dose until a meal is confirmed"
        case .committedCap,
             .confirmedCap: return "The meal-dose limit\(u)"
        case .postRescue: return "Held back after a recent low"
        case .maxIobHeadroom: return "Insulin on board at Boost's limit\(u)"
        case .cumulative60m: return "The hourly SMB limit\(u) reached"
        case .trancheHold: return "Part held to see if the rise continues"
        case .lgsThreshold,
             .lowSuspend,
             .predictedLow: return "Low predicted"
        case .v6Brake: return "Boost's brakes"
        case .lieIn,
             .nightWindow,
             .sleep: return "Night or sleep rules"
        case .highTt: return "A high temp or override target has switched Boost off"
        case .smbOff: return "Microboluses are off"
        case .nightMode: return "Night mode"
        case .smbInterval: return "Too soon after the last bolus"
        case .recoveryTt: return "The limit\(u) under Boost's post-exercise recovery target"
        }
    }
}

/// What can raise a dose above what it would otherwise be, shared with AAPS.
enum BoostRaise: String {
    case inactivity
    case brakeFloor = "brake_floor"
    case velocityBudget = "velocity_budget"
    case primerBolus = "primer_bolus"
    case primerTemp = "primer_temp"

    func words(activityPct: Double) -> String {
        switch self {
        case .inactivity: return "Raised to \(Int(activityPct.rounded()))% for low activity (setting: Inactivity profile %)"
        case .brakeFloor: return "The brake floor raised it"
        case .velocityBudget: return "The high-glucose hold raised it"
        case .primerBolus,
             .primerTemp: return "Includes the early meal primer"
        }
    }
}

enum BoostRecordText {
    static func units(_ u: Double) -> String { String(format: "%.2f", u) }
}

extension BoostRecord {
    /// The phase in words, from V6's state, or why Boost is off when its gate is closed. Keyed on the gate,
    /// as AAPS's BoostRecord.phaseWords is: V1 also doses on open-gate cycles where V6 stands aside for a low suspend.
    static func phaseWords(state: String?, gateOpen: Bool, closedBy: String?) -> String {
        if !gateOpen {
            return closedBy == BoostLimit.highTt.rawValue
                ? "Boost off for a high temp or override target (standard dosing)"
                : "Night or sleep rules (standard dosing)"
        }
        switch state {
        case "IDLE": return "No meal seen"
        case "OBSERVING": return "Watching a rise"
        case "CONFIRMED": return "Meal confirmed"
        case "COMMITTED": return "Meal under way"
        case "RECOVERING": return "After the meal"
        default: return "Standard dosing"
        }
    }

    /// Which limit decided V6's dose inside the engine, in the order the limits are applied, last binding
    /// first: a hard gate, the spike cap, the soft brakes, the IOB headroom clamp, then the state cap.
    static func engineLimit(
        state: MealHypothesis,
        insulinToDeliver: Double,
        reductions r: GateReductions,
        confirmedCapU: Double,
        committedCapU: Double
    ) -> (limit: BoostLimit, brake: String?, limitU: Double?) {
        if let gate = r.hardGateFired {
            return gate == "min_guard_bg" ? (.predictedLow, nil, nil) : (.v6Brake, "hard_gate:\(gate)", nil)
        }
        if r.dynamicSpikeCapped { return (.v6Brake, "spike_cap", nil) }
        let brakes = [
            ("iob_headroom", r.iobHeadroomBrake),
            ("post_action_risk", r.postActionRiskCheck),
            ("deceleration", r.decelerationBrake),
            ("sensor_quality", r.sensorQualityCheck)
        ].filter { $0.1 < 1.0 }.map(\.0)
        if !brakes.isEmpty { return (.v6Brake, brakes.joined(separator: ","), nil) }
        if r.maxIobClampApplied { return (.maxIobHeadroom, nil, nil) }
        switch state {
        case .confirmed where insulinToDeliver >= confirmedCapU - 1E-9:
            return (.confirmedCap, nil, confirmedCapU)
        case .committed where insulinToDeliver >= committedCapU - 1E-9,
             .recovering where insulinToDeliver >= committedCapU - 1E-9:
            return (.committedCap, nil, committedCapU)
        default:
            return (.v6Sizing, nil, nil)
        }
    }

    /// V1's zero temp for a low names the suspend threshold only on the branch where glucose or minGuardBG is
    /// below it, which writes "minGuardBG <x> (<src>) < <y>" straight before the tag. Its other tagged zero temps
    /// (eventual glucose below target, a low temp at rate 0) stay low_suspend.
    static func lowSuspendLimit(reason: String) -> BoostLimit {
        let pattern = #"minGuardBG -?[0-9.]+ \([^)]*\) < -?[0-9.]+"# + NSRegularExpression.escapedPattern(
            for: BoostV1Engine.lowSuspendTag
        )
        return reason.range(of: pattern, options: .regularExpression) != nil ? .lgsThreshold : .lowSuspend
    }

    /// The lowest forecast and the suspend level from V1's suspend line, in mg/dL as the engine writes them, or
    /// nil when V1 did not suspend on it (AAPS 6.4.3 BoostRecord.suspendLevels).
    static func suspendLevels(reason: String) -> (lowest: Double, level: Double)? {
        let pattern = #"minGuardBG (-?[0-9.]+) \([^)]*\) < (-?[0-9.]+)"# + NSRegularExpression.escapedPattern(
            for: BoostV1Engine.lowSuspendTag
        )
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: reason, range: NSRange(reason.startIndex..., in: reason)),
              let a = Range(m.range(at: 1), in: reason), let b = Range(m.range(at: 2), in: reason),
              let lowest = Double(reason[a]), let level = Double(reason[b]) else { return nil }
        return (lowest, level)
    }

    /// A confirm tranche that held part of the dose names the hold, but only over a limit from sizing V6's
    /// dose; SMB off, the hourly limit, night mode and the SMB interval stay named, since they decided it.
    static func withTrancheHold(_ limit: BoostLimit, fromDose: Bool, trancheRan: Bool, confirmed: Bool, heldU: Double)
        -> BoostLimit
    {
        guard fromDose, trancheRan, confirmed, heldU > 0, limit != .nightMode, limit != .smbInterval,
              limit != .recoveryTt else { return limit }
        return .trancheHold
    }

    /// The readable reason that leads the uploaded reason. `delivered` says whether `smbU` was given
    /// (an enacted determination) or only proposed. Glucose is shown in `mmol` when true.
    func summary(delivered: Bool, mmol: Bool, suspend: (lowest: Double, level: Double)? = nil) -> String {
        func g(_ mgdl: Double?) -> String {
            guard let mgdl else { return "-" }
            return mmol ? String(format: "%.1f", mgdl / 18.0182) : String(Int(mgdl.rounded()))
        }
        // ISF to one decimal, as AAPS shows it.
        func sens(_ mgdl: Double?) -> String {
            guard let mgdl else { return "-" }
            return String(format: "%.1f", mmol ? mgdl / 18.0182 : mgdl)
        }
        let verb = delivered ? "Gave" : "Proposes"
        let limit = BoostLimit(rawValue: dose.limitedBy) ?? .none
        let phase = BoostRecord.phaseWords(state: meal?.state, gateOpen: gate.open, closedBy: gate.closedBy)
        let unit = mmol ? " mmol/L" : " mg/dL"
        var why = limit.words(
            limitU: dose.limitU,
            lgsThreshold: limits.lgsThresholdMgdl.map { g($0) + unit },
            suspend: suspend.map { (g($0.lowest) + unit, g($0.level) + unit) }
        )
        if limit == .trancheHold, let held = dose.heldU {
            why = "\(BoostRecordText.units(held)) U held to see if the rise continues"
        }
        if dose.doser == "v6", let v1 = dose.v1SmbU, abs(v1 - dose.proposedSmbU) >= 0.01 {
            why += " (standard dose would be \(BoostRecordText.units(v1)) U)"
        }
        let raises = dose.raisedBy.compactMap(BoostRaise.init(rawValue:)).map { $0.words(activityPct: isf.activityPct) }
        var temp = ""
        if let rate = dose.tempRateUh {
            let minutes = Int((dose.tempMin ?? 0).rounded())
            temp = " + \(String(format: "%.2f", rate)) U/h for \(minutes) min"
        }

        var headline: String
        if dose.proposedSmbU > 0 {
            headline = "\(verb) \(BoostRecordText.units(dose.proposedSmbU)) U now\(temp). \(phase). \(why)."
        } else if limit == .lgsThreshold {
            headline = "Stopped insulin: \(why.prefix(1).lowercased() + why.dropFirst())."
        } else if limit == .lowSuspend || limit == .predictedLow, (dose.tempRateUh ?? 1) == 0 {
            headline = "Stopped insulin: low predicted."
        } else {
            headline = "No extra insulin\(temp): \(why.prefix(1).lowercased() + why.dropFirst()). \(phase)."
        }
        if !raises.isEmpty { headline += " " + raises.joined(separator: ". ") + "." }
        if let released = dose.releasedU, released > 0 {
            headline += " Includes \(BoostRecordText.units(released)) U released from the earlier hold."
        }

        let arrow: String = {
            guard let d = glucose.delta else { return "" }
            // Shared with AAPS, mg/dL per 5 min.
            if d > 5 { return " ↑" }
            if d > 2 { return " ↗" }
            if d >= -2 { return " →" }
            return d >= -5 ? " ↘" : " ↓"
        }()
        var delta = ""
        if let d = glucose.delta {
            let shown = mmol ? String(format: "%+.1f", d / 18.0182) : String(format: "%+.0f", d)
            delta = " \(shown)/5min"
        }
        let iob: String = glucose.iobU.map { String(format: "%.1f", $0) } ?? "-"
        let cob: String = glucose.cobG.map { String(Int($0.rounded())) } ?? "-"
        // The dosing ISF is shown only where it differs from the ISF, as shown (AAPS 6.4.3).
        let dosing: String = isf.dosing.map(sens).flatMap { $0 != sens(isf.current) ? ", dosing ISF \($0)" : nil } ?? ""
        var parts: [String] = [
            headline,
            "Glucose: \(g(glucose.bg))\(arrow)\(delta), heading to \(g(glucose.eventual))",
            "Insulin: IOB \(iob) U, COB \(cob) g",
            "Sensitivity: ISF \(sens(isf.current)) (profile \(sens(isf.profile)))\(dosing)"
        ]
        // Only a closed gate needs saying: with it open the headline's phase already says what Boost is doing.
        if !gate.open, let closer = gate.closedBy.flatMap(BoostLimit.init(rawValue:)) {
            parts.append("Boost off: \(closer.gateWords)")
        }
        return parts.joined(separator: " | ")
    }

    /// The Boost settings as uploaded: every stored preference named `boost…`, plus the general limits Boost
    /// reads, with a hash of them so each cycle can name the settings it ran under.
    static func settingsSnapshot(_ preferences: Preferences) -> (values: [String: AnyCodableValue], hash: String) {
        // Encoded names, as Preferences stores them.
        let general: Set = ["max_iob", "maxSMBBasalMinutes", "maxUAMSMBBasalMinutes", "enableSMB_always", "SMBInterval"]
        guard let data = try? JSONEncoder().encode(preferences),
              let all = try? JSONDecoder().decode([String: AnyCodableValue].self, from: data)
        else { return ([:], "") }
        let values = all.filter { $0.key.hasPrefix("boost") || general.contains($0.key) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let canonical = (try? encoder.encode(values)) ?? Data()
        let hash = SHA256.hash(data: canonical).prefix(8).map { String(format: "%02x", $0) }.joined()
        return (values, hash)
    }
}

/// A JSON scalar or container, to carry the settings snapshot without naming every key.
enum AnyCodableValue: Codable, Equatable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AnyCodableValue])
    case object([String: AnyCodableValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([AnyCodableValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: AnyCodableValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .bool(v): try c.encode(v)
        case let .number(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .array(v): try c.encode(v)
        case let .object(v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

/// The records of recent cycles, keyed by the determination's `deliverAt` (Core Data gives a stored
/// determination a new id, but keeps `deliverAt`), so the uploader can attach each cycle's record.
/// shortcut: in memory only, so a restart between a cycle and its upload sends that cycle without a record;
/// persist it if that proves common.
final class BoostRecordStore {
    static let shared = BoostRecordStore()
    private let lock = NSLock()
    private var records: [Int64: BoostRecord] = [:]
    /// V1's suspend levels for each record, read from the raw reason when it is stored, since the uploader's
    /// mmol/L conversion rewrites the suspend line (AAPS carries them in BoostRecordInputs).
    private var suspends: [Int64: (lowest: Double, level: Double)] = [:]

    private static func key(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    func put(_ record: BoostRecord, deliverAt: Date, suspend: (lowest: Double, level: Double)? = nil) {
        lock.lock()
        defer { lock.unlock() }
        records[Self.key(deliverAt)] = record
        suspends[Self.key(deliverAt)] = suspend
        if records.count > 24, let oldest = records.keys.min() {
            records[oldest] = nil
            suspends[oldest] = nil
        }
    }

    func suspendLevels(deliverAt: Date?) -> (lowest: Double, level: Double)? {
        guard let deliverAt else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return suspends[Self.key(deliverAt)]
    }

    func record(deliverAt: Date?) -> BoostRecord? {
        guard let deliverAt else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return records[Self.key(deliverAt)]
    }
}

// The algorithm package does not compile OpenAPS.
#if !TRIO_ALGORITHM_PACKAGE
    extension OpenAPS {
        private static func dbl(_ d: Decimal) -> Double { (d as NSDecimalNumber).doubleValue }

        /// The cycle's record from what the seam decided. `v1Reason` is the reason before Boost's own tokens,
        /// which become `debug`.
        static func boostRecord(
            det: Determination,
            v1Units: Decimal?,
            v1Reason: String,
            result: BoostV5Adapter.Result,
            mode: BoostMode,
            glucoseStatus: GlucoseStatus,
            glucose: [BloodGlucose],
            profile: Profile,
            preferences: Preferences,
            trioCustomOrefVariables: TrioCustomOrefVariables,
            recentSmb60: Double,
            clock: Date,
            dose d: (doser: String, limit: BoostLimit, brake: String?, limitU: Double?, raises: [BoostRaise]),
            gate g: (open: Bool, closedBy: BoostLimit?, lieIn: Bool),
            heldU: Double,
            releasedU: Double?,
            announced: Bool
        ) -> BoostRecord {
            let decision = result.decision
            let snap = BoostActivityStore.shared.snapshot.flatMap { $0.isFresh(at: clock) ? $0 : nil }
            let activityPct = mode == .active ? BoostActivityStore.activityProfilePercent(snap, trioCustomOrefVariables) : 100
            var raises = d.raises.map(\.rawValue)
            if activityPct > 100 { raises.insert(BoostRaise.inactivity.rawValue, at: 0) }
            // The dosing ISF is stated only in V1's reason ("Dosing sensitivity: 40.23 …").
            let dosingIsf = v1Reason.range(of: #"Dosing sensitivity: (-?[0-9.]+)"#, options: .regularExpression)
                .flatMap { Double(v1Reason[$0].split(separator: " ").last ?? "") }
            return BoostRecord(
                version: BoostVersion.synced,
                mode: mode.rawValue,
                dose: .init(
                    proposedSmbU: dbl(det.units ?? 0),
                    v1SmbU: mode == .active ? v1Units.map(dbl) : nil,
                    v6SmbU: decision.finalDose,
                    tempRateUh: det.rate.map(dbl),
                    tempMin: det.duration.map(dbl),
                    doser: d.doser,
                    limitedBy: d.limit.rawValue,
                    limitU: d.limitU,
                    brake: d.brake,
                    raisedBy: raises,
                    heldU: heldU > 0 ? heldU : nil,
                    releasedU: BoostRecord.deliveredRelease(releasedU, smbU: dbl(det.units ?? 0))
                ),
                meal: .init(
                    state: decision.mealHypothesis.rawValue,
                    score: decision.score,
                    ageCycles: decision.mealHypothesisAge,
                    announced: announced
                ),
                gate: .init(
                    open: mode == .active ? g.open : true,
                    closedBy: g.closedBy?.rawValue,
                    sleepState: BoostActivityStore.shared.sleep(now: clock).state.rawValue,
                    lieIn: g.lieIn,
                    postRescue: BoostV5Adapter.recentLowBg45Min(glucose, now: clock)
                        < SafetyGateConstants.postRescueLowThresholdMgdl
                ),
                glucose: .init(
                    bg: det.bg.map(dbl) ?? dbl(glucoseStatus.glucose),
                    delta: dbl(glucoseStatus.delta),
                    eventual: det.eventualBG.map(Double.init),
                    iobU: det.iob.map(dbl),
                    cobG: det.cob.map(dbl)
                ),
                isf: .init(
                    profile: dbl(profile.sens ?? profile.sensitivityFor(time: clock)),
                    current: det.isf.map(dbl),
                    dosing: dosingIsf,
                    // Boost's TDD-based ISF was removed on 8 December 2026: Boost uses Trio's ISF. The fields stay
                    // because AAPS writes the same record.
                    useTdd: false,
                    tdd: nil,
                    velocityPct: 0,
                    autosens: det.sensitivityRatio.map(dbl),
                    activityPct: activityPct
                ),
                limits: .init(
                    maxIobU: dbl(profile.maxIob),
                    boostMaxIobU: det.boostV1?.v6MaxIob,
                    committedCapU: dbl(preferences.boostV5CommittedCapU),
                    confirmedCapU: dbl(preferences.boostV5ConfirmedCapU),
                    smb60mU: recentSmb60,
                    cumulativeCapU: dbl(preferences.boostCumulativeSmbCap60Min),
                    lgsThresholdMgdl: dbl(profile.thresholdSetting)
                ),
                ml: det.boostV1.map { .init(hypoRisk: $0.mlHypoRisk, mealLikely: $0.mlMealLikely) },
                steps: snap.map { .init(available: $0.stepsAvailable, last60: $0.steps60min.map { Int($0) }) },
                settingsHash: BoostRecord.settingsSnapshot(preferences).hash,
                debug: String(det.reason.dropFirst(v1Reason.count)).trimmingCharacters(in: .whitespaces)
            )
        }
    }
#endif

extension BoostRecord {
    private static let sentHashKey = "boost.ns.settingsHash"
    private static let sentAtKey = "boost.ns.settingsSentAt"

    /// The record to upload in a determination's `boost`, with the enacted SMB for an enacted determination the
    /// pump received, and the full settings when they changed or were last sent over a day ago.
    static func forUpload(_ determination: Determination?, enacted: Bool, preferences: Preferences, now: Date) -> BoostRecord? {
        guard let determination, var record = BoostRecordStore.shared.record(deliverAt: determination.deliverAt)
        else { return nil }
        if enacted, determination.received == true {
            record.dose.deliveredSmbU = determination.units.map { ($0 as NSDecimalNumber).doubleValue } ?? 0
        }
        let snapshot = settingsSnapshot(preferences)
        let defaults = UserDefaults.standard
        let sentAt = defaults.object(forKey: sentAtKey) as? Date ?? .distantPast
        if defaults.string(forKey: sentHashKey) != snapshot.hash || now.timeIntervalSince(sentAt) > 86400 {
            record.settings = snapshot.values
        }
        return record
    }

    /// Called after a successful upload; records the settings as sent if either record carried them.
    static func settingsSent(_ records: [BoostRecord?], now: Date) {
        guard let record = records.compactMap({ $0 }).first(where: { $0.settings != nil }) else { return }
        UserDefaults.standard.set(record.settingsHash, forKey: sentHashKey)
        UserDefaults.standard.set(now, forKey: sentAtKey)
    }

    /// The reason with this cycle's readable summary in front of it, once.
    static func withSummary(_ determination: Determination?, delivered: Bool, mmol: Bool) -> Determination? {
        guard var determination, let record = BoostRecordStore.shared.record(deliverAt: determination.deliverAt),
              !determination.reason.contains(summarySeparator) else { return determination }
        // Boost's own tokens stay in `boost.debug`; the uploaded reason keeps the algorithm's text, which
        // Trio and Nightscout clients parse. The stored reason keeps them for local tools.
        var oref = determination.reason
        if let cut = determination.reason.range(of: boostTokenStart) {
            oref = String(determination.reason[..<cut.lowerBound])
            // The uploader appends the TDD at the very end when the reason's first part has no prediction value.
            let tail = determination.reason[cut.lowerBound...]
            if let tdd = tail.range(of: ", TDD: ", options: .backwards) { oref += tail[tdd.lowerBound...] }
        }
        // V1's dosing sensitivity sentence is in mg/dL and in the summary already (AAPS 6.4.3 orefText).
        oref = oref.replacingOccurrences(of: #"Dosing sensitivity: [^;]*;\s*"#, with: "", options: .regularExpression)
        determination.reason = record.summary(
            delivered: delivered, mmol: mmol,
            suspend: BoostRecordStore.shared.suspendLevels(deliverAt: determination.deliverAt)
        ) + summarySeparator + oref
        return determination
    }

    /// The part of a tranche release that the cycle's SMB still carries after the steps that can cut or
    /// withhold it (the caps, night mode, the SMB interval), so the headline never names insulin not given.
    static func deliveredRelease(_ released: Double?, smbU: Double) -> Double? {
        guard let released, released > 0, smbU > 0 else { return nil }
        return min(released, smbU)
    }

    /// Where Boost's own tokens begin in the stored reason (the V6 engine's tag, appended first).
    static let boostTokenStart = " boostV5["

    /// Between the readable summary and the algorithm's own reason.
    static let summarySeparator = " || "
}
