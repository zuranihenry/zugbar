import Foundation

/// Moving on from the followed train to the planned connection once the user has changed trains.
public enum Handover {
    /// What to follow online after changing: the connection's trip, or its name when it came from the
    /// ICE portal, whose trip IDs Transitous doesn't know.
    public enum Target: Equatable, Sendable {
        case name(String)
        case trip(id: String, label: String)

        /// A train chosen by its name is meant for that day: by the next one, it's not the one that was meant.
        /// A trip runs only once. `chosen` is nil from before that was kept. With a `plan` for it, e.g. from a shared
        /// connection for the day after, it's meant as long as that is.
        public func isOver(chosen: Date?, plan: JourneyPlan?, now: Date) -> Bool {
            guard case .name(let name) = self, let chosen else { return false }
            if let plan, TrainName.same(plan.trainName, name), !plan.isOver(at: now) { return false }
            return now.timeIntervalSince(chosen) > 18 * 60 * 60
        }
    }

    /// Whether the followed train has reached the plan's destination, so the connection is next.
    /// `leeway` counts an arrival that close as reached, e.g. when the train Wi-Fi drops as it pulls in.
    public static func isDue(plan: JourneyPlan?, status: TrainStatus?, now: Date, leeway: TimeInterval = 0) -> Bool {
        guard let plan, isCurrent(plan.connection, now: now), let status, let destination = destination(of: plan, in: status)
        else { return false }
        // Online, "passed" only means the timetable says so, and the live times can lag the real train by minutes.
        if status.isOnline {
            guard let arrival = destination.arrival ?? destination.departure else { return false }
            return arrival.addingTimeInterval(onlineGrace) <= now.addingTimeInterval(leeway)
        }
        if destination.passed { return true }
        guard let arrival = destination.arrival else { return false }
        return arrival <= now.addingTimeInterval(leeway)
    }

    /// Whether an on-board train the clock says has reached the destination is still on its way there: its portal
    /// hasn't passed the stop, and it's going at speed or its GPS is over a kilometer out, e.g. held at a signal
    /// before the portal's times catch up. Only while the portal answers; once the Wi-Fi goes, the clock decides.
    public static func isStillApproaching(plan: JourneyPlan?, status: TrainStatus) -> Bool {
        guard !status.isOnline, let plan, let destination = destination(of: plan, in: status), !destination.passed
        else { return false }
        if let speed = status.speed, speed >= 20 { return true }
        guard let position = status.position, let coordinate = destination.coordinate else { return false }
        return position.distance(to: coordinate) > 1
    }

    /// How long after its expected arrival a train followed online counts as arrived.
    public static let onlineGrace: TimeInterval = 2 * 60

    /// Whether the followed train is `grace` past the plan's destination, with or without a connection:
    /// a destination alone also says where the user gets off.
    public static func hasReached(plan: JourneyPlan?, status: TrainStatus, now: Date, grace: TimeInterval) -> Bool {
        guard let plan, let destination = destination(of: plan, in: status),
              let arrival = destination.arrival ?? destination.departure
        else { return false }
        return arrival.addingTimeInterval(grace) <= now
    }

    /// How long after the destination the train the user rides is still followed online. One they chose themselves may
    /// be known by the timetable alone, and well late.
    public static func arrivalGrace(for status: TrainStatus, isChosen: Bool) -> TimeInterval {
        isChosen && status.hasLiveData == false ? 60 * 60 : 15 * 60
    }

    /// Whether the train was only `chosen` once it had been at the plan's destination: to see how it goes on from there.
    public static func isChosenAfterArrival(_ chosen: Date?, plan: JourneyPlan?, status: TrainStatus) -> Bool {
        guard let chosen, let plan, let destination = destination(of: plan, in: status),
              let arrival = destination.arrival ?? destination.departure
        else { return false }
        // Changed to it only then, e.g. with the laptop opened after the journey: the user didn't choose it.
        if let updated = plan.updated, updated > arrival { return false }
        return chosen > arrival
    }

