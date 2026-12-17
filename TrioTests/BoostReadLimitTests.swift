import Foundation
import Testing
@testable import Trio

/// The time limit on the loop's wait for the activity refresh and on each HealthKit and pedometer read inside it
/// (`answer(within:else:_:)`). On 16 December 2026 a tester's loop waited 255 s on the refresh, which had no limit, at
/// 45 mg/dL, and seven more did not finish there or in the steps before it (REVIEW.md).
@Suite("Boost read limit") struct BoostReadLimitTests {
    @Test("Work that never answers gives the fallback at the limit", .timeLimit(.minutes(1))) func neverAnswers() async {
        let started = Date()
        let value = await answer(within: 0.1, else: -1) { (_: @escaping (Int) -> Void) in }
        #expect(value == -1)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test("An answer inside the limit is returned", .timeLimit(.minutes(1))) func answersInTime() async {
        #expect(await answer(within: 5, else: -1) { finish in finish(7) } == 7)
    }

    @Test("An answer after the limit is dropped", .timeLimit(.minutes(1))) func answersLate() async throws {
        let value = await answer(within: 0.1, else: -1) { finish in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { finish(7) }
        }
        #expect(value == -1)
        try await Task.sleep(nanoseconds: 500_000_000) // the late answer arrives and must not resume twice
    }
}
