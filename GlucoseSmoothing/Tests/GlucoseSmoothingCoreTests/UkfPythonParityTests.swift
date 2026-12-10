import Foundation
@testable import GlucoseSmoothingCore
import Testing

/// The Swift UKF against the reference Python `V4UKF` (trio-ukf-backtest) on captured traces: its
/// `level_offline`, which is `max(smoothed, 39)` as the Swift port writes it.
@Suite("UKF parity with the Python reference") struct UkfPythonParityTests {
    private let tolerance = 1E-6

    private struct Trace: Decodable {
        let values: [Double]
        let timestamps: [Int64]
        let level_offline: [Double]
        let rate_online: [Double]
    }

    @Test("Swift matches the Python V4UKF smoothed level") func swiftMatchesPython() throws {
        let url = try #require(
            Bundle.module
                .url(forResource: "ukf_python_reference", withExtension: "json", subdirectory: "Fixtures")
        )
        let reference = try JSONDecoder().decode([String: Trace].self, from: Data(contentsOf: url))
        #expect(reference.count >= 6)

        for (name, trace) in reference.sorted(by: { $0.key < $1.key }) {
            let input = zip(trace.values, trace.timestamps).map { InMemoryGlucoseValue(timestamp: $1, value: $0) }
            let out = UnscentedKalmanFilter().smooth(input)
            try #require(out.count == trace.level_offline.count, "\(name): length mismatch")
            for i in out.indices {
                let got = out[i].smoothed ?? .nan
                #expect(abs(got - trace.level_offline[i]) <= tolerance, "\(name)[\(i)]: \(got) vs \(trace.level_offline[i])")
            }
        }
    }
}
