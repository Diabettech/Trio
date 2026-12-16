import Foundation
import Testing
@testable import Trio

/// Every Boost setting Trio shares with AAPS has the AAPS default, and a value outside the AAPS range read
/// from a stored or imported preferences file is held to that range. The table is the output of
/// BoostPort/scripts/aaps_boost_settings.py at the AAPS tag Trio is synced to; rerun it at every sync.
///
/// On 16 December 2026 an audit found the primer's temp-basal route defaulting on against AAPS's off, the
/// tranche and step ranges wider or narrower than AAPS, and fourteen settings read from the file with no
/// range at all, so an imported post-exercise target of 50 mg/dL would have been used as it stood.
@Suite("Boost settings match AAPS") struct BoostSettingsAapsTests {
    // AAPS 4.0.0-boost-6.4.4, from BoostPort/scripts/aaps_boost_settings.py
    static let numeric: [(field: String, aaps: String, def: Decimal, min: Decimal, max: Decimal)] = [
        ("boostDynIsfNormalTarget", "ApsBoostDynIsfNormalTarget", 99.0, 70, 120),
        ("boostBolus", "ApsBoostBolus", 2.5, 0.1, 10.0),
        ("boostMaxIOB", "ApsBoostMaxIob", 12.0, 0.1, 12.0),
        ("boostInsulinReqPct", "ApsBoostInsulinReqPct", 50.0, 30.0, 100.0),
        ("boostScale", "ApsBoostScale", 1.0, 0.1, 3.0),
        ("boostPercentScale", "ApsBoostPercentScale", 200.0, 50.0, 500.0),
        ("boostV5Aggression", "ApsBoostV5Aggression", 1.0, 0.7, 1.6),
        ("boostV5HypoCaution", "ApsBoostV5HypoCaution", 1.0, 1.0, 2.0),
        ("boostV5Sensitivity", "ApsBoostV5Sensitivity", 1.0, 0.8, 1.2),
        ("boostV5ConfirmedCapU", "ApsBoostV5ConfirmedCapU", 2.5, 0.0, 7.5),
        ("boostV5CommittedCapU", "ApsBoostV5CommittedCapU", 0.5, 0.0, 5.0),
        ("boostCumulativeSmbCap60Min", "ApsBoostCumulativeSmbCap60Min", 10.0, 0.0, 10.0),
        ("boostV5PrimerCapU", "ApsBoostV5PrimerCapU", 0.0, 0.0, 2.5),
        ("boostV5TrancheFraction", "ApsBoostV5TrancheFraction", 0.5, 0.3, 1.0),
        ("boostV5TrancheThreshold", "ApsBoostV5TrancheThreshold", 0.48, 0.20, 0.80),
        ("boostNightModeBgOffset", "ApsBoostNightModeBgOffset", 27.0, 0, 90),
        ("boostSleepInHours", "ApsBoostSleepInHours", 2.0, 0.0, 18.0),
        ("boostSleepInSteps", "ApsBoostSleepInSteps", 250, 0, 1000),
        ("boostPreSleepLeadMin", "ApsBoostPreSleepLeadMin", 60, 0, 180),
        ("boostSleepHysteresisMin", "ApsBoostSleepHysteresisMin", 10, 5, 30),
        ("boostWakeHrHysteresisMin", "ApsBoostWakeHrHysteresisMin", 5, 2, 15),
        ("boostV6PreMealTargetMgdl", "ApsBoostV6PreMealTargetMgdl", 72.0, 65, 90),
        ("boostV6PreMealLeadMin", "ApsBoostV6PreMealLeadMin", 60.0, 30.0, 90.0),
        ("boostActivitySteps5", "ApsBoostActivitySteps5", 420, 0, 5000),
        ("boostActivitySteps15", "ApsBoostActivitySteps15", 800, 0, 10000),
        ("boostActivitySteps30", "ApsBoostActivitySteps30", 1200, 0, 10000),
        ("boostActivitySteps60", "ApsBoostActivitySteps60", 1800, 0, 10000),
        ("boostActivityPct", "ApsBoostActivityPct", 80.0, 30.0, 150.0),
        ("boostInactivitySteps", "ApsBoostInactivitySteps", 500, 0, 1000),
        ("boostInactivityPct", "ApsBoostInactivityPct", 130.0, 100.0, 200.0),
        ("boostHrMaxBpm", "ApsBoostHrMaxBpm", 180, 150, 220),
        ("boostHrRestingBpm", "ApsBoostHrRestingBpm", 60, 30, 100),
        ("boostHrWindowMinutes", "ApsBoostHrWindowMinutes", 15, 5, 60),
        ("boostPostExerciseHours", "ApsBoostPostExerciseRecoveryHours", 2.0, 0.5, 8.0),
        ("boostPostExerciseTarget", "ApsBoostPostExerciseRecoveryTarget", 144.0, 90, 200),
        ("boostPostExerciseScale", "ApsBoostPostExerciseRecoveryScale", 0.5, 0.0, 1.0),
        ("boostPostExerciseMinDuration", "ApsBoostPostExerciseMinDuration", 10, 1, 120)
    ]
    static let switches: [(field: String, aaps: String, def: Bool)] = [
        ("boostEnablePercentScale", "ApsBoostEnablePercentScale", true),
        ("boostAllowWithHighTt", "ApsBoostAllowWithHighTt", false),
        ("boostV5FastCarbConfirm", "ApsBoostV5FastCarbConfirm", true),
        ("boostV5ComposedFloorActive", "ApsBoostV5ComposedFloorActive", false),
        ("boostV5AggressiveEarlyConfirm", "ApsBoostV5AggressiveEarlyConfirm", false),
        ("boostV5VelocityBudgetActive", "ApsBoostV5VelocityBudgetActive", false),
        ("boostV5PrimerTbrFallback", "ApsBoostV5PrimerTbrFallback", false),
        ("boostV5PrimerBolusMode", "ApsBoostV5PrimerBolusMode", false),
        ("boostV5ConfirmTranche", "ApsBoostV5ConfirmTranche", false),
        ("boostNightModeEnabled", "ApsBoostNightModeEnabled", false),
        ("boostNightModeDisableWithCob", "ApsBoostNightModeDisableWithCob", false),
        ("boostNightModeDisableWithLowTt", "ApsBoostNightModeDisableWithLowTt", false),
        ("boostNightModeAutoBySleep", "ApsBoostNightModeAutoBySleep", false),
        ("boostV6PreMealEnabled", "ApsBoostV6PreMealTarget", false),
        ("boostHrIntegrationEnabled", "ApsBoostHrIntegrationEnabled", false),
        ("boostHrStressDetection", "ApsBoostHrStressDetection", false),
        ("boostPostExerciseEnabled", "ApsBoostPostExerciseRecoveryEnabled", false)
    ]

