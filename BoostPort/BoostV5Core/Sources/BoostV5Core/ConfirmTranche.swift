import Foundation

/// Splits the confirm commitment in two: part now, the rest ten minutes later if the rise continues.
///
/// The confirm shot is otherwise the same size whether the excursion turns out to be 20 mg/dL or
/// 100. Measured over 140 episodes the median delivered at the confirming cycle is 1.45 U for
/// excursions under 30 mg/dL and 1.45 U for those over 75, and the confirm cycle carries 61.7% of
/// the insulin delivered in the following ninety minutes. The only part of the response that scales
/// with what actually happens is the committed holds, and they contribute a median of 0.00 U on the
/// episodes that go nowhere.
///
/// It cannot be sized correctly at the moment it fires. Separating the episodes that reach 75 mg/dL
/// from those that stay under 30, the trace gives 0.730 at the confirming cycle and 0.893 ten
/// minutes later, a paired gain of +0.162 [+0.066, +0.264]. The gain is front-loaded, so one or two
/// cycles are worth more than everything from twenty to forty-five minutes combined. The design
/// therefore does not predict better; it commits less until it knows more, and the knowing arrives
/// quickly.
///
/// The release rule is a logistic on five quantities the loop already holds, derived over 764
/// confirm episodes from eleven participants with participants held out as folds, so no score came
/// from a rule that had seen that person. It reaches 0.882 [0.849, 0.911] across the population and
/// 0.798 to 0.934 per participant, with no failure case.
///
/// Only the threshold is personal. Best values run 0.30 to 0.65 with a median of 0.48, and correlate
/// only -0.32 with a participant's own share of large excursions, so it cannot be inferred. Raising
/// it withholds more, which is a tightening, so the existing raise-guard direction already points
/// the right way.
///
/// This can only deliver less than the engine would without it, never more. Over an episode the
/// immediate part plus any release is at most the confirm shot the engine sized, and a withheld
/// remainder that is never released is insulin not given; the committed cycles that follow are
/// unaffected. Its failure mode is delayed insulin on a real meal rather than extra insulin. On the
/// cycle itself the release is held to the bounds the rest of the V6 dose meets, through
/// `onCycleBounded` (AAPS a33752c9aa).
public final class ConfirmTranche {
    /// Fitted over eleven participants, held out by participant.
    public enum Coefficients {
        public static let intercept = 2.48631
        public static let bgAtConfirm = -0.014480
        public static let riseSince = -0.003822
        public static let maxRiseSince = 0.138821
        public static let slopeNow = 0.072499
        public static let bgNow = -0.018302
    }

    /// Half a cycle of slack on the hold boundary. Cycles do not land on it: a confirm at 14:52:11
    /// was followed by a cycle at 15:02:10, which is 9.991 minutes, so an exact comparison deferred
    /// the decision by a whole cycle. With five-minute cycles that misses roughly half the time,
    /// which is the normal behaviour of the check rather than a rare edge case.
    public static let holdSlackMin = 2.5

    public struct Pending: Equatable, Sendable {
        public var heldU: Double
        public var bgAtConfirm: Double
        public var confirmMs: Double
        public var maxBgSince: Double
    }

    /// Settable rather than fixed at construction, so changing the preference takes effect on the
    /// next cycle rather than at the next restart.
    public var immediateFraction: Double
    public var releaseThreshold: Double
    private let holdMinutes: Double
    private let expiryMinutes: Double

    private var pending: Pending?
    private var lastBg: Double?

    public init(
        immediateFraction: Double = 0.5,
        releaseThreshold: Double = 0.48,
        holdMinutes: Double = 10,
        expiryMinutes: Double = 30
    ) {
        precondition(holdMinutes > 0 && expiryMinutes > holdMinutes, "hold window must be positive and ordered")
        precondition(min(immediateFraction, releaseThreshold) >= 0, "fraction and threshold must be non-negative")
        self.immediateFraction = immediateFraction
        self.releaseThreshold = releaseThreshold
        self.holdMinutes = holdMinutes
        self.expiryMinutes = expiryMinutes
    }

