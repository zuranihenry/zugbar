import Foundation
import Testing
@testable import ZugbarCore

struct CancellationTests {
    let t0 = utc("2026-06-12T16:00:00Z")
    var t1: Date { t0.addingTimeInterval(60) }

    /// Fahrstedt → Oberwald → Erlenstedt, with the Oberwald stop cancelled when `middleCancelled` is set.
    func trip(middleCancelled: Bool, tripCancelled: Bool = false) -> Data {
        Data("""
        {"legs":[{"mode":"HIGHSPEED_RAIL","displayName":"ICE 1","cancelled":\(tripCancelled),
          "from":{"name":"Fahrstedt Hbf","stopId":"ma","departure":"2026-06-12T16:30:00Z","scheduledDeparture":"2026-06-12T16:30:00Z"},
          "intermediateStops":[{"name":"Oberwald (Main) Hbf","stopId":"mid","cancelled":\(middleCancelled),
            "arrival":"2026-06-12T17:10:00Z","scheduledArrival":"2026-06-12T17:10:00Z",
            "departure":"2026-06-12T17:15:00Z","scheduledDeparture":"2026-06-12T17:15:00Z","track":"7"}],
          "to":{"name":"Erlenstedt-Falkenbrück","stopId":"ks","arrival":"2026-06-12T18:30:00Z","scheduledArrival":"2026-06-12T18:30:00Z"}}]}
        """.utf8)
    }

    @Test func parsesCancelledStops() throws {
        let status = try Transitous.parse(trip: trip(middleCancelled: true), now: t0)
        #expect(status.stops.map(\.cancelled) == [false, true, false])
        let whole = try Transitous.parse(trip: trip(middleCancelled: false, tripCancelled: true), now: t0)
        #expect(whole.stops.filter { !$0.cancelled }.isEmpty)
    }

    @Test func nextStopSkipsCancelledStops() throws {
        let status = try Transitous.parse(trip: trip(middleCancelled: true), now: t0.addingTimeInterval(45 * 60))
        #expect(status.nextStop?.name == "Erlenstedt-Falkenbrück")
    }

    @Test func refreshPicksUpCancelledConnection() async throws {
        let data = trip(middleCancelled: true)
        let client = TransitousClient(loader: { _ in data })
        let connection = Connection(tripID: "x", name: "ICE 1", headsign: nil, station: "Oberwald (Main) Hbf",
                                    scheduledDeparture: utc("2026-06-12T17:15:00Z"), expectedDeparture: nil, track: "7")
        let refreshed = try await client.refresh(connection)
        #expect(refreshed.cancelled)
        #expect(refreshed.transfer(after: t0) == .cancelled)
    }

    @Test func destinationCancelledNotifiesOnce() throws {
        let old = try Transitous.parse(trip: trip(middleCancelled: false), now: t0)
        let new = try Transitous.parse(trip: trip(middleCancelled: true), now: t1)
        let destination = try #require(old.stops.first { $0.name == "Oberwald (Main) Hbf" })
        let plan = JourneyPlan(trainName: "ICE 1", destinationStopID: destination.id)
        let first = JourneyWatcher.events(old: old, oldConnection: nil, new: new, newConnection: nil, plan: plan)
        #expect(first == [.stopCancelled(stop: "Oberwald (Main) Hbf")])
        let again = JourneyWatcher.events(old: new, oldConnection: nil, new: new, newConnection: nil, plan: plan)
        #expect(again.isEmpty)
    }

