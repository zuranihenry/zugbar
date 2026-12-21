import Foundation

/// What the user looks at a train for right now. Each has its own headline, modules and menu bar text.
public enum Situation: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    /// No train yet: finding one, or a connection.
    case planning
    /// At a stop or on the way there, before getting on.
    case waiting
    /// On the train, or following one without saying what for.
    case onBoard
    /// About to change trains.
    case transfer
    /// Someone else is on the train: only when and where it gets in matters.
    case pickUp

    /// How long before getting to the change it becomes what matters.
    static let transferLead: TimeInterval = 10 * 60

    /// `onBoard`: the data comes from the train the user is on, not from following it online.
    /// `chosen`: what the user picked for this train, for the one thing the data can't tell: whether they ride it.
    /// `arrival`: when the train should really get to the destination, if that's known better than from `status`.
    public static func of(
        _ status: TrainStatus?, plan: JourneyPlan?, onBoard: Bool, chosen: Situation? = nil, arrival: Date? = nil, now: Date
    ) -> Situation {
        guard let status else { return .planning }
        if status.waitingStop(plan?.boardingStopID, at: now) != nil { return .waiting }
        let destination = status.stops.first { $0.id == plan?.destinationStopID }
        if let destination, let connection = plan?.connection, let due = arrival ?? destination.arrival,
           due.timeIntervalSince(now) <= transferLead,
           // Long gone, e.g. missed while following the train further: not the next thing to do any more.
           (connection.departure ?? due) > now.addingTimeInterval(-10 * 60) {
            return .transfer
        }
        if onBoard { return .onBoard }
        if chosen == .onBoard || chosen == .pickUp { return chosen ?? .onBoard }
        guard destination != nil, let plan else { return .onBoard }
        // Someone who said where they get on, or what they change to, rides the train themselves.
        let rides = plan.boardingStopID != nil || plan.connection != nil
            || plan.boarded.map { now.timeIntervalSince($0) < 12 * 60 * 60 } == true
        return rides ? .onBoard : .pickUp
    }
}

/// A part of the panel the user can switch on and off, for each situation on its own.
public enum PanelModule: String, Codable, CaseIterable, Sendable {
    // Figures, three to a row.
    case speed, topSpeed, track, coach, sector, stopsLeft
    // Whole rows.
    case coaches, approach, stops, connection, charts, vehicle, wifi, data
    case saved, recent, live

    /// A figure with a caption, as opposed to a row or list of its own.
    public var isFigure: Bool {
        switch self {
        case .speed, .topSpeed, .track, .coach, .sector, .stopsLeft: true
        default: false
        }
    }

    /// All that make sense in a situation, in the order they're shown.
    public static func available(in situation: Situation) -> [PanelModule] {
        switch situation {
        case .planning: [.saved, .recent, .live]
        case .waiting: [.track, .coach, .sector, .stopsLeft, .speed, .coaches, .approach, .stops, .connection, .vehicle, .data]
        case .onBoard: [.speed, .track, .coach, .topSpeed, .stopsLeft, .stops, .connection, .coaches, .charts, .vehicle, .wifi, .data]
        case .transfer: [.track, .speed, .stopsLeft, .connection, .stops, .coaches, .data]
        case .pickUp: [.track, .speed, .stopsLeft, .approach, .stops, .vehicle, .data]
        }
    }

    public static func standard(in situation: Situation) -> [PanelModule] {
        switch situation {
        case .planning: [.saved, .recent, .live]
        case .waiting: [.track, .coach, .sector, .coaches, .approach, .stops, .connection]
        case .onBoard: [.speed, .track, .coach, .stops, .connection, .wifi, .data]
        case .transfer: [.connection]
        case .pickUp: [.track, .speed, .stopsLeft, .stops]
        }
    }
}

/// How the user set up the panel and the menu bar, for each situation. What they never touched follows the defaults,
/// also when a later version changes those.
public struct PanelConfiguration: Codable, Equatable, Sendable {
    /// Where the train is: on a map, or only on the line between its stops.
    public enum RouteView: String, Codable, CaseIterable, Sendable {
        case map, band
    }

    private var modules: [Situation: [PanelModule]] = [:]
    private var routes: [Situation: RouteView] = [:]
    private var menus: [Situation: MenuLayout] = [:]

    public init() {}

    public func modules(in situation: Situation) -> [PanelModule] {
        modules[situation] ?? PanelModule.standard(in: situation)
    }

    /// Those switched off, to add.
    public func hidden(in situation: Situation) -> [PanelModule] {
        let shown = modules(in: situation)
        return PanelModule.available(in: situation).filter { !shown.contains($0) }
    }

    public mutating func set(_ module: PanelModule, shown: Bool, in situation: Situation) {
        var wanted = Set(modules(in: situation))
        if shown { wanted.insert(module) } else { wanted.remove(module) }
        // Always in the same order, wherever something was added.
        modules[situation] = PanelModule.available(in: situation).filter(wanted.contains)
    }

    public func route(in situation: Situation) -> RouteView {
        routes[situation] ?? (situation == .planning ? .band : .map)
    }

    public mutating func set(_ route: RouteView, in situation: Situation) { routes[situation] = route }

    public func menu(in situation: Situation) -> MenuLayout {
        menus[situation] ?? MenuLayout.standard(in: situation)
    }

    public mutating func set(_ menu: MenuLayout, in situation: Situation) { menus[situation] = menu }

    /// Whether anything in `situation` differs from the defaults.
    public func isChanged(in situation: Situation) -> Bool {
        modules[situation] != nil || routes[situation] != nil || menus[situation] != nil
    }

    public mutating func reset(_ situation: Situation) {
        modules[situation] = nil
        routes[situation] = nil
        menus[situation] = nil
    }

    // Names an older or newer version doesn't know are left out instead of losing the whole configuration.

    private enum CodingKeys: String, CodingKey { case modules, routes, menus }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func known<Value>(_ raw: [String: Value]) -> [(Situation, Value)] {
            raw.compactMap { key, value in Situation(rawValue: key).map { ($0, value) } }
        }
        let modules = try container.decodeIfPresent([String: [String]].self, forKey: .modules) ?? [:]
        self.modules = Dictionary(uniqueKeysWithValues: known(modules).map { situation, names in
            let wanted = Set(names.compactMap(PanelModule.init(rawValue:)))
            return (situation, PanelModule.available(in: situation).filter(wanted.contains))
        })
        let routes = try container.decodeIfPresent([String: String].self, forKey: .routes) ?? [:]
        self.routes = Dictionary(uniqueKeysWithValues: known(routes).compactMap { situation, name in
            RouteView(rawValue: name).map { (situation, $0) }
        })
        let menus = try container.decodeIfPresent([String: MenuLayout].self, forKey: .menus) ?? [:]
        self.menus = Dictionary(uniqueKeysWithValues: known(menus))
    }
}
