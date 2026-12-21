import Foundation

/// When the train should really reach a stop, going by where it is, next to what is reported.
public struct ArrivalEstimate: Sendable, Equatable {
    public let stopID: String
    public let arrival: Date
    /// Eight in ten trains arrive between these two, as far as the past ones tell.
    public let earliest: Date
    public let latest: Date
    /// Not even flat out, at the limits all the way, would the train be there before this.
    public let fastest: Date

    public enum Verdict: Sendable, Equatable {
        /// The reported time is within what's likely.
        case fits
        case later
        /// Later, and the reported time can't be made any more.
        case outOfReach
        case earlier
    }

    public init(stopID: String, arrival: Date, earliest: Date, latest: Date, fastest: Date) {
        self.stopID = stopID
        self.arrival = arrival
        self.earliest = earliest
        self.latest = latest
        self.fastest = fastest
    }

    /// What the estimate says about the `reported` arrival. Under two minutes apart nothing: times are whole minutes.
    public func verdict(on reported: Date) -> Verdict {
        let apart = arrival.timeIntervalSince(reported)
        // A minute more, as 03:12 holds until 03:13.
        if apart >= 120, fastest > reported.addingTimeInterval(60) { return .outOfReach }
        if apart >= 120, earliest > reported { return .later }
        if apart <= -120, latest < reported { return .earlier }
        return .fits
    }
}

