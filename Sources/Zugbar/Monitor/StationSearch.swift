import Foundation
import Observation
import ZugbarCore

/// What a station or connection search shows instead of results.
enum PickerMessage: Equatable {
    case noStation, loadingDepartures, noDepartures, failed
    /// No direct connection; `regionalOff` means only long-distance trains were searched.
    case noConnection, regionalOff
}

/// Finding a train when not on board: a station's departures for regional trains, and the trains running right now.
@MainActor
@Observable
final class StationSearch {
    var query = "" {
        didSet { queryChanged() }
    }
    var selectedLine: String?
    private(set) var stations: [TransitousClient.Station] = []
    private(set) var selectedStation: TransitousClient.Station?
    private(set) var departures: [TransitousClient.Departure] = []
    private(set) var message: PickerMessage?
    private(set) var liveTrains: [LiveTrain] = []

    @ObservationIgnored private var liveTrainsLoaded: Date?
    @ObservationIgnored private var liveTrainsTask: Task<Void, Never>?
    @ObservationIgnored private var liveTrainsBackoff = Backoff(first: 160, longest: 15 * 60)
    /// Seconds until an open list is refreshed; longer where the last loads didn't get through.
    @ObservationIgnored private(set) var liveTrainsPause: TimeInterval = 160
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    private let client: TransitousClient
    /// Whether the picker is on screen, i.e. no train is followed; departures stop reloading otherwise.
    private let isShown: () -> Bool

    init(client: TransitousClient, isShown: @escaping () -> Bool) {
        self.client = client
        self.isShown = isShown
    }

    var filteredDepartures: [TransitousClient.Departure] {
        guard let selectedLine else { return departures }
        return departures.filter { $0.line == selectedLine }
    }

    var lines: [String] { TransitousClient.lines(in: departures) }

    /// The train that most recently left: if you just boarded, it's probably this one.
    func likelyDeparture(at now: Date) -> TransitousClient.Departure? {
        filteredDepartures.last { departure in
            guard let time = departure.time, !departure.cancelled else { return false }
            return time <= now && time > now.addingTimeInterval(-30 * 60)
        }
    }

    /// Made up for screenshots.
    func show(_ station: String?, live: [LiveTrain] = []) {
        if let station {
            query = station
            searchTask?.cancel()
            selectedStation = TransitousClient.Station(id: "x", name: station)
        }
        liveTrains = live
        liveTrainsLoaded = Date()
    }

    /// Refreshes the "live right now" list at most every five minutes, or more often for the map of all trains.
    /// The load that's running, for who goes by `liveTrainsPause` after it.
    @discardableResult
    func loadLiveTrains(olderThan age: TimeInterval = 300) -> Task<Void, Never>? {
        if let loaded = liveTrainsLoaded, Date().timeIntervalSince(loaded) < age { return nil }
        if let liveTrainsTask { return liveTrainsTask }
        // A map of every moving train, megabytes: not on Wi-Fi with a data limit.
        guard !DataSaver.shared.isOn else { return nil }
        let task: Task<Void, Never> = Task {
            defer { liveTrainsTask = nil }
            // Only a successful load counts, so a failed one is retried the next time the list is shown.
            guard let trains = try? await client.liveTrains() else { return liveTrainsPause = liveTrainsBackoff.failed() }
            liveTrainsBackoff.succeeded()
            liveTrainsPause = 160
            liveTrains = trains
            liveTrainsLoaded = Date()
        }
        liveTrainsTask = task
        return task
    }

    /// The train a typed name means, where the list is recent enough for it to still run.
    func liveTrain(named name: String) -> LiveTrain? {
        guard let loaded = liveTrainsLoaded, Date().timeIntervalSince(loaded) < 60 * 60 else { return nil }
        return LiveTrain.named(name, in: liveTrains)
    }

    func choose(_ station: TransitousClient.Station, line: String? = nil) {
        searchTask?.cancel()
        selectedStation = station
        stations = []
        query = station.name
        selectedLine = line
        message = .loadingDepartures
        // Stored so picking another station or clearing it cancels this load.
        searchTask = Task {
            // Reloaded every minute for new delays, tracks and departures; for half an hour at most, since
            // Transitous is a shared service and the list may sit there unseen.
            for _ in 0..<30 where !Task.isCancelled {
                do {
                    // Start half an hour back so a train you've just boarded is still listed.
                    let found = try await client.departures(from: station, at: Date().addingTimeInterval(-30 * 60), count: 120)
                    guard !Task.isCancelled else { return }
                    departures = found
                    message = found.isEmpty ? .noDepartures : nil
                } catch {
                    guard !Task.isCancelled else { return }
                    // A failed reload keeps the list that's already there.
                    if departures.isEmpty { message = .failed }
                }
                try? await Task.sleep(for: .seconds(60))
                guard isShown(), selectedStation == station else { return }
            }
        }
    }

    func clear() {
        searchTask?.cancel()
        selectedStation = nil
        departures = []
        stations = []
        selectedLine = nil
        message = nil
        query = ""
    }

    private func queryChanged() {
        if let selectedStation {
            guard query != selectedStation.name else { return }
            self.selectedStation = nil
            departures = []
            selectedLine = nil
        }
        searchTask?.cancel()
        let text = query.trimmingCharacters(in: .whitespaces)
        // A train's number isn't a station.
        guard text.count >= 2, TrainQuery.train(in: text) == nil else {
            stations = []
            message = nil
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do {
                let found = try await client.stations(matching: text)
                guard !Task.isCancelled else { return }
                stations = found
                message = found.isEmpty ? .noStation : nil
            } catch {
                guard !Task.isCancelled else { return }
                message = .failed
            }
        }
    }
}
