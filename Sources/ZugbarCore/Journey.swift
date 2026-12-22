import Foundation

/// Where the user gets on and off the followed train, and the train they change to.
public struct JourneyPlan: Codable, Sendable, Equatable {
    /// The plan belongs to this train; it's dropped when another train is followed.
    public var trainName: String
    public var boardingStopID: String?
    public var destinationStopID: String?
    public var connection: Connection? {
        didSet {
            if connection?.tripID != oldValue?.tripID { warnedTransferLevel = nil }
            if connection == nil { onward = nil }
        }
    }
    /// The trains after the connection, in the order they're taken, each to where the next one leaves.
    /// Optional so plans saved by older versions still load.
    public var onward: [Connection]?
    /// The worst transfer state already notified for the current connection. Optional so plans saved
    /// by older versions still load.
    var warnedTransferLevel: Int?
    /// Whether it was said that the train is cancelled. Live data that comes and goes doesn't make it news again.
    var warnedCancelled: Bool?
    /// The stops, by name, of which it was said that the train leaves them out; for the same reason.
    var warnedStops: [String]?
    /// Stops carried over from the previous train's connection, by name, until this train's stop list is known.
    public var pendingBoarding: String?
    public var pendingDestination: String?
    /// When the user or a handover last set it. Optional so plans saved by older versions still load.
    public var updated: Date?
    /// The user's coach on this train, for where it stops on the platform.
    public var seat: Seat?
    /// When the journey was to end as first planned: the first connection's timetabled arrival at its final stop,
    /// or the destination's without one. Kept across replacement connections and the change of trains, so a
    /// missed connection counts towards the delay. Optional so plans saved by older versions still load.
    public var plannedArrival: Date?
    /// When the user was last seen on board on this journey, by a train's portal or its router's GPS.
    public var boarded: Date?
    /// When the train followed now gets the user to where they get off, or in at its last stop: a replacement can be
    /// hours after `plannedArrival`.
    public var trainArrival: Date?
    /// The same by the timetable, to tell the train from another one of its line.
    var scheduledTrainArrival: Date?
    /// Where that is, and the stop the user gets on at, by name: the train's portal and Transitous give them different IDs.
    var arrivalStation: String?
    var boardingStation: String?