    /// What is currently held back, for logging. Zero when nothing is pending.
    public var heldU: Double { pending?.heldU ?? 0 }

    /// Called on a confirming cycle. Returns what to deliver now; the rest is held. A confirm
    /// arriving while something is already pending replaces it, since the older hold belongs to a
    /// rise the engine has evidently stopped tracking.
    public func onConfirm(nowMs: Double, bg: Double, sizedDose: Double) -> Double {
        guard sizedDose > 0, bg.isFinite else { return sizedDose }
        let f = min(max(immediateFraction, 0), 1)
        let now = sizedDose * f
        let held = max(0, sizedDose - now)
        pending = held > 0 ? Pending(heldU: held, bgAtConfirm: bg, confirmMs: nowMs, maxBgSince: bg) : nil
        lastBg = bg
        return now
    }

    /// Called on every non-confirming cycle. Returns the remainder if the rule releases it, or zero.
    ///
    /// The hold is cleared once its window has passed, so a remainder is either released on its
    /// cycle or not at all. Carrying it further would reintroduce the thing being removed, a
    /// commitment made on evidence that has since gone stale.
    public func onCycle(nowMs: Double, bg: Double?) -> Double {
        guard var p = pending else { return 0 }
        guard let bg, bg.isFinite else { return 0 }
        p.maxBgSince = max(p.maxBgSince, bg)
        pending = p
        let prev = lastBg
        lastBg = bg
        let mins = (nowMs - p.confirmMs) / 60000.0
        if mins < holdMinutes - Self.holdSlackMin { return 0 }
        if mins > expiryMinutes {
            pending = nil
            return 0
        }
        let slope = prev.map { bg - $0 } ?? 0
        let probability = Self.releaseProbability(
            bgConfirm: p.bgAtConfirm, riseSince: bg - p.bgAtConfirm, maxRiseSince: p.maxBgSince - p.bgAtConfirm,
            slopeNow: slope, bgNow: bg
        )
        pending = nil
        return probability > releaseThreshold ? p.heldU : 0
    }

    /// The probability the rule would produce right now, for logging without acting.
    public func probeProbability(bg: Double?) -> Double? {
        guard let p = pending, let bg, bg.isFinite else { return nil }
        let slope = lastBg.map { bg - $0 } ?? 0
        return Self.releaseProbability(
            bgConfirm: p.bgAtConfirm, riseSince: bg - p.bgAtConfirm,
            maxRiseSince: max(p.maxBgSince, bg) - p.bgAtConfirm, slopeNow: slope, bgNow: bg
        )
    }

    /// The bounds that apply to a release on this cycle, supplied from outside the controller (AAPS
    /// a33752c9aa, audit item 1). The release rule reads glucose shape only, which is why these sit
    /// outside it.
    public struct ReleaseBounds: Equatable, Sendable {
        /// V6's state is COMMITTED this cycle. A CONFIRMED cycle replaces the hold via `onConfirm`.
        public var inMealState: Bool
        /// A V6 phase-3 hard gate zeroed the dose this cycle.
        public var hardGateFired: Bool
        /// Inside the post-rescue window (45-minute low below the shared threshold).
        public var postRescueWindow: Bool
        /// The most the release may add this cycle; see `releaseCeiling`.
        public var ceilingU: Double

        public init(inMealState: Bool, hardGateFired: Bool, postRescueWindow: Bool, ceilingU: Double) {
            self.inMealState = inMealState
            self.hardGateFired = hardGateFired
            self.postRescueWindow = postRescueWindow
            self.ceilingU = ceilingU
        }
    }

