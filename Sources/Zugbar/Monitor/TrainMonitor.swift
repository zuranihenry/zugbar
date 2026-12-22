import Foundation
import MapKit
import Network
import Observation
import SwiftUI
import ZugbarCore

@MainActor
@Observable
final class TrainMonitor {
    enum ManualTarget: Codable, Equatable {
        case name(String)
        case trip(id: String, label: String)

        var label: String {
            switch self {
            case .name(let name): name
            case .trip(_, let label): label
            }
        }

        init(_ target: Handover.Target) {
            switch target {
            case .name(let name): self = .name(name)
            case .trip(let id, let label): self = .trip(id: id, label: label)
            }
        }

        func isOver(chosen: Date?, plan: JourneyPlan?) -> Bool {
            guard case .name(let name) = self else { return false }
            return Handover.Target.name(name).isOver(chosen: chosen, plan: plan, now: Date())
        }
    }

    enum LookupMessage: Equatable {
        case lookingUp(String), notRunning(String), tripEnded, unreachable
    }

    enum Tracking { case onBoard, online, demo }

    private(set) var status: TrainStatus?
    /// Where the map draws the train; glides between updates instead of jumping. Changes about 30 times a second
    /// while a map shows it, so only the marker and the camera following it read it: any other view reading it is
    /// redone every frame. The rest of the panel uses `predictedPosition(at: now)` or `placesTrain`.
    private(set) var trainPosition: Coordinate? {
        didSet { if (trainPosition != nil) != placesTrain { placesTrain = trainPosition != nil } }
    }
    /// Whether the map has a train to show, for views that only need that, not where it is.
    private(set) var placesTrain = false
    /// The named tunnel or bridge the train is in or on right now. Only from GPS, or the marker carried on from
    /// its last fix in a tunnel; never from a position estimated from the timetable, which can be minutes off.
    private(set) var landmark: Landmark?
    /// When the train should really arrive, by stop ID; only with live GPS on a line with known limits.
    private(set) var arrivals: [String: ArrivalEstimate] = [:]
    @ObservationIgnored private var forecast = ArrivalForecast()
    /// When the arrivals were last worked out, and whether that's still going on.
    @ObservationIgnored private var forecastAt = Date.distantPast
    @ObservationIgnored private var forecasting = false
    let map = MapState()
    let picker: StationSearch
    let estimates = SpeedEstimator()
    let wifi = WiFiForecaster()
    let link = LinkProber()
    let journey: Journey
    let calendar = CalendarJourneys()
    let trips = TripStore()
    let panel: PanelStore
    let saved: SavedJourneys
    let planner: RoutePlanner
    let alternatives: Alternatives
    private(set) var lastUpdate: Date?
    private(set) var lastError: String?
    private(set) var notificationPermission: Notifier.Permission?
    let updates = UpdateChecker()
    /// Set by "stop tracking" on board; cleared when the network changes.
    /// The on-board train the user stopped tracking: its portal is ignored for a while, other trains' aren't.
    @ObservationIgnored private var dismissedTrain: (name: String, at: Date)?

    private(set) var displaySpeed: Int?
    private(set) var topSpeed = 0
    private(set) var now = Date()
    private(set) var lookupMessage: LookupMessage?

    var demoMode = false {
        didSet {
            guard demoMode != oldValue else { return }
            // The demo train would replace the real plan; it comes back, and the demo state goes, when demo mode ends.
            if demoMode {
                takeBackFollowed()
                stashedPlan = journey.plan
            } else {
                lost()
                journey.plan = stashedPlan
                journey.lastSnapshot = nil
                stashedPlan = nil
            }
            restart()
        }
    }
    @ObservationIgnored private var stashedPlan: JourneyPlan?

    /// Which situation to show whatever the train is up to: for demo mode, and for pictures.
    var stagedSituation: Situation?
    /// Coaches made up for pictures, as in demo mode.
    @ObservationIgnored private(set) var madeUpCoaches = false
    /// Whether the user rides the train or waits for someone on it, where they said so.
    private struct Choice: Codable, Equatable {
        var train: String
        var situation: Situation
    }
    private var choice = Journey.load(Choice.self, key: "chosenSituation") {
        didSet { if choice != oldValue { UserDefaults.standard.set(try? JSONEncoder().encode(choice), forKey: "chosenSituation") } }
    }
    /// For the train shown.
    var chosenSituation: Situation? {
        get { chosenSituation(for: status?.trainName) }
        set { choice = newValue.flatMap { situation in status?.trainName.map { Choice(train: $0, situation: situation) } } }
    }

    private func chosenSituation(for train: String?) -> Situation? {
        guard let choice, let train, TrainName.same(train, choice.train) else { return nil }
        return choice.situation
    }

    /// Followed online when no on-board portal answers. On-board data always takes precedence.
    var manualTarget: ManualTarget? = TrainMonitor.loadTarget() {
        didSet {
            guard manualTarget != oldValue else { return }
            if savesTarget { saveTarget() }
            if let manualTarget {
                ride.superseded()
                // No reminders for the train followed before, also when the new one isn't found.
                if let plan = journey.plan, !TrainName.same(manualTarget.label, plan.trainName) { journey.lastSnapshot = nil }
                if restartsOnTargetChange { isNewlyFollowed = true }
            }
            lookupOutages = 0
            if restartsOnTargetChange { restart() }
        }
    }
    @ObservationIgnored private var restartsOnTargetChange = true
    @ObservationIgnored private var savesTarget = true
    /// The user chose the train, or the GPS found it, and it wasn't looked up yet.
    @ObservationIgnored private var isNewlyFollowed = false
    @ObservationIgnored private var targetChosen = UserDefaults.standard.object(forKey: "manualTargetChosen") as? Date
    /// What was followed, while the portal of another train answers; its plan is put aside in `journey`. What's saved
    /// stays as it is.
    @ObservationIgnored private var aside: (target: ManualTarget?, onBoardTrain: (name: String, until: Date)?, pick: RouterRide.Pick?)?
    @ObservationIgnored private var otherTrain = OtherTrainWatch()
    /// The train the user changed from at the plan's destination. Its portal is ignored for a while,
    /// so the Wi-Fi still reaching the platform doesn't pull tracking back to it.
    @ObservationIgnored private var leftTrain: (name: String, at: Date)?
    /// The last train tracked on board. When its portal goes away mid-trip it's followed online instead,
    /// until its portal answers again or its trip is over.
    @ObservationIgnored private var onBoardTrain: (name: String, until: Date)?
    /// While following a train online, the portals are checked about once a minute.
    @ObservationIgnored private var portalProbed = Date.distantPast
    /// Stops for an on-board train whose portal has no trip, kept up to date online.
    @ObservationIgnored private var borrowedStops = BorrowedStops()
    /// The train whose stops were last looked up for that, and when to look again.
    @ObservationIgnored private var stopsLookup: (train: String, next: Date)?
    @ObservationIgnored private var stopsBackoff = TrainMonitor.lookupBackoff
    /// Each lookup may be a map of all trains, on a Wi-Fi that hardly gets anything through.
    private static let lookupBackoff = Backoff(first: 30, longest: 10 * 60)

    var trainDraft = ""

