@testable import GlucoseSmoothingCore
import XCTest

/// Pins the moved exponential smoother to upstream's output. Expected values come from
/// Fixtures/exponential_reference.py, a transcription of upstream applyExponentialSmoothingAndStore.
final class ExponentialSmootherTests: XCTestCase {
    private func run(_ values: [Int], _ minutes: [Double]) -> [Decimal?] {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        return ExponentialSmoother.smooth(values: values, dates: minutes.map { base.addingTimeInterval($0 * 60) })
    }

    func testContiguousSeriesMatchesUpstream() {
        let out = run([100, 104, 111, 109, 118, 125, 121, 130, 138, 135], (0 ..< 10).map { Double($0 * 5) })
        XCTAssertEqual(out, [nil, 104, 110, 112, 116, 121, 123, 127, 133, 136])
    }

    func testShortWindowAfterGapIsRawAndOlderRowsUntouched() {
        let out = run([100, 105, 110, 115, 120, 200, 205, 210], [0, 5, 10, 15, 20, 35, 40, 45])
        XCTAssertEqual(out, [nil, nil, nil, nil, nil, 200, 205, 210])
    }

    func testXDrip38EndsTheWindowAndRawIsFlooredAt39() {
        let out = run([60, 52, 45, 41, 38, 37, 40], (0 ..< 7).map { Double($0 * 5) })
        XCTAssertEqual(out, [nil, nil, nil, nil, nil, 39, 40])
    }
}
