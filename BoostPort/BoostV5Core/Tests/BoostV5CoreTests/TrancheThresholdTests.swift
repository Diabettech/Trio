@testable import BoostV5Core
import XCTest

/// AAPS Boost 6.4.4 TrancheThresholdDeriverTest and TrancheThresholdApplyTest, on the Swift port. The Kotlin
/// suite's agreement with its Python replay reads a fixture of real history, which is not carried here.
final class TrancheThresholdTests: XCTestCase {
    private typealias D = TrancheThresholdDeriver
    private typealias Apply = BoostV5AutoConfigApply

    private func ep(_ p: Double, _ label: D.Label?) -> D.Episode {
        D.Episode(
            confirmMs: 0, bgConfirm: 120, bgNow: 120, riseSince: 0, maxRiseSince: 0, slopeNow: 0, peak: 0, p: p,
            label: label
        )
    }

    private func smalls(_ p: Double...) -> [D.Episode] { p.map { ep($0, .small) } }
    private func larges(_ p: Double...) -> [D.Episode] { p.map { ep($0, .large) } }

    func testTheGridSpansTheSettingRangeInStepsOf0_05() {
        XCTAssertEqual(D.grid.first, 0.20)
        XCTAssertEqual(D.grid.last, 0.80)
        XCTAssertEqual(D.grid.count, 13)
    }

    func testACleanGapPicksTheLowestGridValueThatSeparatesTheClasses() throws {
        // Small episodes all at p <= 0.41, large all at p >= 0.52: J = 1 at 0.45 and 0.50; a tie keeps the lower.
        let eps = smalls(0.31, 0.31, 0.33, 0.33, 0.36, 0.36, 0.38, 0.38, 0.41, 0.41)
            + larges(0.52, 0.52, 0.60, 0.60, 0.70, 0.70, 0.80, 0.80, 0.90, 0.90)
        let d = D.fromEpisodes(eps)
        XCTAssertEqual(d.threshold, 0.45)
        XCTAssertEqual(try XCTUnwrap(d.youdenJ), 1.0, accuracy: 1E-12)
        XCTAssertEqual(d.nSmall, 10)
        XCTAssertEqual(d.nLarge, 10)
    }

    func testOneSmallEpisodeAt0_47MovesTheThresholdTo0_50() throws {
        let eps = smalls(0.31, 0.31, 0.33, 0.33, 0.36, 0.36, 0.38, 0.38, 0.41, 0.41, 0.47)
            + larges(0.52, 0.52, 0.60, 0.60, 0.70, 0.70, 0.80, 0.80, 0.90, 0.90)
        let d = D.fromEpisodes(eps)
        XCTAssertEqual(d.threshold, 0.50)
        XCTAssertEqual(try XCTUnwrap(d.youdenJ), 1.0, accuracy: 1E-12)
        XCTAssertEqual(D.youden(eps, 0.45), 10.0 / 11.0, accuracy: 1E-12)
    }

    func testUnlabelledEpisodesDoNotCountAndTooFewGiveNoThreshold() {
        let labelled = smalls(0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3) + larges(0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7)
        let d = D.fromEpisodes(labelled + Array(repeating: ep(0.5, nil), count: 20))
        XCTAssertEqual(d.nLabelled, 14)
        XCTAssertNil(d.threshold)
        XCTAssertNil(d.youdenJ)
        XCTAssertEqual(d.shortfall, .tooFewLabelled)
    }

    func testOneClassMissingGivesNoThresholdHoweverManyEpisodes() {
        XCTAssertEqual(D.fromEpisodes(Array(repeating: ep(0.3, .small), count: 40)).shortfall, .classTooSmall)
        let thirty = Array(repeating: ep(0.3, .small), count: 30)
        XCTAssertNil(D.fromEpisodes(thirty + larges(0.7, 0.7, 0.7, 0.7)).threshold)
        XCTAssertNotNil(D.fromEpisodes(thirty + larges(0.7, 0.7, 0.7, 0.7, 0.7)).threshold)
    }

    func testOnsetsAreTheFirstConfirmedCycleAfterAnyOtherState() {
        let c: [(ms: Double, state: String?)] = [
            (0, "CONFIRMED"), // first row, no predecessor: not counted
            (60000, "OBSERVING"),
            (120_000, "CONFIRMED"), // onset
            (180_000, "CONFIRMED"), // same episode
            (240_000, "COMMITTED"),
            (300_000, "CONFIRMED"), // onset
            (360_000, nil),
            (420_000, "CONFIRMED") // onset after a cycle with no state
        ]
        XCTAssertEqual(D.confirmOnsets(c.reversed()), [120_000, 300_000, 420_000])
    }

