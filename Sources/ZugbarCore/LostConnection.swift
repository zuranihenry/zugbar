import Foundation

/// What to do about a connection that's cancelled, or left before the train got in.
public enum LostConnection: Sendable, Equatable {
    /// It can still be caught after all.
    case catchable(Connection)
    /// The trains to take instead.
    case replaced([Connection])
    case noNextTrain
    /// To be asked again.
    case noNetwork
}

extension TransitousClient {
    /// What's known of `connection` can be minutes old, and it may be waiting: it's asked about once more before
    /// another way is looked for. `arrival`: when the train got in. `final`: where the journey ends.
    public func resolve(_ connection: Connection, arrival: Date, to final: String?, minTransfer: Int = 0) async -> LostConnection {
        do {
            // The timetable alone, without live data, doesn't say that a cancelled train runs after all.
            if let latest = try await latest(connection), !Handover.needsReplacement(latest, arrival: arrival),
               !(connection.cancelled && latest.live == false) {
                return .catchable(latest)
            }
            guard let next = try await nextRoute(for: connection, to: final, after: arrival, minTransfer: minTransfer) else { return .noNextTrain }
            return .replaced(next)
        } catch {
            return error.isTransientNetwork ? .noNetwork : .noNextTrain
        }
    }

    /// Nil where there's no trip to ask about, as with a connection that was shared, or not any more.
    private func latest(_ connection: Connection) async throws -> Connection? {
        guard connection.portalStationID == nil else { return nil }
        do {
            return try await refresh(connection)
        } catch where !error.isTransientNetwork {
            return nil
        }
    }

    /// The next way from where `connection` leaves to `final`, where the journey ends, or else to where the connection
    /// itself goes: the trains to take.
    public func nextRoute(for connection: Connection, to final: String?, after earliest: Date, minTransfer: Int = 0) async throws -> [Connection]? {
        guard let final = final ?? connection.finalStop,
              let from = try await stations(matching: connection.station).first,
              let to = try await stations(matching: final).first
        else { return nil }
        let options = try await routes(from: from, to: to, after: earliest, regional: true, minTransfer: minTransfer)
        guard var next = Handover.replacement(for: connection, in: options, after: earliest) else { return nil }
        next[0].station = connection.station
        return next
    }
}
