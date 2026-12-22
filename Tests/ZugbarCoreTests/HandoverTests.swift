import Foundation
import Testing
@testable import ZugbarCore

struct HandoverTests {
    let now = utc("2026-06-12T16:00:00Z")

    func minutes(_ value: Double) -> Date { now.addingTimeInterval(value * 60) }

    var connection: Connection {
        Connection(
            tripID: "20260612_RE1", name: "RE 1", headsign: "Regensburg Hbf", station: "Nürnberg Hbf",
            scheduledDeparture: minutes(10), expectedDeparture: nil, track: "12",
            finalStop: "Regensburg Hbf", finalArrival: minutes(70)
        )
    }

    func ice(name: String = "ICE 1356", arrival: Date, passed: Bool = false, cancelled: Bool = false) -> TrainStatus {
        TrainStatus(provider: "DB", trainName: name, stops: [
            Stop(id: "erl", name: "Erlangen", scheduledDeparture: minutes(-20), passed: true),
            Stop(id: "nbg", name: "Nürnberg Hbf", scheduledArrival: arrival, passed: passed, cancelled: cancelled),
            Stop(id: "muc", name: "München Hbf", scheduledArrival: minutes(60)),
        ])
    }

    var plan: JourneyPlan { JourneyPlan(trainName: "ICE 1356", destinationStopID: "nbg", connection: connection) }

    @Test func dueOnceTheTrainArrivesAtTheDestination() {
        #expect(!Handover.isDue(plan: plan, status: ice(arrival: minutes(1)), now: now))
        #expect(Handover.isDue(plan: plan, status: ice(arrival: now), now: now))
        #expect(Handover.isDue(plan: plan, status: ice(arrival: minutes(5), passed: true), now: now))
    }

    @Test func leewayCountsAnArrivalThatIsAboutToHappen() {
        #expect(Handover.isDue(plan: plan, status: ice(arrival: minutes(2)), now: now, leeway: 3 * 60))
        #expect(!Handover.isDue(plan: plan, status: ice(arrival: minutes(10)), now: now, leeway: 3 * 60))
    }

    @Test func notDueWithoutConnectionOrForAnotherTrain() {
        var withoutConnection = plan
        withoutConnection.connection = nil
        #expect(!Handover.isDue(plan: withoutConnection, status: ice(arrival: now), now: now))
        #expect(!Handover.isDue(plan: plan, status: ice(name: "ICE 599", arrival: now), now: now))
        #expect(!Handover.isDue(plan: nil, status: ice(arrival: now), now: now))
        #expect(!Handover.isDue(plan: plan, status: nil, now: now))
    }

    @Test func notDueWhenTheDestinationIsCancelled() {
        #expect(!Handover.isDue(plan: plan, status: ice(arrival: now, cancelled: true), now: now))
    }

    @Test func onBoardTrainStillOnItsWayInIsntLeftYet() {
        let station = Coordinate(latitude: 49.0, longitude: 11.0)
        func onBoard(speed: Int?, kmOut: Double?, passed: Bool = false, provider: String = "DB") -> TrainStatus {
            var status = ice(arrival: minutes(-1), passed: passed)
            status.provider = provider
            status.stops[1].coordinate = station
            status.speed = speed
            status.position = kmOut.map { Coordinate(latitude: 49.0 + $0 / 111.2, longitude: 11.0) }
            return status
        }
        // Held at a signal, or still running in after the portal's arrival time.
        #expect(Handover.isStillApproaching(plan: plan, status: onBoard(speed: 0, kmOut: 3)))
        #expect(Handover.isStillApproaching(plan: plan, status: onBoard(speed: 60, kmOut: nil)))
        // Standing at the platform, or nothing to tell: the clock decides.
        #expect(!Handover.isStillApproaching(plan: plan, status: onBoard(speed: 0, kmOut: 0.3)))
        #expect(!Handover.isStillApproaching(plan: plan, status: onBoard(speed: nil, kmOut: nil)))
        // Through the station already, or followed online, where the router's GPS says it instead.
        #expect(!Handover.isStillApproaching(plan: plan, status: onBoard(speed: 60, kmOut: 3, passed: true)))
        #expect(!Handover.isStillApproaching(plan: plan, status: onBoard(speed: 60, kmOut: 3, provider: "Transitous")))
        #expect(!Handover.isStillApproaching(plan: nil, status: onBoard(speed: 60, kmOut: 3)))
    }

    @Test func otherSpellingOfTheTrainStillCounts() {
        #expect(Handover.isDue(plan: plan, status: ice(name: "ICE1356", arrival: now), now: now))
    }

    @Test func connectionThatLeftLongAgoIsNotFollowed() {
        // A plan from yesterday comes back when the same train number runs again.
        let tomorrow = now.addingTimeInterval(24 * 60 * 60)
        #expect(!Handover.isDue(plan: plan, status: ice(arrival: tomorrow), now: tomorrow))
        #expect(!Handover.isDueAfterTripEnded(plan: plan, trainName: "ICE 1356", last: nil, now: tomorrow))
    }

