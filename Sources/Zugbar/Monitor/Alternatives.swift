import Foundation
import Observation
import ZugbarCore

/// Other ways on from where the user changes trains, for when the planned one is tight, late or cancelled.
@MainActor
@Observable
final class Alternatives {
    /// Each the trains to take in order, soonest first, without the planned one.
    private(set) var routes: [[Connection]] = []
    @ObservationIgnored private var searched: (trip: String, at: Date)?
    @ObservationIgnored private var task: Task<Void, Never>?
    private let client: TransitousClient

    init(client: TransitousClient) {
        self.client = client
    }

    func clear() {
        task?.cancel()
        searched = nil
        if !routes.isEmpty { routes = [] }
    }

    /// Made up for pictures.
    func show(_ routes: [[Connection]]) { self.routes = routes }

    /// Every three minutes while a change is near.
    func refresh(for connection: Connection, to final: String?, arrival: Date, now: Date, madeUp: Bool) {
        if let searched, searched.trip == connection.tripID, now.timeIntervalSince(searched.at) < 180 { return }
        searched = (connection.tripID, now)
        guard !madeUp else { return routes = Self.madeUp(after: connection) }
        guard let final = final ?? connection.finalStop, !DataSaver.shared.isOn else { return routes = [] }
        task?.cancel()
        let client = client, minTransfer = UserDefaults.standard.integer(forKey: "minTransferMinutes")
        task = Task {
            guard let from = try? await client.stations(matching: connection.station).first,
                  let to = try? await client.stations(matching: final).first,
                  let found = try? await client.routes(from: from, to: to, after: arrival, regional: true, minTransfer: minTransfer),
                  !Task.isCancelled
            else { return }
            routes = found.filter { $0.first?.tripID != connection.tripID }.prefix(3).map { route in
                var route = route
                route[0].station = connection.station
                return route
            }
        }
    }

    static func madeUp(after connection: Connection) -> [[Connection]] {
        [30, 60].map { minutes in
            var later = connection
            later.tripID += "+\(minutes)"
            later.scheduledDeparture = connection.scheduledDeparture?.addingTimeInterval(Double(minutes) * 60)
            later.expectedDeparture = later.scheduledDeparture
            later.finalArrival = connection.finalArrival?.addingTimeInterval(Double(minutes) * 60)
            return [later]
        }
    }
}
