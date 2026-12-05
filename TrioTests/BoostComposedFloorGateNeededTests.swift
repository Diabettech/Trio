import Foundation
import Testing
@testable import Trio

/// The 14-day hypo gate is computed only while some switch reads it. Until 2026-12-05 the
/// velocity-budget floor was missing from that list, so with it on alone the gate stayed at its
/// fail-closed default and the floor never acted.
@Suite("Boost composed-floor gate: when the 14-day scan runs") struct BoostComposedFloorGateNeededTests {
    private func prefs(
        mode: BoostMode = .active,
        composed: Bool = false,
        earlyConfirm: Bool = false,
        velocity: Bool = false
    ) -> Preferences {
        var p = Preferences()
        p.boostMode = mode
        p.boostV5ComposedFloorActive = composed
        p.boostV5AggressiveEarlyConfirm = earlyConfirm
        p.boostV5VelocityBudgetActive = velocity
        return p
    }

    @Test("Each reader of the gate keeps it computed on its own") func eachReaderAlone() {
        #expect(BoostComposedFloorGate.isNeeded(prefs(composed: true)))
        #expect(BoostComposedFloorGate.isNeeded(prefs(earlyConfirm: true)))
        #expect(BoostComposedFloorGate.isNeeded(prefs(velocity: true)))
    }

    @Test("In shadow only aggressive early confirm reads it, as in AAPS") func shadow() {
        #expect(BoostComposedFloorGate.isNeeded(prefs(mode: .shadow, earlyConfirm: true)))
        #expect(!BoostComposedFloorGate.isNeeded(prefs(mode: .shadow, composed: true, velocity: true)))
    }

    @Test("Not computed with Boost off or every reader off") func notNeeded() {
        #expect(!BoostComposedFloorGate.isNeeded(prefs(mode: .off, composed: true, earlyConfirm: true, velocity: true)))
        #expect(!BoostComposedFloorGate.isNeeded(prefs()))
        #expect(!BoostComposedFloorGate.isNeeded(nil))
    }
}
