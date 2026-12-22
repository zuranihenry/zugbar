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
