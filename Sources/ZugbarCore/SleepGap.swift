import Foundation

/// Tells whether what was last seen is from before the Mac slept, or was on another train's Wi-Fi: a train's times can
/// have changed a lot meanwhile.
public struct SleepGap: Sendable {
    private var looked: Date?
    private var woken: Date?

    public init() {}

    /// The train is followed again after another one: only what comes from `now` on counts, as after waking.
    public mutating func tookBack(at now: Date) { woken = now }

    /// To be asked about once a second; a longer gap means the Mac slept. True until there's something newer than
    /// that, `seen`, but no longer than a minute: without network the old times are better than none.
    public mutating func isStale(seen: Date?, at now: Date) -> Bool {
        if let looked, now.timeIntervalSince(looked) > 30 { woken = now }
        looked = now
        guard let woken else { return false }
        if let seen, seen >= woken { self.woken = nil }
        if now.timeIntervalSince(woken) >= 60 { self.woken = nil }
        return self.woken != nil
    }
}