    /// Whether the train newly followed, `status`, is another one than that of `plan`, though named the same, and the ride
    /// planned is over: e.g. the way back on an S-Bahn line. Where they got off then isn't where they want to now. By the
    /// timetable, as the train may be chosen again because it's late.
    public static func isNewRide(_ status: TrainStatus, plan: JourneyPlan?, now: Date) -> Bool {
        guard let plan, plan.connection == nil, let name = status.trainName, TrainName.same(name, plan.trainName) else { return false }
        guard let station = plan.arrivalStation, let planned = plan.scheduledTrainArrival,
              let index = status.stops.firstIndex(where: { StationName.same($0.name, station) }),
              let scheduled = status.stops[index].scheduledArrival ?? status.stops[index].scheduledDeparture
        else { return plan.isDone(at: now) }
        if abs(scheduled.timeIntervalSince(planned)) <= 3 * 60 { return false }
        if plan.isDone(at: now) { return true }
        // Just in, or pulling in. Unless they missed it and take the next one to the same place.
        guard let arrival = plan.trainArrival, arrival <= now.addingTimeInterval(3 * 60) else { return false }
        let boarding = status.waitingStop(plan.boardingStopID, at: now)
        return !status.stops[..<index].contains { $0.id == boarding?.id }
    }

    /// The plan's destination among the stops of `status`, when it's the planned train and stops there.
    private static func destination(of plan: JourneyPlan, in status: TrainStatus) -> Stop? {
        guard let name = status.trainName, TrainName.same(plan.trainName, name),
              let destination = status.stops.first(where: { $0.id == plan.destinationStopID }), !destination.cancelled
        else { return nil }
        return destination
    }

    /// After the followed train's trip ended, its part of the journey is over too. Not when it didn't get the user to
    /// the change, as `last` seen.
    public static func isDueAfterTripEnded(plan: JourneyPlan?, trainName: String?, last: TrainStatus?, now: Date) -> Bool {
        guard let plan, isCurrent(plan.connection, now: now), let trainName, TrainName.same(plan.trainName, trainName) else { return false }
        return last?.stops.first { $0.id == plan.destinationStopID }?.cancelled != true
    }

    /// A plan saved on an earlier day can come back when the same train number runs again;
    /// its connection left long ago and isn't worth following. One whose ride isn't over yet still is, e.g. when the
    /// laptop was closed on the first train and opened on the connection more than an hour after it left.
    private static func isCurrent(_ connection: Connection?, now: Date) -> Bool {
        guard let connection else { return false }
        if let end = connection.finalArrival, end > now { return true }
        guard let departure = connection.departure else { return true }
        return departure > now.addingTimeInterval(-60 * 60)
    }

    /// The train of the plan's route that `trainName` is: the user changed trains without Zugbar seeing the
    /// one before arrive, e.g. the laptop was closed and woken on the connection, whose portal answered first, or
    /// stayed closed across a whole train of the journey.
    /// Up to six hours after its departure, as a laptop can stay closed a while.
    public static func boardedConnection(plan: JourneyPlan?, trainName: String?, now: Date) -> Connection? {
        guard let plan, let trainName, !TrainName.same(plan.trainName, trainName),
              let connection = plan.route.first(where: { TrainName.same($0.name, trainName) }), !connection.cancelled
        else { return nil }
        if let departure = connection.departure, departure < now.addingTimeInterval(-6 * 60 * 60) { return nil }
        return connection
    }

    public static func target(for connection: Connection) -> Target {
        if connection.portalStationID != nil || connection.tripID.hasPrefix("iceportal:") {
            return .name(connection.name)
        }
        let label = [connection.name, connection.headsign.map { "→ \($0)" }].compactMap { $0 }.joined(separator: " ")
        return .trip(id: connection.tripID, label: label)
    }

    /// Until when an on-board train is followed online after its portal went away mid-trip:
    /// a quarter of an hour after it's due at its last stop, like a trip followed online, or at the plan's
    /// destination if that comes first, as the user gets off there.
    public static func fallbackDeadline(for status: TrainStatus, plan: JourneyPlan? = nil, now: Date) -> Date {
        var end = status.stops.last?.arrival
        if let plan, let destination = destination(of: plan, in: status), let arrival = destination.arrival ?? destination.departure {
            end = min(arrival, end ?? arrival)
        }
        return end.map { $0.addingTimeInterval(15 * 60) } ?? now.addingTimeInterval(60 * 60)
    }

