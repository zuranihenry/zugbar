import Foundation

/// The train whose Wi-Fi the paired phone is on, as it last told: shown like one from a portal of this Mac's own.
public struct PairedTrain: TrainProvider {
    public let name = "Paired device"
    /// The other side sends an update every few seconds.
    public static let lasts: TimeInterval = 20

    private let latest: @Sendable () async -> TrainStatus?

    public init(latest: @escaping @Sendable () async -> TrainStatus?) { self.latest = latest }

    public func fetch() async throws -> TrainStatus {
        guard let status = await latest() else { throw ProviderError.missingResource("paired train") }
        return status
    }
}
