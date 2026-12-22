import Foundation
import Observation
import ZugbarCore

/// Where the user gets on and off and the connection after that, with the notifications about them.
/// Changing to the connection itself is up to `TrainMonitor`, which decides what is followed.
@MainActor
@Observable
final class Journey {
    var plan: JourneyPlan? = Journey.savedPlan() {
        didSet { if savesPlan { savePlan() } }
    }
    var notificationSettings = Journey.load(NotificationSettings.self, key: "notificationSettings") ?? NotificationSettings() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(notificationSettings), forKey: "notificationSettings") }
    }
    let connections: ConnectionSearch
    let coaches = CoachSectors()
    let seatEditor = SeatEditor()

    /// The status notifications compare the next one with.
    @ObservationIgnored var lastSnapshot: (status: TrainStatus, connection: Connection?)? {
        didSet {
            // Another train or plan: start over with what was notified.
            if lastSnapshot == nil {
                notifiedDelays = [:]
                reminders = JourneyReminders()
            }
        }
    }
    /// The delay last notified per stop and connection; see JourneyWatcher.
    @ObservationIgnored private var notifiedDelays: [String: Int] = [:]
    @ObservationIgnored private var reminders = JourneyReminders()
    /// The plan for the train the user is on, or waits for, with what was notified about it, while the portal of another
    /// one answers: maybe only the one across the platform. What's saved stays as it is.
    @ObservationIgnored private var aside: (
        plan: JourneyPlan?, snapshot: (status: TrainStatus, connection: Connection?)?, delays: [String: Int], reminders: JourneyReminders
    )?
    @ObservationIgnored private var savesPlan = true
    @ObservationIgnored private var connectionRefreshed: Date?
    /// When a shared connection's trips are looked for next.
    @ObservationIgnored private var sharedRetry: Date?
    @ObservationIgnored private var resolvingShared = false
    private let client: TransitousClient
    private let status: () -> TrainStatus?
    private let now: () -> Date
    /// Called when a plan is set, to ask for notification permission.
    private let planSet: () -> Void
    /// Not for the demo train, which DB doesn't know.
    private let loadsCoaches: () -> Bool
    /// Whether the coaches are shown at all, also without a seat entered.
    private let wantsCoaches: () -> Bool

    /// `snapshot`: a plan for rendering screenshots, instead of the saved one.
    init(
        snapshot: JourneyPlan?? = nil, client: TransitousClient, status: @escaping () -> TrainStatus?, now: @escaping () -> Date,
        planSet: @escaping () -> Void, loadsCoaches: @escaping () -> Bool, wantsCoaches: @escaping () -> Bool = { false }
    ) {
        // Before everything else is set, so it doesn't count as a change to save.
        if let snapshot { plan = snapshot }
        self.client = client
        self.status = status
        self.now = now
        self.planSet = planSet
        self.loadsCoaches = loadsCoaches
        self.wantsCoaches = wantsCoaches
        var destination: () -> Stop? = { nil }
        connections = ConnectionSearch(client: client) { .init(destination: destination(), now: now()) }
        destination = { [unowned self] in self.destination }
    }

    var destination: Stop? { status()?.stops.first { $0.id == plan?.destinationStopID } }
    var boarding: Stop? { status()?.stops.first { $0.id == plan?.boardingStopID } }

    func toggleDestination(_ stop: Stop) {
        update { plan in
            plan.pendingDestination = nil
            if plan.destinationStopID == stop.id {
                plan.destinationStopID = nil
                plan.connection = nil
            } else {
                plan.destinationStopID = stop.id
                if plan.connection?.station != stop.name { plan.connection = nil }
            }
            plan.plannedArrival = plan.timetabledArrival(in: status())
        }
        connections.isAdding = false
    }

    func toggleBoarding(_ stop: Stop) {
        update { plan in
            plan.pendingBoarding = nil
            plan.boardingStopID = plan.boardingStopID == stop.id ? nil : stop.id
        }
    }

    /// The trains to take from the destination on, in order: one, or several with changes between them.
    func chooseRoute(_ route: [Connection]) {
        update { plan in
            plan.route = route
            plan.plannedArrival = plan.timetabledArrival(in: status())
        }
        connections.isAdding = false
    }

    /// Takes a plan made elsewhere for the train shown, e.g. from a shared connection.
    func adopt(_ plan: JourneyPlan) {
        self.plan = plan
        sharedRetry = nil
        planSet()
        lastSnapshot = status().map { ($0, plan.connection) }
        reminders.planned()
        refreshCoaches()
    }

    /// Takes what the calendar suggested: the stop from the train's own list, then the rest of the booked journey,
    /// its trains by name. Their trips are found on the departure boards afterwards, like a shared connection's.
    func take(_ suggestion: CalendarJourney.Suggestion) {
        guard let stop = status()?.stops.first(where: { $0.id == suggestion.stopID }) else { return }
        if plan?.destinationStopID != stop.id { toggleDestination(stop) }
        defer { takeSeats(suggestion.seats) }
        guard !suggestion.rest.isEmpty, plan?.connection == nil else { return }
        chooseRoute(suggestion.route)
        sharedRetry = nil
        resolveSharedIfNeeded()
    }

    /// Puts reserved seats on the trains they're for: the one shown and those after it. The first one, if any was.
    @discardableResult
    func takeSeats(_ seats: [SeatReservation]) -> Seat? {
        guard !seats.isEmpty, let train = status()?.trainName else { return nil }
        var updated = plan ?? JourneyPlan(trainName: train)
        guard updated.take(seats) > 0 else { return nil }
        updated.updated = now()
        plan = updated
        refreshCoaches()
        return updated.seat ?? updated.route.lazy.compactMap(\.seat).first
    }

    func removeConnection() {
        update { plan in
            plan.connection = nil
            plan.plannedArrival = plan.timetabledArrival(in: status())
        }
    }

    /// The user's coach on the followed train, or with `connection` on the train they change to.
    func setSeat(_ seat: Seat?, connection: Bool = false) {
        update { plan in
            if connection { plan.connection?.seat = seat } else { plan.seat = seat }
        }
        refreshCoaches()
    }

    /// Where the user's coach stops: at the boarding stop and destination, and where the connection leaves.
    func refreshCoaches() {
        guard loadsCoaches(), let status = status(), let train = status.trainName else { return }
        let now = now(), wanted = wantsCoaches()
        if plan?.seat != nil || wanted, let boarding, !boarding.passed, !boarding.cancelled {
            coaches.load(train: train, at: boarding, departure: boarding.scheduledDeparture, track: boarding.track, now: now)
        }
        if plan?.seat != nil, let destination, !destination.cancelled {
            coaches.load(train: train, at: destination, departure: destination.scheduledDeparture, track: destination.track, now: now)
        }
        // On the way any stop will do: the coaches stay the same, only the sectors change.
        if wanted, coaches.latest(for: train) == nil, CoachSequence.numbersCoaches(train),
           let stop = status.stops.first(where: { !$0.passed && !$0.cancelled && $0.scheduledDeparture != nil }) {
            coaches.load(train: train, at: stop, departure: stop.scheduledDeparture, track: stop.track, now: now)
        }
        // The connection leaves from the station the followed train gets to, but from its own track.
        if let connection = plan?.connection, connection.seat != nil || wanted && CoachSequence.numbersCoaches(connection.name), let destination {
            coaches.load(train: connection.name, at: destination, departure: connection.scheduledDeparture,
                         track: connection.track, now: now)
        }
    }

    /// The followed train's coach sequence at `stop`, or the connection's where it leaves.
    func coachSequence(at stop: Stop, connection: Connection? = nil) -> CoachSequence? {
        if let connection {
            return coaches.sequence(train: connection.name, at: stop, departure: connection.scheduledDeparture, track: connection.track)
        }
        guard let train = status()?.trainName else { return nil }
        return coaches.sequence(train: train, at: stop, departure: stop.scheduledDeparture, track: stop.track)
    }

    func clear() { plan = nil }

    private static func savedPlan() -> JourneyPlan? {
        guard let plan = load(JourneyPlan.self, key: "journeyPlan"), !plan.isOver(at: Date()) else { return nil }
        return plan
    }

    private func savePlan() { UserDefaults.standard.set(try? JSONEncoder().encode(plan), forKey: "journeyPlan") }

    var planAside: JourneyPlan? { aside?.plan }

    func putAside() {
        aside = (plan, lastSnapshot, notifiedDelays, reminders)
        savesPlan = false
        plan = nil
        savesPlan = true
        lastSnapshot = nil
    }

    /// Back to the plan put aside, unless there's a new one.
    func takeBack() {
        guard let aside else { return }
        self.aside = nil
        guard plan == nil else { return }
        plan = aside.plan
        lastSnapshot = aside.snapshot
        notifiedDelays = aside.delays
        reminders = aside.reminders
    }

    /// The user is on the other train.
    func forgetAside() {
        guard aside != nil else { return }
        aside = nil
        savePlan()
    }

    /// Changes the plan for the train shown; an empty plan is dropped.
    func update(_ change: (inout JourneyPlan) -> Void) {
        let status = status()
        guard let trainName = status?.trainName else { return }
        var updated = plan ?? JourneyPlan(trainName: trainName)
        change(&updated)
        updated.updated = now()
        if let status { updated.noteArrival(in: status) }
        let isEmpty = updated.boardingStopID == nil && updated.destinationStopID == nil && updated.connection == nil
            && updated.pendingBoarding == nil && updated.pendingDestination == nil && updated.seat == nil
        plan = isEmpty ? nil : updated
        if !isEmpty { planSet() }
        lastSnapshot = status.map { ($0, plan?.connection) }
        reminders.planned()
    }

    /// Keeps the plan in step with a new status of the followed train: dropped for another train, stops matched
    /// by name or moved between portal and online stop IDs for the same one.
    /// `onBoard`: the status comes from the train the user is on.
    func follow(_ newStatus: TrainStatus, previous: TrainStatus?, onBoard: Bool) {
        // A portal briefly reporting no train name shouldn't throw away the plan, nor should
        // another spelling of the same train ("ICE1356", "ICE 1356").
        guard let plan, let name = newStatus.trainName else { return }
        if !TrainName.same(plan.trainName, name) || plan.isOver(at: now()) {
            self.plan = nil
            lastSnapshot = nil
        } else {
            var updated = plan.resolved(in: newStatus)
            // Shown until now may have been another train, e.g. the one across the platform.
            let shown = previous.flatMap { $0.trainName.map { TrainName.same($0, name) } == true ? $0 : nil }
            if let old = shown ?? lastSnapshot?.status { updated = updated.remapped(from: old, to: newStatus) }
            updated.noteArrival(in: newStatus)
            if onBoard { updated.noteOnBoard(at: now()) }
            if updated != plan { self.plan = updated }
        }
    }

    func notifyChanges(to newStatus: TrainStatus, strings: Strings) {
        defer { lastSnapshot = (newStatus, plan?.connection) }
        guard var plan else { return }
        var events: [JourneyEvent]
        if let last = lastSnapshot {
            guard last.status.trainName == newStatus.trainName else { return }
            events = JourneyWatcher.events(
                old: last.status, oldConnection: last.connection, new: newStatus, newConnection: plan.connection, plan: plan,
                settings: notificationSettings, delays: &notifiedDelays
            )
        } else {
            events = JourneyWatcher.events(first: newStatus, plan: plan)
        }
        events = plan.withoutRepeatedWarnings(events)
        if plan != self.plan { self.plan = plan }
        post(events, of: newStatus, plan: plan, strings: strings)
    }

    /// Reminds of getting on and off once it's time, also while the train sends nothing.
    func remind(strings: Strings) {
        guard let plan, let status = lastSnapshot?.status else { return }
        post(reminders.due(status, plan: plan, settings: notificationSettings, at: now()), of: status, plan: plan, strings: strings)
    }

    private func post(_ events: [JourneyEvent], of status: TrainStatus, plan: JourneyPlan, strings: Strings) {
        let destination = status.stops.first { $0.id == plan.destinationStopID }
        for event in events {
            var (title, body) = strings.notification(event)
            if let connection = plan.connection, let destination {
                switch event {
                // The arrival reminder is the moment to think about the connection, so mention it.
                case .arrivingSoon:
                    body = [body, strings.connectionSummary(connection, arrival: destination.arrival)].compactMap { $0 }.joined(separator: " · ")
                // What the change looks like now, without opening the menu bar.
                case .transferChanged(_, let transfer) where transfer != .cancelled:
                    body = [body, strings.transferDetails(connection, arrival: destination.arrival)]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                default: break
                }
            }
            Notifier.post(title: title, body: body, id: event.replaceableID)
        }
    }

    /// Once the train is at the journey's last stop an hour or more late: part of the fare may be due back.
    /// Said once per journey, also across a restart or a wake. `seen` is when `status` was fetched.
    func notifyLateArrival(of status: TrainStatus, seen: Date, strings: Strings) {
        guard notificationSettings.passengerRights,
              let late = PassengerRights.arrival(plan: plan, status: status, seen: seen, now: now()),
              UserDefaults.standard.string(forKey: "passengerRightsHinted") != late.key
        else { return }
        UserDefaults.standard.set(late.key, forKey: "passengerRightsHinted")
        Notifier.post(title: strings.arrivedLate(late.delayMinutes, at: late.stop, observed: late.observed), body: strings.refundPossible(late.refund.rawValue),
                      url: strings.passengerRightsURL, action: strings.passengerRights)
    }

    /// Connections come from Transitous, so check them every few minutes, and about once a minute close to the change.
    func refreshConnectionIfNeeded() {
        let now = now()
        let interval = Connection.refreshInterval(arrival: destination?.arrival, now: now)
        // Transitous trips only: not the demo connection or one an older version took from the ICE portal.
        guard let connection = plan?.connection, connection.portalStationID == nil,
              connectionRefreshed.map({ now.timeIntervalSince($0) > interval }) ?? true
        else { return }
        connectionRefreshed = now
        Task {
            guard var updated = try? await client.refresh(connection), plan?.connection?.tripID == updated.tripID else { return }
            // The coach may have been entered while this was loading.
            updated.seat = plan?.connection?.seat
            plan?.connection = updated
        }
    }

    /// A shared connection names its trains; their trips, with live times, are found on the departure boards of
    /// where they leave. Tried again after two minutes without network, and now and then for a train no board has.
    func resolveSharedIfNeeded() {
        let now = now()
        guard !resolvingShared, let shared = plan?.route.filter(\.isShared), !shared.isEmpty,
              sharedRetry.map({ now >= $0 }) ?? true
        else { return }
        resolvingShared = true
        Task {
            var wait: TimeInterval = 15 * 60
            for connection in shared {
                do {
                    guard let departure = try await client.departure(for: connection), var route = plan?.route,
                          let index = route.firstIndex(where: { $0.tripID == connection.tripID })
                    else { continue }
                    // The coach may have been entered while this was loading.
                    var resolved = route[index].resolved(with: departure)
                    resolved.seat = route[index].seat
                    route[index] = resolved
                    plan?.route = route
                } catch {
                    wait = 2 * 60
                    break
                }
            }
            sharedRetry = self.now().addingTimeInterval(wait)
            resolvingShared = false
        }
    }

    static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