    /// `onCycle` under `bounds` (AAPS a33752c9aa, audit item 1). Returns the units to add and a short
    /// note for the reason line, empty when nothing was bounded.
    ///
    /// The hold is dropped, not deferred, when the state has left COMMITTED, a hard gate fired or the
    /// post-rescue window is open. Each is the engine deciding against more insulin, and a hold
    /// carried past it would be released on evidence that predates it. In the AAPS field data a
    /// release of 1.675 U landed in RECOVERING with V6's own dose at 0 and eventualBG 65. A release
    /// the rule grants is clamped to the ceiling.
    public func onCycleBounded(nowMs: Double, bg: Double?, bounds: ReleaseBounds) -> (units: Double, note: String) {
        guard pending != nil else { return (0, "") }
        let dropReason: String? = !bounds.inMealState ? "state"
            : bounds.hardGateFired ? "hard-gate"
            : bounds.postRescueWindow ? "post-rescue"
            : nil
        if let dropReason {
            let held = heldU
            reset()
            return (0, "dropped:\(dropReason),\(Self.roundMilli(held))")
        }
        let granted = onCycle(nowMs: nowMs, bg: bg)
        if granted <= 0 { return (0, "") }
        let ceiling = max(0, bounds.ceilingU)
        if granted > ceiling {
            return (ceiling, "clamped:\(Self.roundMilli(granted))->\(Self.roundMilli(ceiling))")
        }
        return (granted, "")
    }

    /// The most a release may add on this cycle (AAPS a33752c9aa, audit item 1): what is left of the
    /// maxIOB headroom and of the CONFIRMED per-cycle cap after the cycle's own dose. Both bounds are
    /// what the confirm shot itself was held to, so the held remainder can never take a cycle above a
    /// dose the engine would have been allowed to give in one go. Never negative.
    public static func releaseCeiling(cycleDoseU: Double, maxIobU: Double, iobU: Double, confirmedCapU: Double) -> Double {
        max(0, min(maxIobU - iobU - cycleDoseU, confirmedCapU - cycleDoseU))
    }

    private static func roundMilli(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    /// Drops any hold. Used when the engine leaves a meal state entirely.
    public func reset() {
        pending = nil
        lastBg = nil
    }

    private static func sigmoid(_ z: Double) -> Double { 1 / (1 + exp(-z)) }

    /// The release rule's probability from its five features, shared with `TrancheThresholdDeriver` so the
    /// threshold auto-config derives is scored on the quantity the controller compares it with.
    public static func releaseProbability(
        bgConfirm: Double, riseSince: Double, maxRiseSince: Double, slopeNow: Double, bgNow: Double
    ) -> Double {
        sigmoid(
            Coefficients.intercept + Coefficients.bgAtConfirm * bgConfirm + Coefficients.riseSince * riseSince
                + Coefficients.maxRiseSince * maxRiseSince + Coefficients.slopeNow * slopeNow + Coefficients.bgNow * bgNow
        )
    }
}

/// Derives the confirm-tranche release threshold from a person's own confirm episodes: a port of AAPS
/// Boost 6.4.4 `TrancheThresholdDeriver`. Each first CONFIRMED cycle is scored with the tranche rule's
/// probability ten minutes on and labelled by how far glucose went on to rise; the threshold is the grid
/// value that best separates the episodes that stayed small from those that went large.
public enum TrancheThresholdDeriver {
    public static let lookbackDays = 45
    static let offsetMs = 10.0 * 60000
    static let forwardMs = 180.0 * 60000
    static let largeMgdl = 75.0
    static let smallMgdl = 30.0
    public static let minLabelled = 15
    public static let minPerClass = 5
    /// 0.20 to 0.80 in steps of 0.05, the range of the setting.
    public static let grid: [Double] = (0 ... 12).map { ((0.20 + 0.05 * Double($0)) * 100).rounded() / 100 }

    public enum Label: Sendable { case small, large }

    public struct Episode: Equatable, Sendable {
        public let confirmMs: Double
        public let bgConfirm: Double
        public let bgNow: Double
        public let riseSince: Double
        public let maxRiseSince: Double
        public let slopeNow: Double
        public let peak: Double
        public let p: Double
        public let label: Label?
    }

    public enum Shortfall: Sendable { case none, tooFewLabelled, classTooSmall }