    @Test func connectionStillUnderwayIsFollowedAfterAWake() {
        // Closed on the ICE, opened on the RE 80 minutes after it left: it's still 40 minutes from its last stop.
        var long = plan
        long.connection?.finalArrival = minutes(130)
        let woken = minutes(90)
        #expect(Handover.isDue(plan: long, status: ice(arrival: minutes(5)), now: woken))
        #expect(Handover.isDueAfterTripEnded(plan: long, trainName: "ICE 1356", last: nil, now: woken))
        // Once it got there, it's over.
        #expect(!Handover.isDue(plan: long, status: ice(arrival: minutes(5)), now: minutes(135)))
        // Without an arrival time, an hour after leaving is as long as it counts.
        var noArrival = long
        noArrival.connection?.finalArrival = nil
        #expect(!Handover.isDue(plan: noArrival, status: ice(arrival: minutes(5)), now: woken))
        #expect(Handover.isDue(plan: noArrival, status: ice(arrival: minutes(5)), now: minutes(60)))
    }

    @Test func dueAfterTheFollowedTripEnded() {
        #expect(Handover.isDueAfterTripEnded(plan: plan, trainName: "ICE 1356", last: nil, now: now))
        #expect(Handover.isDueAfterTripEnded(plan: plan, trainName: "ICE 1356 → München Hbf", last: nil, now: now))
        #expect(!Handover.isDueAfterTripEnded(plan: plan, trainName: "RE 1", last: nil, now: now))
        #expect(!Handover.isDueAfterTripEnded(plan: plan, trainName: nil, last: nil, now: now))
        #expect(Handover.isDueAfterTripEnded(plan: plan, trainName: "ICE 1356", last: ice(arrival: now), now: now))
        // It never got to the change.
        #expect(!Handover.isDueAfterTripEnded(plan: plan, trainName: "ICE 1356", last: ice(arrival: now, cancelled: true), now: now))
    }

    @Test func followsTransitousConnectionsByTrip() {
        #expect(Handover.target(for: connection) == .trip(id: "20260612_RE1", label: "RE 1 → Regensburg Hbf"))
    }

    @Test func followsPortalConnectionsByName() {
        var portal = connection
        portal.tripID = "iceportal:8000284:ICE 1001"
        portal.name = "ICE 1001"
        portal.portalStationID = "8000284_00"
        #expect(Handover.target(for: portal) == .name("ICE 1001"))
    }

    @Test func newPlanCarriesOverTheConnectionsStops() {
        let next = Handover.plan(after: connection)
        #expect(next.trainName == "RE 1")
        #expect(next.connection == nil)
        #expect(next.pendingBoarding == "Nürnberg Hbf")
        #expect(next.pendingDestination == "Regensburg Hbf")
    }

    @Test func pendingStopsResolveAgainstTheNewTrain() {
        let regional = TrainStatus(provider: "Transitous", trainName: "RE 1", stops: [
            Stop(id: "0-fue", name: "Fürth Hbf"),
            Stop(id: "1-nbg", name: "Nürnberg Hauptbahnhof"),
            Stop(id: "2-nm", name: "Neumarkt (Oberpf)"),
            Stop(id: "3-rbg", name: "Regensburg Hbf"),
        ])
        let resolved = Handover.plan(after: connection).resolved(in: regional)
        #expect(resolved.boardingStopID == "1-nbg")
        #expect(resolved.destinationStopID == "3-rbg")
        #expect(resolved.pendingBoarding == nil)
        #expect(resolved.pendingDestination == nil)
    }

    @Test func destinationMustComeAfterBoarding() {
        // A train running the other way passes the final stop first.
        let opposite = TrainStatus(provider: "Transitous", trainName: "RE 1", stops: [
            Stop(id: "0-rbg", name: "Regensburg Hbf"),
            Stop(id: "1-nbg", name: "Nürnberg Hbf"),
        ])
        let resolved = Handover.plan(after: connection).resolved(in: opposite)
        #expect(resolved.boardingStopID == "1-nbg")
        #expect(resolved.destinationStopID == nil)
        #expect(resolved.pendingDestination == "Regensburg Hbf")
    }

    @Test func resolvingTakesOverThePortalsSpelling() {
        var plan = Handover.plan(after: connection)
        plan.trainName = "ICE 1001"
        let portal = TrainStatus(provider: "DB", trainName: "ICE1001", stops: [])
        #expect(plan.resolved(in: portal).trainName == "ICE1001")
    }

    @Test func plansSavedWithPlatformIDsFindTheirStations() {
        let stops = ["0-de:1:100", "1-de:1:200", "2-de:1:300"].map { Stop(id: $0, name: $0, passed: false) }
        let status = TrainStatus(provider: "Transitous", trainName: "RE 7", stops: stops)
        let plan = JourneyPlan(trainName: "RE 7", boardingStopID: "0-de:1:100:1:2", destinationStopID: "2-de:1:300:9:1")
        let resolved = plan.resolved(in: status)
        #expect(resolved.boardingStopID == "0-de:1:100")
        #expect(resolved.destinationStopID == "2-de:1:300")
        // Another station starting alike isn't the same one.
        #expect(JourneyPlan(trainName: "RE 7", destinationStopID: "2-de:1:3000").resolved(in: status).destinationStopID == "2-de:1:3000")
    }

    @Test func fallbackLastsUntilAQuarterHourAfterTheLastStop() {
        #expect(Handover.fallbackDeadline(for: ice(arrival: minutes(5)), now: now) == minutes(75))
        let unknown = TrainStatus(provider: "DB", trainName: "ICE 1356", stops: [])
        #expect(Handover.fallbackDeadline(for: unknown, now: now) == minutes(60))
    }

    func run(arrivingAtB arrival: Date, cancelled: Bool = false) -> TrainStatus {
        TrainStatus(provider: "DB", trainName: "ICE 901", stops: [
            Stop(id: "a", name: "A", scheduledDeparture: minutes(-30), passed: true),
            Stop(id: "b", name: "B", scheduledArrival: arrival, cancelled: cancelled),
            Stop(id: "c", name: "C", scheduledArrival: minutes(60)),
        ])
    }

