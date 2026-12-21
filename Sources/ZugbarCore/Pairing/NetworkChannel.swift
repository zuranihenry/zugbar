import Foundation
import Network

/// The connection to the phone over a network both are on, e.g. at home or on the phone's hotspot. Trains' Wi-Fi mostly
/// keeps its guests apart; there it's Bluetooth.
public final class NetworkChannel: PairingChannel {
    private let connection: NWConnection

    /// Waits until connected; throws when that fails or takes longer than `timeout`.
    public init(to endpoint: NWEndpoint, timeout: Duration = .seconds(8)) async throws {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.connectionTimeout = Int(timeout.components.seconds)
        let connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: options))
        self.connection = connection
        let states = AsyncStream<NWConnection.State> { continuation in
            connection.stateUpdateHandler = { state in
                continuation.yield(state)
                if case .cancelled = state { continuation.finish() }
            }
        }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            connection.cancel()
        }
        defer { deadline.cancel() }
        connection.start(queue: DispatchQueue(label: "zugbar.pairing.network"))
        for await state in states {
            switch state {
            case .ready: return
            case .failed, .cancelled:
                connection.cancel()
                throw PairingError.closed
            // Waiting for a route that may never come: whoever looks for the phone tries again anyway.
            case .waiting:
                connection.cancel()
            default: break
            }
        }
        throw PairingError.closed
    }

    public func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { [connection] error in
            if error != nil { connection.cancel() }
        })
    }

    public func receive() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                    if let data, !data.isEmpty { continuation.resume(returning: data) } else { continuation.resume(throwing: PairingError.closed) }
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    /// What was sent just before still goes out.
    public func close() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [connection] in connection.cancel() }
    }
}