    public struct Derivation: Equatable, Sendable {
        public let episodes: [Episode]
        public let nSmall: Int
        public let nLarge: Int
        public let threshold: Double?
        public let youdenJ: Double?
        public let shortfall: Shortfall
        public var nLabelled: Int { nSmall + nLarge }
    }

    /// The first CONFIRMED cycle after a cycle in any other state. The first cycle of all has no predecessor
    /// and is not counted.
    public static func confirmOnsets(_ cycles: [(ms: Double, state: String?)]) -> [Double] {
        let c = cycles.sorted { $0.ms < $1.ms }
        return zip(c, c.dropFirst()).compactMap { prev, cur in
            cur.state == "CONFIRMED" && prev.state != "CONFIRMED" ? cur.ms : nil
        }
    }

    public static func episodes(confirmTimesMs: [Double], glucose: [(ms: Double, mgdl: Double)]) -> [Episode] {
        let g = glucose.filter { $0.mgdl.isFinite && $0.mgdl > 0 }.sorted { $0.ms < $1.ms }
        let ts = g.map(\.ms)
        let bg = g.map(\.mgdl)
        var out: [Episode] = []
        for t0 in confirmTimesMs {
            let j = bisectRight(ts, t0) - 1
            let m = bisectRight(ts, t0 + offsetMs) - 1
            if j < 1 || m <= j || m >= ts.count - 12 { continue }
            let b = bisectRight(ts, t0 + forwardMs)
            if b - j < 14 { continue }
            guard let segMax = bg[j ..< b].max(), let winMax = bg[j ... m].max() else { continue }
            let rise = bg[m] - bg[j]
            let maxRise = winMax - bg[j]
            let slope = bg[m] - bg[m - 1]
            let peak = segMax - bg[j]
            out.append(Episode(
                confirmMs: t0, bgConfirm: bg[j], bgNow: bg[m], riseSince: rise, maxRiseSince: maxRise, slopeNow: slope,
                peak: peak,
                p: ConfirmTranche.releaseProbability(
                    bgConfirm: bg[j], riseSince: rise, maxRiseSince: maxRise, slopeNow: slope, bgNow: bg[m]
                ),
                label: peak >= largeMgdl ? .large : peak < smallMgdl ? .small : nil
            ))
        }
        return out
    }

    /// Share of small episodes withheld at `t` less the share of large ones withheld; withheld is p <= t.
    public static func youden(_ episodes: [Episode], _ t: Double) -> Double {
        let small = episodes.filter { $0.label == .small }
        let large = episodes.filter { $0.label == .large }
        let ws = Double(small.filter { $0.p <= t }.count) / Double(max(small.count, 1))
        let wl = Double(large.filter { $0.p <= t }.count) / Double(max(large.count, 1))
        return ws - wl
    }

    public static func derive(confirmTimesMs: [Double], glucose: [(ms: Double, mgdl: Double)]) -> Derivation {
        fromEpisodes(episodes(confirmTimesMs: confirmTimesMs, glucose: glucose))
    }

    public static func fromEpisodes(_ eps: [Episode]) -> Derivation {
        let nSmall = eps.filter { $0.label == .small }.count
        let nLarge = eps.filter { $0.label == .large }.count
        let shortfall: Shortfall = nSmall + nLarge < minLabelled ? .tooFewLabelled
            : nSmall < minPerClass || nLarge < minPerClass ? .classTooSmall : .none
        guard shortfall == .none else {
            return Derivation(episodes: eps, nSmall: nSmall, nLarge: nLarge, threshold: nil, youdenJ: nil, shortfall: shortfall)
        }
        var bestT = grid[0]
        var bestJ = -Double.infinity
        for t in grid {
            let j = youden(eps, t)
            if j > bestJ { // strict: a tie keeps the lower value
                bestJ = j
                bestT = t
            }
        }
        return Derivation(episodes: eps, nSmall: nSmall, nLarge: nLarge, threshold: bestT, youdenJ: bestJ, shortfall: .none)
    }

    /// Index after the last element not greater than `x`.
    private static func bisectRight(_ a: [Double], _ x: Double) -> Int {
        var lo = 0
        var hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if x < a[mid] { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}
