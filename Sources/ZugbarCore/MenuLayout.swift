import Foundation

/// A piece of the menu bar text.
public enum MenuPart: String, Codable, CaseIterable, Sendable {
    case speed, train, station, time, countdown, delay, track

    /// Those that say something in a situation, in the order they're shown.
    public static func available(in situation: Situation) -> [MenuPart] {
        switch situation {
        case .planning: []
        case .waiting: [.train, .station, .time, .countdown, .delay, .track]
        case .onBoard, .pickUp: [.speed, .train, .station, .time, .countdown, .delay, .track]
        case .transfer: [.train, .time, .countdown, .delay, .track]
        }
    }
}

/// What the menu bar shows in one situation, and how.
public struct MenuLayout: Codable, Equatable, Sendable {
    public private(set) var parts: [MenuPart]
    public var showsUnit = true
    /// "7′" instead of "6:42".
    public var minutesOnly = false
    public var stationStyle = MenuTitleOptions.StationStyle.automatic

    public init(parts: [MenuPart], showsUnit: Bool = true, minutesOnly: Bool = false,
                stationStyle: MenuTitleOptions.StationStyle = .automatic) {
        self.parts = parts
        self.showsUnit = showsUnit
        self.minutesOnly = minutesOnly
        self.stationStyle = stationStyle
    }

    public static func standard(in situation: Situation) -> MenuLayout {
        switch situation {
        case .planning: MenuLayout(parts: [])
        case .waiting: MenuLayout(parts: [.countdown, .delay, .track])
        case .onBoard: MenuLayout(parts: [.speed, .station, .countdown])
        case .transfer: MenuLayout(parts: [.train, .countdown, .track], minutesOnly: true)
        case .pickUp: MenuLayout(parts: [.station, .time, .countdown], minutesOnly: true)
        }
    }

    public func hidden(in situation: Situation) -> [MenuPart] {
        MenuPart.available(in: situation).filter { !parts.contains($0) }
    }

    public mutating func set(_ part: MenuPart, shown: Bool, in situation: Situation) {
        var wanted = Set(parts)
        if shown { wanted.insert(part) } else { wanted.remove(part) }
        parts = MenuPart.available(in: situation).filter(wanted.contains)
    }

    /// The next way to write a part: with or without unit, a shorter name, whole minutes. False when there's only one.
    @discardableResult
    public mutating func changeStyle(of part: MenuPart) -> Bool {
        switch part {
        case .speed: showsUnit.toggle()
        case .countdown: minutesOnly.toggle()
        case .station:
            let styles = MenuTitleOptions.StationStyle.allCases
            stationStyle = styles[((styles.firstIndex(of: stationStyle) ?? 0) + 1) % styles.count]
        case .train, .time, .delay, .track: return false
        }
        return true
    }

    // Tolerant of names another version added.

    private enum CodingKeys: String, CodingKey { case parts, showsUnit, minutesOnly, stationStyle }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        parts = try container.decode([String].self, forKey: .parts).compactMap(MenuPart.init(rawValue:))
        showsUnit = try container.decodeIfPresent(Bool.self, forKey: .showsUnit) ?? true
        minutesOnly = try container.decodeIfPresent(Bool.self, forKey: .minutesOnly) ?? false
        stationStyle = try container.decodeIfPresent(String.self, forKey: .stationStyle)
            .flatMap(MenuTitleOptions.StationStyle.init(rawValue:)) ?? .automatic
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(parts.map(\.rawValue), forKey: .parts)
        try container.encode(showsUnit, forKey: .showsUnit)
        try container.encode(minutesOnly, forKey: .minutesOnly)
        try container.encode(stationStyle.rawValue, forKey: .stationStyle)
    }
}

/// The menu bar text, put together from what the user chose for the situation.
public struct MenuText: Equatable, Sendable {
    /// What stands in front of the text, drawn as a symbol.
    public enum Mark: Sendable {
        /// As fast as the train has been on this trip.
        case topSpeed
        case waiting, transfer
    }

    public struct Part: Equatable, Sendable {
        public var part: MenuPart
        public var text: String
    }

    public var mark: Mark?
    public var parts: [Part]

    public var text: String { parts.map(\.text).joined(separator: " · ") }

    /// What the text is made from, whatever the user chose of it.
    public struct Source: Sendable {
        public var status: TrainStatus
        public var plan: JourneyPlan?
        public var now: Date
        /// Where the user gets on, while waiting there.
        public var boarding: Stop?
        public var speed: Int?
        public var isTopSpeed: Bool
        /// Used when there's no live speed.
        public var estimatedSpeed: Int?
        public var arrivals: [String: ArrivalEstimate]
        public var words: Words