    func testFeaturesAndLabelAreReadFromTheGlucoseSeriesTenMinutesOn() throws {
        // Five-minute series: flat at 120 until the confirm at t = 60 min, then +3 per minute to +105.
        let min = 60000.0
        let g: [(ms: Double, mgdl: Double)] = (0 ... 80).map { k in
            let mins = Double(k * 5 - 60)
            return (Double(k * 5) * min, 120.0 + (mins <= 0 ? 0 : Swift.min(105.0, 3.0 * mins)))
        }
        let eps = D.episodes(confirmTimesMs: [60 * min], glucose: g)
        XCTAssertEqual(eps.count, 1)
        let e = try XCTUnwrap(eps.first)
        XCTAssertEqual(e.bgConfirm, 120)
        XCTAssertEqual(e.bgNow, 150)
        XCTAssertEqual(e.riseSince, 30)
        XCTAssertEqual(e.maxRiseSince, 30)
        XCTAssertEqual(e.slopeNow, 15)
        XCTAssertEqual(e.peak, 105)
        XCTAssertEqual(e.label, .large)
        XCTAssertEqual(
            e.p,
            ConfirmTranche.releaseProbability(bgConfirm: 120, riseSince: 30, maxRiseSince: 30, slopeNow: 15, bgNow: 150)
        )
    }

    func testAConfirmWithoutEnoughReadingsAroundItIsSkipped() {
        let min = 60000.0
        let g: [(ms: Double, mgdl: Double)] = (0 ... 20).map { (Double($0 * 5) * min, 120.0) }
        XCTAssertTrue(D.episodes(confirmTimesMs: [60 * min], glucose: g).isEmpty) // 8 readings after
        XCTAssertTrue(D.episodes(confirmTimesMs: [0], glucose: g).isEmpty) // none before
    }

    func testTheReleaseProbabilityIsTheFittedRule() {
        let z = 2.48631 - 0.014480 * 110.0 - 0.003822 * 50.0 + 0.138821 * 50.0 + 0.072499 * 30.0 - 0.018302 * 160.0
        XCTAssertEqual(
            ConfirmTranche.releaseProbability(bgConfirm: 110, riseSince: 50, maxRiseSince: 50, slopeNow: 30, bgNow: 160),
            1.0 / (1.0 + exp(-z)), accuracy: 1E-12
        )
    }

    // MARK: resolving it (TrancheThresholdApplyTest)

    private func derivation(_ threshold: Double?, nSmall: Int = 20, nLarge: Int = 20) -> D.Derivation {
        D.Derivation(
            episodes: [], nSmall: nSmall, nLarge: nLarge, threshold: threshold, youdenJ: threshold.map { _ in 0.6 },
            shortfall: threshold == nil ? .tooFewLabelled : .none
        )
    }

    private func resolve(
        _ d: D.Derivation?, well: Bool, stored: Double = 0.48, written: Double? = nil, allowLowering: Bool = false,
        sev54: Double = 0.1
    ) -> (outcome: Apply.TrancheOutcome, value: Double, reason: String) {
        Apply.resolveTrancheThreshold(
            derivation: d, tbrBelow70Pct: well ? 1.0 : 2.0, timeBelow54Pct: sev54, stored: stored, lastWritten: written,
            allowLowering: allowLowering
        )
    }

    func testAHigherThresholdAppliesEvenWhenNotWellControlled() {
        let r = resolve(derivation(0.65, nSmall: 8, nLarge: 8), well: false)
        XCTAssertEqual(r.outcome, .written)
        XCTAssertEqual(r.value, 0.65)
    }

