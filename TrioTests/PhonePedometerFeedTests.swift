import Foundation
import Testing
@testable import Trio

/// The phone pedometer's windows are the positive growth of its running total. A restart of the
/// updates (launch, local midnight) begins a new running total, which must not read as steps.
@Suite("PhonePedometerFeedTests") struct PhonePedometerFeedTests {
    private typealias S = PhonePedometerFeed.Sample
    private let min = 60000.0

    @Test("Growth between samples on one anchor is the steps taken") func growthOnOneAnchor() {
        let a = 0.0
        let samples = [S(tMs: 10 * min, total: 1000, anchorMs: a), S(tMs: 50 * min, total: 1300, anchorMs: a)]
        #expect(PhonePedometerFeed.growth(samples, sinceMs: 20 * min, nowMs: 60 * min) == 300)
    }

    @Test("A restart's opening total is not steps") func restartIsNotSteps() {
        // Updates restarted at 30 min on a new anchor that began before the window: its first total
        // of 5000 is the day so far, not 5000 new steps.
        let samples = [
            S(tMs: 10 * min, total: 1000, anchorMs: 0),
            S(tMs: 40 * min, total: 5000, anchorMs: -600 * min),
            S(tMs: 50 * min, total: 5200, anchorMs: -600 * min)
        ]
        #expect(PhonePedometerFeed.growth(samples, sinceMs: 20 * min, nowMs: 60 * min) == 200)
    }

    @Test("After midnight the new day's opening total counts from 0") func midnightAnchorInsideWindow() {
        // The anchor (midnight) is inside the window, so the first total of the new day is new steps.
        let samples = [S(tMs: 5 * min, total: 900, anchorMs: 0), S(tMs: 25 * min, total: 1000, anchorMs: 20 * min)]
        #expect(PhonePedometerFeed.growth(samples, sinceMs: 2 * min, nowMs: 30 * min) == 1000)
    }

    @Test("Samples outside the window are not counted") func outsideWindow() {
        let samples = [S(tMs: 10 * min, total: 1000, anchorMs: 0), S(tMs: 15 * min, total: 1500, anchorMs: 0)]
        #expect(PhonePedometerFeed.growth(samples, sinceMs: 20 * min, nowMs: 60 * min) == 0)
    }

    @Test("A feed that has not reported since launch is unavailable, not 0 steps") func notLiveIsNil() throws {
        let feed = PhonePedometerFeed(defaults: try #require(UserDefaults(suiteName: "PhonePedometerFeedTests.\(UUID())")))
        #expect(feed.steps(lastMinutes: 60, nowMs: Date().timeIntervalSince1970 * 1000) == nil)
        feed.record(S(tMs: Date().timeIntervalSince1970 * 1000, total: 10, anchorMs: 0))
        #expect(feed.steps(lastMinutes: 60, nowMs: Date().timeIntervalSince1970 * 1000) != nil)
    }
}