    /// The trains still to change to, in order: the connection and those after it.
    public var route: [Connection] {
        get { connection.map { [$0] + (onward ?? []) } ?? [] }
        set {
            connection = newValue.first
            onward = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }

    /// Where the journey ends, when it goes on past the followed train.
    public var finalStop: String? { route.last?.finalStop }

    /// When the journey ends by the timetable, as the plan stands: with the last connection, or at the destination.
    public func timetabledArrival(in status: TrainStatus?) -> Date? {
        if let last = route.last { return last.scheduledFinalArrival }
        return status?.stops.first { $0.id == destinationStopID }?.scheduledArrival
    }

    /// Notes the user on board, at most every ten minutes so the plan isn't saved with every update.
    public mutating func noteOnBoard(at now: Date) {
        if boarded.map({ now.timeIntervalSince($0) >= 10 * 60 }) ?? true { boarded = now }
    }

    /// Notes when and where the train gets in, as `status` of it has it.
    public mutating func noteArrival(in status: TrainStatus) {
        let destination = status.stops.first { $0.id == destinationStopID }
        trainArrival = destination?.arrival ?? status.stops.last?.arrival ?? trainArrival
        if let boarding = status.stops.first(where: { $0.id == boardingStopID }) { boardingStation = boarding.name }
        // A destination that isn't listed there is still where the user gets off.
        if let stop = destination ?? (destinationStopID == nil ? status.stops.last : nil) {
            arrivalStation = stop.name
            scheduledTrainArrival = stop.scheduledArrival ?? stop.scheduledDeparture
        }
    }

    /// Whether the user rides the train themselves, rather than waiting for someone on it: they said so, `chosen`, or
    /// where they get on or what they change to, or were seen on it.
    public func isRidden(at now: Date, chosen: Situation? = nil) -> Bool {
        if chosen == .onBoard || chosen == .pickUp { return chosen == .onBoard }
        return boardingStopID != nil || connection != nil || boarded.map { now.timeIntervalSince($0) < 12 * 60 * 60 } == true
    }

    /// Whether it's of a ride long over: the same train runs again another day, and nothing of this one is meant for it.
    public func isOver(at now: Date) -> Bool {
        if isRecent(at: now) { return false }
        if let end = [route.last?.finalArrival, plannedArrival, trainArrival, boarded].compactMap({ $0 }).max() {
            return now.timeIntervalSince(end) > 6 * 60 * 60
        }
        return updated.map { now.timeIntervalSince($0) > 18 * 60 * 60 } ?? false
    }

    /// Whether the train is in where the user got off, and there's nothing to change to: the next train they take, also
    /// one of the same line, has nothing to do with it.
    public func isDone(at now: Date) -> Bool {
        connection == nil && trainArrival.map { now.timeIntervalSince($0) > 15 * 60 } == true
    }

    /// Set within the last six hours, so it's about the trip the user is on now.
    public func isRecent(at now: Date) -> Bool {
        updated.map { now.timeIntervalSince($0) < 6 * 60 * 60 } ?? false
    }

    public init(trainName: String, boardingStopID: String? = nil, destinationStopID: String? = nil, connection: Connection? = nil) {
        self.trainName = trainName
        self.boardingStopID = boardingStopID
        self.destinationStopID = destinationStopID
        self.connection = connection
    }

    /// Drops transfer warnings that aren't worse than one already sent. A delay swinging around the
    /// five-minute mark would otherwise send "tight connection" again every time it tips over.
    /// Comfortable again after "at risk" or "cancelled" is an all-clear, sent once, and later warnings count anew.
    public mutating func withoutRepeatedWarnings(_ events: [JourneyEvent]) -> [JourneyEvent] {
        events.filter { event in
            if case .trainCancelled = event {
                defer { warnedCancelled = true }
                return warnedCancelled != true
            }
            if case .stopCancelled(let stop) = event {
                guard warnedStops?.contains(stop) != true else { return false }
                warnedStops = (warnedStops ?? []) + [stop]
                return true
            }
            guard case .transferChanged(_, let transfer) = event else { return true }
            if transfer.severity == 0 {
                // Not after just "tight": the change was never in doubt, and that's where a delay swings back and forth.
                guard (warnedTransferLevel ?? 0) >= 2 else { return false }
                warnedTransferLevel = 0
                return true
            }
            guard transfer.severity > (warnedTransferLevel ?? 0) else { return false }
            warnedTransferLevel = transfer.severity
            return true
        }
    }
}

/// The train to change to at the destination.
public struct Connection: Codable, Sendable, Equatable {
    public var tripID: String
    public var name: String
    public var headsign: String?
    public var station: String
    public var scheduledDeparture: Date?
    public var expectedDeparture: Date?
    public var track: String?
    public var cancelled: Bool
    /// Where the user is headed with this train, e.g. "Musterstadt".
    public var finalStop: String?
    public var finalArrival: Date?
    /// The timetable's arrival there, for how late the journey ends up. Optional so saved plans still load.
    public var scheduledFinalArrival: Date?
    /// Set on connections an older version took from the ICE portal, on the demo connection, and on one read
    /// from a shared connection until its trip is found: they aren't refreshed from Transitous and are followed
    /// by name after changing.
    public var portalStationID: String?
    /// The user's coach on this train; it moves to the plan for the train once they've changed.
    public var seat: Seat?
    /// False when the source has only the timetable for this train, so its departure isn't known to be on time.
    /// Nil when it doesn't say, and on plans saved by older versions.
    public var live: Bool?

    public init(
        tripID: String, name: String, headsign: String?, station: String,
        scheduledDeparture: Date?, expectedDeparture: Date?, track: String?, cancelled: Bool = false,
        finalStop: String? = nil, finalArrival: Date? = nil, portalStationID: String? = nil
    ) {
        self.tripID = tripID
        self.name = name
        self.headsign = headsign
        self.station = station
        self.scheduledDeparture = scheduledDeparture
        self.expectedDeparture = expectedDeparture
        self.track = track
        self.cancelled = cancelled
        self.finalStop = finalStop
        self.finalArrival = finalArrival
        self.portalStationID = portalStationID
    }