    @Test func fallbackEndsAQuarterHourAfterTheDestination() {
        // No connection: the destination alone says where the user gets off.
        let toB = JourneyPlan(trainName: "ICE 901", destinationStopID: "b")
        #expect(Handover.fallbackDeadline(for: run(arrivingAtB: minutes(5)), plan: toB, now: now) == minutes(20))
        #expect(Handover.fallbackDeadline(for: run(arrivingAtB: minutes(5)), plan: nil, now: now) == minutes(75))
        let otherTrain = JourneyPlan(trainName: "ICE 902", destinationStopID: "b")
        #expect(Handover.fallbackDeadline(for: run(arrivingAtB: minutes(5)), plan: otherTrain, now: now) == minutes(75))
        let elsewhere = JourneyPlan(trainName: "ICE 901", destinationStopID: "x")
        #expect(Handover.fallbackDeadline(for: run(arrivingAtB: minutes(5)), plan: elsewhere, now: now) == minutes(75))
        #expect(Handover.fallbackDeadline(for: run(arrivingAtB: minutes(5), cancelled: true), plan: toB, now: now) == minutes(75))
    }

    /// Its portal went away before it got late, and then the Wi-Fi drops for a moment.
    @Test func aLateTrainSeenOnlineIsFollowedForLonger() {
        let toB = JourneyPlan(trainName: "ICE 901", destinationStopID: "b")
        let late = Handover.fallbackDeadline(minutes(20), seenOnline: run(arrivingAtB: minutes(35)), plan: toB, now: now)
        #expect(late == minutes(50))
        // By the timetable again, its delay unknown.
        #expect(Handover.fallbackDeadline(late, seenOnline: run(arrivingAtB: minutes(5)), plan: toB, now: now) == minutes(50))
        #expect(Handover.fallbackDeadline(minutes(20), seenOnline: run(arrivingAtB: minutes(35)), plan: nil, now: now) == minutes(75))
        // Without times it doesn't go on for ever.
        let unknown = TrainStatus(provider: "Transitous", trainName: "ICE 901", stops: [])
        #expect(Handover.fallbackDeadline(minutes(20), seenOnline: unknown, plan: toB, now: now) == minutes(20))
    }

    @Test func trainPickedFromRouterGPSEndsAtTheDestination() {
        // Picked from the router's GPS, with a destination set: once the router is gone, it's followed only that far.
        var status = run(arrivingAtB: minutes(5))
        status.provider = "Transitous"
        let toB = JourneyPlan(trainName: "ICE 901", destinationStopID: "b")
        var ride = RouterRide()
        ride.picked(.init(tripID: "t1", label: "ICE 901"))
        ride.followed(until: Handover.fallbackDeadline(for: status, plan: toB, now: now))
        for _ in 0..<4 { ride.unreachable() }
        #expect(ride.pickToFollow(at: minutes(19)) != nil)
        #expect(ride.pickToFollow(at: minutes(21)) == nil)
    }

    @Test func trainFollowedOnlineStaysUpThroughADeadZone() {
        var online = run(arrivingAtB: minutes(5))
        online.provider = "Transitous"
        let limit = Handover.outageLimit
        // A short outage keeps any train up; a failure that wasn't the network doesn't.
        #expect(Handover.staysUp(online, outages: 1, now: now))
        #expect(!Handover.staysUp(online, outages: 0, now: now))
        // Past the limit, while its trip runs: until a quarter of an hour after its last stop, or the destination.
        #expect(Handover.staysUp(online, outages: limit + 40, now: minutes(70)))
        #expect(!Handover.staysUp(online, outages: limit + 40, now: minutes(76)))
        let toB = JourneyPlan(trainName: "ICE 901", destinationStopID: "b")
        #expect(Handover.staysUp(online, outages: limit, plan: toB, now: minutes(15)))
        #expect(!Handover.staysUp(online, outages: limit, plan: toB, now: minutes(21)))
        // Without times there's no telling how long it runs; an on-board train's portal has its own fallback.
        let noTimes = TrainStatus(provider: "Transitous", trainName: "ICE 901", stops: [])
        #expect(!Handover.staysUp(noTimes, outages: limit, now: now))
        #expect(!Handover.staysUp(run(arrivingAtB: minutes(5)), outages: limit, now: now))
        #expect(!Handover.staysUp(nil, outages: limit, now: now))
        #expect(Handover.staysUp(nil, outages: limit - 1, now: now))
    }

    @Test func reachedTheDestinationWithoutAConnection() {
        let toB = JourneyPlan(trainName: "ICE 901", destinationStopID: "b")
        #expect(Handover.hasReached(plan: toB, status: run(arrivingAtB: minutes(-20)), now: now, grace: 15 * 60))
        #expect(!Handover.hasReached(plan: toB, status: run(arrivingAtB: minutes(-5)), now: now, grace: 15 * 60))
        #expect(!Handover.hasReached(plan: toB, status: run(arrivingAtB: minutes(-20), cancelled: true), now: now, grace: 15 * 60))
        let otherTrain = JourneyPlan(trainName: "ICE 902", destinationStopID: "b")
        #expect(!Handover.hasReached(plan: otherTrain, status: run(arrivingAtB: minutes(-20)), now: now, grace: 15 * 60))
        #expect(!Handover.hasReached(plan: nil, status: run(arrivingAtB: minutes(-20)), now: now, grace: 15 * 60))
    }