/// Works out arrivals from the train's GPS, the line's speed limits and what trains usually make up, since reported
/// times often lag behind: a train standing in the open or sent another way is "on time" for a long while.
///
/// The figures come from about 1300 sections of 130 long-distance trains: a late train makes up about a third of the
/// slack the timetable has over the shortest running time, a very late one hardly any.
public actor ArrivalForecast {
    private let bundle: @Sendable () -> TrackBundle?
    /// How far the train got in seconds of the shortest running time, to see whether it's crawling.
    private var marks: [(at: Date, done: Double)] = []
    private var marksFor: String?
    private var standingSince: Date?
    private var line: (route: Route, limits: LineLimits?)?
    private var detour: (stopID: String, route: Route, limits: LineLimits, fastest: RunningTime)?
    private var detourFailed: (stopID: String, at: Date)?

    /// How long a crawling train is looked back on.
    private static let window: TimeInterval = 300
    /// Usual time over the shortest one, for trains with nothing to wait for.
    private static let usual = 1.15
    /// The limits in the data aren't always today's: a few trains beat the shortest time by a little.
    private static let shortest = 0.93

    private struct Chained {
        let arrival: Date, fastest: Date
    }

    private struct Run {
        let expected: Double, fastest: Double
    }

    public init(bundle: @escaping @Sendable () -> TrackBundle? = { TrackBundle.shared }) {
        self.bundle = bundle
    }

    /// Arrivals at the stops ahead, or none when the train can't be placed: without a live position and speed,
    /// a route, or tracks in the bundle.
    public func update(_ status: TrainStatus, heading: Double?, at now: Date) -> [ArrivalEstimate] {
        guard let position = status.position, let speed = status.speed, let route = status.route, let tracks = bundle() else { return [] }
        if line?.route != route { line = (route, LineLimits(along: route, bundle: tracks)) }
        let traction = Traction.of(status.trainName, family: status.family)
        let alongs = status.stopAlongs(on: route)
        let stops = status.stops.indices.filter { !status.stops[$0].cancelled && alongs[$0] != nil }
        guard let next = stops.firstIndex(where: { !status.stops[$0].passed }) else { return [] }

        let place = route.projection(of: position, heading: speed >= 20 ? heading : nil)
        let nextStop = status.stops[stops[next]]
        standingSince = speed < 5 ? standingSince ?? now : nil

        // Standing at a platform, also of a stop its source already calls passed.
        let platform = [next, next - 1].first { index in
            speed < 5 && stops.indices.contains(index)
                && status.stops[stops[index]].coordinate.map { $0.distance(to: position) < 0.5 } == true
        }
        if let platform {
            forget(nil)
            let arrived = min(now.timeIntervalSince(standingSince ?? now), 3600)
            let departure = Self.departure(from: status.stops[stops[platform]], arrival: now.addingTimeInterval(-arrived), now: now)
            let rest = onward(status, stops: stops, alongs: alongs, from: platform, departure: departure, traction: traction)
            return estimates(status, stops: stops, first: platform + 1, chain: rest, now: now)
        }

        let run: Run?
        if place.offset < (place.pieceLength > 2_000 ? 1.5 : 0.5) {
            detour = nil
            guard let end = alongs[stops[next]] else { return [] }
            guard place.along < end else {
                // Just past the stop, before it counts as passed: on from there.
                forget(nil)
                let left = max(now, nextStop.scheduledDeparture ?? now)
                let rest = onward(status, stops: stops, alongs: alongs, from: next, departure: left, traction: traction)
                return estimates(status, stops: stops, first: next + 1, chain: rest, now: now)
            }
            let previous = next > 0 ? stops[next - 1] : nil
            run = ahead(from: previous.map { status.stops[$0] }, at: previous.flatMap { alongs[$0] }, to: nextStop, at: end,
                        along: place.along, speed: speed, traction: traction, now: now)
        } else {
            run = around(from: position, heading: heading, to: nextStop, speed: speed, traction: traction, tracks: tracks, now: now)
        }
        guard let run else { return [] }
        let arrival = now.addingTimeInterval(run.expected)
        // Trains wait for their time or roll in slowly, but a minute early is common.
        let planned = nextStop.scheduledArrival?.addingTimeInterval(-60)
        let first = Chained(arrival: max(planned ?? arrival, arrival), fastest: now.addingTimeInterval(run.fastest))
        let departure = Self.departure(from: nextStop, arrival: first.arrival, now: first.arrival)
        let rest = onward(status, stops: stops, alongs: alongs, from: next, departure: departure, traction: traction, fastestArrival: first.fastest)
        // A diversion runs over busier, slower lines, and nobody says what else is waiting there.
        let doubt = detour == nil ? 0 : 60 + run.expected * 0.17
        return estimates(status, stops: stops, first: next, chain: [first] + rest, doubt: doubt, now: now)
    }

    // MARK: - To the next stop

    /// The rest of the section between two stops, on the line the timetable has.
    private func ahead(
        from previous: Stop?, at start: Double?, to next: Stop, at end: Double, along: Double, speed: Int, traction: Traction, now: Date
    ) -> Run? {
        guard let limits = line?.limits else { return nil }
        let section = limits.section(from: along, to: end)
        guard let left = RunningTime(length: end - along, limits: section, traction: traction, startSpeed: Double(speed)) else { return nil }
        guard let previous, let start, along > start, let departure = previous.scheduledDeparture, let arrival = next.scheduledArrival,
              arrival > departure
        else { return Run(expected: left.total * Self.usual, fastest: left.total * Self.shortest) }
        guard let whole = RunningTime(length: end - start, limits: limits.section(from: start, to: end), traction: traction) else { return nil }
        let planned = max(arrival.timeIntervalSince(departure), Self.reportedRun(from: previous, to: next))
        let done = whole.time(at: along - start)
        let plannedLeft = planned * (1 - done / whole.total)
        let late = now.timeIntervalSince(departure.addingTimeInterval(planned - plannedLeft))
        // Slower than the timetable has it here, it first needs to get up to speed again.
        let steady = RunningTime(length: end - along, limits: section, traction: traction, startSpeed: whole.speed(at: along - start))
        let behind = max(0, left.total - (steady?.total ?? left.total))
        let expected = plannedLeft - Self.madeUp(planned: plannedLeft, possible: min(left.total, plannedLeft), late: late) + behind
        let lost = lost(on: "\(previous.id)→\(next.id)", done: done, left: left.total, now: now)
        return Run(expected: max(expected, left.total) + lost, fastest: left.total * Self.shortest)
    }

    /// Off the timetable's line: the quickest way to the next stop along the tracks.
    private func around(
        from position: Coordinate, heading: Double?, to next: Stop, speed: Int, traction: Traction, tracks: TrackBundle, now: Date
    ) -> Run? {
        guard let target = next.coordinate else { return nil }
        if let known = detour, known.stopID != next.id || known.route.projection(of: position).offset >= 0.15 { detour = nil }
        if detour == nil {
            if let failed = detourFailed, failed.stopID == next.id, now.timeIntervalSince(failed.at) < 60 { return nil }
            guard let found = Detour.find(from: position, heading: heading, to: target, in: tracks),
                  let limits = LineLimits(along: found, bundle: tracks),
                  let fastest = RunningTime(length: found.length, limits: limits.section(from: 0, to: found.length), traction: traction, startSpeed: 100)
            else {
                detourFailed = (next.id, now)
                return nil
            }
            detour = (next.id, found, limits, fastest)
            forget(nil)
        }
        guard let detour else { return nil }
        let (length, along) = (detour.route.length, detour.route.projection(of: position).along)
        guard let left = RunningTime(length: length - along, limits: detour.limits.section(from: along, to: length), traction: traction,
                                     startSpeed: Double(speed))
        else { return nil }
        let lost = lost(on: "detour→\(next.id)", done: detour.fastest.time(at: along), left: left.total, now: now)
        return Run(expected: left.total * Self.usual + lost, fastest: left.total * Self.shortest)
    }

    /// Seconds still to be lost to whatever holds the train up now. Nobody says how long that lasts; going on for
    /// about as long again as so far is the best guess, so a long halt weighs more than a short one.
    private func lost(on section: String, done: Double, left: Double, now: Date) -> Double {
        if marksFor != section { forget(section) }
        marks.append((now, done))
        while marks.count > 2, now.timeIntervalSince(marks[1].at) >= Self.window { marks.removeFirst() }
        let halt = standingSince.map { now.timeIntervalSince($0) } ?? 0
        if halt >= 20 { return min(max(halt * 0.7, 30), 600) }
        let time = now.timeIntervalSince(marks[0].at)
        guard time >= 120 else { return 0 }
        let pace = (done - marks[0].done) / time
        // Trains usually manage 0.8 seconds of the shortest running time a second.
        guard pace <= 0.6 else { return 0 }
        return min(time / 2, left) * (1 - max(pace, 0) * Self.usual)
    }

    private func forget(_ section: String?) {
        marks.removeAll()
        marksFor = section
    }

    // MARK: - From stop to stop

    /// After leaving the stop at `from`, an index into `stops`.
    private func onward(
        _ status: TrainStatus, stops: [Int], alongs: [Double?], from: Int, departure: Date, traction: Traction, fastestArrival: Date? = nil
    ) -> [Chained] {
        var chained: [Chained] = []
        var leaving = departure
        let scheduled = status.stops[stops[from]].scheduledDeparture
        var fastest = fastestArrival.map { max($0.addingTimeInterval(60), scheduled ?? $0) } ?? departure
        // New delays come up on the way as well: over a whole ride, no more than half of one is made up.
        var stays = scheduled.map { max(0, departure.timeIntervalSince($0)) / 2 } ?? 0
        for index in stops.indices.dropFirst(from + 1) {
            let a = status.stops[stops[index - 1]], b = status.stops[stops[index]]
            guard let left = a.scheduledDeparture, let reached = b.scheduledArrival,
                  let start = alongs[stops[index - 1]], let end = alongs[stops[index]]
            else { break }
            let planned = max(reached.timeIntervalSince(left), status.hasLiveData == false ? 0 : Self.reportedRun(from: a, to: b))
            let run = line?.limits.flatMap { RunningTime(length: end - start, limits: $0.section(from: start, to: end), traction: traction) }
            // Slower than the timetable means the limit data is wrong here, e.g. missing on a new line.
            let possible = min(run?.total ?? planned * 0.85, planned * 0.95)
            stays = max(0, stays - Self.waiting(planned: planned, possible: possible))
            let madeUp = Self.madeUp(planned: planned, possible: possible, late: leaving.timeIntervalSince(left))
            let arrival = max(leaving.addingTimeInterval(planned - madeUp), reached.addingTimeInterval(stays))
            fastest = fastest.addingTimeInterval(possible * Self.shortest)
            chained.append(Chained(arrival: arrival, fastest: min(fastest, arrival)))
            leaving = Self.departure(from: b, arrival: arrival, now: arrival)
            if let next = b.scheduledDeparture { stays = min(stays, leaving.timeIntervalSince(next)) }
            fastest = max(fastest.addingTimeInterval(60), b.scheduledDeparture ?? fastest)
        }
        return chained
    }

    private func estimates(_ status: TrainStatus, stops: [Int], first: Int, chain: [Chained], doubt: Double = 0, now: Date) -> [ArrivalEstimate] {
        chain.enumerated().map { index, chained in
            let ahead = chained.arrival.timeIntervalSince(now)
            // One in ten trains arrives earlier than this, one in ten later.
            let early = 60 + ahead * 0.03, late = 60 + ahead * 0.08 + doubt
            return ArrivalEstimate(
                stopID: status.stops[stops[first + index]].id, arrival: chained.arrival,
                earliest: max(chained.arrival.addingTimeInterval(-early), min(chained.fastest, chained.arrival), now),
                latest: chained.arrival.addingTimeInterval(late), fastest: chained.fastest
            )
        }
    }

    /// Seconds a train `late` by so much makes up of `planned` ones when `possible` would do: less the later it is,
    /// as it lost its slot. Slack beyond the usual is waiting time, on night trains above all, and most of it goes.
    static func madeUp(planned: Double, possible: Double, late: Double) -> Double {
        guard late >= 60 else { return 0 }
        let share = min(max(0.3 * (2400 - late) / 1500, 0), 0.3)
        let waiting = waiting(planned: planned, possible: possible)
        return min(share * (max(0, planned - possible) - waiting) + waiting, late)
    }

    /// Seconds of a section the train would only spend waiting for its time.
    private static func waiting(planned: Double, possible: Double) -> Double { 0.8 * max(0, planned * 0.65 - possible) }

    /// Longer than planned where the source knows of works or a slow order; 0 when it has nothing.
    private static func reportedRun(from: Stop, to: Stop) -> Double {
        guard let departure = from.expectedDeparture, let arrival = to.expectedArrival else { return 0 }
        return arrival.timeIntervalSince(departure)
    }

    /// Not before its time, and after a stop that's cut short when late: up to three minutes hardly, longer by half.
    private static func departure(from stop: Stop, arrival: Date, now: Date) -> Date {
        guard let scheduled = stop.scheduledDeparture else { return max(arrival.addingTimeInterval(120), now) }
        let planned = stop.scheduledArrival.map { scheduled.timeIntervalSince($0) } ?? 120
        let dwell = planned <= 180 ? max(planned, 90) : 180 + (planned - 180) / 2
        return max(scheduled, arrival.addingTimeInterval(dwell), now.addingTimeInterval(15))
    }
}