    public init(_ departure: TransitousClient.Departure, at station: String) {
        self.init(
            tripID: departure.tripID, name: departure.displayName, headsign: departure.headsign, station: station,
            scheduledDeparture: departure.scheduled, expectedDeparture: departure.expected,
            track: departure.track, cancelled: departure.cancelled
        )
    }

    public var departure: Date? { expectedDeparture ?? scheduledDeparture }

    /// How long to wait between checks of the connection, given when the followed train gets to the change: every
    /// five minutes while that's more than half an hour away, when a minute's news doesn't matter and train Wi-Fi
    /// may be capped, then every minute.
    public static func refreshInterval(arrival: Date?, now: Date) -> TimeInterval {
        guard let arrival, arrival.timeIntervalSince(now) > 30 * 60 else { return 60 }
        return 5 * 60
    }

    public var delayMinutes: Int? {
        guard let scheduledDeparture, let expectedDeparture else { return nil }
        return minutes(from: scheduledDeparture, to: expectedDeparture)
    }

    public enum Transfer: Equatable, Sendable {
        case comfortable(minutes: Int)
        case tight(minutes: Int)
        case atRisk(minutes: Int)
        case cancelled
    }

    /// How much time is left to change trains after arriving at `arrival`.
    public func transfer(after arrival: Date?) -> Transfer? {
        if cancelled { return .cancelled }
        guard let arrival, let departure else { return nil }
        let gap = Int((departure.timeIntervalSince(arrival) / 60).rounded(.down))
        if gap >= 5 { return .comfortable(minutes: gap) }
        if gap >= 2 { return .tight(minutes: gap) }
        return .atRisk(minutes: gap)
    }
}

public struct NotificationSettings: Codable, Sendable, Equatable {
    /// Minutes before arriving at the destination.
    public var arrivalReminders: Set<Int> = [15, 5]
    /// Minutes before departing from the boarding stop, when following a train online.
    public var departureReminders: Set<Int> = [10]
    /// Smallest delay change worth a notification, in minutes.
    public var delayThreshold = 3
    public var trackChanges = true
    public var connectionAlerts = true
    /// A hint that part of the fare may be due back after arriving an hour or more late.
    public var passengerRights = true

    public static let reminderChoices = [30, 15, 10, 5, 2]
    public static let thresholdChoices = [1, 3, 5, 10]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case arrivalReminders, departureReminders, delayThreshold, trackChanges, connectionAlerts, passengerRights
    }

    /// Settings saved by older versions lack newer keys; those keep their defaults instead of failing the whole decode.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = NotificationSettings()
        arrivalReminders = try container.decodeIfPresent(Set<Int>.self, forKey: .arrivalReminders) ?? defaults.arrivalReminders
        departureReminders = try container.decodeIfPresent(Set<Int>.self, forKey: .departureReminders) ?? defaults.departureReminders
        delayThreshold = try container.decodeIfPresent(Int.self, forKey: .delayThreshold) ?? defaults.delayThreshold
        trackChanges = try container.decodeIfPresent(Bool.self, forKey: .trackChanges) ?? defaults.trackChanges
        connectionAlerts = try container.decodeIfPresent(Bool.self, forKey: .connectionAlerts) ?? defaults.connectionAlerts
        passengerRights = try container.decodeIfPresent(Bool.self, forKey: .passengerRights) ?? defaults.passengerRights
    }
}

public enum JourneyEvent: Equatable, Sendable {
    case arrivingSoon(stop: String, minutes: Int, track: String?)
    case departingSoon(stop: String, minutes: Int, track: String?)
    /// The train no longer stops at the user's boarding stop or destination.
    case stopCancelled(stop: String)
    /// It doesn't run at all.
    case trainCancelled(name: String)
    case delayChanged(stop: String, from: Int, to: Int)
    case trackChanged(stop: String, from: String, to: String)
    case connectionDelayChanged(name: String, from: Int, to: Int)
    case connectionTrackChanged(name: String, from: String, to: String)
    case transferChanged(name: String, Connection.Transfer)
}

