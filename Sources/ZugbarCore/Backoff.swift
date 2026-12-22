import Foundation

/// How long to wait before asking again for something that didn't come: longer after every failure in a row, as where
/// it didn't get through, it hardly will a moment later.
public struct Backoff: Sendable {
    private let first: TimeInterval
    private let longest: TimeInterval
    private var failures = 0

    public init(first: TimeInterval, longest: TimeInterval) {
        self.first = first
        self.longest = longest
    }

    /// Counts a failure. The seconds to wait: `first`, then twice as long each time, up to `longest`, or `limit` where
    /// it's needed sooner.
    public mutating func failed(atMost limit: TimeInterval = .infinity) -> TimeInterval {
        let pause: TimeInterval = min(first * pow(2, Double(min(failures, 20))), longest, limit)
        failures += 1
        return pause
    }

    public mutating func succeeded() { failures = 0 }
}