    /// One notice, not one for each stop, and nothing about a change nobody gets to.
    @Test func cancelledTrainNotifiesOnce() throws {
        let runs = try Transitous.parse(trip: trip(middleCancelled: false), now: t0)
        let cancelled = try Transitous.parse(trip: trip(middleCancelled: true, tripCancelled: true), now: t1)
        #expect(!runs.isCancelled)
        #expect(cancelled.isCancelled)
        #expect(try !Transitous.parse(trip: trip(middleCancelled: true), now: t0).isCancelled)
        var plan = JourneyPlan(trainName: "ICE 1", boardingStopID: runs.stops[0].id, destinationStopID: runs.stops[1].id)
        // On time before, and now leaving a minute after the cancelled train would have got in.
        var late = Connection(tripID: "x", name: "RB 2", headsign: nil, station: "Oberwald (Main) Hbf",
                              scheduledDeparture: utc("2026-06-12T17:11:00Z"), expectedDeparture: utc("2026-06-12T17:30:00Z"), track: "7")
        let before = late
        late.expectedDeparture = nil
        plan.connection = late
        #expect(JourneyWatcher.events(old: runs, oldConnection: before, new: cancelled, newConnection: late, plan: plan)
            == [.trainCancelled(name: "ICE 1")])
        #expect(JourneyWatcher.events(old: cancelled, oldConnection: before, new: cancelled, newConnection: late, plan: plan).isEmpty)
        // Only where the user sits is known.
        #expect(JourneyWatcher.events(old: runs, oldConnection: nil, new: cancelled, newConnection: nil, plan: JourneyPlan(trainName: "ICE 1")).isEmpty)
    }

    /// E.g. a journey kept for later and opened after its train was cancelled.
    @Test func cancelledFromTheStart() throws {
        let cancelled = try Transitous.parse(trip: trip(middleCancelled: true, tripCancelled: true), now: t0)
        let runs = try Transitous.parse(trip: trip(middleCancelled: false), now: t0)
        let first = Connection(tripID: "1", name: "ICE 1", headsign: nil, station: runs.stops[0].name, scheduledDeparture: runs.stops[0].departure,
                               expectedDeparture: nil, track: nil, finalStop: runs.stops[1].name)
        let second = Connection(tripID: "2", name: "RB 2", headsign: nil, station: runs.stops[1].name,
                                scheduledDeparture: utc("2026-06-12T17:30:00Z"), expectedDeparture: nil, track: nil, finalStop: "Unterwald")
        var before = JourneyPlan(trainName: "ICE 0")
        before.route = [first, second]
        let made = Handover.plan(after: first, from: before, now: t0)
        var plan = made.resolved(in: cancelled)
        #expect(plan.boardingStopID == cancelled.stops[0].id)
        #expect(plan.destinationStopID == cancelled.stops[1].id)
        // Said once, also after the live data was gone for a while or the app was started again.
        let events = JourneyWatcher.events(first: cancelled, plan: plan)
        #expect(events == [.trainCancelled(name: "ICE 1")])
        #expect(plan.withoutRepeatedWarnings(events) == events)
        #expect(plan.withoutRepeatedWarnings(events).isEmpty)
        #expect(JourneyWatcher.events(first: runs, plan: plan).isEmpty)
        #expect(JourneyWatcher.events(first: cancelled, plan: JourneyPlan(trainName: "ICE 1")).isEmpty)
        // It never gets to the change, and is the one to replace.
        #expect(!Handover.isDueAfterTripEnded(plan: plan, trainName: "ICE 1", last: cancelled, now: t0))
        #expect(Handover.replacesFollowed(plan: plan, status: cancelled, now: t0))
        #expect(!Handover.replacesFollowed(plan: plan, status: runs, now: t0))
    }

    /// The same, but the train only leaves out the stop where the user gets on, or off.
    @Test func stopLeftOutFromTheStart() {
        func train(_ cancelled: Set<String>, now: Date) -> TrainStatus {
            let stops = [("a", "Astadt", 30.0), ("m", "Mstadt", 40), ("b", "Bstadt", 60), ("b2", "Bstadt", 65), ("c", "Cstadt", 90)].map { id, name, minute in
                Stop(id: id, name: name, scheduledArrival: t0.addingTimeInterval(minute * 60), scheduledDeparture: t0.addingTimeInterval(minute * 60),
                     passed: t0.addingTimeInterval(minute * 60) < now, cancelled: cancelled.contains(id))
            }
            return TrainStatus(provider: "Transitous", trainName: "RB 1", stops: stops)
        }
        var kept = JourneyPlan(trainName: "RB 1")
        kept.pendingBoarding = "Astadt"
        kept.pendingDestination = "Bstadt"
        kept.connection = Connection(tripID: "2", name: "RE 5", headsign: nil, station: "Bstadt",
                                     scheduledDeparture: t0.addingTimeInterval(80 * 60), expectedDeparture: nil, track: nil)
        for (left, stop) in [(["a"], "Astadt"), (["b", "b2"], "Bstadt")] as [(Set<String>, String)] {
            let status = train(left, now: t0)
            var plan = kept.resolved(in: status)
            #expect(plan.boardingStopID == "a")
            #expect(plan.destinationStopID == "b")
            #expect(Handover.replacesFollowed(plan: plan, status: status, now: t0))
            // Said once, also after the app was started again.
            let events = JourneyWatcher.events(first: status, plan: plan)
            #expect(events == [.stopCancelled(stop: stop)])
            #expect(plan.withoutRepeatedWarnings(events) == events)
            #expect(plan.withoutRepeatedWarnings(events).isEmpty)
            // On board already.
            let later = t0.addingTimeInterval(35 * 60)
            #expect(JourneyWatcher.events(first: train(left, now: later), plan: plan).isEmpty == (stop == "Astadt"))
        }
        // It calls at the other one of that name.
        #expect(kept.resolved(in: train(["b"], now: t0)).destinationStopID == "b2")
        #expect(JourneyWatcher.events(first: train(["m"], now: t0), plan: kept.resolved(in: train(["m"], now: t0))).isEmpty)
    }

    /// The train goes, but not from where the user waits, or not to the change.
    @Test func theTrainThatLeavesOutTheStopIsReplaced() {
        let now = utc("2026-06-12T17:00:00Z")
        func train(from: Bool = true, to: Bool = true) -> TrainStatus {
            TrainStatus(provider: "Transitous", trainName: "ICE 1", stops: [
                Stop(id: "a", name: "Astadt", scheduledDeparture: now.addingTimeInterval(20 * 60), cancelled: !from),
                Stop(id: "m", name: "Mstadt", scheduledArrival: now.addingTimeInterval(40 * 60)),
                Stop(id: "b", name: "Bstadt", scheduledArrival: now.addingTimeInterval(60 * 60), cancelled: !to),
            ])
        }
        let connection = Connection(tripID: "2", name: "RE 5", headsign: nil, station: "Bstadt",
                                    scheduledDeparture: now.addingTimeInterval(70 * 60), expectedDeparture: nil, track: nil)
        let plan = JourneyPlan(trainName: "ICE 1", boardingStopID: "a", destinationStopID: "b", connection: connection)
        #expect(!Handover.replacesFollowed(plan: plan, status: train(), now: now))
        #expect(Handover.replacesFollowed(plan: plan, status: train(from: false), now: now))
        #expect(Handover.replacesFollowed(plan: plan, status: train(to: false), now: now))
        // On the way already, the connection is what's left to change.
        #expect(!Handover.replacesFollowed(plan: plan, status: train(to: false), now: now.addingTimeInterval(30 * 60)))
        #expect(!Handover.replacesFollowed(plan: plan, status: nil, now: now))
        #expect(Handover.replacesFollowed(plan: JourneyPlan(trainName: "ICE 1"), status: train(), now: now))
    }

    @Test func noChangeFromAStopTheTrainDoesntReach() throws {
        let runs = try Transitous.parse(trip: trip(middleCancelled: false), now: t0)
        let leftOut = try Transitous.parse(trip: trip(middleCancelled: true), now: t0)
        let connection = Connection(tripID: "x", name: "RB 2", headsign: nil, station: "Oberwald (Main) Hbf",
                                    scheduledDeparture: utc("2026-06-12T17:11:00Z"), expectedDeparture: nil, track: "7")
        var waiting = connection
        waiting.expectedDeparture = utc("2026-06-12T17:30:00Z")
        let plan = JourneyPlan(trainName: "ICE 1", destinationStopID: runs.stops[1].id, connection: connection)
        #expect(JourneyWatcher.events(old: runs, oldConnection: connection, new: leftOut, newConnection: connection, plan: plan)
            == [.stopCancelled(stop: "Oberwald (Main) Hbf")])
        let near = utc("2026-06-12T17:05:00Z")
        #expect(Situation.of(runs, plan: plan, onBoard: true, now: near) == .transfer)
        #expect(Situation.of(leftOut, plan: plan, onBoard: true, now: near) == .onBoard)
    }
}

