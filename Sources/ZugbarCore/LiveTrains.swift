import Foundation

/// A long-distance train running right now, between two stops.
public struct LiveTrain: Sendable, Equatable, Identifiable {
    public var id: String { tripID }
    public let tripID: String
    public let name: String
    public let from: String
    public let to: String
    /// Average km/h between the two stops; an estimate, not live speed.
    public let averageSpeed: Int
    public let delayMinutes: Int
    /// The stretch between the two stops, about a kilometer exact, and when it's on it: for a place on the map.
    public var stretch: Route?
    public var departure: Date?
    public var arrival: Date?
    /// The two stops are too close together for the average speed to say anything.
    public var isShortHop = false

    public init(tripID: String, name: String, from: String, to: String, averageSpeed: Int, delayMinutes: Int, stretch: Route? = nil,
                departure: Date? = nil, arrival: Date? = nil, isShortHop: Bool = false) {
        self.tripID = tripID
        self.name = name
        self.from = from
        self.to = to
        self.averageSpeed = averageSpeed
        self.delayMinutes = delayMinutes
        self.stretch = stretch
        self.departure = departure
        self.arrival = arrival
        self.isShortHop = isShortHop
    }

    /// About where it is, by the times: they don't know how fast it goes on the way.
    public func position(at now: Date) -> Coordinate? {
        guard let stretch, let progress = progress(at: now) else { return nil }
        return stretch.coordinate(at: stretch.length * progress)
    }

    /// 0 at the last stop, 1 at the next.
    public func progress(at now: Date) -> Double? {
        guard let departure, let arrival, arrival > departure else { return nil }
        return min(max(now.timeIntervalSince(departure) / arrival.timeIntervalSince(departure), 0), 1)
    }

    public static func fastest(_ trains: [LiveTrain], count: Int = 2) -> [LiveTrain] {
        Array(trains.filter { !$0.isShortHop }.sorted { $0.averageSpeed > $1.averageSpeed }.prefix(count))
    }

    public static func mostDelayed(_ trains: [LiveTrain], count: Int = 2) -> [LiveTrain] {
        Array(trains.filter { $0.delayMinutes > 0 }.sorted { $0.delayMinutes > $1.delayMinutes }.prefix(count))
    }

    /// The one a typed name means, "ICE 123", "ice123" or "123". Nil when it could be several, or the number is only
    /// some other train's: the one meant may leave later.
    public static func named(_ name: String, in trains: [LiveTrain]) -> LiveTrain? {
        let wanted = Transitous.normalize(name)
        guard !wanted.isEmpty else { return nil }
        let isNumber = wanted.allSatisfy(\.isNumber)
        let matches: [LiveTrain] = trains.filter { train in
            let known = Transitous.normalize(train.name)
            return isNumber ? known.drop(while: \.isLetter) == wanted[...] && Transitous.isLongDistance(known) : known == wanted
        }
        return matches.count == 1 ? matches.first : nil
    }
}

/// A train running close to a GPS fix.
public struct NearbyTrain: Sendable, Equatable {
    public let tripID: String
    public let name: String
    /// Seconds between now and when the live times have the train at the fix.
    public let lag: TimeInterval
}

extension TransitousClient {
    public func liveTrains(at now: Date = Date()) async throws -> [LiveTrain] {
        var url = Transitous.base.appending(path: "v6/map/trips")
        url.appendQuery([
            URLQueryItem(name: "zoom", value: "6"),
            URLQueryItem(name: "min", value: "41,-5"),
            URLQueryItem(name: "max", value: "56,20"),
            URLQueryItem(name: "startTime", value: now.formatted(.iso8601)),
            URLQueryItem(name: "endTime", value: now.addingTimeInterval(60).formatted(.iso8601)),
            URLQueryItem(name: "precision", value: String(Self.livePrecision)),
        ])
        return try Self.parseLiveTrains(await loader(url))
    }

    /// Decimals of a degree in the lines: enough to put a train on a map of the country.
    private static let livePrecision = 2

    static func parseLiveTrains(_ data: Data) throws -> [LiveTrain] {
        let segments = try JSONDecoder.portal.decode([Segment].self, from: data)
        var seen = Set<String>()
        return segments.compactMap { segment in
            guard ["HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL"].contains(segment.mode),
                  let trip = segment.trips.first, let name = trip.displayName, seen.insert(trip.tripId).inserted,
                  let departure = segment.departure, let arrival = segment.arrival,
                  // Some trains are in the data of two operators, as two trips.
                  seen.insert("\(name)|\(segment.to.name)|\(arrival.timeIntervalSince1970)").inserted
            else { return nil }

            // The API's `distance` covers the whole trip, so estimate the hop from coordinates
            // plus 10% for curves. Short hops are too noisy to be meaningful; they only count for the map.
            let duration = arrival.timeIntervalSince(departure)
            let kilometers = segment.from.distance(to: segment.to) * 1.1
            guard duration > 0 else { return nil }
            let speed = Int((kilometers / (duration / 3600)).rounded())
            let isShortHop = duration < 8 * 60 || kilometers < 30
            guard isShortHop || speed <= 350 else { return nil }

            let line = segment.polyline.map { Route.decode($0, precision: livePrecision) } ?? []
            return LiveTrain(
                tripID: trip.tripId,
                name: name,
                from: StationName.tidy(segment.from.name),
                to: StationName.tidy(segment.to.name),
                averageSpeed: min(max(speed, 1), 350),
                delayMinutes: segment.scheduledArrival.map { minutes(from: $0, to: arrival) } ?? 0,
                stretch: Route(points: line.count > 1 ? line : [segment.from.coordinate, segment.to.coordinate]),
                departure: departure, arrival: arrival, isShortHop: isShortHop
            )
        }
    }

