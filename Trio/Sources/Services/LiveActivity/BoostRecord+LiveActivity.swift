import Foundation

/// The two Boost lines of the Live Activity, by the rules of the AAPS Boost meal widget (BoostMealWidgetFormat), so
/// the lock screen reads the same as the Android home screen. Built in the app, where the record is, so the
/// extension only draws text.
extension BoostRecord {
    private static let phaseWords = [
        "IDLE": "No meal seen",
        "OBSERVING": "Watching a rise",
        "CONFIRMED": "Meal confirmed",
        "COMMITTED": "Meal under way",
        "RECOVERING": "After the meal"
    ]

    private static let limitWords: [BoostLimit: String] = [
        .cumulative60m: "Hourly limit",
        .committedCap: "Meal limit",
        .confirmedCap: "Meal limit",
        .nonMealCap: "Standard dose until a meal",
        .lowSuspend: "Low predicted",
        .lgsThreshold: "Low predicted",
        .predictedLow: "Low predicted",
        .postRescue: "After a low",
        .smbOff: "SMBs off",
        .smbInterval: "Too soon after last bolus",
        .v6Brake: "Brakes",
        .maxIobHeadroom: "IOB ceiling",
        .recoveryTt: "Recovery limit"
    ]

    /// nil in shadow mode, where the record describes V6's view while stock oref doses.
    func liveActivityLine(deliveredU: Double?) -> LiveActivityAttributes.BoostLine? {
        guard mode == BoostMode.active.rawValue else { return nil }
        let off = !gate.open
        let phase = off
            ? "Boost off: " + (gate.closedBy.flatMap(BoostLimit.init(rawValue:))?.gateWords ?? "closed")
            : meal.flatMap { Self.phaseWords[$0.state] } ?? "Meal engine unavailable"

        let given = deliveredU ?? 0
        var text = given > 0 ? "Gave \(BoostRecordText.units(given)) U"
            : dose.proposedSmbU > 0 ? "Proposes \(BoostRecordText.units(dose.proposedSmbU)) U"
            : "No extra bolus"

        // A code this build does not know still held the dose back, so it reads as a limit, as on Android.
        let unknown = BoostLimit(rawValue: dose.limitedBy) == nil
        var limit = BoostLimit(rawValue: dose.limitedBy) ?? .none
        // A hold under plain sizing still held part of the dose back.
        if limit == .none || limit == .v6Sizing, (dose.heldU ?? 0) > 0 { limit = .trancheHold }
        let raised = !dose.raisedBy.isEmpty
        if let why = unknown ? "Limited" : liveActivityWhy(limit, off: off, raised: raised) { text += " · " + why }

        let limited = unknown || (limit != .none && limit != .v6Sizing)
        return LiveActivityAttributes.BoostLine(
            phase: phase,
            mealState: off ? nil : meal?.state,
            dose: text,
            doseTone: limited ? .limited : raised ? .raised : .plain
        )
    }

    private func liveActivityWhy(_ limit: BoostLimit, off: Bool, raised: Bool) -> String? {
        switch limit {
        case .none,
             .v6Sizing: return raised ? "Raised" : nil
        case .trancheHold: return dose.heldU.map { "\(BoostRecordText.units($0)) U held" } ?? "Part held"
        // The phase line already says why Boost is off.
        case .highTt: return off ? nil : "High target"
        case .lieIn,
             .nightMode,
             .nightWindow,
             .sleep: return off ? nil : "Night rules"
        default: return Self.limitWords[limit] ?? "Limited"
        }
    }
}