struct SavedSettingsTests {
    @Test func oldSettingsKeepTheirValues() throws {
        let saved = Data(#"{"arrivalReminders":[30],"delayThreshold":5,"trackChanges":false,"connectionAlerts":true}"#.utf8)
        let settings = try JSONDecoder().decode(NotificationSettings.self, from: saved)
        #expect(settings.arrivalReminders == [30])
        #expect(settings.delayThreshold == 5)
        #expect(!settings.trackChanges)
        #expect(settings.departureReminders == NotificationSettings().departureReminders)
    }
}

struct UpdateTests {
    @Test func comparesVersions() {
        #expect(Release.isVersion("1.10.0", newerThan: "1.9.2"))
        #expect(Release.isVersion("1.1.3", newerThan: "1.1.2"))
        #expect(Release.isVersion("2", newerThan: "1.9"))
        #expect(!Release.isVersion("1.1.2", newerThan: "1.1.2"))
        #expect(!Release.isVersion("1.1", newerThan: "1.1.0"))
        #expect(!Release.isVersion("1.0.9", newerThan: "1.1.0"))
    }

    @Test func parsesLatestRelease() throws {
        let json = Data(#"{"tag_name":"v1.2.0","html_url":"https://github.com/zuranihenry/zugbar/releases/tag/v1.2.0"}"#.utf8)
        let release = try Release.parse(json)
        #expect(release.version == "1.2.0")
        #expect(release.url.absoluteString.hasSuffix("/v1.2.0"))
    }
}

struct HistoryPruningTests {
    @Test func dropsItemsUnusedForNinetyDays() {
        var history = TrainHistory()
        let start = utc("2026-01-01T08:00:00Z")
        history.record(.train("ICE 1"), at: start)
        history.record(.train("ICE 2"), at: start.addingTimeInterval(100 * 86_400))
        #expect(history.suggestions(at: start.addingTimeInterval(100 * 86_400)) == [.train("ICE 2")])
        #expect(history == {
            var expected = TrainHistory()
            expected.record(.train("ICE 2"), at: start.addingTimeInterval(100 * 86_400))
            return expected
        }())
    }
}

struct EstimatedMenuTitleTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func showsEstimateOnlyWithoutLiveSpeed() {
        let stop = Stop(id: "a", name: "Lorraine TGV", expectedArrival: now.addingTimeInterval(402))
        let status = TrainStatus(provider: "Transitous", stops: [stop], nextStopID: "a")
        let title = { (live: Int?, options: MenuTitleOptions) in
            MenuTitle.make(status: status, displaySpeed: live, isTopSpeed: false, now: now, options: options, estimatedSpeed: 287)
        }
        #expect(title(nil, .init()) == "≈ 287 km/h · → Lorraine TGV 6:42")
        #expect(title(250, .init()) == "250 km/h · → Lorraine TGV 6:42")
        #expect(title(nil, .init(showEstimate: false)) == "→ Lorraine TGV 6:42")
        #expect(title(nil, .init(showSpeed: false)) == "→ Lorraine TGV 6:42")
    }
}