extension JourneyEvent {
    /// For news that outdates the last notification of its kind, like a delay that grew again: posted under this ID,
    /// it replaces that one instead of piling up next to it. Nil for reminders and cancellations, which stand alone.
    public var replaceableID: String? {
        switch self {
        case .delayChanged(let stop, _, _): "delay:" + stop
        case .trackChanged(let stop, _, _): "track:" + stop
        case .connectionDelayChanged(let name, _, _): "connectionDelay:" + name
        case .connectionTrackChanged(let name, _, _): "connectionTrack:" + name
        case .transferChanged(let name, _): "transfer:" + name
        case .arrivingSoon, .departingSoon, .stopCancelled, .trainCancelled: nil
        }
    }
}

/// Compares two snapshots of a followed train and reports what's worth a notification. What goes by the clock is up to
/// `JourneyReminders`.
public enum JourneyWatcher {
    public static func events(
        old: TrainStatus, oldConnection: Connection?,
        new: TrainStatus, newConnection: Connection?,
        plan: JourneyPlan, settings: NotificationSettings = NotificationSettings()
    ) -> [JourneyEvent] {
        var delays: [String: Int] = [:]
        return events(old: old, oldConnection: oldConnection, new: new,
                      newConnection: newConnection, plan: plan, settings: settings, delays: &delays)
    }

    /// The first look at a train: only that it's cancelled, or doesn't stop there, is news, where the user still wants
    /// to get on or off.
    public static func events(first status: TrainStatus, plan: JourneyPlan) -> [JourneyEvent] {
        let planned = status.stops.filter { !$0.passed && ($0.id == plan.boardingStopID || $0.id == plan.destinationStopID) }
        if status.isCancelled { return planned.isEmpty ? [] : [.trainCancelled(name: status.trainName ?? plan.trainName)] }
        return planned.filter(\.cancelled).map { .stopCancelled(stop: $0.name) }
    }

    /// `delays` holds the delay last notified per stop and connection, so one growing a minute at a time is
    /// noticed once it has changed by the threshold, not only when it jumps between two updates.
    public static func events(
        old: TrainStatus, oldConnection: Connection?,
        new: TrainStatus, newConnection: Connection?,
        plan: JourneyPlan, settings: NotificationSettings = NotificationSettings(), delays: inout [String: Int]
    ) -> [JourneyEvent] {
        // Once for the train, not for each stop, and nothing about a change nobody gets to.
        if new.isCancelled { return old.isCancelled ? [] : events(first: new, plan: plan) }
        var events: [JourneyEvent] = []

        func stop(_ id: String?, in status: TrainStatus) -> Stop? {
            status.stops.first { $0.id == id }
        }

        /// The plan's stop in the previous update. Online, a stop without a station ID is known by its platform,
        /// so its ID changes when the train changes track; its place in the trip and its name stay.
        func previous(_ id: String?) -> Stop? {
            if let before = stop(id, in: old) { return before }
            guard old.provider == new.provider, let index = new.stops.firstIndex(where: { $0.id == id }) else { return nil }
            let name = new.stops[index].name
            if old.stops.indices.contains(index), StationName.same(old.stops[index].name, name) { return old.stops[index] }
            return old.stops.first { StationName.same($0.name, name) && stop($0.id, in: new) == nil }
        }

        // Before boarding: departure delay and track at the boarding stop.
        if let before = previous(plan.boardingStopID), let after = stop(plan.boardingStopID, in: new), !after.passed {
            events += changes(before: before, after: after, departure: true, settings: settings, delays: &delays)
        }

        if let before = previous(plan.destinationStopID), let after = stop(plan.destinationStopID, in: new), !after.passed {
            events += changes(before: before, after: after, departure: false, settings: settings, delays: &delays)

            if settings.connectionAlerts, let oldConnection, let newConnection, oldConnection.tripID == newConnection.tripID {
                let key = "connection:" + newConnection.tripID
                if let to = newConnection.delayMinutes, let from = delays[key] ?? oldConnection.delayMinutes {
                    if abs(to - from) >= settings.delayThreshold {
                        events.append(.connectionDelayChanged(name: newConnection.name, from: from, to: to))
                        delays[key] = to
                    } else if delays[key] == nil {
                        delays[key] = from
                    }
                }
                if settings.trackChanges, let from = oldConnection.track, let to = newConnection.track, from != to {
                    events.append(.connectionTrackChanged(name: newConnection.name, from: from, to: to))
                }
                let oldSeverity = oldConnection.transfer(after: before.arrival)?.severity ?? 0
                // Worse than before, or comfortable again, e.g. because the connection waits.
                if let newTransfer = newConnection.transfer(after: after.cancelled ? nil : after.arrival),
                   newTransfer.severity > oldSeverity || newTransfer.severity == 0 && oldSeverity > 0 {
                    events.append(.transferChanged(name: newConnection.name, newTransfer))
                }
            }
        }
        return events
    }

