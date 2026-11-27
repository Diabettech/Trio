import Foundation
import Testing
@testable import Trio

/// The phone pedometer reads each window with its own query. A failed query is unavailable, never
/// 0 steps, so a locked or refused motion chip cannot read as a person sitting still.
@Suite("PhonePedometerFeedTests") struct PhonePedometerFeedTests {
    @Test("Every window read: live, with the steps the queries returned") func allRead() async {
        let feed = PhonePedometerFeed { (from: Date, to: Date) -> (steps: Int?, error: String?) in
            (Int(to.timeIntervalSince(from) / 60), nil)
        }
        let r = await feed.read(now: Date())
        #expect(r.live)
        #expect(r.windows == [5, 15, 30, 60])
        #expect(r.error == nil)
    }

    @Test("A failed query makes the reading not live, and its window unavailable") func failedQuery() async {
        let feed = PhonePedometerFeed { (from: Date, to: Date) -> (steps: Int?, error: String?) in
            if to.timeIntervalSince(from) > 3000 { return (nil, "CMErrorDomain 105") }
            return (0, nil)
        }
        let r = await feed.read(now: Date())
        #expect(!r.live)
        #expect(r.windows == [0, 0, 0, nil])
        #expect(r.error == "CMErrorDomain 105")
    }

    @Test("A query returning 0 is 0 steps, which is still live") func zeroIsZero() async {
        let feed = PhonePedometerFeed { (_: Date, _: Date) -> (steps: Int?, error: String?) in (0, nil) }
        let r = await feed.read(now: Date())
        #expect(r.live)
        #expect(r.today == 0)
    }

    @Test("Only a full read moves the time the lie-in grace counts from") func lastLiveAt() async {
        var fail = false
        let feed = PhonePedometerFeed { (_: Date, _: Date) -> (steps: Int?, error: String?) in fail ? (nil, "x") : (0, nil) }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(feed.lastLiveAt == nil)
        _ = await feed.read(now: t0)
        fail = true
        _ = await feed.read(now: t0.addingTimeInterval(300))
        #expect(feed.lastLiveAt == t0)
    }
}