    /// `deadline` of an on-board train, moved on by how it was just seen online: late, it's followed for longer. Never
    /// sooner, as online its delay may be unknown.
    public static func fallbackDeadline(_ deadline: Date, seenOnline status: TrainStatus, plan: JourneyPlan?, now: Date) -> Date {
        guard status.stops.last?.arrival != nil else { return deadline }
        return max(deadline, fallbackDeadline(for: status, plan: plan, now: now))
    }

    /// Whether a train followed until `deadline` is still looked up. Where the user changes from it also later, e.g. after
    /// the lid was closed: it's in and the connection is next, or it's late.
    public static func isLookedUp(_ trainName: String, until deadline: Date, plan: JourneyPlan?, last: TrainStatus?, now: Date) -> Bool {
        now < deadline || isDueAfterTripEnded(plan: plan, trainName: trainName, last: last, now: now)
    }

    /// Whether to go on to the connection though nothing is known of the train any more: by `last`, how it was last seen,
    /// it got to the change a quarter of an hour ago.
    public static func isOverdue(plan: JourneyPlan?, last: TrainStatus?, now: Date) -> Bool {
        guard let last, isDue(plan: plan, status: last, now: now) else { return false }
        return fallbackDeadline(for: last, plan: plan, now: now) <= now
    }

    /// Updates in a row that may fail for lack of network before the shown train is given up: about ten minutes at 30 s.
    public static let outageLimit = 20

    /// Whether the shown train stays up after `outages` updates in a row failed for lack of network. A train followed
    /// online also stays through a longer dead zone, e.g. on a rural line, as long as its trip runs by the timetable:
    /// its stops and times are still there, and router GPS still moves it. Until its fallback deadline, with `plan`
    /// when only followed to the destination.
    public static func staysUp(_ status: TrainStatus?, outages: Int, plan: JourneyPlan? = nil, now: Date) -> Bool {
        guard outages > 0 else { return false }
        if outages < outageLimit { return true }
        guard let status, status.isOnline, status.stops.last?.arrival != nil else { return false }
        return now < fallbackDeadline(for: status, plan: plan, now: now)
    }

    /// Finds a connection listed by the ICE portal on a Transitous departure board, so it can be followed by
    /// trip; Transitous's name search only knows long-distance trains. Matches the departure time, then the
    /// name or line ("RE 6" and "RE6 (89736)"), or else the category and where the train is headed.
    public static func departure(for connection: Connection, in departures: [TransitousClient.Departure]) -> TransitousClient.Departure? {
        guard let wanted = connection.scheduledDeparture ?? connection.expectedDeparture else { return nil }
        let atTime = departures.filter { departure in
            guard let time = departure.scheduled ?? departure.expected else { return false }
            return abs(time.timeIntervalSince(wanted)) <= 90
        }
        // Known by its number alone, "4711": the train with that number, "RE80 (4711)" or "RE 4711", or else the
        // only train leaving at that very minute, from the same track where both name one: the train the other
        // way often leaves the same minute.
        if !connection.name.isEmpty, connection.name.allSatisfy(\.isNumber) {
            if let numbered = atTime.first(where: { TrainStatus(provider: "", trainName: $0.displayName).trainNumber?.number == connection.name }) {
                return numbered
            }
            let sameMinute = atTime.filter { ($0.scheduled ?? $0.expected).map { abs($0.timeIntervalSince(wanted)) < 60 } == true }
            let digits = { (track: String?) in track.map { $0.filter(\.isNumber) } }
            guard sameMinute.count == 1, let only = sameMinute.first,
                  connection.track == nil || only.track == nil || digits(connection.track) == digits(only.track)
            else { return nil }
            return only
        }
        let line = Transitous.normalize(TransitousClient.lineName(from: connection.name))
        if let named = atTime.first(where: {
            TrainName.same($0.displayName, connection.name) || Transitous.normalize($0.line) == line
        }) {
            return named
        }
        let category = Transitous.normalize(connection.name).prefix { $0.isLetter }
        guard !category.isEmpty, let headsign = connection.finalStop ?? connection.headsign else { return nil }
        return atTime.first { departure in
            Transitous.normalize(departure.displayName).prefix { $0.isLetter } == category
                && departure.headsign.map { StationName.same($0, headsign) } == true
        }
    }