        public init(status: TrainStatus, plan: JourneyPlan?, now: Date, boarding: Stop? = nil, speed: Int? = nil, isTopSpeed: Bool = false,
                    estimatedSpeed: Int? = nil, arrivals: [String: ArrivalEstimate] = [:], words: Words = Words()) {
            self.status = status
            self.plan = plan
            self.now = now
            self.boarding = boarding
            self.speed = speed
            self.isTopSpeed = isTopSpeed
            self.estimatedSpeed = estimatedSpeed
            self.arrivals = arrivals
            self.words = words
        }
    }

    public struct Words: Sendable {
        public var now = "now"
        public var cancelled = "cancelled"
        public var track: @Sendable (String) -> String = { "Pl. \($0)" }

        public init() {}

        public init(now: String, cancelled: String, track: @escaping @Sendable (String) -> String) {
            self.now = now
            self.cancelled = cancelled
            self.track = track
        }
    }

    public init(_ source: Source, in situation: Situation, layout: MenuLayout) {
        let (status, now, words) = (source.status, source.now, source.words)
        parts = []

        // Whose times and track count: the stop to get on, the change, the destination, else the next stop.
        var name: String?, train = status.trainName, due: Date?, delay: Int?, track: String?
        var cancelled = false, isThere = false, estimate: ArrivalEstimate?
        switch situation {
        case .planning:
            return
        case .waiting:
            guard let stop = source.boarding else { return }
            mark = .waiting
            (name, due, delay, track, cancelled) = (stop.name, stop.departure, stop.departureDelayMinutes, stop.track, stop.cancelled)
        case .transfer:
            guard let connection = source.plan?.connection else { return }
            mark = .transfer
            train = TransitousClient.lineName(from: connection.name)
            (due, delay, track, cancelled) = (connection.departure, connection.delayMinutes, connection.track, connection.cancelled)
        case .onBoard, .pickUp:
            let destination = situation == .pickUp ? status.stops.first { $0.id == source.plan?.destinationStopID } : nil
            let place = status.place(at: now, late: Set(source.arrivals.keys))
            if let stop = destination ?? place.map({ status.stops[$0.next] }) ?? status.nextStop {
                estimate = source.arrivals[stop.id].flatMap { found in
                    stop.arrival.map { found.verdict(on: $0) != .fits } == true ? found : nil
                }
                isThere = stop.isCurrent(at: now) && source.arrivals[stop.id] == nil
                (name, due, delay, track) = (stop.name, estimate?.arrival ?? stop.arrival, stop.delayMinutes, stop.track)
                cancelled = stop.cancelled
            }
            if source.isTopSpeed, (source.speed ?? 0) > 0, layout.parts.contains(.speed) { mark = .topSpeed }
        }

        for part in layout.parts {
            let text: String? = switch part {
            case .speed:
                (source.speed.map { "\($0)" } ?? source.estimatedSpeed.map { "≈ \($0)" }).map { $0 + (layout.showsUnit ? " km/h" : "") }
            case .train: train
            case .station: name.map { MenuTitle.shorten($0, style: layout.stationStyle) }
            // A cancelled stop has no times worth showing; said once, below.
            case .time where !cancelled:
                due.map { (estimate == nil ? "" : "≈ ") + $0.formatted(.dateTime.hour().minute()) }
            case .countdown where !cancelled:
                if isThere {
                    words.now
                } else {
                    due.map { due in
                        // Time left to catch a train is rounded down; an estimate isn't good to the second.
                        let leaving = situation == .waiting || situation == .transfer
                        if estimate != nil { return "≈ " + MenuTitle.minutesLeft(to: due, from: now, nowLabel: words.now) }
                        return layout.minutesOnly ? MenuTitle.minutesLeft(to: due, from: now, nowLabel: words.now, roundingUp: !leaving)
                            : MenuTitle.countdown(to: due, from: now, nowLabel: words.now)
                    }
                }
            case .delay where !cancelled: delay.flatMap { $0 == 0 ? nil : $0 > 0 ? "+\($0)" : "\($0)" }
            case .track where !cancelled: track.map(words.track)
            case .time, .countdown, .delay, .track: nil
            }
            if let text, !text.isEmpty { parts.append(Part(part: part, text: text)) }
        }
        let time: Set<MenuPart> = [.time, .countdown, .delay, .track]
        if cancelled, let index = layout.parts.firstIndex(where: time.contains) {
            parts.insert(Part(part: layout.parts[index], text: words.cancelled), at: min(index, parts.count))
        }
    }

    /// With automatic station names: full when no wider than `maxWidth` as measured by `width`, else shortened, so a
    /// long name doesn't push the item off a full menu bar. Other styles as chosen.
    public static func fitted(_ source: Source, in situation: Situation, layout: MenuLayout, maxWidth: Double = 260,
                              width: (String) -> Double) -> MenuText {
        var text = MenuText(source, in: situation, layout: layout)
        guard layout.stationStyle == .automatic else { return text }
        for style in [MenuTitleOptions.StationStyle.compact, .short] where width(text.text) > maxWidth {
            var shorter = layout
            shorter.stationStyle = style
            text = MenuText(source, in: situation, layout: shorter)
        }
        return text
    }
}