    func testALowerThresholdIsHeldAsShippedAndUnderEachConditionWhenLoweringIsAllowed() {
        XCTAssertEqual(resolve(derivation(0.30, nSmall: 30, nLarge: 30), well: true).outcome, .looseningHeld) // lowering off
        let notWell = resolve(derivation(0.30, nSmall: 30, nLarge: 30), well: false, allowLowering: true)
        XCTAssertEqual(notWell.outcome, .looseningHeld)
        XCTAssertEqual(notWell.value, 0.48)
        XCTAssertTrue(notWell.reason.contains("not-well-controlled"))
        // Time below 54 at the cut, not under it.
        XCTAssertEqual(
            resolve(derivation(0.30, nSmall: 30, nLarge: 30), well: true, allowLowering: true, sev54: 0.3).outcome,
            .looseningHeld
        )
        let few = resolve(derivation(0.30, nSmall: 15, nLarge: 14), well: true, allowLowering: true)
        XCTAssertEqual(few.outcome, .looseningHeld)
        XCTAssertTrue(few.reason.contains("n<30"))
        let applied = resolve(derivation(0.30, nSmall: 15, nLarge: 15), well: true, allowLowering: true)
        XCTAssertEqual(applied.outcome, .written)
        XCTAssertEqual(applied.value, 0.30)
    }

    func testALoweringFromAValueAutoConfigRaisedEarlierIsHeld() {
        let r = resolve(derivation(0.50, nSmall: 10, nLarge: 10), well: true, stored: 0.65, written: 0.65, allowLowering: true)
        XCTAssertEqual(r.outcome, .looseningHeld)
        XCTAssertEqual(r.value, 0.65)
    }

    func testAValueSetByHandIsKeptAndOneAutoConfigWroteIsNot() {
        for derived in [0.30, 0.75] {
            let r = resolve(derivation(derived, nSmall: 40, nLarge: 40), well: true, stored: 0.65)
            XCTAssertEqual(r.outcome, .keptUserTuned)
            XCTAssertEqual(r.value, 0.65)
        }
        XCTAssertEqual(resolve(derivation(0.75), well: true, stored: 0.65, written: 0.65).value, 0.75)
    }

    func testAsShippedAutoConfigMayNotLowerTheThreshold() {
        XCTAssertFalse(Apply.trancheAllowLowering)
        // With the shipped default (no allowLowering argument) a lower derivation is held even when every
        // other condition for lowering is met, and a later one leaves a raised threshold where it is.
        let held = Apply.resolveTrancheThreshold(
            derivation: derivation(0.30, nSmall: 30, nLarge: 30), tbrBelow70Pct: 1.0, timeBelow54Pct: 0.1, stored: 0.48,
            lastWritten: nil
        )
        XCTAssertEqual(held.outcome, .looseningHeld)
        XCTAssertTrue(held.reason.contains("lowering-off"))
        let raised = Apply.resolveTrancheThreshold(
            derivation: derivation(0.65), tbrBelow70Pct: 1.0, timeBelow54Pct: 0.1, stored: 0.48, lastWritten: nil
        )
        XCTAssertEqual(raised.value, 0.65)
        let later = Apply.resolveTrancheThreshold(
            derivation: derivation(0.50, nSmall: 30, nLarge: 30), tbrBelow70Pct: 1.0, timeBelow54Pct: 0.1,
            stored: raised.value, lastWritten: raised.value
        )
        XCTAssertEqual(later.outcome, .looseningHeld)
        XCTAssertEqual(later.value, 0.65)
    }

    func testTheWrittenValueStaysInsideTheSettingRange() {
        XCTAssertEqual(resolve(derivation(0.95), well: true).value, 0.80)
        let low = resolve(derivation(0.05, nSmall: 30, nLarge: 30), well: true, allowLowering: true)
        XCTAssertEqual(low.value, 0.20)
    }

    func testTheControllersProbeUsesTheSharedProbability() throws {
        let c = ConfirmTranche()
        _ = c.onConfirm(nowMs: 0, bg: 110, sizedDose: 2.0)
        _ = c.onCycle(nowMs: 5 * 60000, bg: 130)
        XCTAssertEqual(
            try XCTUnwrap(c.probeProbability(bg: 160)),
            ConfirmTranche.releaseProbability(bgConfirm: 110, riseSince: 50, maxRiseSince: 50, slopeNow: 30, bgNow: 160)
        )
    }

    func testNoDerivationWritesNothingAndAnEqualOneIsUnchanged() {
        XCTAssertEqual(resolve(derivation(nil, nSmall: 3, nLarge: 2), well: true).outcome, .insufficientEvidence)
        XCTAssertEqual(resolve(nil, well: true).outcome, .insufficientEvidence)
        XCTAssertEqual(resolve(derivation(0.48), well: true).outcome, .insideDeadband)
    }
}
