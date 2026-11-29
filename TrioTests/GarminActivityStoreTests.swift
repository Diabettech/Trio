import Foundation
import Testing
@testable import Trio

/// The Boost Garmin face's messages: heart-rate pairs and the daily step counter (ported from the
/// feature/garmin-activity-feed tests, e3102b750, to the store Boost now blends).
@Suite("GarminActivityStoreTests") struct GarminActivityStoreTests {
    private let t0: Double = 1_800_000_000 // epoch s

    private func store() throws -> GarminActivityStore {
        GarminActivityStore(defaults: try #require(UserDefaults(suiteName: "GarminActivityStoreTests.\(UUID())")))
    }

    // As the Connect IQ SDK delivers it: integer NSNumbers in an NSDictionary.
    private func msg(_ t: Double, cum: Int, hr: [[Int]] = []) -> [String: Any] {
        var body: [String: Any] = [:]
        for (k, v) in NSDictionary(dictionary: [
            "boostActivity": NSNumber(value: 1), "t": NSNumber(value: Int(t)), "cum": NSNumber(value: cum),
            "hr": hr.map { $0.map { NSNumber(value: $0) } }
        ]) {
            if let k = k as? String { body[k] = v }
        }
        return body
    }

    /// Wakes every 5 min from `from` for `minutes`, `stepsPerWake` each, with a heart-rate reading.
    @discardableResult private func wakes(
        _ s: GarminActivityStore,
        from: Double,
        minutes: Int,
        cum0: Int,
        stepsPerWake: Int
    ) -> Int {
        var cum = cum0
        for k in 0 ... minutes / 5 {
            let t = from + Double(k * 300)
            s.ingest(msg(t, cum: cum, hr: [[Int(t) - 30, 80]]), receivedAtMs: t * 1000)
            cum += stepsPerWake
        }
        return cum
    }

    @Test("The counter difference between wakes becomes steps; heart rate is kept") func counterToSteps() throws {
        let s = try store()
        #expect(s.ingest(msg(t0, cum: 1000, hr: [[Int(t0) - 60, 72]]), receivedAtMs: t0 * 1000)?.isEmpty == true)
        let added = s.ingest(msg(t0 + 300, cum: 1400, hr: [[Int(t0) + 240, 95]]), receivedAtMs: (t0 + 300) * 1000)
        #expect(added == [.init(startMs: t0 * 1000, endMs: (t0 + 300) * 1000, value: 400)])
        #expect(s.steps(sinceMs: (t0 - 3600) * 1000, nowMs: (t0 + 300) * 1000) == 400)
        #expect(s.heartRate(sinceMs: (t0 - 600) * 1000, nowMs: (t0 + 300) * 1000).map(\.value) == [72, 95])
        #expect(s.dayTotal(nowMs: (t0 + 300) * 1000, maxAgeMs: 1_800_000) == 1400)
    }

    @Test("Steps are not used until the face has covered a whole hour without a break") func needsAnHour() throws {
        let s = try store()
        wakes(s, from: t0, minutes: 55, cum0: 0, stepsPerWake: 10)
        #expect(!s.stepsUsable(nowMs: (t0 + 55 * 60) * 1000)) // 55 min covered
        wakes(s, from: t0 + 3600, minutes: 0, cum0: 120, stepsPerWake: 0)
        #expect(s.stepsUsable(nowMs: (t0 + 3600) * 1000))
    }

    @Test("A gap over 15 min restarts the hour, so a walk out of range never reads as sitting still") func gapRestarts() throws {
        let s = try store()
        let cum = wakes(s, from: t0, minutes: 60, cum0: 0, stepsPerWake: 10)
        #expect(s.stepsUsable(nowMs: (t0 + 3600) * 1000))
        let back = t0 + 3600 + 3000 // 50 min out of range while walking, then back
        s.ingest(msg(back, cum: cum + 5000, hr: [[Int(back) - 30, 110]]), receivedAtMs: back * 1000)
        #expect(!s.stepsUsable(nowMs: back * 1000))
        wakes(s, from: back + 300, minutes: 55, cum0: cum + 5100, stepsPerWake: 100)
        #expect(s.stepsUsable(nowMs: (back + 3600) * 1000))
    }

    @Test("A midnight reset counts the steps since midnight; an unread counter gives none") func resetAndUnread() throws {
        let s = try store()
        s.ingest(msg(t0, cum: 9000), receivedAtMs: t0 * 1000)
        #expect(s.ingest(msg(t0 + 300, cum: 20), receivedAtMs: (t0 + 300) * 1000)?.first?.value == 20)
        #expect(s.ingest(msg(t0 + 600, cum: -1), receivedAtMs: (t0 + 600) * 1000)?.isEmpty == true)
        #expect(s.ingest(msg(t0 + 900, cum: 120), receivedAtMs: (t0 + 900) * 1000)?.first?.value == 100)
    }

    @Test("Off the wrist (no heart rate) or stale, the steps are not used") func notWornOrStale() throws {
        let s = try store()
        var cum = 0
        for k in 0 ... 12 { // an hour of wakes with no heart rate
            s.ingest(msg(t0 + Double(k * 300), cum: cum), receivedAtMs: (t0 + Double(k * 300)) * 1000)
            cum += 10
        }
        #expect(!s.stepsUsable(nowMs: (t0 + 3600) * 1000))
        let worn = try store()
        wakes(worn, from: t0, minutes: 60, cum0: 0, stepsPerWake: 10)
        #expect(!worn.stepsUsable(nowMs: (t0 + 3600 + 13 * 60) * 1000)) // 13 min since the last message
        #expect(worn.dayTotal(nowMs: (t0 + 3600 + 31 * 60) * 1000, maxAgeMs: 1_800_000) == nil)
    }

    @Test("A malformed message is refused") func malformed() throws {
        let s = try store()
        #expect(s.ingest(["boostActivity": 1], receivedAtMs: 0) == nil)
        #expect(s.ingest(msg(t0, cum: 0, hr: [[Int(t0), 0]]), receivedAtMs: 0) == nil)
    }

    @Test("A message no newer than the last reading moves nothing back") func staleMessageIgnored() throws {
        let s = try store()
        s.ingest(msg(t0, cum: 1000), receivedAtMs: t0 * 1000)
        s.ingest(msg(t0 + 300, cum: 1400), receivedAtMs: (t0 + 300) * 1000)
        // the first message again, delivered late
        #expect(s.ingest(msg(t0, cum: 1000), receivedAtMs: (t0 + 320) * 1000)?.isEmpty == true)
        #expect(s.ingest(msg(t0 + 600, cum: 1500), receivedAtMs: (t0 + 600) * 1000)?.first?.value == 100)
        #expect(s.steps(sinceMs: (t0 - 600) * 1000, nowMs: (t0 + 600) * 1000) == 500)
    }

    @Test("Windows end at the last counter reading, and an unread counter does not keep the feed live") func windowsEndAtReading() throws {
        let s = try store()
        let cum = wakes(s, from: t0, minutes: 60, cum0: 0, stepsPerWake: 50) // last reading at t0 + 3600
        // 4 minutes later, nothing new yet: the 5-minute window is the last interval, not 0
        #expect(s.steps(lastMinutes: 5, nowMs: (t0 + 3600 + 240) * 1000) == 50)
        // the face keeps waking with the counter unread: not live once the last reading is 12 min old
        for k in 1 ... 3 {
            let t = t0 + 3600 + Double(k * 300)
            s.ingest(msg(t, cum: -1, hr: [[Int(t) - 30, 80]]), receivedAtMs: t * 1000)
        }
        #expect(s.steps(lastMinutes: 60, nowMs: (t0 + 3600 + 900) * 1000) == nil)
        _ = cum
    }

    @Test("The hour is covered up to the last reading, where the windows end, not up to now") func coveredToLastReading() throws {
        let s = try store()
        wakes(s, from: t0, minutes: 55, cum0: 0, stepsPerWake: 10) // last reading at t0 + 55 min
        // at t0 + 60 the run is an hour old, but the 60-minute window to the last reading starts before it
        #expect(s.steps(lastMinutes: 60, nowMs: (t0 + 3600) * 1000) == nil)
    }

    @Test("A face clock far ahead does not set the counter's time") func clockAhead() throws {
        let s = try store()
        s.ingest(msg(t0, cum: 1000), receivedAtMs: t0 * 1000)
        #expect(s.ingest(msg(t0 + 7200, cum: 1100), receivedAtMs: (t0 + 60) * 1000)?.isEmpty == true)
        #expect(s.ingest(msg(t0 + 300, cum: 1400), receivedAtMs: (t0 + 300) * 1000)?.first?.value == 400)
    }
}