    private static func changes(before: Stop, after: Stop, departure: Bool, settings: NotificationSettings,
                                delays: inout [String: Int]) -> [JourneyEvent] {
        if after.cancelled {
            return before.cancelled ? [] : [.stopCancelled(stop: after.name)]
        }
        var events: [JourneyEvent] = []
        let delay = { (stop: Stop) -> Int? in
            if departure, let s = stop.scheduledDeparture, let e = stop.expectedDeparture { return minutes(from: s, to: e) }
            return stop.delayMinutes
        }
        let key = after.id + (departure ? ":departure" : ":arrival")
        if let to = delay(after), let from = delays[key] ?? delay(before) {
            if abs(to - from) >= settings.delayThreshold {
                events.append(.delayChanged(stop: after.name, from: from, to: to))
                delays[key] = to
            } else if delays[key] == nil {
                delays[key] = from
            }
        }
        if settings.trackChanges, let from = before.track, let to = after.track, from != to {
            events.append(.trackChanged(stop: after.name, from: from, to: to))
        }
        return events
    }

}

extension Connection.Transfer {
    /// 0 comfortable … 3 cancelled.
    public var severity: Int {
        switch self {
        case .comfortable: 0
        case .tight: 1
        case .atRisk: 2
        case .cancelled: 3
        }
    }
}

extension TransitousClient {
    /// Ways from `station` (where the followed train arrives) to `target`, leaving after `arrival`: each the trains
    /// to take in order, one for a direct train. S-Bahn and regional trains are only included when `regional` is
    /// set. `changes`: how often a route may change trains, 0 for direct trains only. `minTransfer`: the minutes
    /// every change must leave at least, 0 for what the timetable allows.
    public func routes(
        from station: Station, to target: Station, after arrival: Date, regional: Bool,
        changes: Int = TransitousClient.maxTransfers, minTransfer: Int = 0, arriveBy: Bool = false
    ) async throws -> [[Connection]] {
        var modes = ["HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL"]
        if regional { modes += ["REGIONAL_FAST_RAIL", "REGIONAL_RAIL", "SUBURBAN"] }
        var url = Transitous.base.appending(path: "v6/plan")
        var query = [
            URLQueryItem(name: "fromPlace", value: station.id),
            URLQueryItem(name: "toPlace", value: target.id),
            URLQueryItem(name: "time", value: arrival.formatted(.iso8601)),
            URLQueryItem(name: "numItineraries", value: "6"),
            URLQueryItem(name: "maxTransfers", value: String(changes)),
            URLQueryItem(name: "directModes", value: ""),
            URLQueryItem(name: "transitModes", value: modes.joined(separator: ",")),
            // Without the stops and shapes along the way: train Wi-Fi may be capped.
            URLQueryItem(name: "detailedLegs", value: "false"),
            URLQueryItem(name: "detailedTransfers", value: "false"),
        ]
        if arriveBy { query.append(URLQueryItem(name: "arriveBy", value: "true")) }
        if minTransfer > 0 { query.append(URLQueryItem(name: "minTransferTime", value: String(minTransfer))) }
        url.appendQuery(query)
        return try Self.parseRoutes(await loader(url), station: station.name)
    }

    /// Changes of train a route may have, beyond which a journey is rarely worth taking.
    public static let maxTransfers = 3

