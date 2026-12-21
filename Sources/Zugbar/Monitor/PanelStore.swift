import Foundation
import Observation
import ZugbarCore

/// The panel and menu bar as the user set them up, saved as they change.
@MainActor
@Observable
final class PanelStore {
    private static let key = "panelConfiguration"

    var configuration: PanelConfiguration {
        didSet {
            guard saves, configuration != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(configuration), forKey: Self.key)
        }
    }
    /// Being set up right now, in the panel itself; and for which situation, whatever the train is up to.
    var editing: Situation?
    var showsOptions = false
    /// Not for a configuration made up for screenshots.
    @ObservationIgnored private let saves: Bool

    init(made configuration: PanelConfiguration) {
        self.configuration = configuration
        saves = false
    }

    init() {
        saves = true
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode(PanelConfiguration.self, from: data) {
            configuration = saved
        } else {
            configuration = Self.fromOlderSettings(UserDefaults.standard)
        }
    }

    /// Before situations there was one set of switches for the menu bar, and one for the map.
    static func fromOlderSettings(_ defaults: UserDefaults) -> PanelConfiguration {
        var configuration = PanelConfiguration()
        func on(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        var menu = MenuLayout(
            parts: [on("showSpeed") ? .speed : nil, on("showStation") ? .station : nil,
                    on("showStation") && on("showCountdown") ? .countdown : nil].compactMap { $0 },
            showsUnit: on("showUnit"), minutesOnly: defaults.bool(forKey: "minutesOnly"),
            stationStyle: defaults.string(forKey: "stationStyle").flatMap(MenuTitleOptions.StationStyle.init(rawValue:)) ?? .automatic
        )
        if menu != .standard(in: .onBoard) { configuration.set(menu, in: .onBoard) }
        if !on("showStation") || defaults.bool(forKey: "minutesOnly") {
            menu = MenuLayout.standard(in: .waiting)
            menu.minutesOnly = defaults.bool(forKey: "minutesOnly")
            if menu != .standard(in: .waiting) { configuration.set(menu, in: .waiting) }
        }
        if !on("showMap") {
            for situation in Situation.allCases where situation != .planning { configuration.set(.band, in: situation) }
        }
        return configuration
    }

    /// Where the train is shown. The map gives way to the line between two stops while saving data.
    func route(in situation: Situation) -> PanelConfiguration.RouteView {
        let wanted = configuration.route(in: situation)
        return wanted == .map && DataSaver.shared.isOn ? .band : wanted
    }

    func shows(_ module: PanelModule, in situation: Situation) -> Bool {
        configuration.modules(in: situation).contains(module)
    }
}

/// Journeys planned ahead and kept for later, soonest first.
@MainActor
@Observable
final class SavedJourneys {
    struct Saved: Codable, Identifiable, Equatable {
        var id = UUID()
        var route: [Connection]

        var departure: Date? { route.first?.departure }
        var arrival: Date? { route.last?.finalArrival }
    }

    private static let key = "savedJourneys"

    private(set) var all: [Saved] {
        didSet { if saves { UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key) } }
    }
    @ObservationIgnored private let saves: Bool

    init(made: [Saved]? = nil) {
        saves = made == nil
        all = made ?? UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
    }

    /// Those not over yet.
    func upcoming(at now: Date) -> [Saved] {
        all.filter { ($0.arrival ?? $0.departure ?? .distantPast) > now.addingTimeInterval(-60 * 60) }
    }

    func contains(_ route: [Connection]) -> Bool { all.contains { $0.route.map(\.tripID) == route.map(\.tripID) } }

    func toggle(_ route: [Connection]) {
        if let index = all.firstIndex(where: { $0.route.map(\.tripID) == route.map(\.tripID) }) {
            all.remove(at: index)
        } else {
            let kept = upcoming(at: Date()) + [Saved(route: route)]
            all = kept.sorted { ($0.departure ?? .distantFuture) < ($1.departure ?? .distantFuture) }
        }
    }

    func remove(_ saved: Saved) { all.removeAll { $0.id == saved.id } }
}