    /// Known by the timetable alone, a train can be well late: one the user chose isn't given up after a quarter of an hour.
    @Test func aChosenTrainWithoutLiveDataGetsLonger() {
        let toB = JourneyPlan(trainName: "ICE 901", boardingStopID: "a", destinationStopID: "b")
        func isOver(arrived: Double, live: Bool?, chosen: Bool) -> Bool {
            var status = run(arrivingAtB: minutes(-arrived))
            status.hasLiveData = live
            return Handover.hasReached(plan: toB, status: status, now: now, grace: Handover.arrivalGrace(for: status, isChosen: chosen))
        }
        #expect(isOver(arrived: 16, live: true, chosen: true))
        #expect(isOver(arrived: 16, live: nil, chosen: true))
        #expect(!isOver(arrived: 40, live: false, chosen: true))
        #expect(isOver(arrived: 61, live: false, chosen: true))
        #expect(isOver(arrived: 16, live: false, chosen: false))
    }

    /// Chosen again past the destination, it's not to get there.
    @Test func chosenOnlyAfterItArrived() {
        let toB = JourneyPlan(trainName: "ICE 901", boardingStopID: "a", destinationStopID: "b")
        let status = run(arrivingAtB: minutes(-20))
        #expect(Handover.isChosenAfterArrival(minutes(-5), plan: toB, status: status))
        #expect(!Handover.isChosenAfterArrival(minutes(-60), plan: toB, status: status))
        #expect(!Handover.isChosenAfterArrival(nil, plan: toB, status: status))
        #expect(!Handover.isChosenAfterArrival(minutes(-5), plan: nil, status: status))
        #expect(!Handover.isChosenAfterArrival(minutes(-5), plan: JourneyPlan(trainName: "ICE 901", boardingStopID: "a"), status: status))
    }

    /// Opened after the journey, the laptop goes on to its last train, which is over as well.
    @Test func changedToOnlyAfterItArrived() {
        var plan = JourneyPlan(trainName: "ICE 901", boardingStopID: "a", destinationStopID: "b")
        plan.updated = minutes(-5)
        #expect(!Handover.isChosenAfterArrival(minutes(-5), plan: plan, status: run(arrivingAtB: minutes(-20))))
        // Planned before, then chosen to see how it goes on.
        plan.updated = minutes(-90)
        #expect(Handover.isChosenAfterArrival(minutes(-5), plan: plan, status: run(arrivingAtB: minutes(-20))))
    }

    /// The S 3, at Bstadt `minute` minutes from now by the timetable, `late` minutes late; the other way from Cstadt.
    func s3(_ name: String = "S 3", atB minute: Double, late: Double = 0, back: Bool = false) -> TrainStatus {
        func stop(_ id: String, _ station: String, _ time: Double) -> Stop {
            Stop(id: id, name: station, scheduledArrival: minutes(time), expectedArrival: minutes(time + late),
                 scheduledDeparture: minutes(time), expectedDeparture: minutes(time + late))
        }
        let ends = [stop("a", "Astadt", minute + (back ? 20 : -20)), stop("c", "Cstadt", minute + (back ? -20 : 20))]
        let between = stop("b", "Bstadt", minute)
        return TrainStatus(provider: "Transitous", trainName: name,
                           stops: back ? [ends[1], between, ends[0]] : [ends[0], between, ends[1]])
    }

    func toB(on status: TrainStatus, boarding: String? = nil) -> JourneyPlan {
        var plan = JourneyPlan(trainName: "S 3", boardingStopID: boarding, destinationStopID: "b")
        plan.noteArrival(in: status)
        return plan
    }

    /// Out on the S 3, got off at Bstadt, and back on it: that's known by the same name.
    @Test func theWayBackOnTheSameLineIsAnotherRide() {
        for arrival in [-120.0, -7, 2] {
            let out = toB(on: s3(atB: arrival), boarding: "a")
            #expect(Handover.isNewRide(s3(atB: 6, back: true), plan: out, now: now) == true, "in at \(arrival)")
            #expect(!Handover.isNewRide(s3("S 4", atB: 6, back: true), plan: out, now: now))
        }
        #expect(!Handover.isNewRide(s3(atB: 6, back: true), plan: nil, now: now))
        // The first one was late.
        #expect(Handover.isNewRide(s3(atB: 6, back: true), plan: toB(on: s3(atB: -10, late: 9)), now: now))
        // On with the next one.
        #expect(Handover.isNewRide(s3(atB: 4), plan: toB(on: s3(atB: -7), boarding: "a"), now: now))
        // Still on the way: another one to the same place.
        #expect(!Handover.isNewRide(s3(atB: 20), plan: toB(on: s3(atB: 10)), now: now))
        #expect(!Handover.isNewRide(s3(atB: 6, back: true), plan: JourneyPlan(trainName: "S 3", destinationStopID: "b"), now: now))
        // Still to change there.
        var changing = toB(on: s3(atB: -120))
        changing.connection = connection
        #expect(!Handover.isNewRide(s3(atB: 6, back: true), plan: changing, now: now))
    }

    /// Nothing got through for a while, and the user chooses the train again: it's in much later than was known.
    @Test func theLateTrainChosenAgainIsTheSameRide() {
        let known = toB(on: s3(atB: -18))
        #expect(!Handover.isNewRide(s3(atB: -18, late: 35), plan: known, now: now))
        #expect(!Handover.isNewRide(s3(atB: -18, late: 35), plan: known, now: minutes(-10)))
    }