    /// The itineraries of a plan as the trains to take; walks between platforms or stations aren't trains.
    /// The first train leaves from `station`, the rest from the stations the plan names.
    static func parseRoutes(_ data: Data, station: String) throws -> [[Connection]] {
        struct Plan: Decodable { let itineraries: [Itinerary] }
        struct Itinerary: Decodable { let legs: [Leg] }
        struct Leg: Decodable {
            let mode: String
            let tripId: String?
            let displayName: String?
            let headsign: String?
            let cancelled: Bool?
            let realTime: Bool?
            let from: Transitous.Place
            let to: Transitous.Place
        }

        var seen = Set<String>()
        return try JSONDecoder.portal.decode(Plan.self, from: data).itineraries.compactMap { itinerary in
            let rides = itinerary.legs.filter { $0.mode != "WALK" }
            guard !rides.isEmpty, rides.allSatisfy({ $0.tripId != nil && railModes.contains($0.mode) }),
                  seen.insert(rides.compactMap(\.tripId).joined(separator: "|")).inserted
            else { return nil }
            return rides.enumerated().map { index, leg in
                var connection = Connection(
                    tripID: leg.tripId ?? "",
                    name: leg.displayName ?? "?",
                    headsign: leg.headsign.map(StationName.tidy),
                    station: index == 0 ? station : StationName.tidy(leg.from.name),
                    scheduledDeparture: leg.from.scheduledDeparture,
                    expectedDeparture: leg.from.departure,
                    track: (leg.from.track ?? leg.from.scheduledTrack)?.number,
                    cancelled: leg.cancelled ?? false,
                    finalStop: StationName.tidy(leg.to.name),
                    finalArrival: leg.to.arrival ?? leg.to.scheduledArrival
                )
                connection.scheduledFinalArrival = leg.to.scheduledArrival
                connection.live = leg.realTime
                return connection
            }
        }
    }

    /// Re-fetches a connecting train and reads its departure at `station`.
    public func refresh(_ connection: Connection) async throws -> Connection {
        let status = try Transitous.parse(trip: await loader(Transitous.tripURL(connection.tripID, shape: false)), now: Date())
        // The station is named as the followed train names it, which can differ ("Hauptbahnhof (oben)"); the
        // planned departure came from this same trip, so it finds the stop when the name doesn't. The closest one,
        // since S-Bahn stops can be a minute apart.
        let byTime = connection.scheduledDeparture.flatMap { planned in
            status.stops
                .compactMap { stop in stop.scheduledDeparture.map { (stop, abs($0.timeIntervalSince(planned))) } }
                .filter { $0.1 <= 90 }
                .min { $0.1 < $1.1 }?.0
        }
        guard let stop = status.stops.first(where: { StationName.same($0.name, connection.station) }) ?? byTime
        else { return connection }
        var updated = connection
        updated.scheduledDeparture = stop.scheduledDeparture ?? connection.scheduledDeparture
        updated.expectedDeparture = stop.expectedDeparture
        updated.track = stop.track ?? connection.track
        updated.cancelled = stop.cancelled
        updated.live = status.hasLiveData ?? connection.live
        return updated
    }
}

extension TrainStatus {
    /// It doesn't run at all, as opposed to leaving out some stops.
    public var isCancelled: Bool { !stops.isEmpty && stops.allSatisfy(\.cancelled) }

    /// The stop the user gets on at, while waiting there for this train followed online. Until three minutes after
    /// its expected departure: the live times can lag the real train.
    public func waitingStop(_ id: String?, at now: Date) -> Stop? {
        guard isOnline, let id, let stop = stops.first(where: { $0.id == id }),
              (stop.departure ?? stop.arrival).map({ $0 > now.addingTimeInterval(-3 * 60) }) ?? !stop.passed
        else { return nil }
        return stop
    }

    /// Stops the train still calls at before getting to `stop`; 0 when it's the train's next stop or it's standing there.
    public func stopsBefore(_ stop: Stop, at now: Date) -> Int? {
        guard let target = stops.firstIndex(where: { $0.id == stop.id }), let next = nextStopIndex(at: now), next <= target
        else { return nil }
        return stops[next..<target].filter { !$0.cancelled }.count
    }

    /// The last stop the train left before getting to `stop`, while it's still on its way there.
    public func lastStop(before stop: Stop, at now: Date) -> Stop? {
        guard !stop.isCurrent(at: now), let next = nextStopIndex(at: now), next > 0 else { return nil }
        return stops[..<next].last { !$0.cancelled }
    }
}
