import CoreMotion
import Foundation

/// The iPhone's own step count from CoreMotion, the iOS counterpart of AAPS's `StepService` (the
/// Android hardware step counter). HealthKit refuses reads while the iPhone is locked; the motion
/// chip keeps its own seven-day history, which this queries afresh on every refresh. Whether those
/// queries succeed while the iPhone is locked is what the device test of this branch measures.
///
/// Each window is one query for [now - minutes, now], so steps are attributed to when they were taken
/// whatever Trio was doing in between, and a failed query reads as unavailable, never as 0 steps.
final class PhonePedometerFeed: @unchecked Sendable {
    static let shared = PhonePedometerFeed()

    /// The windows Boost reads, in minutes.
    static let windows = [5, 15, 30, 60]

    struct Reading {
        /// Steps in each of `windows`, nil where the query failed.
        let windows: [Int?]
        /// Steps since local midnight, nil when the query failed.
        let today: Int?
        /// The last query error, as "domain code", nil when every query succeeded.
        let error: String?

        /// Every window was read, so their zeros are 0 steps.
        var live: Bool { !windows.contains(nil) }
    }

    /// Steps in [from, to], or nil with the error when the query failed.
    typealias Query = (Date, Date) async -> (steps: Int?, error: String?)

    private let query: Query
    private let lock = NSLock()
    private var lastLive: Date?

    /// The last refresh on which every window was read, for the lie-in's 30-minute grace.
    var lastLiveAt: Date? {
        lock.lock()
        defer { lock.unlock() }
        return lastLive
    }

    init(query: Query? = nil) {
        self.query = query ?? Self.motionQuery(CMPedometer())
    }

    static var authorization: String {
        guard CMPedometer.isStepCountingAvailable() else { return "unavailable" }
        switch CMPedometer.authorizationStatus() {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "notDetermined"
        @unknown default: return "unknown"
        }
    }

    private static func motionQuery(_ pedometer: CMPedometer) -> Query {
        { from, to in
            guard CMPedometer.isStepCountingAvailable() else { return (nil, "unavailable") }
            return await withCheckedContinuation { continuation in
                pedometer.queryPedometerData(from: from, to: to) { data, error in
                    if let error = error as NSError? {
                        continuation.resume(returning: (nil, "\(error.domain) \(error.code)"))
                    } else {
                        continuation.resume(returning: (data?.numberOfSteps.intValue ?? 0, nil))
                    }
                }
            }
        }
    }

    func read(now: Date = Date()) async -> Reading {
        var windows: [Int?] = []
        var lastError: String?
        for minutes in Self.windows {
            let result = await query(now.addingTimeInterval(-Double(minutes) * 60), now)
            windows.append(result.steps)
            if let error = result.error { lastError = error }
        }
        let today = await query(Calendar.current.startOfDay(for: now), now)
        if let error = today.error { lastError = error }
        let reading = Reading(windows: windows, today: today.steps, error: lastError)
        if reading.live {
            lock.lock()
            lastLive = now
            lock.unlock()
        }
        return reading
    }
}
