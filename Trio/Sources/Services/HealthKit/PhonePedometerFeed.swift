import CoreMotion
import Foundation

/// The iPhone's own step count from CoreMotion, the iOS counterpart of AAPS's `StepService` (the
/// Android hardware step counter). HealthKit refuses reads while the iPhone is locked; CMPedometer's
/// live updates come from the motion coprocessor and are expected to keep arriving while locked,
/// which the device test of this branch checks.
///
/// Live updates run from a start-of-day anchor and report a running total. Each update is stored as a
/// (time, total, anchor) sample, and the windows are the positive growth between samples, as the sleep
/// detector measures steps, so restarting the updates at midnight or at launch never reads as steps.
/// Updates only arrive when the count changes, so a window with no new sample is 0 steps once the feed
/// has reported at all (AAPS `StepService.FeedState.LIVE`).
final class PhonePedometerFeed: @unchecked Sendable {
    static let shared = PhonePedometerFeed()

    struct Sample: Codable, Equatable {
        let tMs: Double
        let total: Int
        let anchorMs: Double
    }

    /// Samples kept: the longest window read (the detector's 60 minutes) plus margin.
    static let retentionMs: Double = 3 * 3_600_000

    private let pedometer = CMPedometer()
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key = "boost_phone_pedometer_samples_v1"
    private var samples: [Sample]
    private var anchor: Date?
    private var liveThisLaunch = false
    private var storedError: String?

    /// The last update's error code, nil after a good update. A locked phone would show here.
    var lastError: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        samples = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Sample].self, from: $0) } ?? []
    }

    static var isAvailable: Bool { CMPedometer.isStepCountingAvailable() }

    static var authorization: String {
        guard isAvailable else { return "unavailable" }
        switch CMPedometer.authorizationStatus() {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "notDetermined"
        @unknown default: return "unknown"
        }
    }

    /// Starts, or restarts after local midnight, the live updates. The first start asks for Motion &
    /// Fitness access. Cheap to call every loop cycle.
    func ensureRunning(now: Date = Date()) {
        guard Self.isAvailable else { return }
        let dayStart = Calendar.current.startOfDay(for: now)
        lock.lock()
        let current = anchor
        if current == dayStart { lock.unlock()
            return }
        anchor = dayStart
        lock.unlock()
        if current != nil { pedometer.stopUpdates() }
        let anchorMs = dayStart.timeIntervalSince1970 * 1000
        pedometer.startUpdates(from: dayStart) { [weak self] data, error in
            guard let self else { return }
            if let error {
                self.lock.lock()
                self.storedError = (error as NSError).code.description
                self.lock.unlock()
                return
            }
            guard let data else { return }
            self.record(Sample(
                tMs: data.endDate.timeIntervalSince1970 * 1000,
                total: data.numberOfSteps.intValue,
                anchorMs: anchorMs
            ))
        }
    }

    func record(_ sample: Sample) {
        lock.lock()
        defer { lock.unlock() }
        liveThisLaunch = true
        storedError = nil
        samples.append(sample)
        samples.sort { $0.tMs < $1.tMs }
        let cutoff = sample.tMs - Self.retentionMs
        samples.removeAll { $0.tMs < cutoff }
        if let data = try? JSONEncoder().encode(samples) { defaults.set(data, forKey: key) }
    }

    /// The feed has reported since launch, so a window with no sample is 0 steps.
    var isLive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return liveThisLaunch
    }

    /// Steps in the last `minutes`, or nil while the feed has not reported since launch.
    func steps(lastMinutes minutes: Int, nowMs: Double) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard liveThisLaunch else { return nil }
        return Self.growth(samples, sinceMs: nowMs - Double(minutes) * 60000, nowMs: nowMs)
    }

    /// Today's total, the running total of the newest sample from today's anchor; -1 when there is none.
    func stepsToday(now: Date) -> Int {
        let dayStartMs = Calendar.current.startOfDay(for: now).timeIntervalSince1970 * 1000
        lock.lock()
        defer { lock.unlock() }
        guard liveThisLaunch, let last = samples.last(where: { $0.anchorMs == dayStartMs }) else { return -1 }
        return last.total
    }

    /// Positive growth of the running total over samples in (sinceMs, nowMs], each measured from the
    /// sample before it on the same anchor. The first sample of an anchor counts from 0 only when the
    /// anchor itself is inside the window, so a restart's opening total is not read as new steps.
    static func growth(_ samples: [Sample], sinceMs: Double, nowMs: Double) -> Int {
        var sum = 0
        for (i, s) in samples.enumerated() where s.tMs > sinceMs && s.tMs <= nowMs {
            if i > 0, samples[i - 1].anchorMs == s.anchorMs {
                sum += max(0, s.total - samples[i - 1].total)
            } else if s.anchorMs > sinceMs {
                sum += max(0, s.total)
            }
        }
        return sum
    }
}