    /// Whether the connection leaves before the followed train gets there, so it can't be caught.
    public static func isMissed(_ connection: Connection, arrival: Date?) -> Bool {
        guard !connection.cancelled, let arrival, let departure = connection.departure else { return false }
        return departure < arrival
    }

    /// Whether to take the next train to the same place instead of the connection: it's cancelled, or it leaves
    /// before the followed train gets there.
    public static func needsReplacement(_ connection: Connection, arrival: Date?) -> Bool {
        connection.cancelled || isMissed(connection, arrival: arrival)
    }

    /// Whether the followed train is the one to replace by a later one, rather than the connection: there's none, or
    /// before getting on the train is cancelled, as a whole or where the user gets on or off.
    public static func replacesFollowed(plan: JourneyPlan, status: TrainStatus?, now: Date) -> Bool {
        guard plan.connection != nil else { return true }
        guard let status, let boarding = status.stops.first(where: { $0.id == plan.boardingStopID }) else { return false }
        if status.isCancelled { return true }
        guard status.waitingStop(plan.boardingStopID, at: now) != nil else { return false }
        return boarding.cancelled || status.stops.first { $0.id == plan.destinationStopID }?.cancelled == true
    }

    /// From when on a train later than `connection` is looked for: long after it was cancelled, one still to come.
    public static func laterThan(_ connection: Connection, now: Date) -> Date {
        max((connection.departure ?? now).addingTimeInterval(60), now)
    }

    /// The way to take instead of a missed train: of the routes leaving from `earliest` on, the one that gets
    /// there first, and of those the one with the fewest changes. An RE leaving a few minutes after an S-Bahn
    /// often overtakes it.
    public static func replacement(for connection: Connection, in routes: [[Connection]], after earliest: Date) -> [Connection]? {
        routes
            .filter { route in
                guard let first = route.first else { return false }
                return !route.contains(where: \.cancelled) && first.tripID != connection.tripID
                    && (first.departure ?? .distantPast) >= earliest
            }
            .min { a, b in
                let (arrivalA, arrivalB) = (a.last?.finalArrival ?? .distantFuture, b.last?.finalArrival ?? .distantFuture)
                if arrivalA != arrivalB { return arrivalA < arrivalB }
                if a.count != b.count { return a.count < b.count }
                return (a[0].departure ?? .distantFuture) < (b[0].departure ?? .distantFuture)
            }
    }

    /// The plan for the connecting train: boarding where the user changes, getting off at the connection's
    /// final stop. Stops are matched by name once the train's own stop list is known.
    /// `previous` is the plan it follows from: the journey's planned arrival and the user having been on board
    /// carry over, and the trains its route has after `connection` are the ones to change to next.
    public static func plan(after connection: Connection, from previous: JourneyPlan? = nil, now: Date = Date()) -> JourneyPlan {
        var plan = JourneyPlan(trainName: connection.name)
        plan.updated = now
        plan.pendingBoarding = connection.station
        plan.pendingDestination = connection.finalStop
        plan.seat = connection.seat
        if let route = previous?.route, let index = route.firstIndex(where: { $0.tripID == connection.tripID }) {
            plan.route = Array(route[(index + 1)...])
        }
        plan.plannedArrival = previous?.plannedArrival ?? plan.route.last?.scheduledFinalArrival ?? connection.scheduledFinalArrival
        plan.trainArrival = connection.finalArrival
        plan.scheduledTrainArrival = connection.scheduledFinalArrival
        plan.arrivalStation = connection.finalStop
        plan.boarded = previous?.boarded
        return plan
    }
}

