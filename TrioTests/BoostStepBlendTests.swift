import Foundation
import Testing
@testable import Trio

/// How BoostActivityMonitor blends its step sources (AAPS blends phone and wear the same way): each
/// window is the largest source, never the sum, and a source that could not read adds nothing.
@Suite("BoostStepBlendTests") struct BoostStepBlendTests {
    private let none: [Double?] = [nil, nil, nil, nil]

    private func blend(
        health: [Double?], pedometer: [Double?]? = nil, watch: [Double?]? = nil, garmin: [Double?]? = nil,
        dose: Bool = true, pedometerLive: Bool = false, watchReliable: Bool = false, garminUsable: Bool = false
    ) -> (windows: [Double], available: Bool) {
        BaseBoostActivityMonitor.blendSteps(
            health: health, pedometer: pedometer ?? none, watch: watch ?? none, garmin: garmin ?? none,
            extraFeedsDose: dose, pedometerLive: pedometerLive, watchReliable: watchReliable, garminUsable: garminUsable
        )
    }

    @Test("Each window is the largest source, so wearing two devices does not add their steps") func largestNotSum() {
        let r = blend(health: none, watch: [100, 300, 600, 900], garmin: [120, 250, 700, 800], watchReliable: true)
        #expect(r.windows == [120, 300, 700, 900])
        #expect(r.available)
    }

    @Test("With the extra feeds off only Health counts, as before them") func switchOff() {
        let r = blend(health: [5, 15, 30, 60], pedometer: [500, 500, 500, 500], dose: false, pedometerLive: true)
        #expect(r.windows == [5, 15, 30, 60])
        #expect(r.available)
        #expect(!blend(health: none, pedometer: [0, 0, 0, 0], dose: false, pedometerLive: true).available)
    }

    @Test("A locked phone with no live feed has no steps available, so 0 is not read as rest") func lockedNoFeed() {
        let r = blend(health: none, watch: [0, 0, 0, 0])
        #expect(r.windows == [0, 0, 0, 0])
        #expect(!r.available) // the watch read 0 but is not reliable (Health-store source, off the wrist)
    }

    @Test("A Health window that was read keeps its count when another failed") func partialHealth() {
        let r = blend(health: [40, 900, nil, nil], dose: false)
        #expect(r.windows == [40, 900, 0, 0])
        #expect(!r.available)
    }
}