    private(set) var history = TrainMonitor.loadHistory() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(history), forKey: "history") }
    }
    /// Track shape for on-board trains, whose portals only list the stops. Borrowed from Transitous, once per train
    /// as soon as it has one.
    private var onBoardRoutes: [String: Route] = [:]
    private var onBoardRouteRequests: Set<String> = []
    /// Trains whose route couldn't be loaded, e.g. because the train Wi-Fi had no internet yet, or Transitous no shape,
    /// and when to try again.
    @ObservationIgnored private var onBoardRouteFailures: [String: (next: Date, backoff: Backoff)] = [:]

    private var provider: (any TrainProvider)?
    private var failures = 0
    /// Lookups of the shown train that failed for lack of network since it last updated. Train Wi-Fi drops in and
    /// out, and every drop restarts the poll loop: the train stays up meanwhile instead of the panel going blank.
    @ObservationIgnored private var lookupOutages = 0
    private var pollTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var routerGPSTask: Task<Void, Never>?
    /// On a train whose router only has GPS (Icomera), or with the paired phone's: its fixes, and the train picked from them.
    @ObservationIgnored private var ride = RouterRide()
    /// Whether the last request to such a router was answered; `nil` before the first one on this network.
    @ObservationIgnored private var routerAnswers: Bool?
    let phone: PhoneLink
    /// Found which SBB train the user is on since joining this network, or that there's nothing to switch to.
    @ObservationIgnored private var sbbSettled = false
    @ObservationIgnored private var sbbTried: Date?
    @ObservationIgnored private var networkJoined = Date()
    /// The DHCP domains when last joining a network: path updates also come from VPNs and lease renewals.
    @ObservationIgnored private var networkDomains: [String] = []
    @ObservationIgnored private var networkRouter: String?
    @ObservationIgnored private var wasOffline = false
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var sleepGap = SleepGap()
    private let pathMonitor = NWPathMonitor()
    private let client: TransitousClient

    /// The parts get the monitor through a weak box: closures can't capture `self` before it's initialized.
    /// Snapshot values are set here rather than in the convenience init, so they don't trigger saving.
    private init(snapshot plan: JourneyPlan??, history: TrainHistory?, demo: Bool, phone: PhoneLink = PhoneLink(), panel: PanelStore? = nil) {
        self.phone = phone
        let client = TransitousClient()
        let store = panel ?? PanelStore()
        self.panel = store
        saved = plan == nil ? SavedJourneys() : SavedJourneys(made: [])
        let box = WeakBox<TrainMonitor>()
        self.client = client
        if let history { self.history = history }
        demoMode = demo
        picker = StationSearch(client: client) { box.value?.status == nil }
        journey = Journey(
            snapshot: plan, client: client, status: { box.value?.status }, now: { box.value?.now ?? Date() },
            planSet: { box.value?.askForNotifications() }, loadsCoaches: { box.value?.demoMode == false },
            wantsCoaches: { box.value?.wantsCoaches == true }
        )
        planner = RoutePlanner(client: client, origin: picker)
        alternatives = Alternatives(client: client)
        box.value = self
    }

    convenience init() {
        self.init(snapshot: nil, history: nil, demo: CommandLine.arguments.contains("--demo"))
        estimates.loadLearnedSpeeds()
        wifi.load()
        startTicking()
        startFrames()
        startRouterGPS()
        startPhone()
        restart()
        // Boarding means joining a new network; look for a portal right away.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let isConnected = path.status == .satisfied
            Task { @MainActor in
                guard let self, !self.demoMode else { return }
                self.askPortalsOnNewNetwork(isConnected: isConnected)
                let domains = OnboardNetwork.dhcpDomains
                if domains != self.networkDomains {
                    self.networkDomains = domains
                    self.networkJoined = Date()
                    self.sbbSettled = false
                    self.sbbTried = nil
                    self.ride.joinedNetwork()
                    self.routerAnswers = nil
                    self.askEverythingAgain()
                }
                self.restart()
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.askEverythingAgain() }
        }
    }

    /// On a new network or after waking: whatever was left alone for not answering may now.
    private func askEverythingAgain() {
        Providers.joinedNetwork()
        lookUpAgain()
    }

    private func lookUpAgain() {
        stopsLookup = nil
        stopsBackoff = Self.lookupBackoff
        onBoardRouteFailures = [:]
    }

    /// Not every train's Wi-Fi has a DHCP domain to tell it by. Asking its portals once too often costs little; left
    /// alone, a train would be missed.
    private func askPortalsOnNewNetwork(isConnected: Bool) {
        guard isConnected else { return wasOffline = true }
        let router = OnboardNetwork.router
        if wasOffline || router != networkRouter { askEverythingAgain() }
        wasOffline = false
        networkRouter = router
    }

    /// A static monitor for rendering screenshots; doesn't poll.
    convenience init(
        snapshot status: TrainStatus?, topSpeed: Int = 0, now: Date = Date(),
        history: TrainHistory = TrainHistory(), plan: JourneyPlan? = nil, arrivals: [ArrivalEstimate] = [], phone: PhoneLink = PhoneLink(),
        panel: PanelConfiguration = PanelConfiguration(), staged: Situation? = nil, coaches: Bool = false, ride: Trip? = nil
    ) {
        self.init(snapshot: .some(plan), history: history, demo: false, phone: phone, panel: PanelStore(made: panel))
        stagedSituation = staged
        madeUpCoaches = coaches
        if let ride { trips.show(ride) }
        self.status = status
        self.arrivals = Dictionary(uniqueKeysWithValues: arrivals.map { ($0.stopID, $0) })
        self.isSnapshot = true
        self.notificationPermission = .allowed
        self.now = now
        self.displaySpeed = status?.speed
        self.topSpeed = max(topSpeed, status?.speed ?? 0)
        if let position = status?.position {
            trainPosition = position
            map.followsTrain = true
            map.followDistance = 260_000
            map.move(to: .camera(center: position, distance: 260_000, heading: 0))
        }
    }

    var isOnline: Bool { provider is Transitous }
    /// On board by the phone's word: this Mac isn't on the train's Wi-Fi itself.
    private var isOnPhonesTrain: Bool { provider is PairedTrain }

    /// The stop and connection a booking in the calendar has for the train shown, for the user to take or leave.
    var calendarSuggestion: CalendarJourney.Suggestion? {
        demoMode || isSnapshot ? nil : calendar.suggestion(for: status, plan: journey.plan, now: now)
    }

    var tracking: Tracking? {
        guard let status else { return nil }
        if demoMode { return .demo }
        // Between a dropped connection and the next update there's no provider; the status still says where it came from.
        return status.isOnline ? .online : .onBoard
    }

    /// A train followed online that the user is on: its portal went quiet, or it was picked from its router's GPS.
    var isAboardOnline: Bool {
        guard let status, status.isOnline else { return false }
        if followsPick { return true }
        return manualTarget == nil && onBoardTrain.map { TrainName.same($0.name, status.trainName ?? "") } == true
    }

    /// Whether anything shows the train's coaches, or where the user's stops.
    private var wantsCoaches: Bool {
        guard !DataSaver.shared.isOn else { return false }
        if coachesShown > 0 { return true }
        let modules = panel.configuration.modules(in: situation)
        return [.coaches, .coach, .sector].contains { modules.contains($0) }
    }
    /// Views on screen that show the coaches whatever modules are switched on.
    @ObservationIgnored var coachesShown = 0 {
        didSet { if coachesShown > oldValue { journey.refreshCoaches() } }
    }

    /// Follows the first train of a planned journey, to change to the others on the way.
    func follow(_ route: [Connection]) {
        guard let first = route.first, canFollowOthers else { return }
        if demoMode { demoMode = false }
        if first.name.contains(where: \.isNumber), CoachSequence.numbersCoaches(first.name) { history.record(.train(first.name)) }
        onBoardTrain = nil
        ride.superseded()
        lost()
        var plan = Handover.plan(after: first)
        plan.route = Array(route.dropFirst())
        plan.plannedArrival = route.last?.scheduledFinalArrival
        quietlySetTarget(ManualTarget(Handover.target(for: first)))
        journey.plan = plan
        journey.lastSnapshot = nil
        askForNotifications()
        restart()
    }

    /// Stops whatever is being shown: online following, demo mode, or (until the network changes) the on-board train.
    func endTracking() {
        // No reminders for a train that isn't followed any more.
        journey.lastSnapshot = nil
        switch tracking {
        case .demo: demoMode = false
        case .online: stopTracking()
        case .onBoard:
            dismissedTrain = status?.trainName.map { ($0, Date()) }
            trips.finish()
            onBoardTrain = nil
            // Not on it any more: the next one isn't just another train's Wi-Fi.
            if aside == nil { journey.plan?.boarded = nil }
            lost()
            takeBackFollowed()
            restart()
        case nil: break
        }
    }

    func refreshNotificationPermission() {
        guard !isSnapshot else { return }
        Task { notificationPermission = await Notifier.permission() }
    }

    /// Screenshot monitors show a finished state instead of asking the system.
    @ObservationIgnored private var isSnapshot = false

    /// A plan was set: notifications are what it's for. Asks the system once; opening System Settings after a
    /// "no" is left to the buttons that say so.
    private func askForNotifications() {
        guard Notifier.isEnabled, notificationPermission == nil || notificationPermission == .notAsked else { return }
        Task {
            _ = await Notifier.requestPermission()
            notificationPermission = await Notifier.permission()
        }
    }

    func requestNotificationPermission() {
        Task {
            if notificationPermission == .denied {
                Notifier.openSystemSettings()
            } else {
                _ = await Notifier.requestPermission()
            }
            notificationPermission = await Notifier.permission()
        }
    }

    var isTopSpeed: Bool {
        guard let displaySpeed else { return false }
        return topSpeed > 0 && displaySpeed >= topSpeed
    }

    /// Reload: also brings back an on-board train the user stopped tracking.
    func refresh() {
        dismissedTrain = nil
        Providers.lookAgain()
        lookUpAgain()
        ride.lookAgain()
        restart()
    }

    /// The user looks for their train: portals left alone and the search by GPS get another try. The portals also while
    /// it's followed online, as its own may be there by now.
    func lookAgain() {
        guard !isSnapshot, tracking != .onBoard else { return }
        Providers.lookAgain()
        if status == nil { ride.lookAgain() }
    }

    // MARK: - Manual tracking

    func trackTrain() {
        let name = trainDraft.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return manualTarget = nil }
        history.record(.train(name))
        guard let known = picker.liveTrain(named: name) else { return follow(.name(name)) }
        // Without another map of all trains to find it. Still by name, so it's searched when Transitous renumbers trips.
        Task {
            await Transitous.remember(known.name, tripID: known.tripID, until: Date().addingTimeInterval(60 * 60))
            follow(.name(known.name))
        }
    }

    private func follow(_ target: ManualTarget) {
        guard manualTarget == target else { return manualTarget = target }
        // Chosen again: meant from now on, and looked for right away.
        isNewlyFollowed = true
        saveTarget()
        restart()
    }

    var suggestions: [TrainHistory.Item] { history.suggestions(at: now) }

    func open(_ item: TrainHistory.Item) {
        switch item {
        case .train(let name):
            trainDraft = name
            trackTrain()
        case .line(let stationID, let stationName, let line):
            picker.choose(TransitousClient.Station(id: stationID, name: stationName), line: line)
        }
    }

    func forget(_ item: TrainHistory.Item) {
        history.remove(item)
    }

    func follow(_ train: LiveTrain) {
        manualTarget = .trip(id: train.tripID, label: train.name)
    }

    func surpriseMe() {
        if let train = picker.liveTrains.randomElement() { follow(train) }
    }

    func follow(_ departure: TransitousClient.Departure) {
        if departure.isRegional, let station = picker.selectedStation {
            history.record(.line(stationID: station.id, stationName: station.name, line: departure.line))
        } else if !departure.isRegional {
            history.record(.train(departure.displayName))
        }
        let label = [departure.displayName, departure.headsign.map { "→ \($0)" }]
            .compactMap { $0 }
            .joined(separator: " ")
        manualTarget = .trip(id: departure.tripID, label: label)
    }

    func stopTracking() {
        trainDraft = ""
        lookupOutages = 0
        onBoardTrain = nil
        if manualTarget == nil, status?.isOnline == true, ride.pick != nil { ride.stopped() }
        // Following the on-board train online has no target to clear, so restart explicitly.
        if manualTarget == nil { restart() } else { manualTarget = nil }
    }

    // MARK: - Map position

    /// Moves the marker on from GPS fixes: along the route at the reported speed, else gliding from fix to fix.
    @ObservationIgnored private var marker = GPSMarker()
    /// Holds the last good fix while a stale one lies behind the train.
    @ObservationIgnored private var gpsFilter = GPSFilter()
    /// Where the router's GPS last had the followed train on its route, for moments without a fix. Not as meters along
    /// it: a line that was straight from stop to stop gets longer once its shape is there.
    @ObservationIgnored private var routerPlace: (train: String, position: Coordinate, heading: Double?)?
    private var frameTask: Task<Void, Never>?

    /// Maps on screen; the marker only needs smooth frames while one is.
    @ObservationIgnored var mapsShown = 0

    /// Recomputes the marker about 30 times a second from the clock, so it moves at a constant pace, while a map
    /// shows it; once a second otherwise, so the heading stays fresh for when one opens. On battery or in Low
    /// Power Mode fewer frames, as few as still look the same: each one makes the map draw itself again.
    private func startFrames() {
        frameTask?.cancel()
        frameTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.moveTrain()
                try? await Task.sleep(for: self?.frameInterval ?? .seconds(1))
            }
        }
    }

    private var frameInterval: Duration {
        guard mapsShown > 0, status != nil else { return .seconds(1) }
        let power = PowerState.shared
        let frames = MapFrames.perSecond(onBattery: power.onBattery, lowPowerMode: power.lowPowerMode,
                                         pointsPerSecond: map.pointsPerSecond(at: Date()))
        return .milliseconds(1000 / frames)
    }

    private func moveTrain() {
        guard let status else {
            if trainPosition != nil { trainPosition = nil }
            if landmark != nil { landmark = nil }
            return
        }
        let date = Date()
        var located = true
        if let gps = status.position {
            marker.update(gps, speed: status.speed, route: status.route, nextStop: status.nextStop?.coordinate, at: date)
            trainPosition = marker.position(at: date)
        } else if holdsMarker(for: status, at: date), let held = marker.position(at: date) {
            // In a tunnel the router's GPS goes quiet: the marker goes on from its last fix as between fixes, instead of
            // jumping to where the times say and back.
            trainPosition = held
        } else if !status.isOnline, let held = marker.held(at: date) {
            // The portal has no current fix, e.g. the ICE portal's "last known position", which can come every other
            // minute at speed: go on from the last fix for a while, instead of jumping to the timetable and back.
            trainPosition = held
        } else {
            // Back on GPS later, the marker starts from the new fix instead of gliding from an old one.
            marker = GPSMarker()
            trainPosition = estimates.position(of: status, at: date)
            located = false
        }
        if let trainPosition { map.trainMoved(to: trainPosition, at: date) }
        let passing = located ? trainPosition.flatMap { LandmarkBundle.shared?.landmark(at: $0, heading: map.heading.degrees) } : nil
        // Only when it changes: this runs every frame, and the panel redraws on every assignment.
        if passing != landmark { landmark = passing }
    }

    /// Where the marker will be at `date`, for camera animations that should end on the moving train.
    func predictedPosition(at date: Date) -> Coordinate? {
        guard let status else { return nil }
        guard status.position != nil else {
            if holdsMarker(for: status, at: date), let held = marker.position(at: date) { return held }
            if !status.isOnline, let held = marker.held(at: date) { return held }
            return estimates.position(of: status, at: date)
        }
        return marker.position(at: date) ?? status.position
    }

    /// A train followed online whose router GPS last had it on its line, and still answers with a recent fix.
    private func holdsMarker(for status: TrainStatus, at date: Date) -> Bool {
        guard status.isOnline, let last = routerPlace, TrainName.same(last.train, status.trainName ?? "") else { return false }
        return ride.holdsPosition(at: date)
    }

    // MARK: - Debug

    func postTestNotification(_ event: JourneyEvent, withConnection: Bool = false) {
        var (title, body) = strings.notification(event)
        if withConnection {
            let arrival = Date().addingTimeInterval(5 * 60)
            let connection = Connection(tripID: "test", name: "RE 1", headsign: nil, station: "Nürnberg Hbf",
                                        scheduledDeparture: arrival.addingTimeInterval(10 * 60), expectedDeparture: nil, track: "12")
            body = [body, strings.connectionSummary(connection, arrival: arrival)].compactMap { $0 }.joined(separator: " · ")
        }
        Notifier.post(title: title, body: body, force: true)
    }

    func demoAddDelay() { Task { await DemoScenario.shared.addDelay(5) } }
    func demoChangeTrack() { Task { await DemoScenario.shared.changeTrack() } }
    func demoSkipAhead() { Task { await DemoScenario.shared.skipAhead(minutes: 5) } }

    func demoResetScenario() {
        Task { await DemoScenario.shared.reset() }
    }

    /// Sets the stop after next as destination with a made-up connection 8 minutes after arrival.
    func demoPlanJourney() {
        guard let status, let index = status.stops.firstIndex(where: { !$0.passed }) else { return }
        let destination = status.stops[min(index + 1, status.stops.count - 1)]
        let departure = (destination.arrival ?? now).addingTimeInterval(8 * 60)
        let connection = Connection(
            tripID: "demo", name: "RE 1", headsign: "Regensburg Hbf", station: destination.name,
            scheduledDeparture: departure, expectedDeparture: departure, track: "12",
            finalStop: "Regensburg Hbf", portalStationID: "demo"
        )
        journey.update { plan in
            plan.destinationStopID = destination.id
            plan.connection = connection
        }
    }

    func clearHistory() { history = TrainHistory() }

    private var strings: Strings {
        Strings(AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .system)
    }

    /// The stop after next as destination, a connection there, and the situation shown as if it were so.
    func demoStage(_ situation: Situation?) {
        stagedSituation = situation
        guard situation != nil, journey.plan?.connection == nil else { return }
        demoPlanJourney()
    }

    private static func loadHistory() -> TrainHistory {
        guard let data = UserDefaults.standard.data(forKey: "history"),
              let history = try? JSONDecoder().decode(TrainHistory.self, from: data)
        else { return TrainHistory() }
        return history
    }

    private static func loadTarget() -> ManualTarget? {
        guard let data = UserDefaults.standard.data(forKey: "manualTarget") else { return nil }
        return try? JSONDecoder().decode(ManualTarget.self, from: data)
    }

    // MARK: - Polling

    private func restart() {
        pollTask?.cancel()
        provider = nil
        failures = 0
        lookupMessage = nil
        if demoMode { status = nil; topSpeed = 0 }
        pollTask = Task { [weak self] in await self?.pollLoop() }
    }

    private func pollLoop() async {
        while !Task.isCancelled {
            if !sbbSettled, !demoMode, sbbTried.map({ Date().timeIntervalSince($0) > 120 }) ?? true,
               journey.plan?.isRecent(at: Date()) == true, OnboardNetwork.dhcpDomains.contains(where: SBB.isTrainWiFi) {
                sbbTried = Date()
                switch await followSBBTrain() {
                case .switched: sbbSettled = true; return
                case .settled: sbbSettled = true
                case .retry: break
                }
            }
            if provider == nil {
                if demoMode {
                    provider = DemoProvider()
                    continue
                } else if await takeOverFromPortal() {
                    // On-board data takes precedence.
                } else if Task.isCancelled {
                    return
                } else if arrivedAsWiFiWent {
                    // The train's Wi-Fi went away as it arrived at the destination: the user is changing trains.
                    followConnection()
                } else if let search = replacementSearch, search.networkError, !findingReplacement,
                          search.tripID == journey.plan?.connection?.tripID, Date().timeIntervalSince(search.at) > 120 {
                    // The search for the next train failed without network, e.g. right after waking: again.
                    followConnection()
                } else if status == nil, manualTarget?.isOver(chosen: targetChosen, plan: journey.plan) == true {
                    quietlySetTarget(nil)
                    lookupMessage = nil
                } else if let manualTarget {
                    await lookUp(manualTarget)
                } else if let train = fallbackTrain {
                    await lookUp(.name(train), fallback: true)
                } else if let pick = ride.pickToFollow(at: Date(), isChangeDue: isConnectionDue(afterTripOf: ride.pick?.label)) {
                    // Picked from the router's GPS earlier: back after Reload, a network change or a failed update.
                    await lookUp(pick)
                } else if status == nil, isLastSeenArrived {
                    // It got in while the Mac was on another train's Wi-Fi, or asleep.
                    followConnection()
                } else if ride.shouldSearch(at: Date()) {
                    await followRouterTrain()
                }
            } else if let provider {
                // Also with a train the user picked: boarding it doesn't always change the network, e.g. when the Mac was
                // on the Wi-Fi before the portal answered.
                if isOnline || isOnPhonesTrain, Date().timeIntervalSince(portalProbed) > 60 {
                    if await takeOverFromPortal() {
                        try? await Task.sleep(for: pollInterval)
                        continue
                    }
                }
                do {
                    let next = try await provider.fetch()
                    if !isOnline, isLeftBehind(next) { self.provider = nil } else { apply(next) }
                    lastError = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    lastError = String(describing: error)
                    handle(error)
                }
            }

            // A restart cancelled this loop while it waited; the new loop takes it from here.
            if Task.isCancelled { return }
            if provider == nil, status != nil, !staysUp(after: lookupOutages) { lost() }
            try? await Task.sleep(for: pollInterval)
        }
    }

    /// Switches to an on-board portal if one answers, other than the train the user changed from.
    private func takeOverFromPortal() async -> Bool {
        portalProbed = Date()
        let portals = Providers.onBoard(loader: PortalRecorder.wrap(URLSession.portal.loader),
                                        json: PortalRecorder.wrap(URLSession.portal.jsonLoader))
        var answer = await Self.firstResponding(portals)
        if answer == nil, let first = try? await phone.trainProvider.fetch() { answer = (phone.trainProvider, first) }
        guard !Task.isCancelled else { return false }
        if answer == nil, provider == nil, aside != nil { otherPortalGone() }
        guard let (found, first) = answer, !isLeftBehind(first),
              !Handover.isStandingBy(first, shown: status, target: manualTarget?.label, plan: journey.plan, now: Date())
        else { return false }
        if first.stops.isEmpty { await rememberTrip(of: first) }
        guard !Task.isCancelled else { return false }
        provider = found
        apply(first)
        return true
    }

    /// The portal of a train answers. It leads from now on if it's the one followed: a search from before boarding, or
    /// the train itself followed while waiting for it, shouldn't come back once this train's Wi-Fi is gone, as it's
    /// then followed online only to the destination. Another train's only leads once the user rides it.
    private func met(_ portal: TrainStatus) {
        guard let name = portal.trainName else { return }
        let now = Date()
        // Shown until now may be one picked by GPS, which isn't kept as the train on board.
        let follows = manualTarget != nil || Handover.isOnPlanned(journey.plan, trains: [onBoardTrain?.name, status?.trainName], now: now)
        let target = (aside?.target ?? manualTarget)?.label, plan = journey.planAside ?? journey.plan
        let isMeant = Handover.isMeant(name, target: target, plan: plan, now: now)
        let gotOff = Handover.gotOff(at: portal, target: target, plan: plan, chosen: chosenSituation(for: plan?.trainName), now: now)
        switch otherTrain.met(portal, follows: follows, isMeant: isMeant, isPlanned: journey.plan != nil, gotOff: gotOff, at: now) {
        case .leads:
            forgetFollowed()
        case .putAside:
            aside = (manualTarget, onBoardTrain, ride.pick)
            onBoardTrain = nil
            savesTarget = false
            quietlySetTarget(nil)
            savesTarget = true
            journey.putAside()
        case .takeBack:
            takeBackFollowed()
            forgetFollowed()
        case .unchanged: break
        }
    }

    private func forgetFollowed() {
        journey.forgetAside()
        if manualTarget != nil { quietlySetTarget(nil) }
        guard aside != nil else { return }
        aside = nil
        otherTrain.nothingAside()
        saveTarget()
    }

    private func takeBackFollowed() {
        guard let aside else { return }
        self.aside = nil
        otherTrain.tookBack()
        journey.takeBack()
        let now = Date()
        sleepGap.tookBack(at: now)
        onBoardTrain = aside.onBoardTrain
        savesTarget = false
        quietlySetTarget(aside.target)
        savesTarget = true
        if let pick = aside.pick { ride.tookBack(pick, until: now.addingTimeInterval(15 * 60)) }
    }

    /// The other train is gone without the user having ridden it, unless they planned to.
    private func otherPortalGone() {
        if journey.plan != nil { return forgetFollowed() }
        lost()
        takeBackFollowed()
    }

    private func saveTarget() {
        targetChosen = manualTarget == nil ? nil : Date()
        UserDefaults.standard.set(try? JSONEncoder().encode(manualTarget), forKey: "manualTarget")
        UserDefaults.standard.set(targetChosen, forKey: "manualTargetChosen")
    }

    /// The portal has no trip, and the train was followed online by its trip until now: its stops are looked up by
    /// that trip instead of searching the name, which downloads a map of the moving trains. Not one without live data,
    /// as the search may find a copy with it.
    private func rememberTrip(of onBoard: TrainStatus) async {
        guard case .trip(let id, let label)? = manualTarget, let name = onBoard.trainName, TrainName.same(label, name),
              let status, status.isOnline, status.hasLiveData == true, TrainName.same(status.trainName ?? "", name),
              let start = status.stops.first?.departure, start < Date().addingTimeInterval(2 * 60 * 60)
        else { return }
        await Transitous.remember(name, tripID: id, until: Handover.fallbackDeadline(for: status, now: Date()))
    }

    /// The on-board train to follow online while its portal doesn't answer, e.g. after the Wi-Fi dropped.
    private var fallbackTrain: String? {
        guard let onBoardTrain, Handover.isLookedUp(onBoardTrain.name, until: onBoardTrain.until, plan: journey.plan,
                                                    last: journey.lastSnapshot?.status, now: Date())
        else { return nil }
        return onBoardTrain.name
    }

    /// Portals are local and cheap; Transitous is a shared community service.
    private var pollInterval: Duration {
        if provider == nil {
            // A train followed online is looked up once a minute, and through a dead zone at the pace of its updates.
            guard manualTarget != nil || fallbackTrain != nil else { return .seconds(15) }
            return .seconds(lookupOutages > 0 ? 30 : 60)
        }
        return isOnline ? .seconds(DataSaver.shared.isOn ? 60 : 30) : .seconds(3)
    }

    /// Whether the shown train stays up after `outages` updates failed for lack of network. One the user chose is
    /// kept to its last stop; the on-board train, or one picked from the router's GPS, only to the destination.
    private func staysUp(after outages: Int) -> Bool {
        Handover.staysUp(status, outages: outages, plan: manualTarget == nil ? journey.plan : nil, now: Date())
    }

    /// `fallback`: following the on-board train whose portal went away; a failed search ends that quietly.
    @discardableResult
    private func lookUp(_ target: ManualTarget, fallback: Bool = false) async -> Error? {
        let online = switch target {
        case .name(let name): Transitous(query: name, isChosen: !fallback)
        case .trip(let id, let label): Transitous(tripID: id, label: label, isChosen: !fallback)
        }
        lookupMessage = .lookingUp(target.label)
        do {
            let first = try await online.fetch()
            guard !Task.isCancelled else { return nil }
            provider = online
            lookupMessage = nil
            lookupOutages = 0
            apply(first)
            return nil
        } catch {
            guard !Task.isCancelled else { return error }
            if error.isTransientNetwork, let name = status?.trainName, TrainName.same(target.label, name) {
                lookupOutages += 1
                lastError = String(describing: error)
            }
            if fallback, let error = error as? Transitous.LookupError {
                onBoardTrain = nil
                lookupMessage = nil
                if error == .tripEnded, isConnectionDue(afterTripOf: target.label) {
                    followConnection()
                }
                return error
            }
            switch error as? Transitous.LookupError {
            case .notRunning: lookupMessage = .notRunning(target.label)
            case .tripEnded:
                if isConnectionDue(afterTripOf: target.label) {
                    followConnection()
                    return error
                }
                // A picked trip won't run again, so don't keep asking for it after a relaunch.
                if case .trip = target { quietlySetTarget(nil) }
                lookupMessage = .tripEnded
            case nil:
                if case .trip = target, case ProviderError.badStatus(404) = error {
                    quietlySetTarget(nil)
                    lookupMessage = .tripEnded
                } else {
                    lookupMessage = .unreachable
                }
            }
            return error
        }
    }

    private func handle(_ error: Error) {
        failures += 1
        if error as? Transitous.LookupError == .tripEnded {
            onBoardTrain = nil
            if isConnectionDue(afterTripOf: status?.trainName) { return followConnection() }
            lost()
            lookupMessage = .tripEnded
            // A picked trip won't run again; a train name might tomorrow.
            if case .trip = manualTarget { quietlySetTarget(nil) }
        } else if (isOnline && error.isTransientNetwork) ? !staysUp(after: failures) : failures >= 4 {
            if aside != nil {
                otherPortalGone()
                return restart()
            }
            if arrivedAsWiFiWent { return followConnection() }
            // A portal that stops answering mid-trip is like a dropped Wi-Fi: the train stays up, and is looked for
            // again right away, on its portal and else online.
            if !isOnline, !demoMode, fallbackTrain != nil { return restart() }
            lost()
        }
    }

    private func isConnectionDue(afterTripOf train: String?) -> Bool {
        Handover.isDueAfterTripEnded(plan: journey.plan, trainName: train, last: journey.lastSnapshot?.status, now: Date())
    }

    /// Whether the train no longer found was in at the change, by how it was last seen.
    private var isLastSeenArrived: Bool {
        let last = journey.lastSnapshot?.status, now = Date()
        return otherTrain.isChangeDue(plan: journey.plan, last: last, now: now) || Handover.isOverdue(plan: journey.plan, last: last, now: now)
    }

    /// Train Wi-Fi often drops while pulling into a station, a little before the timetabled arrival.
    private static let arrivalLeeway: TimeInterval = 3 * 60

    /// Whether the on-board train was due at the destination when its portal went quiet.
    private var arrivedAsWiFiWent: Bool {
        guard let status, !status.isOnline,
              Handover.isDue(plan: journey.plan, status: status, now: Date(), leeway: Self.arrivalLeeway)
        else { return false }
        // Borrowed times can be well off: not when the train was just seen further out than it gets in that time.
        guard let name = status.trainName, let seen = borrowedStops.lastPosition(of: name, at: Date()),
              let destination = journey.destination?.coordinate
        else { return true }
        return seen.distance(to: destination) < 10
    }

    /// Switches to the planned connection after the user changed trains at the destination.
    private func followConnection() {
        guard !demoMode, !findingReplacement, let plan = journey.plan, let connection = plan.connection else { return }
        let arrival = (status ?? journey.lastSnapshot?.status)?.stops.first { $0.id == plan.destinationStopID }?.arrival
            ?? replacementSearch.flatMap { $0.tripID == connection.tripID ? $0.after : nil }
        if Handover.needsReplacement(connection, arrival: arrival) {
            // The connection is cancelled, or left before the train got in: take the next train to the same place
            // instead. Searched once per connection, again only after a network error.
            if let search = replacementSearch, search.tripID == connection.tripID,
               !(search.networkError && Date().timeIntervalSince(search.at) > 120) {
                return
            }
            findingReplacement = true
            let title = connection.cancelled ? strings.connectionCancelled : strings.connectionMissed
            let after = arrival ?? Date()
            Task {
                let found = await client.resolve(connection, arrival: after, to: plan.finalStop, minTransfer: minTransfer)
                findingReplacement = false
                // The user changed the plan meanwhile, or started the demo.
                guard !demoMode, let current = journey.plan?.connection, current.tripID == connection.tripID else { return }
                if case .catchable(var waiting) = found {
                    waiting.seat = current.seat
                    journey.plan?.connection = waiting
                    return followConnection()
                }
                replacementSearch = (connection.tripID, Date(), found == .noNetwork, after)
                switch found {
                case .replaced(let next):
                    Notifier.post(title: title, body: strings.nextRoute(next))
                    journey.plan?.route = next
                    followConnection()
                case .noNextTrain:
                    Notifier.post(title: title, body: strings.noNextTrain)
                    // Nothing to change to: the train is then followed only to the destination, as without a connection.
                    // The connection may have been all that told the user rides it.
                    journey.plan?.connection = nil
                    journey.plan?.noteOnBoard(at: Date())
                case .catchable, .noNetwork: break
                }
            }
            return
        }
        leftTrain = (plan.trainName, Date())
        onBoardTrain = nil
        replacementSearch = nil
        journey.plan = Handover.plan(after: connection, from: plan)
        journey.lastSnapshot = nil
        let target = Handover.target(for: connection)
        quietlySetTarget(ManualTarget(target))
        lost()
        restart()
        if case .name = target { findTrip(of: connection) }
    }

    @ObservationIgnored private var findingReplacement = false
    /// `after`: when the train got in, kept for a retry once its status is gone.
    @ObservationIgnored private var replacementSearch: (tripID: String, at: Date, networkError: Bool, after: Date)?

    private var minTransfer: Int { UserDefaults.standard.integer(forKey: "minTransferMinutes") }

    /// Missed the train, or would rather take a later one: before changing, swaps the planned connection
    /// for the next one; after changing, follows the next train between the same two stops instead.
    func takeNextTrain() {
        guard let plan = journey.plan else { return }
        let leg: Connection
        let following = Handover.replacesFollowed(plan: plan, status: status, now: Date())
        if let connection = plan.connection, !following {
            leg = connection
        } else if let status, let boarding = status.stops.first(where: { $0.id == plan.boardingStopID }),
                  let final = status.stops.first(where: { $0.id == plan.destinationStopID })?.name ?? plan.pendingDestination {
            let tripID = if case .trip(let id, _) = manualTarget { id } else { "" }
            leg = Connection(tripID: tripID, name: status.trainName ?? "", headsign: nil, station: boarding.name,
                             scheduledDeparture: boarding.departure, expectedDeparture: nil, track: nil, finalStop: final)
        } else {
            return
        }
        Task {
            let earliest = Handover.laterThan(leg, now: Date())
            guard let next = try? await client.nextRoute(for: leg, to: plan.finalStop, after: earliest, minTransfer: minTransfer) else {
                Notifier.post(title: strings.takeNextTrain, body: strings.noNextTrain, force: true)
                return
            }
            Notifier.post(title: strings.nextTrainTitle, body: strings.nextRoute(next), force: true)
            if following {
                var onward = Handover.plan(after: next[0], from: journey.plan)
                onward.route = Array(next.dropFirst())
                journey.plan = onward
                journey.lastSnapshot = nil
                quietlySetTarget(ManualTarget(Handover.target(for: next[0])))
                restart()
            } else {
                journey.update { $0.route = next }
            }
        }
    }

    // MARK: - Shared connections

    enum SharedResult: Equatable {
        case taken(from: String, to: String, trains: Int)
        case notAConnection, over
        /// A ticket's reservation for the train shown or the one after it.
        case seat(Seat)
        /// On board a train that isn't part of it.
        case otherTrain(String)
    }

    /// Takes a connection shared from DB Navigator as text: the train shown gets its stop and the trains after
    /// it, or, when it isn't one of them, the connection's next train is followed instead. Read from the text
    /// alone; the trips behind the trains are looked up afterwards, like picking them by hand does.
    @discardableResult
    func importShared(_ text: String) -> SharedResult {
        let now = Date()
        let seats = SeatReservation.all(in: text)
        guard !demoMode, let shared = SharedJourney(text: text, now: now),
              let first = shared.legs.first, let last = shared.legs.last
        else {
            // A ticket or a booking: no connection to take, but where the user sits.
            guard !demoMode, let seat = journey.takeSeats(seats) else { return .notAConnection }
            return .seat(seat)
        }
        let taken = SharedResult.taken(from: first.from, to: last.to, trains: shared.legs.count)
        if let status, var plan = shared.plan(on: status, previous: journey.plan, now: now) {
            plan.take(seats)
            journey.connections.isAdding = false
            journey.adopt(plan)
            journey.resolveSharedIfNeeded()
            return taken
        }
        // The portal's train leads while it answers: another train's plan wouldn't last.
        if let status, !status.isOnline, let name = status.trainName { return .otherTrain(name) }
        guard var (train, plan) = shared.start(at: now) else { return .over }
        plan.take(seats)
        onBoardTrain = nil
        ride.superseded()
        quietlySetTarget(nil)
        lost()
        restart()
        journey.plan = plan
        journey.lastSnapshot = nil
        lookupMessage = .lookingUp(train.name)
        let client = client
        Task {
            // By trip once the departure board has the train. Until then by name, which finds long-distance trains,
            // and the board is asked again for a few minutes, e.g. while the network comes up.
            for attempt in 0..<10 {
                let departure = try? await client.departure(for: train)
                guard status == nil, journey.plan.map({ TrainName.same($0.trainName, train.name) }) == true,
                      manualTarget == (attempt == 0 ? nil : .name(train.name))
                else { return }
                if let departure {
                    let found = train.resolved(with: departure)
                    journey.plan?.trainName = found.name
                    manualTarget = ManualTarget(Handover.target(for: found))
                    return
                }
                if attempt == 0 { manualTarget = .name(train.name) }
                try? await Task.sleep(for: .seconds(30))
            }
        }
        return taken
    }

    /// What became of the text last pasted, shown for a few seconds: the connection taken, or why it wasn't.
    private(set) var sharedNotice: SharedResult?

    func pasteShared(_ text: String) {
        let result = importShared(text)
        sharedNotice = result
        Task {
            try? await Task.sleep(for: .seconds(8))
            if sharedNotice == result { sharedNotice = nil }
        }
    }

    /// Connections from the ICE portal are first searched by name, which only finds long-distance trains.
    /// Looks the train up on the station's departure board to follow it by trip instead.
    private func findTrip(of connection: Connection) {
        let client = client
        Task {
            let time = (connection.scheduledDeparture ?? Date()).addingTimeInterval(-10 * 60)
            guard let station = try? await client.stations(matching: connection.station).first,
                  let departures = try? await client.departures(from: station, at: time, count: 60),
                  let departure = Handover.departure(for: connection, in: departures),
                  manualTarget == .name(connection.name)
            else { return }
            // Takes over Transitous's spelling, so the plan isn't dropped as belonging to another train.
            if let plan = journey.plan, plan.trainName == connection.name { journey.plan?.trainName = departure.displayName }
            let label = [departure.displayName, departure.headsign.map { "→ \($0)" }].compactMap { $0 }.joined(separator: " ")
            // The same train still, not one the user chose anew.
            quietlySetTarget(.trip(id: departure.tripID, label: label))
            restart()
        }
    }

    /// The train the user changed from, or stopped tracking, within the last three hours.
    private func isLeftBehind(_ status: TrainStatus) -> Bool {
        guard let name = status.trainName else { return false }
        return [leftTrain, dismissedTrain].contains { train in
            guard let train, Date().timeIntervalSince(train.at) < 3 * 60 * 60 else { return false }
            return TrainName.same(train.name, name)
        }
    }

    /// Changes the target from within the poll loop, without restarting it.
    private func quietlySetTarget(_ target: ManualTarget?) {
        restartsOnTargetChange = false
        manualTarget = target
        restartsOnTargetChange = true
    }

    private func apply(_ newStatus: TrainStatus) {
        guard !Task.isCancelled else { return }
        lookupOutages = 0
        if !newStatus.isOnline, !demoMode {
            met(newStatus)
            ride.superseded()
        }
        var newStatus = newStatus
        let anotherTrain = status?.trainName.flatMap { old in newStatus.trainName.map { !TrainName.same(old, $0) } } ?? false
        if anotherTrain { gpsFilter = GPSFilter() }
        if !newStatus.isOnline, let position = newStatus.position {
            // Before the marker, the trip and learned speeds see it: at speed the ICE portal sometimes sends a fix
            // from a minute ago again.
            newStatus.position = gpsFilter.filter(position, speed: newStatus.speed, at: Date())
        }
        if !newStatus.isOnline, !demoMode { newStatus = withBorrowedStops(newStatus) }
        // The new train's section right away, not up to a second later.
        estimates.refreshSection(for: newStatus, at: Date())
        newStatus = withRouterGPS(newStatus)
        if manualTarget == nil, let pick = ride.pick, newStatus.isOnline, TrainName.same(pick.label, newStatus.trainName ?? "") {
            ride.followed(until: Handover.fallbackDeadline(for: newStatus, plan: journey.plan, now: Date()))
        }
        // Without stops, their lookup brings the route too.
        if newStatus.route == nil, !newStatus.stops.isEmpty, !isOnline, !demoMode, let name = newStatus.trainName {
            if let route = onBoardRoutes[name] { newStatus.route = route } else { loadOnBoardRoute(for: name) }
        }
        if let plan = journey.plan, let connection = Handover.boardedConnection(plan: plan, trainName: newStatus.trainName, now: Date()) {
            // On the connection already, e.g. woken on it: hand over instead of dropping the plan as another train's.
            leftTrain = (plan.trainName, Date())
            onBoardTrain = nil
            journey.plan = Handover.plan(after: connection, from: plan)
            journey.lastSnapshot = nil
        }
        if isNewlyFollowed, newStatus.isOnline {
            isNewlyFollowed = false
            if Handover.isNewRide(newStatus, plan: journey.plan, now: Date()) {
                journey.clear()
                journey.lastSnapshot = nil
            }
        }
        // On board: the train's own portal, or the train picked from its router's GPS.
        let picked = manualTarget == nil && newStatus.isOnline && !ride.isGone
            && ride.pick.map { TrainName.same($0.label, newStatus.trainName ?? "") } == true
        journey.follow(newStatus, previous: status, onBoard: !demoMode && (!newStatus.isOnline || picked))
        if !newStatus.isOnline, !demoMode, let name = newStatus.trainName {
            onBoardTrain = (name, Handover.fallbackDeadline(for: newStatus, plan: journey.plan, now: Date()))
        } else if !demoMode, let train = onBoardTrain, TrainName.same(train.name, newStatus.trainName ?? "") {
            onBoardTrain = (train.name, Handover.fallbackDeadline(train.until, seenOnline: newStatus, plan: journey.plan, now: Date()))
        }
        journey.notifyChanges(to: newStatus, strings: strings)
        if !demoMode { journey.notifyLateArrival(of: newStatus, seen: Date(), strings: strings) }
        if anotherTrain {
            // Another train: its own top speed, and its marker doesn't glide from where the last one was.
            topSpeed = 0
            displaySpeed = nil
            marker = GPSMarker()
            resetForecast()
        }
        journey.refreshConnectionIfNeeded()
        if !demoMode { journey.resolveSharedIfNeeded() }
        if !demoMode {
            let measured = newStatus.isOnline ? nil : link.current(at: Date())
            // The forecast learns from the last request alone; the panel shows the last two minutes.
            newStatus.internet = Internet.combining(portal: newStatus.internet, measured: measured?.latest)
            if !isOnPhonesTrain { newStatus = wifi.update(newStatus, strings: strings) }
            newStatus.internet = Internet.combining(portal: newStatus.internet, measured: measured?.quality)
        }
        status = newStatus
        lastUpdate = Date()
        otherTrain.updated()
        phone.share(newStatus.isOnline || isOnPhonesTrain || demoMode ? nil : newStatus)
        journey.refreshCoaches()
        estimates.prepareProfile(for: newStatus)
        if !demoMode {
            estimates.learn(from: newStatus)
            trips.record(newStatus)
        }
        failures = 0
        if newStatus.speed == nil { displaySpeed = nil }
        if Handover.isDue(plan: journey.plan, status: newStatus, now: Date()), !stillAboard(newStatus) {
            followConnection()
        } else if newStatus.isOnline, isRidden(newStatus),
                  Handover.hasReached(plan: journey.plan, status: newStatus, now: Date(),
                                      grace: Handover.arrivalGrace(for: newStatus, isChosen: manualTarget != nil)),
                  !stillAboard(newStatus) {
            // It got the user to their destination; it isn't followed on to its last stop.
            let wasChosen = manualTarget != nil
            quietlySetTarget(nil)
            onBoardTrain = nil
            ride.superseded()
            lost()
            // The plan is done with too: chosen again, e.g. for the way back on the same line, the train would end by it.
            if wasChosen {
                journey.clear()
                journey.lastSnapshot = nil
            }
        }
    }

    /// Whether the user rides the train followed online, rather than waiting for someone on it. One picked from the
    /// router's GPS only counts once its router is gone: while it answers, the user is still on it, even in a tunnel
    /// without a fix.
    private func isRidden(_ status: TrainStatus) -> Bool {
        guard manualTarget == nil else {
            return journey.plan?.isRidden(at: Date(), chosen: chosenSituation) == true
                && !Handover.isChosenAfterArrival(targetChosen, plan: journey.plan, status: status)
        }
        let train = onBoardTrain?.name ?? (followsPick && ride.isGone ? ride.pick?.label : nil)
        return train.map { TrainName.same($0, status.trainName ?? "") } == true
    }

    private func loadOnBoardRoute(for trainName: String) {
        guard !onBoardRouteRequests.contains(trainName) else { return }
        if let failed = onBoardRouteFailures[trainName], Date() < failed.next { return }
        onBoardRouteRequests.insert(trainName)
        Task {
            // Needs the train Wi-Fi to have internet access; without it the map keeps straight lines between stops.
            if let route = try? await Transitous(query: trainName).track() {
                onBoardRoutes[trainName] = route
                onBoardRouteFailures[trainName] = nil
            } else {
                var backoff = onBoardRouteFailures[trainName]?.backoff ?? Self.lookupBackoff
                onBoardRouteFailures[trainName] = (Date().addingTimeInterval(backoff.failed()), backoff)
            }
            onBoardRouteRequests.remove(trainName)
        }
    }

    /// The stops for a portal that has no trip: the ones shown until now, e.g. from following the train online while
    /// waiting for it, and looked up online every minute from then on.
    private func withBorrowedStops(_ newStatus: TrainStatus) -> TrainStatus {
        guard let name = newStatus.trainName else { return newStatus }
        guard newStatus.stops.isEmpty else {
            borrowedStops = BorrowedStops()
            return newStatus
        }
        let now = Date()
        if let status, TrainName.same(status.trainName ?? "", name), status.isOnline || !borrowedStops.covers(name) {
            borrowedStops.take(status, at: lastUpdate ?? now)
        }
        if !borrowedStops.covers(name) || borrowedStops.updated.map({ now.timeIntervalSince($0) > stopsInterval }) == true {
            lookUpStops(of: name)
        }
        return borrowedStops.fill(newStatus, heading: map.heading.degrees, at: now)
    }

    private var stopsInterval: TimeInterval { DataSaver.shared.isOn ? 120 : 60 }

    private func lookUpStops(of trainName: String) {
        if let last = stopsLookup, last.train == trainName {
            if Date() < last.next { return }
        } else {
            stopsBackoff = Self.lookupBackoff
        }
        // Longer than a lookup takes, so there's only one at a time.
        let deadline = Date().addingTimeInterval(120)
        stopsLookup = (trainName, deadline)
        Task {
            var found = try? await Transitous(query: trainName).fetch()
            found?.trainName = trainName
            guard stopsLookup.map({ $0.train == trainName }) ?? true else { return }
            // Not when everything is asked again meanwhile, or was already.
            if stopsLookup?.next == deadline {
                // Without internet, or no such train online: what's there stays, and the portal's speed and GPS show
                // anyway. Without any stops yet no destination can be set, so then it's asked again sooner.
                let longest: TimeInterval = borrowedStops.covers(trainName) ? .infinity : 2 * 60
                stopsLookup?.next = Date().addingTimeInterval(found == nil ? stopsBackoff.failed(atMost: longest) : stopsInterval)
            }
            guard let found else { return }
            stopsBackoff.succeeded()
            borrowedStops.take(found, at: Date())
        }
    }

    /// Signs the user is still on the train followed online, when the timetable says it has arrived: its router's GPS
    /// isn't at the destination yet, or an SBB train's Wi-Fi is still there. Leaving the Wi-Fi is the moment to change.
    /// On board, the portal still shows the train on its way in.
    private func stillAboard(_ status: TrainStatus) -> Bool {
        var status = status
        if !status.isOnline, status.position == nil, let name = status.trainName {
            // Borrowed times can be well off, so a moment without a fix doesn't leave it to them.
            status.position = borrowedStops.lastPosition(of: name, at: Date())
        }
        if Handover.isStillApproaching(plan: journey.plan, status: status) { return true }
        guard status.isOnline, let plan = journey.plan,
              let destination = status.stops.first(where: { $0.id == plan.destinationStopID })
        else { return false }
        if let position = status.position, let coordinate = destination.coordinate {
            return position.distance(to: coordinate) > 1
        }
        return OnboardNetwork.dhcpDomains.contains(where: SBB.isTrainWiFi)
    }

    // MARK: - SBB trains

    enum SBBCheck { case switched, settled, retry }

    /// On an SBB train's Wi-Fi with a plan for another train, the user got on a different train than planned:
    /// follows the SBB train that left their boarding stop for their destination, and moves the plan over.
    /// `retry` when a request failed or the train hasn't left yet.
    private func followSBBTrain() async -> SBBCheck {
        guard let plan = journey.plan else { return .settled }
        guard let (boarding, destination) = await stopNames(of: plan) else { return .retry }
        var anchor = SBB.transitousStopID(plan.boardingStopID)
        if anchor == nil { anchor = try? await client.stations(matching: boarding).first?.id }
        let now = Date()
        guard let anchor,
              let departures = try? await client.longDistanceDepartures(near: anchor, before: now.addingTimeInterval(15 * 60), count: 40)
        else { return .retry }
        for departure in SBB.candidates(departures, now: now, joined: networkJoined).prefix(6) {
            guard let trip = try? await Transitous(tripID: departure.tripID, label: departure.displayName).fetch() else {
                if Task.isCancelled { return .retry }
                continue
            }
            guard SBB.serves(trip, from: boarding, to: destination) else { continue }
            // Already on it, e.g. after a relaunch: the plan moved over earlier.
            if TrainName.same(plan.trainName, departure.displayName) { return .settled }
            if let name = status?.trainName, TrainName.same(name, departure.displayName) { return .settled }
            // Boarded early: switch once it has left, in case the user gets off again.
            if let time = departure.time, time > Date() { return .retry }
            guard !Task.isCancelled else { return .retry }
            Notifier.post(title: strings.onOtherTrain(departure.displayName),
                          body: strings.planMoved(from: plan.trainName, to: StationName.tidy(destination)))
            journey.plan = SBB.plan(plan, on: departure.displayName, from: boarding, to: destination)
            journey.lastSnapshot = nil
            let label = [departure.displayName, departure.headsign.map { "→ \($0)" }].compactMap { $0 }.joined(separator: " ")
            quietlySetTarget(.trip(id: departure.tripID, label: label))
            restart()
            return .switched
        }
        return .settled
    }

    /// The plan's boarding stop and destination by name, from the followed train or else the planned one.
    private func stopNames(of plan: JourneyPlan) async -> (String, String)? {
        func names(in status: TrainStatus?) -> (String, String)? {
            let boarding = status?.stops.first { $0.id == plan.boardingStopID }?.name ?? plan.pendingBoarding
            let destination = status?.stops.first { $0.id == plan.destinationStopID }?.name ?? plan.pendingDestination
            guard let boarding, let destination else { return nil }
            return (boarding, destination)
        }
        if let found = names(in: status) { return found }
        return names(in: try? await Transitous(query: plan.trainName).fetch())
    }

    // MARK: - Router GPS

    /// Polls the train router's GPS while nothing or a train online is followed: on DB Regio and other trains with
    /// Icomera Wi-Fi, that's the real position and speed instead of an estimate, and tells which train it is.
    private func startRouterGPS() {
        routerGPSTask = Task { [weak self] in
            let router = Icomera()
            while !Task.isCancelled {
                guard let self, !demoMode, status?.isOnline ?? true else {
                    try? await Task.sleep(for: .seconds(5))
                    continue
                }
                // The phone's fixes come by themselves.
                if routerAnswers == false, phone.sendsPosition(at: Date()) {
                    try? await Task.sleep(for: .seconds(3))
                    continue
                }
                do {
                    ride.received(try await router.fetch(), at: Date())
                    routerAnswers = true
                    DataSaver.shared.routerAnswered(router)
                } catch ProviderError.missingResource("GPS fix") {
                    ride.answeredWithoutFix()
                    routerAnswers = true
                    DataSaver.shared.routerAnswered(router)
                } catch {
                    routerAnswers = false
                    if phone.isAlong(at: Date()) { ride.answeredWithoutFix() } else { ride.unreachable() }
                }
                checkRouterTrain()
                try? await Task.sleep(for: .seconds(ride.pollDelay))
            }
        }
    }

    // MARK: - Paired phone

    /// The phone's GPS stands in for a train router's, and the train whose Wi-Fi it's on for a portal of this Mac's own.
    private func startPhone() {
        phone.onFix = { [weak self] fix in
            guard let self, !demoMode, status?.isOnline ?? true else { return }
            ride.received(fix, at: Date())
            checkRouterTrain()
        }
        phone.onTrain = { [weak self] in
            guard let self, !demoMode, provider == nil || isOnline else { return }
            restart()
        }
        phone.start()
    }

    private func updatePhone() {
        guard !isSnapshot else { return }
        phone.want(position: !demoMode && routerAnswers == false && (status?.isOnline ?? true),
                   train: !demoMode && (provider == nil || isOnline || isOnPhonesTrain))
    }

    /// The followed train is the one picked from the router's GPS.
    private var followsPick: Bool { ride.pick != nil && manualTarget == nil && isOnline }

    /// After each poll: puts the GPS on the followed train, and drops the pick, or a train left behind, once the
    /// GPS shows the user is on another one.
    private func checkRouterTrain() {
        guard let status, status.isOnline else { return }
        let updated = withRouterGPS(status)
        if updated != status {
            self.status = updated
            if updated.speed == nil { displaySpeed = nil }
        }
        guard manualTarget == nil, isOnline, followsPick || fallbackTrain != nil else { return }
        let now = Date()
        var wrong = ride.isWrongTrain(gpsOnLine: updated.position != nil, at: now)
        // A train that runs through its own stops isn't this one; unless the user planned their trip on it.
        if followsPick, !wrong, updated.position != nil, let route = status.route, let fix = ride.freshFix(at: now),
           journey.plan.map({ TrainName.same($0.trainName, status.trainName ?? "") }) != true {
            let stops = status.stops.filter { !$0.cancelled }.compactMap(\.coordinate).map { route.projection(of: $0).along }
            wrong = ride.skipsStops(along: route.projection(of: fix.coordinate, heading: ride.heading).along, stops: stops, at: now)
        }
        guard wrong else { return }
        if followsPick { ride.reject() } else { onBoardTrain = nil }
        lost()
        restart()
    }

    /// On a train whose Wi-Fi only has GPS, follows the train running there. Needs the train moving: at a station,
    /// the GPS can't tell the trains standing there apart.
    private func followRouterTrain() async {
        guard let fix = ride.freshFix(at: Date()), let heading = ride.heading,
              manualTarget == nil, status == nil, provider == nil
        else { return }
        let train: NearbyTrain?
        do {
            train = try await client.train(at: fix, heading: heading, excluding: ride.rejected)
        } catch {
            // Ended by a restart, e.g. Reload: the next one is due right away.
            if !Task.isCancelled { ride.searchFailed(at: Date()) }
            return
        }
        guard !Task.isCancelled else { return }
        ride.searched(found: train != nil, at: Date(), savesData: DataSaver.shared.isOn)
        guard let train, manualTarget == nil, status == nil, provider == nil else { return }
        // Not a manual target: that would be remembered after leaving the train and keep a portal from taking over.
        let pick = RouterRide.Pick(tripID: train.tripID, label: train.name)
        ride.picked(pick)
        isNewlyFollowed = true
        await lookUp(pick)
    }

    private func lookUp(_ pick: RouterRide.Pick) async {
        let error = await lookUp(.trip(id: pick.tripID, label: pick.label), fallback: true)
        guard !Task.isCancelled else { return }
        if provider == nil {
            // Not a train the user asked for, so no "unreachable" for it. A network outage, a busy or broken server
            // say nothing about the train; only other failures, like its trip having ended, count against it.
            lookupMessage = nil
            if error?.isTransientNetwork == true { return }
            ride.lookupFailed()
        } else if ride.pick != pick {
            // Dropped while being looked up, e.g. the router went away meanwhile.
            provider = nil
            lost()
        } else {
            ride.lookupSucceeded()
        }
    }

    /// The router's position and speed on a train followed online, if the fix is fresh and on that train's line.
    private func withRouterGPS(_ status: TrainStatus) -> TrainStatus {
        guard status.isOnline else { return status }
        var status = status
        status.position = nil
        status.speed = nil
        guard let fix = ride.freshFix(at: Date()), isOnTrack(fix, of: status) else {
            // A moment without a fix, in a tunnel or under a station roof, doesn't put the train back where the times
            // say: it's still about where the GPS last had it.
            if !ride.isGone, let last = routerPlace, TrainName.same(last.train, status.trainName ?? ""), let route = status.route {
                return status.passingStops(at: route.projection(of: last.position, heading: last.heading).along, on: route)
            }
            return status
        }
        status.position = fix.coordinate
        status.speed = fix.speed
        // The router knows where the train is; without live data the times only say where it should be. Not while
        // waiting for this train at the boarding stop: the GPS is then from the train the user is on or just left.
        let boarding = journey.plan?.resolved(in: status).boardingStopID
        if let route = status.route, route.points.count > 1, let name = status.trainName,
           followsPick || status.waitingStop(boarding, at: Date()) == nil {
            // The smoothed heading even when slow, so a train standing on its way back stays on that leg.
            let along = route.projection(of: fix.coordinate, heading: ride.heading).along
            routerPlace = (name, fix.coordinate, ride.heading)
            status = status.passingStops(at: along, on: route)
        }
        return status
    }

    /// Whether a router fix belongs to this train: on its line, going its way, and unless the GPS picked it, near
    /// where the live times put it. Following another train from inside one with router Wi-Fi mustn't move it.
    private func isOnTrack(_ fix: Icomera.Fix, of status: TrainStatus) -> Bool {
        let picked = manualTarget == nil && ride.pick != nil
        guard let route = status.route, route.points.count > 1 else {
            guard let estimate = estimates.position(of: status, at: Date()) else { return false }
            return fix.coordinate.distance(to: estimate) < (picked ? 30 : 5)
        }
        let position = route.projection(of: fix.coordinate, heading: fix.speed >= 20 ? ride.heading : nil)
        // Long pieces are straight lines between stops where the feed has no shape.
        guard position.offset < (position.pieceLength > 2_000 ? 1.5 : 0.5) else { return false }
        if fix.speed >= 20, let heading = ride.heading, let bearing = route.bearing(at: position.along),
           abs((bearing - heading + 540).truncatingRemainder(dividingBy: 360) - 180) >= 90 {
            return false
        }
        // The live times can be well off: for the train picked from the GPS, about as far off as the search allows.
        guard let estimate = estimates.position(of: status, at: Date()) else { return picked }
        return abs(position.along - route.projection(of: estimate).along) < (picked ? 30_000 : 15_000)
    }

    private func lost() {
        lookupOutages = 0
        phone.share(nil)
        provider = nil
        status = nil
        trainPosition = nil
        landmark = nil
        displaySpeed = nil
        topSpeed = 0
        // The next train's first fix shouldn't glide from where this one was.
        marker = GPSMarker()
        gpsFilter = GPSFilter()
        routerPlace = nil
        resetForecast()
    }

    private func resetForecast() {
        forecast = ArrivalForecast()
        forecastAt = .distantPast
        if !arrivals.isEmpty { arrivals = [:] }
    }

    /// Other trains to take at the change, looked up once it comes near.
    private func updateAlternatives() {
        guard situation == .transfer, let connection = journey.plan?.connection, let destination = journey.destination else {
            return alternatives.clear()
        }
        alternatives.refresh(for: connection, to: journey.plan?.finalStop, arrival: bestArrival(at: destination) ?? now, now: now, madeUp: demoMode)
    }

    /// Works out when the train really arrives, every ten seconds while there's a live position. Off the main thread:
    /// a new line's limits, or a way around, take a moment.
    private func updateForecast() {
        guard !demoMode, let status, status.position != nil, status.speed != nil else {
            // A few minutes without GPS, e.g. in a tunnel, don't change much; after that it's too old to go by.
            if !arrivals.isEmpty, now.timeIntervalSince(forecastAt) > 180 { arrivals = [:] }
            return
        }
        guard !forecasting, now.timeIntervalSince(forecastAt) >= 10 else { return }
        forecasting = true
        forecastAt = now
        let (forecast, heading, now) = (forecast, map.heading.degrees, now)
        Task {
            let found = await forecast.update(status, heading: heading, at: now)
            forecasting = false
            // Another train meanwhile.
            guard forecast === self.forecast else { return }
            arrivals = Dictionary(found.map { ($0.stopID, $0) }) { first, _ in first }
        }
    }

    nonisolated private static func firstResponding(_ providers: [any TrainProvider]) async -> (any TrainProvider, TrainStatus)? {
        await withTaskGroup(of: (any TrainProvider, TrainStatus)?.self) { group in
            for provider in providers {
                group.addTask {
                    guard let status = try? await provider.fetch() else { return nil }
                    return (provider, status)
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    // MARK: - Display

    /// Eases the shown speed toward the reported one and ticks countdowns.
    private func startTicking() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func tick() {
        let date = Date()
        if Int(date.timeIntervalSince1970) != Int(now.timeIntervalSince1970) {
            now = date
            trips.finishIfIdle()
            // Not by the times from before a sleep or another train's Wi-Fi.
            if !sleepGap.isStale(seen: lastUpdate, at: date) { journey.remind(strings: strings) }
            // The last status may be from before the Wi-Fi went as the train pulled in.
            if let status, let lastUpdate, !demoMode { journey.notifyLateArrival(of: status, seen: lastUpdate, strings: strings) }
            // Picks up the setting being switched on and the train entering a new section without waiting for the next poll.
            if let status { estimates.prepareProfile(for: status) }
            estimates.refreshSection(for: status, at: now)
            updateForecast()
            updateAlternatives()
            updateLink()
            updatePhone()
            // The calendar only matters next to a train it can be matched with.
            if status != nil, !demoMode { calendar.refresh(now: now) } else { calendar.pause() }
        }

        // An on-board train whose portal stopped answering, e.g. after the Wi-Fi went away or a sleep: its last
        // speed and GPS fix aren't live any more. Online, router GPS updates them between polls.
        if var kept = status, !kept.isOnline, kept.speed != nil || kept.position != nil,
           let last = lastUpdate, date.timeIntervalSince(last) > 90 {
            kept.speed = nil
            kept.position = nil
            status = kept
            displaySpeed = nil
        }

        guard let target = status?.speed else { return }
        var shown = displaySpeed ?? target
        if abs(shown - target) > 20 {
            shown = target
        } else if shown < target {
            shown += 1
        } else if shown > target {
            shown -= 1
        }
        if shown != displaySpeed { displaySpeed = shown }
        if shown > topSpeed { topSpeed = shown }
    }
}

extension TrainMonitor {
    /// Measures the Wi-Fi on board, where a portal answers; not while following a train online, where the Mac is
    /// often on a regional train's Wi-Fi with a data limit, or on a phone's hotspot, nor while saving data.
    fileprivate func updateLink() {
        let onBoard = status.map { !$0.isOnline } == true && !demoMode && !isSnapshot && !isOnPhonesTrain
        // On board, or on a train followed online that's running now: not one looked up for later at home.
        let underway = status.map { status in
            status.isOnline && (status.stops.first?.departure).map { $0 <= now } == true
                && (status.stops.last?.arrival).map { $0 >= now } == true
        } == true
        DataSaver.shared.followsTrain(!demoMode && !isSnapshot && (onBoard || isOnPhonesTrain || followsPick || underway))
        link.run(onBoard && !DataSaver.shared.isOn)
        // With the portal silent, e.g. its own server down, only the measurement still knows.
        guard onBoard, var kept = status, let last = lastUpdate, now.timeIntervalSince(last) > 10,
              let reading = link.current(at: now), kept.internet?.current != reading.quality
        else { return }
        kept.internet = Internet(current: reading.quality)
        status = kept
    }
}

/// Lets the parts reach the monitor without keeping it alive.
private final class WeakBox<T: AnyObject> {
    weak var value: T?
}
