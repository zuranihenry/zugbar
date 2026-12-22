import Foundation

/// Tells whether the portal that answers is of the train the user is on or waits for. All ICEs share a Wi-Fi name, so
/// the Mac also joins the one across the platform. What was followed until then is put aside, and comes back unless
/// the user rides the other train.
public struct OtherTrainWatch: Sendable {
    public enum Step: Equatable, Sendable {
        /// The portal's train is the one to follow from now on; what was followed before is done with.
        case leads
        /// It's another train than the one followed, whose target and plan are put aside.
        case putAside
        /// The followed train's portal after all: what was put aside comes back, and the portal leads.
        case takeBack
        case unchanged
    }

    private var isAside = false
    /// Back to what was put aside, and nothing new heard of it yet.
    private var isBack = false
    private var other: OtherTrain?

    public init() {}

    /// `follows`: the user follows a train, or has a plan for the one they're on. `isMeant`: that's the portal's train,
    /// see `Handover.isMeant`. `isPlanned`: they made a plan for the portal's train since it was put aside. `gotOff`: they
    /// left the one followed where the portal's train is, see `Handover.gotOff`.
    public mutating func met(_ portal: TrainStatus, follows: Bool, isMeant: Bool, isPlanned: Bool, gotOff: Bool = false, at now: Date) -> Step {
        guard let name = portal.trainName else { return .unchanged }
        if isMeant {
            other = nil
            defer { isAside = false }
            return isAside ? .takeBack : .leads
        }
        if gotOff || !isAside && !follows {
            other = nil
            isAside = false
            return .leads
        }
        // Met again after its Wi-Fi dropped, the same train goes on counting.
        if other?.isStill(name, at: now) != true { other = OtherTrain(portal, name: name, at: now) }
        if other?.isRidden(portal, at: now) == true || isAside && isPlanned {
            other = nil
            isAside = false
            return .leads
        }
        defer { isAside = true }
        return isAside ? .unchanged : .putAside
    }

    /// Nothing is put aside any more: the user planned on the other train, and its portal is gone.
    public mutating func nothingAside() { isAside = false }

    /// What was put aside is followed again.
    public mutating func tookBack() {
        isAside = false
        isBack = true
    }

    /// The train followed was updated, so its times are known again.
    public mutating func updated() { isBack = false }

    /// Whether to go on to the connection by `last`, how the train was seen before the other one's portal answered.
    /// Only asked where there's no news of it to be had: it may be held, with the user still on it.
    public func isChangeDue(plan: JourneyPlan?, last: TrainStatus?, now: Date) -> Bool {
        isBack && Handover.isDue(plan: plan, status: last, now: now)
    }
}

/// A train whose portal answers though the user is on, or waits for, another one. It counts as ridden by the measure
/// trips are logged by.
struct OtherTrain: Sendable {
    let name: String
    private let since: Date
    private var seen: Date
    private var from: Coordinate?
    private let next: Stop?

    init(_ first: TrainStatus, name: String, at now: Date) {
        self.name = name
        since = now
        seen = now
        from = first.position
        next = first.stops.first { !$0.passed }
    }

    func isStill(_ name: String, at now: Date) -> Bool {
        TrainName.same(self.name, name) && now >= seen && now.timeIntervalSince(seen) < 10 * 60
    }

    mutating func isRidden(_ status: TrainStatus, at now: Date) -> Bool {
        seen = now
        if from == nil { from = status.position }
        guard now.timeIntervalSince(since) >= TripRecorder.minimumDuration else { return false }
        if let from, let position = status.position { return from.distance(to: position) >= TripRecorder.minimumDistance }
        // Without a place: it goes, or left the stop it stood at.
        if (status.speed ?? 0) >= 20 { return true }
        return next.map { next in status.stops.contains { $0.id == next.id && $0.passed } } ?? false
    }
}

extension Handover {
    /// Whether `trainName` is the train the user follows, `target` or the plan's, or one they change to.
    public static func isMeant(_ trainName: String, target: String?, plan: JourneyPlan?, now: Date) -> Bool {
        if let target, TrainName.same(target, trainName) { return true }
        guard let plan else { return false }
        return TrainName.same(plan.trainName, trainName) || boardedConnection(plan: plan, trainName: trainName, now: now) != nil
    }

    /// Whether the user has a plan for the train they're on: one of `trains`, last on board or shown until now, or they
    /// were seen on it within half an hour, e.g. before the app was started again. Not once that ride is done.
    public static func isOnPlanned(_ plan: JourneyPlan?, trains: [String?], now: Date) -> Bool {
        guard let plan, !plan.isDone(at: now) else { return false }
        if trains.contains(where: { $0.map { TrainName.same($0, plan.trainName) } == true }) { return true }
        return plan.boarded.map { now.timeIntervalSince($0) < 30 * 60 } == true
    }

    /// Whether the user, with nothing to change to, got off the plan's train by now where the portal's train is, or was
    /// before it took them on. One that still has to get there, or came from there, stands next to the own train: that may
    /// be held, and later than was known. `target`: the train they chose to follow. `chosen`: what they said about the
    /// plan's train.
    public static func gotOff(at portal: TrainStatus, target: String?, plan: JourneyPlan?, chosen: Situation?, now: Date) -> Bool {
        guard let plan, plan.connection == nil, plan.isRidden(at: now, chosen: chosen),
              target.map({ TrainName.same($0, plan.trainName) }) ?? true,
              let station = plan.arrivalStation, let arrival = plan.trainArrival, arrival.addingTimeInterval(onlineGrace) <= now,
              let stop = portal.stops.first(where: { !$0.cancelled && StationName.same($0.name, station) })
        else { return false }
        if let there = stop.arrival, there > now { return false }
        let isGone = stop.passed && stop.departure.map { $0 <= now } ?? true
        return !isGone || (portal.speed ?? 0) >= 20 && stop.departure.map { $0 >= arrival } ?? true
    }

    /// Whether the portal is of a train standing at the platform where the user waits for `shown`, another one. Without
    /// a speed, it's one that still calls there.
    public static func isStandingBy(_ portal: TrainStatus, shown: TrainStatus?, target: String?, plan: JourneyPlan?, now: Date) -> Bool {
        guard let name = portal.trainName, let waiting = shown?.waitingStop(plan?.boardingStopID, at: now) else { return false }
        if let speed = portal.speed {
            if speed >= 20 { return false }
        } else if !portal.stops.isEmpty, !portal.stops.contains(where: { !$0.passed && StationName.same($0.name, waiting.name) }) {
            return false
        }
        return !isMeant(name, target: target, plan: plan, now: now)
    }
}
