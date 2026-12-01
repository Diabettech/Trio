import Foundation
import Testing
@testable import Trio

/// The Boost lines of the Live Activity, worded as on the AAPS Boost meal widget.
extension BoostRecordTests {
    @Test("The Live Activity lines follow the AAPS meal widget") func liveActivityLine() throws {
        var rec = record(smb: 1.0, v1: 2.0, state: "COMMITTED", doser: "v6", limit: .committedCap, limitU: 1.0)
        var line = try #require(rec.liveActivityLine(deliveredU: 0.95))
        #expect(line.phase == "Meal under way")
        #expect(line.mealState == "COMMITTED")
        #expect(line.dose == "Gave 0.95 U · Meal limit")
        #expect(line.doseTone == .limited)

        line = try #require(rec.liveActivityLine(deliveredU: nil)) // not yet given: the proposal
        #expect(line.dose == "Proposes 1.00 U · Meal limit")

        rec = record(smb: 0.4, v1: 0.4, state: "OBSERVING", doser: "v6", limit: .v6Sizing, raises: ["inactivity"])
        line = try #require(rec.liveActivityLine(deliveredU: nil))
        #expect(line.dose == "Proposes 0.40 U · Raised")
        #expect(line.doseTone == .raised)

        rec.dose.heldU = 0.8 // a hold under plain sizing names the amount held
        #expect(try #require(rec.liveActivityLine(deliveredU: nil)).dose == "Proposes 0.40 U · 0.80 U held")

        rec = record(smb: 0, v1: 0, state: "IDLE", doser: "v1", limit: .nightWindow)
        rec.gate = .init(open: false, closedBy: "night_window", lieIn: false, postRescue: false)
        line = try #require(rec.liveActivityLine(deliveredU: nil))
        #expect(line.phase == "Boost off: night window")
        #expect(line.mealState == nil)
        #expect(line.dose == "No extra bolus") // the phase already says why
        rec.gate.closedBy = "something_new"
        #expect(try #require(rec.liveActivityLine(deliveredU: nil)).phase == "Boost off: closed")

        rec = record(smb: 0, v1: 0.2, state: "IDLE", doser: "v6", limit: .smbInterval)
        rec.meal = nil
        line = try #require(rec.liveActivityLine(deliveredU: nil))
        #expect(line.phase == "Meal engine unavailable")
        #expect(line.dose == "No extra bolus · Too soon after last bolus")

        rec.dose.limitedBy = "a_future_limit"
        line = try #require(rec.liveActivityLine(deliveredU: nil))
        #expect(line.dose == "No extra bolus · Limited")
        #expect(line.doseTone == .limited)

        rec.mode = "shadow" // stock oref doses, so the lock screen shows no Boost line
        #expect(rec.liveActivityLine(deliveredU: nil) == nil)
    }

    @Test("Every limit Trio emits has its own words on the Live Activity") func liveActivityLimitWords() throws {
        for limit in BoostLimit.allCases {
            let rec = record(smb: 0.5, v1: 0.5, state: "OBSERVING", doser: "v6", limit: limit)
            #expect(try !#require(rec.liveActivityLine(deliveredU: nil)).dose.contains("Limited"), "\(limit)")
        }
    }
}
