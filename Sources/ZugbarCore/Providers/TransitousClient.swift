import Foundation

/// Station search and departure boards, used to pick regional trains (S, RB, RE).
public struct TransitousClient: Sendable {
    let loader: DataLoader

    public init(loader: @escaping DataLoader = URLSession.transitous.loader) {
        self.loader = loader
    }

    public struct Station: Sendable, Equatable, Identifiable, Decodable {
        public let id: String
        public var name: String
        let modes: [String]?
        /// The town or city the stop is in, first, for names like "Hauptbahnhof Süd".
        let areas: [Area]?

        public init(id: String, name: String) {
            self.id = id
            self.name = name
            self.modes = nil
            self.areas = nil
        }

        struct Area: Decodable, Equatable, Sendable {
            let name: String
            let `default`: Bool?
        }
    }

    public struct Departure: Sendable, Equatable, Identifiable {
        public var id: String { tripID }
        public let tripID: String
        /// e.g. "RE6 (89736)", "S19", "ICE 123"
        public let displayName: String
        public let line: String
        public let headsign: String?
        public let scheduled: Date?
        public let expected: Date?
        public let track: String?
        public let cancelled: Bool
        public let realTime: Bool
        /// S-Bahn and regional trains, as opposed to long-distance and night trains.
        public let isRegional: Bool
        /// The trip starts or ends in Switzerland.
        public let servesSwitzerland: Bool

        public init(
            tripID: String, displayName: String, line: String, headsign: String?,
            scheduled: Date?, expected: Date?, track: String?, cancelled: Bool, realTime: Bool, isRegional: Bool = true,
            servesSwitzerland: Bool = false
        ) {
            self.tripID = tripID
            self.displayName = displayName
            self.line = line
            self.headsign = headsign
            self.scheduled = scheduled
            self.expected = expected
            self.track = track
            self.cancelled = cancelled
            self.realTime = realTime
            self.isRegional = isRegional
            self.servesSwitzerland = servesSwitzerland
        }

        public var time: Date? { expected ?? scheduled }

        public var delayMinutes: Int? {
            guard let scheduled, let expected else { return nil }
            return minutes(from: scheduled, to: expected)
        }
    }

    static let regionalModes: Set<String> = ["REGIONAL_FAST_RAIL", "REGIONAL_RAIL", "SUBURBAN"]

    static let railModes: Set<String> = [
        "HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL", "REGIONAL_FAST_RAIL", "REGIONAL_RAIL", "SUBURBAN", "RAIL",
    ]

    public func stations(matching text: String) async throws -> [Station] {
        var url = Transitous.base.appending(path: "v1/geocode")
        url.appendQuery([URLQueryItem(name: "text", value: text), URLQueryItem(name: "type", value: "STOP")])
        return try Self.parseStations(await loader(url))
    }

    /// Only trains are asked for: at a main station buses and trams would fill the answer with the past few minutes.
    /// Without "RAIL", which takes the subway in as well.
    public func departures(from station: Station, at time: Date = Date(), count: Int = 80) async throws -> [Departure] {
        var url = Transitous.base.appending(path: "v6/stoptimes")
        url.appendQuery([
            URLQueryItem(name: "stopId", value: station.id),
            URLQueryItem(name: "time", value: time.formatted(.iso8601)),
            URLQueryItem(name: "n", value: String(count)),
            URLQueryItem(name: "mode", value: Self.railModes.subtracting(["RAIL"]).sorted().joined(separator: ",")),
        ])
        return try Self.parseDepartures(await loader(url))
    }

    /// Long-distance trains that left the station around `stopID` before `time`. A platform's stop ID is enough:
    /// the radius takes in the whole station.
    public func longDistanceDepartures(near stopID: String, before time: Date, count: Int = 30) async throws -> [Departure] {
        var url = Transitous.base.appending(path: "v6/stoptimes")
        url.appendQuery([
            URLQueryItem(name: "stopId", value: stopID),
            URLQueryItem(name: "radius", value: "300"),
            URLQueryItem(name: "time", value: time.formatted(.iso8601)),
            URLQueryItem(name: "direction", value: "EARLIER"),
            URLQueryItem(name: "n", value: String(count)),
            URLQueryItem(name: "mode", value: "HIGHSPEED_RAIL,LONG_DISTANCE"),
        ])
        return try Self.parseDepartures(await loader(url))
    }

