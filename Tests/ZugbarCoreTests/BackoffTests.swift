import Foundation
import Testing
@testable import ZugbarCore

struct BackoffTests {
    @Test func pausesGrowUpToALimit() {
        var backoff = Backoff(first: 30, longest: 600)
        let pauses: [TimeInterval] = (0..<7).map { _ in backoff.failed() }
        #expect(pauses == [30, 60, 120, 240, 480, 600, 600])
        backoff.succeeded()
        #expect(backoff.failed() == 30)
    }
}