    /// Missed, and the next one is taken from the same stop.
    @Test func theNextTrainInsteadOfAMissedOneKeepsThePlan() {
        #expect(!Handover.isNewRide(s3(atB: 25), plan: toB(on: s3(atB: -5), boarding: "a"), now: now))
    }

    /// Saved by an older version, or the train doesn't call there: by the time since the arrival.
    @Test func withoutTheTimetableTheRideIsOverAfterAWhile() {
        var plan = JourneyPlan(trainName: "S 3", destinationStopID: "b")
        plan.trainArrival = minutes(-10)
        #expect(!Handover.isNewRide(s3(atB: 4), plan: plan, now: now))
        plan.trainArrival = minutes(-20)
        #expect(Handover.isNewRide(s3(atB: 4), plan: plan, now: now))
    }

    /// What was known of the connection is minutes old when the train gets in: it's asked about once more.
    @Test func aConnectionIsAskedAboutBeforeItsCalledMissed() async throws {
        let start = now
        @Sendable func time(_ minutes: Double) -> String { start.addingTimeInterval(minutes * 60).formatted(.iso8601) }
        var known = Connection(tripID: "t", name: "RE 1", headsign: nil, station: "Astadt Hbf", scheduledDeparture: minutes(-5),
                               expectedDeparture: nil, track: "3", finalStop: "Bstadt Hbf", finalArrival: minutes(70))
        #expect(Handover.needsReplacement(known, arrival: now))

        /// `leaves`: when the connection really does; `offline`: the path that doesn't get through.
        func resolve(leaves: Double?, cancelled: Bool = false, live: Bool = true, offline: String? = nil, _ connection: Connection) async -> (LostConnection, [String]) {
            let asked = PathLog()
            let client = TransitousClient { url in
                await asked.add(url.lastPathComponent)
                if url.lastPathComponent == offline { throw URLError(.notConnectedToInternet) }
                switch url.lastPathComponent {
                case "trip":
                    guard let leaves else { throw ProviderError.badStatus(404) }
                    return Data("""
                    {"legs":[{"mode":"REGIONAL_RAIL","displayName":"RE 1","cancelled":\(cancelled),"realTime":\(live),
                      "from":{"name":"Astadt Hbf","stopId":"n","departure":"\(time(leaves))",
                              "scheduledDeparture":"\(time(-5))"},
                      "to":{"name":"Bstadt Hbf","stopId":"r","arrival":"\(time(70))"}}]}
                    """.utf8)
                case "geocode": return Data(#"[{"type":"STOP","id":"x","name":"X","modes":["REGIONAL_RAIL"]}]"#.utf8)
                case "plan":
                    return Data("""
                    {"itineraries":[{"legs":[{"mode":"REGIONAL_RAIL","tripId":"later","displayName":"RE 3",
                      "from":{"name":"X","departure":"\(time(30))"},
                      "to":{"name":"Y","arrival":"\(time(90))"}}]}]}
                    """.utf8)
                default: throw ProviderError.badStatus(404)
                }
            }
            let found = await client.resolve(connection, arrival: now, to: nil)
            return (found, await asked.paths)
        }

        // It waited.
        guard case (.catchable(let waiting), let asked) = await resolve(leaves: 3, known) else { return #expect(Bool(false)) }
        #expect(waiting.departure == minutes(3))
        #expect(asked == ["trip"])
        // Gone, cancelled, or its trip isn't known any more.
        for (leaves, cancelled) in [(-4.0 as Double?, false), (3, true), (nil, false)] {
            guard case (.replaced(let next), _) = await resolve(leaves: leaves, cancelled: cancelled, known) else { return #expect(Bool(false)) }
            #expect(next.map(\.name) == ["RE 3"])
            #expect(next[0].station == "Astadt Hbf")
        }
        // Known to be cancelled, it runs again by live data only.
        var cancelled = known
        cancelled.cancelled = true
        guard case (.catchable, _) = await resolve(leaves: 3, cancelled) else { return #expect(Bool(false)) }
        guard case (.replaced, _) = await resolve(leaves: 3, live: false, cancelled) else { return #expect(Bool(false)) }
        // Without network nothing is said about it, whichever question fails.
        #expect(await resolve(leaves: 3, offline: "trip", known).0 == .noNetwork)
        #expect(await resolve(leaves: -4, offline: "plan", known).0 == .noNetwork)
        // One that was shared has no trip yet.
        known.portalStationID = "shared"
        #expect(await !resolve(leaves: 3, known).1.contains("trip"))
    }

    /// The next train of that name, or tomorrow's, isn't the one a plan or a typed name was meant for.
    @Test func whatBelongsToARideGoesWithIt() {
        func hours(_ value: Double) -> Date { minutes(value * 60) }
        var ridden = plan
        ridden.updated = hours(-1)
        ridden.plannedArrival = minutes(-10)
        ridden.boarded = now
        // The connection gets in at an hour past.
        #expect(!ridden.isOver(at: hours(5)))
        #expect(!ridden.isOver(at: hours(7)))
        #expect(ridden.isOver(at: hours(8)))
        // Planned ahead for the day after.
        var ahead = ridden
        ahead.plannedArrival = hours(30)
        #expect(!ahead.isOver(at: hours(20)))
        // Set again while the train is hours late.
        ridden.updated = hours(7)
        #expect(!ridden.isOver(at: hours(8)))
        // With no end known, it goes by when it was set.
        var seated = JourneyPlan(trainName: "ICE 1356")
        seated.seat = Seat(coach: "7")
        #expect(!seated.isOver(at: hours(48)))
        seated.updated = now
        #expect(!seated.isOver(at: hours(17)))
        #expect(seated.isOver(at: hours(19)))
    }

    @Test func aLaterTrainIsOneStillToCome() {
        #expect(Handover.laterThan(connection, now: now) == minutes(11))
        #expect(Handover.laterThan(connection, now: minutes(60)) == minutes(60))
    }

    /// The plan lasts as long as the train followed now, however late or long after the journey first planned.
    @Test func aPlanLastsUntilItsTrainIsIn() {
        func hours(_ value: Double) -> Date { minutes(value * 60) }
        // Missed in the evening, and the next train leaves in the morning.
        var missed = JourneyPlan(trainName: "RE 1", destinationStopID: "b")
        missed.plannedArrival = hours(2)
        missed.updated = now
        var early = connection
        early.scheduledDeparture = hours(9)
        early.finalArrival = hours(11)
        let morning = Handover.plan(after: early, from: missed, now: now)
        #expect(morning.plannedArrival == hours(2))
        #expect(!morning.isOver(at: hours(8.7)))
        #expect(morning.isOver(at: hours(18)))
        // Hours late.
        missed.noteArrival(in: TrainStatus(provider: "", trainName: "RE 1", stops: [
            Stop(id: "b", name: "Bstadt", scheduledArrival: hours(2), expectedArrival: hours(8.5)),
            Stop(id: "c", name: "Cstadt", scheduledArrival: hours(3), expectedArrival: hours(9.5)),
        ]))
        #expect(missed.trainArrival == hours(8.5))
        #expect(!missed.isOver(at: hours(8.4)))
        // On a night train with only a seat: until its last stop. A moment without stops changes nothing.
        var night = JourneyPlan(trainName: "NJ 2")
        night.updated = now
        night.boarded = hours(0.5)
        #expect(night.isOver(at: hours(11)))
        night.noteArrival(in: TrainStatus(provider: "", trainName: "NJ 2", stops: [Stop(id: "z", name: "Zstadt", scheduledArrival: hours(12))]))
        night.noteArrival(in: TrainStatus(provider: "", trainName: "NJ 2"))
        #expect(!night.isOver(at: hours(11)))
    }

    @Test func aTrainChosenByNameIsMeantForThatDay() {
        let name = Handover.Target.name("ICE 1356"), trip = Handover.Target.trip(id: "t", label: "ICE 1356")
        #expect(!name.isOver(chosen: now, plan: nil, now: minutes(14 * 60)))
        #expect(name.isOver(chosen: now, plan: nil, now: minutes(23 * 60)))
        #expect(!trip.isOver(chosen: now, plan: nil, now: minutes(23 * 60)))
        // From before the time was kept.
        #expect(!name.isOver(chosen: nil, plan: nil, now: now))
        // With a plan for the day after.
        var tomorrow = plan
        tomorrow.updated = now
        tomorrow.plannedArrival = minutes(24 * 60)
        #expect(!name.isOver(chosen: now, plan: tomorrow, now: minutes(23 * 60)))
        #expect(name.isOver(chosen: now, plan: tomorrow, now: minutes(31 * 60)))
        tomorrow.trainName = "ICE 599"
        #expect(name.isOver(chosen: now, plan: tomorrow, now: minutes(23 * 60)))
    }

    @Test func planFollowsTheTrainFromItsPortalToTransitous() {
        let portal = TrainStatus(provider: "DB", trainName: "ICE 1356", stops: [
            Stop(id: "8001844_00", name: "Erlangen"),
            Stop(id: "8000284_00", name: "Nürnberg Hbf"),
            Stop(id: "8000261_00", name: "München Hbf"),
        ])
        let online = TrainStatus(provider: "Transitous", trainName: "ICE 1356", stops: [
            Stop(id: "0-erl", name: "Erlangen"),
            Stop(id: "1-nbg", name: "Nürnberg Hauptbahnhof"),
            Stop(id: "2-muc", name: "München Hbf"),
        ])
        let plan = JourneyPlan(trainName: "ICE 1356", boardingStopID: "8001844_00", destinationStopID: "8000284_00")
        let moved = plan.remapped(from: portal, to: online)
        #expect(moved.boardingStopID == "0-erl")
        #expect(moved.destinationStopID == "1-nbg")
        #expect(moved.remapped(from: online, to: portal) == plan)
    }

    /// Stopped while it was followed online, the train's portal answers again: the stops have other IDs there.
    @Test func thePlansStopsAreFoundByNameToo() {
        func ride(_ provider: String, ids: [String], from: Int = 0) -> TrainStatus {
            let all: [Stop] = zip(ids, ["Astadt Hbf", "Bstadt", "Cstadt", "Dstadt"]).map { Stop(id: $0, name: $1, scheduledArrival: now) }
            return TrainStatus(provider: provider, trainName: "ICE 9201", stops: Array(all[from...]))
        }
        let portal = ride("DB", ids: ["1", "2", "3", "4"]), online = ride("Transitous", ids: ["a", "b", "c", "d"])
        var plan = JourneyPlan(trainName: "ICE 9201", boardingStopID: "b", destinationStopID: "c")
        plan.noteArrival(in: online)
        let onBoard = plan.resolved(in: portal)
        #expect(onBoard.boardingStopID == "2")
        #expect(onBoard.destinationStopID == "3")
        #expect(plan.resolved(in: online) == plan)
        // It doesn't call there: nothing else is meant.
        #expect(plan.resolved(in: ride("DB", ids: ["1", "2", "3", "4"], from: 3)).destinationStopID == "c")
        // Another stop is chosen: that one from then on.
        plan.destinationStopID = "d"
        plan.noteArrival(in: online)
        #expect(plan.resolved(in: portal).destinationStopID == "4")
    }

    @Test func remappingLeavesOtherTrainsAlone() {
        let portal = TrainStatus(provider: "DB", trainName: "ICE 1356", stops: [Stop(id: "8000284_00", name: "Nürnberg Hbf")])
        let other = TrainStatus(provider: "Transitous", trainName: "ICE 599", stops: [Stop(id: "0-nbg", name: "Nürnberg Hbf")])
        let plan = JourneyPlan(trainName: "ICE 1356", destinationStopID: "8000284_00")
        #expect(plan.remapped(from: portal, to: other) == plan)
    }

    func departure(_ name: String, at time: Date, headsign: String = "Regensburg Hbf", trip: String) -> TransitousClient.Departure {
        TransitousClient.Departure(
            tripID: trip, displayName: name, line: TransitousClient.lineName(from: name), headsign: headsign,
            scheduled: time, expected: nil, track: nil, cancelled: false, realTime: false
        )
    }

    var portalConnection: Connection {
        Connection(
            tripID: "iceportal:8000284:RE 6", name: "RE 6", headsign: "Regensburg Hbf", station: "Nürnberg Hbf",
            scheduledDeparture: minutes(10), expectedDeparture: nil, track: "12",
            finalStop: "Regensburg Hbf", portalStationID: "8000284_00"
        )
    }

    @Test func findsPortalConnectionOnTheDepartureBoardByLine() {
        let board = [
            departure("RE6 (89734)", at: minutes(-50), trip: "earlier"),
            departure("RB 61", at: minutes(10), headsign: "Neumarkt", trip: "other"),
            departure("RE6 (89736)", at: minutes(10), trip: "wanted"),
        ]
        #expect(Handover.departure(for: portalConnection, in: board)?.tripID == "wanted")
    }

    @Test func findsPortalConnectionByTrainNumber() {
        var connection = portalConnection
        connection.name = "RE 89736"
        let board = [departure("RE6 (89736)", at: minutes(10), trip: "wanted")]
        #expect(Handover.departure(for: connection, in: board)?.tripID == "wanted")
    }

    @Test func fallsBackToCategoryAndHeadsign() {
        var connection = portalConnection
        connection.name = "RE 4"
        let board = [
            departure("RB 61", at: minutes(10), trip: "regional"),
            departure("RE 40", at: minutes(10), trip: "wanted"),
        ]
        #expect(Handover.departure(for: connection, in: board)?.tripID == "wanted")
    }

    @Test func noMatchAtAnotherTime() {
        let board = [departure("RE6 (89738)", at: minutes(70), trip: "later")]
        #expect(Handover.departure(for: portalConnection, in: board) == nil)
    }

    @Test func plansSavedBeforePendingStopsStillLoad() throws {
        let json = #"{"trainName":"ICE 1356","destinationStopID":"nbg"}"#
        let plan = try JSONDecoder().decode(JourneyPlan.self, from: Data(json.utf8))
        #expect(plan.destinationStopID == "nbg")
        #expect(plan.pendingDestination == nil)
    }
}

struct TrainNameTests {
    @Test(arguments: [
        ("ICE 1356", "ICE 1356"),
        ("ICE 1356", "ICE1356"),
        ("ice 1356", "ICE 1356"),
        ("RE80 (4711)", "RE 4711"),
        ("RE 1 → Nürnberg Hbf", "RE 1"),
        ("IC 2013", "ICE 2013"),
        ("RE80 (4711)", "RE 80"),
        ("RE80", "RE 80 (4711)"),
    ])
    func same(_ a: String, _ b: String) {
        #expect(TrainName.same(a, b))
    }

    @Test(arguments: [
        ("ICE 1356", "ICE 599"),
        ("RE 1", "RB 1"),
        ("RE 1", "S 1"),
        ("ICE 1356", "RE 1"),
        ("RE80 (4711)", "RE80 (4713)"),
        ("RE80 (4711)", "RE 8"),
        ("RE80 (4711)", "RB 80"),
    ])
    func different(_ a: String, _ b: String) {
        #expect(!TrainName.same(a, b))
    }

    @Test func missedConnection() {
        let departure = utc("2026-06-12T16:20:00Z")
        let connection = Connection(tripID: "re-1", name: "RE 1", headsign: "B", station: "A",
                                    scheduledDeparture: departure, expectedDeparture: departure, track: "1", finalStop: "B")
        #expect(!Handover.isMissed(connection, arrival: departure.addingTimeInterval(-6 * 60)))
        #expect(Handover.isMissed(connection, arrival: departure.addingTimeInterval(4 * 60)))
        #expect(!Handover.isMissed(connection, arrival: nil))
    }

    @Test func cancelledConnectionIsReplacedLikeAMissedOne() {
        let departure = utc("2026-06-12T16:20:00Z")
        var connection = Connection(tripID: "re-1", name: "RE 1", headsign: "B", station: "A",
                                    scheduledDeparture: departure, expectedDeparture: departure, track: "1", finalStop: "B")
        let inTime = departure.addingTimeInterval(-6 * 60)
        #expect(!Handover.needsReplacement(connection, arrival: inTime))
        #expect(Handover.needsReplacement(connection, arrival: departure.addingTimeInterval(4 * 60)))
        connection.cancelled = true
        #expect(Handover.needsReplacement(connection, arrival: inTime))
        #expect(Handover.needsReplacement(connection, arrival: nil))
    }

    @Test func replacementIsTheNextTrainThatRuns() {
        let missed = utc("2026-06-12T16:20:00Z")
        func train(_ id: String, minutes: Double, cancelled: Bool = false) -> Connection {
            let time = missed.addingTimeInterval(minutes * 60)
            return Connection(tripID: id, name: "RE 1", headsign: nil, station: "A",
                              scheduledDeparture: time, expectedDeparture: time, track: nil, cancelled: cancelled)
        }
        let connection = train("missed", minutes: 0)
        let options = [train("missed", minutes: 0), train("later", minutes: 60), train("cancelled", minutes: 30, cancelled: true), train("soon", minutes: 45)]
        let next = Handover.replacement(for: connection, in: options.map { [$0] }, after: missed.addingTimeInterval(5 * 60))
        #expect(next?.map(\.tripID) == ["soon"])
        #expect(Handover.replacement(for: connection, in: [[connection]], after: missed) == nil)
    }

    @Test func replacementArrivesFirst() {
        // The RE leaves later than the S-Bahn but overtakes it.
        let base = utc("2026-06-12T16:00:00Z")
        func train(_ name: String, leaves: Double, arrives: Double) -> Connection {
            Connection(tripID: name, name: name, headsign: nil, station: "A",
                       scheduledDeparture: base.addingTimeInterval(leaves * 60), expectedDeparture: nil, track: nil,
                       finalArrival: base.addingTimeInterval(arrives * 60))
        }
        let options = [train("S 1 late", leaves: 88, arrives: 122), train("RE 1", leaves: 80, arrives: 107), train("S 1 later", leaves: 118, arrives: 152)]
        let missed = train("RE 1 missed", leaves: 20, arrives: 47)
        let next = Handover.replacement(for: missed, in: options.map { [$0] }, after: base.addingTimeInterval(70 * 60))
        #expect(next?.map(\.name) == ["RE 1"])
        // A way with a change that gets there sooner still wins; of two as fast, the one without a change.
        let viaB = [train("RB 3", leaves: 75, arrives: 90), train("RB 4", leaves: 95, arrives: 105)]
        let withChange = Handover.replacement(for: missed, in: options.map { [$0] } + [viaB], after: base.addingTimeInterval(70 * 60))
        #expect(withChange?.map(\.name) == ["RB 3", "RB 4"])
        let asFast = [train("RB 5", leaves: 75, arrives: 90), train("RB 6", leaves: 95, arrives: 107)]
        let direct = Handover.replacement(for: missed, in: [asFast] + options.map { [$0] }, after: base.addingTimeInterval(70 * 60))
        #expect(direct?.map(\.name) == ["RE 1"])
        // A way whose later train is cancelled is no way.
        var cancelled = viaB
        cancelled[1].cancelled = true
        #expect(Handover.replacement(for: missed, in: [cancelled], after: base) == nil)
    }

    @Test func handoverMovesAlongTheRoute() {
        let now = utc("2026-06-12T16:00:00Z")
        func minutes(_ value: Double) -> Date { now.addingTimeInterval(value * 60) }
        func train(_ name: String, from: String, to: String, leaves: Double, arrives: Double) -> Connection {
            var train = Connection(tripID: name, name: name, headsign: nil, station: from, scheduledDeparture: minutes(leaves),
                                   expectedDeparture: nil, track: nil, finalStop: to, finalArrival: minutes(arrives))
            train.scheduledFinalArrival = minutes(arrives)
            return train
        }
        let second = train("RE 1", from: "Nürnberg Hbf", to: "B", leaves: 10, arrives: 40)
        let third = train("RB 2", from: "B", to: "C", leaves: 50, arrives: 80)
        let fourth = train("S 3", from: "C", to: "D", leaves: 90, arrives: 100)
        var plan = JourneyPlan(trainName: "ICE 1356", destinationStopID: "nbg")
        plan.route = [second, third, fourth]
        plan.plannedArrival = minutes(100)

        // Changed to the second train: the third is the connection now, the fourth comes after it.
        let onSecond = Handover.plan(after: second, from: plan, now: now)
        #expect(onSecond.trainName == "RE 1")
        #expect(onSecond.pendingBoarding == "Nürnberg Hbf" && onSecond.pendingDestination == "B")
        #expect(onSecond.route == [third, fourth])
        #expect(onSecond.plannedArrival == minutes(100))
        let onThird = Handover.plan(after: third, from: onSecond, now: now)
        #expect(onThird.route == [fourth])
        #expect(Handover.plan(after: fourth, from: onThird, now: now).route.isEmpty)

        // Woken on the third train, the laptop closed across the second: its place in the route is found.
        #expect(Handover.boardedConnection(plan: plan, trainName: "RB 2", now: minutes(55)) == third)
        #expect(Handover.plan(after: third, from: plan, now: now).route == [fourth])
        #expect(Handover.boardedConnection(plan: plan, trainName: "RB 9", now: minutes(55)) == nil)
    }
}

/// What a stubbed loader was asked for, in order.
private actor PathLog {
    private(set) var paths: [String] = []
    func add(_ path: String) { paths.append(path) }
}