extension JourneyPlan {
    /// Turns pending stop names into stop IDs of `status` and takes over its spelling of the train name.
    /// The destination must come after the boarding stop; names that don't match stay pending.
    public func resolved(in status: TrainStatus) -> JourneyPlan {
        var plan = self
        if let name = status.trainName { plan.trainName = name }
        // Saved while online stops were named by platform, "3-…:6115:1:3", now by station, "3-…:6115".
        func migrated(_ id: String?) -> String? {
            guard let id, !status.stops.contains(where: { $0.id == id }) else { return id }
            return status.stops.first { id.hasPrefix($0.id + ":") }?.id ?? id
        }
        // One it leaves out is still where the user wants to get on or off, unless it calls at another of that name.
        func named(_ name: String, in stops: ArraySlice<Stop>) -> Stop? {
            let named: [Stop] = stops.filter { StationName.same($0.name, name) }
            return named.first { !$0.cancelled } ?? named.first
        }
        // Known by another ID there, e.g. in the train's portal after it was followed online.
        func known(_ id: String?, as name: String?, after start: Int = 0) -> String? {
            guard let id = migrated(id), let name, !status.stops.contains(where: { $0.id == id }) else { return migrated(id) }
            return named(name, in: status.stops[start...])?.id ?? id
        }
        plan.boardingStopID = known(plan.boardingStopID, as: boardingStation)
        let boarding = status.stops.firstIndex { $0.id == plan.boardingStopID }.map { $0 + 1 } ?? 0
        plan.destinationStopID = known(plan.destinationStopID, as: arrivalStation, after: boarding)
        if let pending = pendingBoarding, plan.boardingStopID == nil,
           let stop = named(pending, in: status.stops[...]) {
            plan.boardingStopID = stop.id
            plan.pendingBoarding = nil
        }
        if let pending = pendingDestination, plan.destinationStopID == nil {
            let start = status.stops.firstIndex { $0.id == plan.boardingStopID }.map { $0 + 1 } ?? 0
            if let stop = named(pending, in: status.stops[start...]) {
                plan.destinationStopID = stop.id
                plan.pendingDestination = nil
            }
        }
        return plan
    }
}

extension JourneyPlan {
    /// Moves the stop IDs over to `new` when the same train comes from another source, e.g. online after
    /// its portal went away; portals and Transitous name the stops alike but give them different IDs.
    public func remapped(from old: TrainStatus, to new: TrainStatus) -> JourneyPlan {
        guard let oldName = old.trainName, let newName = new.trainName, TrainName.same(oldName, newName) else { return self }
        func counterpart(_ id: String?, after start: Int = 0) -> String? {
            guard let id, !new.stops.contains(where: { $0.id == id }),
                  let stop = old.stops.first(where: { $0.id == id }), start < new.stops.count
            else { return id }
            return new.stops[start...].first { StationName.same($0.name, stop.name) }?.id ?? id
        }
        var plan = self
        plan.boardingStopID = counterpart(boardingStopID)
        let start = new.stops.firstIndex { $0.id == plan.boardingStopID }.map { $0 + 1 } ?? 0
        plan.destinationStopID = counterpart(destinationStopID, after: start)
        return plan
    }
}

public enum TrainName {
    /// Whether two names mean the same train, e.g. "ICE 1356" and "ICE1356", "RE80 (4711)" and "RE 4711",
    /// a followed trip's label "RE 1 → Nürnberg Hbf" and "RE 1", or "RE80 (4711)" and its line alone, "RE 80":
    /// one feed adds the train's number to the line, another doesn't.
    public static func same(_ a: String, _ b: String) -> Bool {
        let (a, b) = (withoutHeadsign(a), withoutHeadsign(b))
        if Transitous.normalize(a) == Transitous.normalize(b) { return true }
        if isLine(a, of: b) || isLine(b, of: a) { return true }
        guard let x = number(a), let y = number(b), x.number == y.number else { return false }
        // Long-distance numbers are unique; short ones are line numbers and need the same category too.
        return x.number.count >= 3 || x.category == y.category
    }

    /// "RE 80" for "RE80 (4711)".
    private static func isLine(_ line: String, of name: String) -> Bool {
        name.contains("(") && !line.contains("(")
            && Transitous.normalize(TransitousClient.lineName(from: name)) == Transitous.normalize(line)
    }

    private static func withoutHeadsign(_ name: String) -> String {
        name.split(separator: "→", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? name
    }

    private static func number(_ name: String) -> (category: String, number: String)? {
        if let number = TrainStatus(provider: "", trainName: name).trainNumber { return number }
        // "ICE1356" without a space.
        let compact = Transitous.normalize(name)
        let category = compact.prefix { $0.isLetter }
        let digits = compact.dropFirst(category.count)
        guard !category.isEmpty, !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        return (String(category), String(digits))
    }
}
