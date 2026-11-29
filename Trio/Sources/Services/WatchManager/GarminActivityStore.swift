import Foundation

/// Heart rate and steps from the Boost Garmin face (tim2000s/BoostGarmin, built with monkey-trio.jungle),
/// which wakes every 5 minutes whatever the iPhone is doing and sends `{boostActivity, t, cum, hr}`. Kept
/// for two hours in UserDefaults, readable while the iPhone is locked, unlike Health. One of the step
/// sources `BoostActivityMonitor` blends, as AAPS reads Garmin rows beside its wear and phone steps.
///
/// The face sends its daily step counter, not steps per interval. The difference between two wakes up to
/// `maxGapS` apart becomes one step sample between them. A longer gap, the first message or a restart begins
/// a new run, and the steps count only once a run has lasted the whole 60-minute window: an hour holding
/// part of the steps would read a walk as sitting still and allow the inactivity raise.
final class GarminActivityStore: @unchecked Sendable {
    static let shared = GarminActivityStore()

    struct Sample: Codable, Equatable, Hashable {
        let startMs: Double
        let endMs: Double
        let value: Double
    }

    /// The longest gap between two wakes whose counter difference is placed between them (wakes are 5 to
    /// 6 min apart).
    static let maxGapS: Double = 15 * 60
    /// A run must cover the longest window read before its steps count.
    static let coverMs: Double = 3_600_000
    /// The feed is live while its newest message is this recent (AAPS WearStepSource.FRESH_MS).
    static let freshMs: Double = 12 * 60000
    static let keepMs: Double = 2 * 3_600_000

    private struct Stored: Codable {
        var heartRate: [Sample] = []
        var steps: [Sample] = []
        var prevT: Double?
        var prevCum: Double?
        var prevCumAtMs: Double?
        var coveredSinceMs: Double?
    }

    private let key = "boost_garmin_activity_v1"
    private let lock = NSLock()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func load() -> Stored {
        guard let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(Stored.self, from: data) else {
            return Stored()
        }
        return s
    }

    private func save(_ s: Stored) {
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: key) }
    }

    /// A message from the face: `t` (epoch s), `cum` (the daily step counter, -1 when unread) and `hr`
    /// ([[epoch s, bpm]]). Returns the step samples it added, or nil for a malformed message, which is
    /// stored as nothing.
    @discardableResult func ingest(_ body: [String: Any], receivedAtMs: Double) -> [Sample]? {
        guard let t = (body["t"] as? NSNumber)?.doubleValue, t.isFinite, t > 0,
              let cum = (body["cum"] as? NSNumber)?.doubleValue, cum.isFinite,
              let rows = body["hr"] as? [[NSNumber]]
        else { return nil }
        var hr: [Sample] = []
        for r in rows {
            guard r.count == 2, r[0].doubleValue.isFinite, r[0].doubleValue > 0, r[1].doubleValue > 0 else { return nil }
            let ms = r[0].doubleValue * 1000
            hr.append(Sample(startMs: ms, endMs: ms, value: r[1].doubleValue))
        }
        lock.lock()
        defer { lock.unlock() }
        var s = load()
        var steps: [Sample] = []
        // A message no newer than the last reading (resent, or delivered late) would move the counter back
        // and count an interval twice; its heart rate is kept, its counter is not.
        // and a face clock far ahead cannot set the reading's time, which would freeze the counter until then
        if cum >= 0, t * 1000 <= receivedAtMs + Self.freshMs, s.prevT.map({ t > $0 }) ?? true {
            if let pt = s.prevT, let pc = s.prevCum, t - pt <= Self.maxGapS {
                // A counter that went down was reset at midnight; the steps since then are a lower bound.
                steps.append(Sample(startMs: pt * 1000, endMs: t * 1000, value: cum >= pc ? cum - pc : cum))
            } else {
                s.coveredSinceMs = t * 1000
            }
            s.prevT = t
            s.prevCum = cum
            s.prevCumAtMs = t * 1000
        }
        let cutoff = receivedAtMs - Self.keepMs
        s.heartRate = Array(Set(s.heartRate + hr)).filter { $0.endMs > cutoff }.sorted { $0.endMs < $1.endMs }
        s.steps = Array(Set(s.steps + steps)).filter { $0.endMs > cutoff }.sorted { $0.endMs < $1.endMs }
        save(s)
        return steps
    }

    /// Age of the newest step-counter reading by the face's clock; nil before one has arrived. A message
    /// with the counter unread (-1) does not count, since the steps since the last reading are unknown.
    func ageMs(nowMs: Double) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return load().prevCumAtMs.map { nowMs - $0 }
    }

    func isLive(nowMs: Double) -> Bool {
        guard let age = ageMs(nowMs: nowMs) else { return false }
        return age <= Self.freshMs && age >= -Self.freshMs // a face clock far ahead is not trusted either
    }

    /// The steps can be read as the person's: live, worn (heart rate within `freshMs`), and a run that has
    /// covered the whole hour up to the last reading, where the windows end.
    func stepsUsable(nowMs: Double) -> Bool {
        let covered: Bool = {
            lock.lock()
            defer { lock.unlock() }
            let s = load()
            guard let since = s.coveredSinceMs, let end = s.prevCumAtMs else { return false }
            return end - since >= Self.coverMs
        }()
        return covered && isLive(nowMs: nowMs) && !heartRate(sinceMs: nowMs - Self.freshMs, nowMs: nowMs).isEmpty
    }

    /// Steps in the `minutes` before the newest counter reading, not before now: the steps since that
    /// reading are not yet known, and would read as 0. nil while the steps are not usable.
    func steps(lastMinutes minutes: Int, nowMs: Double) -> Double? {
        guard stepsUsable(nowMs: nowMs), let age = ageMs(nowMs: nowMs) else { return nil }
        let end = nowMs - age
        return steps(sinceMs: end - Double(minutes) * 60000, nowMs: end)
    }

    /// Steps in [sinceMs, nowMs], a sample straddling an edge counted in proportion to its overlap.
    func steps(sinceMs: Double, nowMs: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return load().steps.reduce(0) { sum, s in
            let overlap = min(s.endMs, nowMs) - max(s.startMs, sinceMs)
            return overlap > 0 && s.endMs > s.startMs ? sum + s.value * overlap / (s.endMs - s.startMs) : sum
        }
    }

    /// The face's daily step counter while its newest reading is within `maxAgeMs`; nil otherwise. A running
    /// total for the sleep detector's watch series.
    func dayTotal(nowMs: Double, maxAgeMs: Double) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        let s = load()
        guard let cum = s.prevCum, let at = s.prevCumAtMs, nowMs - at <= maxAgeMs, nowMs >= at - Self.freshMs,
              // worn: a face on its charger counts no steps and must not hold a lie-in
              s.heartRate.contains(where: { $0.endMs >= nowMs - maxAgeMs && $0.endMs <= nowMs })
        else { return nil }
        return Int(cum)
    }

    /// Heart-rate samples in [sinceMs, nowMs], oldest first.
    func heartRate(sinceMs: Double, nowMs: Double) -> [Sample] {
        lock.lock()
        defer { lock.unlock() }
        return load().heartRate.filter { $0.endMs >= sinceMs && $0.endMs <= nowMs }
    }
}
