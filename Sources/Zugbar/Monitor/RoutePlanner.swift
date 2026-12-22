import Foundation
import Observation
import ZugbarCore

/// Finding a way from one station to another, at any time. Where from is the station the departures are shown for.
@MainActor
@Observable
final class RoutePlanner {
    let origin: StationSearch
    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    private(set) var targets: [TransitousClient.Station] = []
    private(set) var target: TransitousClient.Station?
    /// Nil: now.
    var time: Date? {
        didSet { if time != oldValue { search() } }
    }
    /// Whether `time` is when to be there, rather than when to leave.
    var arrives = false {
        didSet { if arrives != oldValue, time != nil { search() } }
    }
    /// Each the trains to take in order.
    private(set) var routes: [[Connection]] = []
    private(set) var message: PickerMessage?
    private(set) var isSearching = false
    /// The route looked at, by `ConnectionSearch.id`.
    var selected: String? {
        didSet { if selected != oldValue { loadDetails() } }
    }
    /// The trains of the route looked at, with all their stops and the track they take, by trip.
    private(set) var details: [String: TrainStatus] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var detailsTask: Task<Void, Never>?
    @ObservationIgnored private var searched: (from: String, to: String)?
    private let client: TransitousClient

    init(client: TransitousClient, origin: StationSearch) {
        self.client = client
        self.origin = origin
    }

    /// Made up for screenshots.
    func show(_ routes: [[Connection]], to name: String, details: [String: TrainStatus] = [:]) {
        query = name
        task?.cancel()
        target = TransitousClient.Station(id: "x", name: name)
        self.routes = routes
        self.details = details
        selected = routes.first.map(ConnectionSearch.id)
    }

    var selectedRoute: [Connection]? { routes.first { ConnectionSearch.id($0) == selected } }

    func choose(_ station: TransitousClient.Station) {
        targets = []
        target = station
        query = station.name
        search()
    }

    /// The other way round.
    func swap() {
        guard let from = origin.selectedStation else {
            guard let target else { return }
            clearTarget()
            return origin.choose(target)
        }
        guard let to = target else {
            origin.clear()
            return choose(from)
        }
        target = from
        query = from.name
        origin.choose(to)
        search()
    }

    func clearTarget() {
        target = nil
        query = ""
    }

    /// No time set any more, neither to leave nor to be there.
    func leaveNow() {
        time = nil
        arrives = false
    }

    func clear() {
        clearTarget()
        leaveNow()
        origin.clear()
    }

    func search() { load(from: nil) }

    /// Leaving after the last one listed.
    func later() {
        guard let last = routes.last?.first?.departure else { return }
        load(from: last.addingTimeInterval(60))
    }

    /// `next`: nil for a new search, else where to go on with the last one.
    private func load(from next: Date?) {
        task?.cancel()
        guard let from = origin.selectedStation, let to = target, from.id != to.id else {
            routes = []
            details = [:]
            selected = nil
            isSearching = false
            return
        }
        // Another pair of stations: the old list has nothing to do with it.
        if searched.map({ $0 != (from.id, to.id) }) ?? true { routes = [] }
        searched = (from.id, to.id)
        message = nil
        isSearching = true
        let defaults = UserDefaults.standard
        let regional = defaults.object(forKey: "regionalTrains") as? Bool ?? true
        let minTransfer = defaults.integer(forKey: "minTransferMinutes")
        let start = next ?? time ?? Date()
        let arriveBy = next == nil && arrives && time != nil
        task = Task {
            defer { if !Task.isCancelled { isSearching = false } }
            do {
                let found = try await client.routes(from: from, to: to, after: start, regional: regional, minTransfer: minTransfer,
                                                    arriveBy: arriveBy)
                guard !Task.isCancelled else { return }
                let known = Set((next == nil ? [] : routes).map(ConnectionSearch.id))
                let new = found.filter { !known.contains(ConnectionSearch.id($0)) }
                routes = ((next == nil ? [] : routes) + new).sorted { ($0.first?.departure ?? .distantPast) < ($1.first?.departure ?? .distantPast) }
                message = routes.isEmpty ? (regional ? .noConnection : .regionalOff) : nil
                if selectedRoute == nil { selected = routes.first.map(ConnectionSearch.id) }
            } catch {
                guard !Task.isCancelled else { return }
                message = .failed
            }
        }
    }

    /// Whether something shows the trains' stops and tracks; they aren't loaded otherwise.
    var showsDetails = false {
        didSet { if showsDetails, !oldValue { loadDetails() } }
    }

    private func loadDetails() {
        detailsTask?.cancel()
        guard showsDetails, let route = selectedRoute, !DataSaver.shared.isOn else { return }
        detailsTask = Task {
            for leg in route where details[leg.tripID] == nil && leg.portalStationID == nil {
                // A leg that can't be loaded is shown with its first and last stop.
                guard let status = try? await Transitous(tripID: leg.tripID, label: leg.name).fetch(), !Task.isCancelled else { continue }
                details[leg.tripID] = status
            }
        }
    }

    private func queryChanged() {
        if let target, target.name == query { return }
        target = nil
        task?.cancel()
        isSearching = false
        routes = []
        message = nil
        selected = nil
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { return targets = [] }
        task = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do {
                let found = try await client.stations(matching: text)
                guard !Task.isCancelled else { return }
                targets = found
                message = found.isEmpty ? .noStation : nil
            } catch {
                guard !Task.isCancelled else { return }
                targets = []
                message = .failed
            }
        }
    }
}

/// Tells a train typed into the station field from a station: "ICE 123", "ice123", "123".
enum TrainQuery {
    static func train(in text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let letters = text.prefix { $0.isLetter }, rest = text.dropFirst(letters.count).trimmingCharacters(in: .whitespaces)
        guard letters.count <= 4, (1...5).contains(rest.count), rest.allSatisfy(\.isNumber) else { return nil }
        return letters.isEmpty ? rest : "\(letters.uppercased()) \(rest)"
    }
}