    /// Matches a line ("RE5", "re 5", "S19") or a train number ("26836").
    public static func filter(_ departures: [Departure], line text: String) -> [Departure] {
        let wanted = Transitous.normalize(text)
        guard !wanted.isEmpty else { return departures }
        return departures.filter {
            Transitous.normalize($0.line) == wanted || Transitous.normalize($0.displayName).contains("(\(wanted))")
        }
    }

    static func parseStations(_ data: Data) throws -> [Station] {
        try JSONDecoder().decode([Station].self, from: data)
            .filter { !railModes.isDisjoint(with: $0.modes ?? []) }
            .map { station in
                var station = station
                station.name = StationName.tidy(station.name)
                // Two "Hauptbahnhof Süd" in different towns can't be told apart otherwise.
                if StationName.lacksCity(station.name), let city = station.areas?.first(where: { $0.default == true })?.name,
                   !station.name.contains(city) {
                    station.name = "\(city) \(station.name)"
                }
                return station
            }
    }

    static func parseDepartures(_ data: Data) throws -> [Departure] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let departures = try decoder.decode(StopTimes.self, from: data).stopTimes
            .filter { railModes.contains($0.mode) }
            .map { stopTime in
                let name = stopTime.displayName ?? stopTime.routeShortName ?? "?"
                return Departure(
                    tripID: stopTime.tripId,
                    displayName: name,
                    line: lineName(from: name),
                    headsign: stopTime.headsign.map(StationName.tidy),
                    scheduled: stopTime.place.scheduledDeparture,
                    expected: stopTime.place.departure,
                    track: (stopTime.place.track ?? stopTime.place.scheduledTrack)?.number,
                    cancelled: stopTime.cancelled ?? false,
                    realTime: stopTime.realTime ?? false,
                    isRegional: regionalModes.contains(stopTime.mode),
                    servesSwitzerland: [stopTime.tripFrom, stopTime.tripTo].contains { $0?.tz == "Europe/Zurich" }
                )
            }
        return deduplicated(departures)
    }

    /// Overlapping feeds (e.g. DELFI and a regional one) list the same train twice; keep one, preferring live data.
    /// Both copies' trip IDs start with when the trip starts ("20260616_18:35_…"), which tells them apart from a
    /// train of the same line leaving the same minute the other way.
    /// On an hourly line the two directions can start and call at the very same minutes, though: two trains whose
    /// names carry different numbers, "RE80 (4711)" and "RE80 (4712)", are never copies of each other.
    static func deduplicated(_ departures: [Departure]) -> [Departure] {
        var kept: [Departure] = []
        var indicesByKey: [String: [Int]] = [:]
        let number = { (departure: Departure) in TrainStatus(provider: "", trainName: departure.displayName).trainNumber?.number }
        for departure in departures {
            let start = departure.tripID.split(separator: "_").prefix(2).joined(separator: "_")
            let key = "\(Transitous.normalize(departure.line))|\(departure.scheduled?.timeIntervalSince1970 ?? 0)|\(start)"
            let copy = indicesByKey[key]?.first { index in
                guard let a = number(kept[index]), let b = number(departure) else { return true }
                return a == b
            }
            if let copy {
                if departure.realTime && !kept[copy].realTime { kept[copy] = departure }
            } else {
                indicesByKey[key, default: []].append(kept.count)
                kept.append(departure)
            }
        }
        return kept
    }

    /// Regional lines at a station for picking, S-Bahn first: ["S3", "S4", "RB38", "RE2", "RE80"].
    public static func lines(in departures: [Departure]) -> [String] {
        func rank(_ line: String) -> Int {
            let prefix = line.prefix { $0.isLetter }.uppercased()
            return ["S": 0, "RB": 1, "RE": 2, "IRE": 3].first { $0.key == prefix }?.value ?? 4
        }
        return Array(Set(departures.filter(\.isRegional).map(\.line))).sorted {
            rank($0) != rank($1) ? rank($0) < rank($1) : $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    /// "RE6 (89736)" → "RE6"
    public static func lineName(from displayName: String) -> String {
        displayName.split(separator: "(").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? displayName
    }

    struct StopTimes: Decodable {
        let stopTimes: [StopTime]
    }

    struct StopTime: Decodable {
        let mode: String
        let tripId: String
        let displayName: String?
        let routeShortName: String?
        let headsign: String?
        let cancelled: Bool?
        let realTime: Bool?
        let place: Transitous.Place
        let tripFrom: TripEnd?
        let tripTo: TripEnd?
    }

    struct TripEnd: Decodable {
        let tz: String?
    }
}