    /// The train a router's GPS fix belongs to: on a line through the fix, going the same way, closest in time.
    /// The live times can lag the real train by minutes, so the time only ranks trains that fit the line.
    /// `excluding` holds trips already found not to be it on this ride.
    public func train(at fix: Icomera.Fix, heading: Double, excluding: Set<String> = [], now: Date = Date()) async throws -> NearbyTrain? {
        // Rounded to about a kilometer: the middle of the box would be exactly where the user is.
        let latitude = (fix.coordinate.latitude * 100).rounded() / 100, longitude = (fix.coordinate.longitude * 100).rounded() / 100
        var url = Transitous.base.appending(path: "v6/map/trips")
        // Trips crossing a ~3 km box; in a city a larger one means megabytes of buses.
        url.appendQuery([
            URLQueryItem(name: "zoom", value: "14"),
            URLQueryItem(name: "min", value: "\(latitude - 0.015),\(longitude - 0.025)"),
            URLQueryItem(name: "max", value: "\(latitude + 0.015),\(longitude + 0.025)"),
            URLQueryItem(name: "startTime", value: now.addingTimeInterval(-20 * 60).formatted(.iso8601)),
            URLQueryItem(name: "endTime", value: now.addingTimeInterval(5 * 60).formatted(.iso8601)),
            URLQueryItem(name: "precision", value: String(Self.linePrecision)),
        ])
        let segments = try JSONDecoder.portal.decode([Segment].self, from: await loader(url))
            .filter { segment in !segment.trips.contains { excluding.contains($0.tripId) } }
        return Self.train(at: fix.coordinate, heading: heading, in: segments, now: now)
    }

    /// Decimals of a degree in the lines near the train: ten meters are close enough, at half the size of one.
    private static let linePrecision = 4

    /// Regional trains first: long-distance trains share their lines, and in Germany they have a portal of their own.
    static func train(at coordinate: Coordinate, heading: Double, in segments: [Segment], now: Date) -> NearbyTrain? {
        let regional: Set = ["REGIONAL_FAST_RAIL", "REGIONAL_RAIL", "SUBURBAN", "RAIL"]
        let longDistance: Set = ["HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL"]
        return closest(to: coordinate, heading: heading, in: segments.filter { regional.contains($0.mode) }, now: now)
            ?? closest(to: coordinate, heading: heading, in: segments.filter { longDistance.contains($0.mode) }, now: now)
    }

    private static func closest(to coordinate: Coordinate, heading: Double, in segments: [Segment], now: Date) -> NearbyTrain? {
        let matches = segments.compactMap { segment -> (train: NearbyTrain, offset: Double)? in
            guard let trip = segment.trips.first, let name = trip.displayName,
                  let departure = segment.departure, let arrival = segment.arrival, arrival > departure
            else { return nil }
            let from = Coordinate(latitude: segment.from.lat, longitude: segment.from.lon)
            let to = Coordinate(latitude: segment.to.lat, longitude: segment.to.lon)
            // The track between the two stops, or a straight line where the feed has no shape.
            let shape = segment.polyline.map { Route.decode($0, precision: linePrecision) } ?? []
            let shaped = shape.count >= 3
            let route = Route(points: shaped ? shape : [from, to])
            guard route.length > 0 else { return nil }
            let position = route.projection(of: coordinate)
            // Projections stop at the ends, so a fix past the last stop or on a branch is off the line.
            guard position.offset < (shaped ? 0.5 : 1.5),
                  let bearing = route.bearing(at: position.along),
                  abs((bearing - heading + 540).truncatingRemainder(dividingBy: 360) - 180) < 60
            else { return nil }
            let expected = departure.addingTimeInterval(arrival.timeIntervalSince(departure) * position.along / route.length)
            let lag = abs(now.timeIntervalSince(expected))
            guard lag < 20 * 60 else { return nil }
            return (NearbyTrain(tripID: trip.tripId, name: name, lag: lag), position.offset)
        }
        // Within a minute of each other, the one closer to the line.
        return matches.min { a, b in
            abs(a.train.lag - b.train.lag) < 60 ? a.offset < b.offset : a.train.lag < b.train.lag
        }?.train
    }

    struct Segment: Decodable {
        let mode: String
        /// Encoded with the requested precision.
        var polyline: String?
        let trips: [Transitous.TripRef]
        let from: Point
        let to: Point
        let departure: Date?
        let arrival: Date?
        let scheduledArrival: Date?
    }

    struct Point: Decodable {
        let name: String
        let lat: Double
        let lon: Double

        var coordinate: Coordinate { Coordinate(latitude: lat, longitude: lon) }

        func distance(to other: Point) -> Double { coordinate.distance(to: other.coordinate) }
    }
}