    /// Trio settings with no AAPS key of the same form: the night window as hours of the day with the minutes
    /// as a fraction, up to 23:59 (AAPS holds HH:mm, defaults 22:00 and 07:00).
    static let trioOnly: [(field: String, def: Decimal, min: Decimal, max: Decimal)] = [
        ("boostNightModeStartHour", 22, 0, Decimal(1439) / 60),
        ("boostNightModeEndHour", 7, 0, Decimal(1439) / 60)
    ]

    /// Boost fields that are state or bookkeeping, not settings.
    static let notSettings: Set<String> = [
        "boostMode", "boostMaxIOBMigrated", "boostV5ConfirmedCapUUserSet", "boostV5CommittedCapUUserSet",
        "boostCumulativeSmbCap60MinUserSet", "boostV5AutoConfigDone", "boostV5AutoConfigResolved",
        "boostV5AutoConfigSchemaVersion"
    ]

    private func value(_ prefs: Preferences, _ name: String) -> Any? {
        Mirror(reflecting: prefs).children.first { $0.label == name }?.value
    }

    /// Equal to within 1e-9, since a Decimal float literal and a JSON round trip can differ in the last digits.
    private func same(_ a: Decimal?, _ b: Decimal) -> Bool {
        guard let a else { return false }
        return abs(NSDecimalNumber(decimal: a - b).doubleValue) < 1E-9
    }

    private func read(_ name: String, _ stored: Decimal) throws -> Decimal? {
        var file = try #require(
            JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(Preferences())) as? [String: Any]
        )
        file[name] = NSDecimalNumber(decimal: stored)
        let prefs = try JSONCoding.decoder.decode(Preferences.self, from: JSONSerialization.data(withJSONObject: file))
        return value(prefs, name) as? Decimal
    }

    @Test("Every Boost setting is in the AAPS table or named as Trio-only or as state") func everySettingListed() {
        let listed = Set(Self.numeric.map(\.field) + Self.switches.map(\.field) + Self.trioOnly.map(\.field))
            .union(Self.notSettings)
        let fields = Mirror(reflecting: Preferences()).children.compactMap(\.label).filter { $0.hasPrefix("boost") }
        #expect(fields.filter { !listed.contains($0) }.isEmpty)
        #expect(listed.subtracting(fields).isEmpty)
    }

    @Test("Defaults match AAPS") func defaults() {
        let p = Preferences()
        for row in Self.numeric { #expect(same(value(p, row.field) as? Decimal, row.def), "\(row.field)") }
        for row in Self.switches { #expect(value(p, row.field) as? Bool == row.def, "\(row.field)") }
        for row in Self.trioOnly { #expect(same(value(p, row.field) as? Decimal, row.def), "\(row.field)") }
    }

    @Test("A value outside the AAPS range read from the file is held to the range") func loadClamps() throws {
        let rows = Self.numeric.map { ($0.field, $0.min, $0.max) } + Self.trioOnly.map { ($0.field, $0.min, $0.max) }
        for (field, lo, hi) in rows {
            #expect(same(try read(field, lo - 1000), lo), "\(field) below \(lo)")
            #expect(same(try read(field, hi + 1000), hi), "\(field) above \(hi)")
            #expect(same(try read(field, lo), lo), "\(field) at \(lo)")
            #expect(same(try read(field, hi), hi), "\(field) at \(hi)")
        }
    }

    @Test("The night window's hours carry minutes as a fraction") func nightWindowMinutes() {
        var p = Preferences()
        #expect(p.boostNightStartMinute == 1320)
        #expect(p.boostNightEndMinute == 420)
        p.boostNightModeStartHour = 22.5
        p.boostNightModeEndHour = Decimal(6 * 60 + 47) / 60 // 06:47, not exact as a decimal fraction
        #expect(p.boostNightStartMinute == 1350)
        #expect(p.boostNightEndMinute == 407)
        p.boostNightModeEndHour = Decimal(123) / 60 // 02:03, which truncation would read as 02:02
        #expect(p.boostNightEndMinute == 123)
        p.boostNightModeEndHour = 30
        #expect(p.boostNightEndMinute == 1439)
    }
}
