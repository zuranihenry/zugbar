import Foundation
import Testing
@testable import ZugbarCore

/// The ICE portal answering with its status but no trip.
struct PortalWithoutTripTests {
    /// Like the real answer, with the train number as a number; made-up train and place.
    let status = Data(#"""
    {"connection":true,"gpsStatus":"VALID","internet":"HIGH","latitude":50.5,"longitude":8,"series":"412",
     "speed":212.4,"trainType":"ICE","tzn":"ICE9018","vzn":4711}
    """#.utf8)

    func portal(status: Data, trip: @escaping @Sendable () throws -> Data) -> ICEPortal {
        ICEPortal { url in url == ICEPortal.tripURL ? try trip() : status }
    }

    @Test func missingTripStillGivesTheTrain() async throws {
        let answers: [@Sendable () throws -> Data] = [
            { throw ProviderError.badStatus(404) },
            { Data() },
            { Data("<html></html>".utf8) },
            { Data(#"{"status":404,"error":"Not Found"}"#.utf8) },
            { Data(#"{"trip":{"stops":[]}}"#.utf8) },
        ]
        for answer in answers {
            let found = try await portal(status: status, trip: answer).fetch()
            #expect(found.trainName == "ICE 4711")
            #expect(found.speed == 212)
            #expect(found.position == Coordinate(latitude: 50.5, longitude: 8))
            #expect(found.vehicle == "ICE 4 · Tz 9018 „Freistaat Bayern“")
            #expect(found.family != nil)
            #expect(found.internet == Internet(current: .good))
            #expect(found.stops.isEmpty && found.nextStopID == nil && found.progress == nil && found.destination == nil)
            #expect(!found.isOnline && found.portal != nil)
        }
    }

    @Test func trainNumberAsText() throws {
        let json = Data(#"{"gpsStatus":"INVALID","trainType":"IC","vzn":"4712"}"#.utf8)
        #expect(try ICEPortal.parse(status: json, trip: nil).trainName == "IC 4712")
    }

    /// Nothing to tell the train by: as good as no portal.
    @Test(arguments: [#"{"speed":80,"gpsStatus":"VALID"}"#, #"{"trainType":"ICE","vzn":0}"#, #"{"trainType":"","vzn":4711}"#, #"{"vzn":4711}"#])
    func withoutATrainNameItFails(json: String) {
        #expect(throws: (any Error).self) { try ICEPortal.parse(status: Data(json.utf8), trip: nil) }
    }

    /// A timeout is the Wi-Fi, not a portal without a trip.
    @Test func noAnswerStillThrows() async {
        await #expect(throws: URLError.self) { try await portal(status: status, trip: { throw URLError(.timedOut) }).fetch() }
        await #expect(throws: ProviderError.badStatus(404)) {
            try await ICEPortal { _ in throw ProviderError.badStatus(404) }.fetch()
        }
    }

    @Test func theTripWinsWhenThere() async throws {
        let found = try await portal(status: status, trip: { try DemoProvider.resource("demo_db_trip") }).fetch()
        #expect(found.trainName == "ICE 503")
        #expect(found.stops.count == 7)
    }
}

struct BorrowedStopsTests {
    let t0 = utc("2026-06-12T16:00:00Z")
    /// `km` north of a made-up origin.
    func point(_ km: Double) -> Coordinate { Coordinate(latitude: 50 + km / 111.2, longitude: 8) }

    /// A at 0 km, B at 50, C at 100 and D at 200, half an hour apart.
    func online(route: Bool = true, provider: String = "Transitous") -> TrainStatus {
        let stops = [("a", 0.0), ("b", 50), ("c", 100), ("d", 200)].enumerated().map { index, stop in
            Stop(id: stop.0, name: stop.0.uppercased(), scheduledArrival: t0.addingTimeInterval(Double(index) * 1800),
                 scheduledDeparture: t0.addingTimeInterval(Double(index) * 1800 + 60), coordinate: point(stop.1))
        }
        var status = TrainStatus(provider: provider, trainName: "ICE 4711", destination: "D", stops: stops, nextStopID: "b",
                                 route: route ? Route(points: stride(from: 0.0, through: 200, by: 1).map(point)) : nil)
        status.hasLiveData = false
        return status
    }

    func onBoard(at km: Double?, speed: Int? = 200, name: String = "ICE 4711") -> TrainStatus {
        TrainStatus(provider: "Deutsche Bahn", trainName: name, speed: speed, position: km.map(point))
    }

    func borrowed(_ status: TrainStatus? = nil) -> BorrowedStops {
        var stops = BorrowedStops()
        stops.take(status ?? online(), at: t0)
        return stops
    }

    @Test func fillsInWhatThePortalLacks() {
        var stops = borrowed()
        let filled = stops.fill(onBoard(at: 60), at: t0.addingTimeInterval(40 * 60))
        #expect(filled.stops.map(\.id) == ["a", "b", "c", "d"])
        #expect(filled.destination == "D")
        #expect(filled.route != nil)
        #expect(filled.hasLiveData == false)
        // The portal's own data stays, and so does being on board.
        #expect(filled.provider == "Deutsche Bahn" && !filled.isOnline)
        #expect(filled.speed == 200)
        #expect(filled.position == point(60))
        #expect(filled.nextStop?.id == "c")
        #expect(abs((filled.progress ?? 0) - 0.3) < 0.01)
    }

    /// Without a shape, straight lines between the stops do.
    @Test(arguments: [true, false])
    func gpsBeatsTheTimetable(route: Bool) {
        var stops = borrowed(online(route: route))
        // By the times the train has left C; it's still before B.
        let late = stops.fill(onBoard(at: 30), at: t0.addingTimeInterval(65 * 60))
        #expect(late.stops.map(\.passed) == [true, false, false, false])
        #expect(late.nextStopID == "b")
    }

    @Test func aTunnelDoesNotBringTheTimetableBack() {
        var stops = borrowed()
        let now = t0.addingTimeInterval(65 * 60)
        _ = stops.fill(onBoard(at: 30), at: now)
        let tunnel = stops.fill(onBoard(at: nil), at: now.addingTimeInterval(300))
        #expect(tunnel.nextStopID == "b")
        #expect(stops.lastPosition(of: "ICE 4711", at: now.addingTimeInterval(300)) == point(30))
        // Too long ago to say where the train is.
        let later = stops.fill(onBoard(at: nil), at: now.addingTimeInterval(900))
        #expect(later.nextStopID == "d")
        #expect(stops.lastPosition(of: "ICE 4711", at: now.addingTimeInterval(900)) == nil)
    }

    @Test func offItsLineTheClockDecides() {
        var stops = borrowed()
        var away = onBoard(at: 30)
        away.position = Coordinate(latitude: 50.3, longitude: 9)
        let filled = stops.fill(away, at: t0.addingTimeInterval(65 * 60))
        #expect(filled.nextStopID == "d")
        #expect(filled.position == away.position)
    }

    @Test func neverAnotherTrainsStops() {
        var stops = borrowed()
        let other = stops.fill(onBoard(at: 60, name: "ICE 4712"), at: t0)
        #expect(other.stops.isEmpty)
        #expect(!stops.covers("ICE 4712"))
        #expect(stops.lastPosition(of: "ICE 4712", at: t0) == nil)
        // A portal with its own trip keeps it.
        let own = online(provider: "Deutsche Bahn")
        let kept = stops.fill(own, at: t0)
        #expect(kept == own)
    }

    /// The plan made while waiting for the train goes on when its portal takes over without a trip.
    @Test func thePlanCarriesOver() {
        var stops = borrowed()
        let plan = JourneyPlan(trainName: "ICE 4711", boardingStopID: "a", destinationStopID: "c")
        let filled = stops.fill(onBoard(at: 60), at: t0.addingTimeInterval(40 * 60))
        #expect(plan.resolved(in: filled).remapped(from: online(), to: filled) == plan)
    }
}

struct TripWithoutStopsTests {
    let t0 = utc("2026-06-12T16:00:00Z")
    func point(_ km: Double) -> Coordinate { Coordinate(latitude: 50 + km / 111.2, longitude: 8) }

    func status(at km: Double, stops: Bool) -> TrainStatus {
        TrainStatus(provider: "Deutsche Bahn", trainName: "ICE 4711", speed: 200, stops: stops ? [
            Stop(id: "a", name: "A", scheduledDeparture: t0, passed: true, coordinate: point(0)),
            Stop(id: "b", name: "B", scheduledArrival: t0.addingTimeInterval(900), scheduledDeparture: t0.addingTimeInterval(960),
                 passed: km > 50, coordinate: point(50)),
            Stop(id: "c", name: "C", scheduledArrival: t0.addingTimeInterval(3600), coordinate: point(200)),
        ] : [], position: point(km))
    }

    @Test func boardingStopComesWithTheStops() {
        var recorder = TripRecorder()
        for minute in 5..<30 {
            // The stops only turn up once the train has left B, ten minutes later.
            _ = recorder.update(status(at: Double(minute) * 3.3, stops: minute > 20), at: t0.addingTimeInterval(Double(minute) * 60))
        }
        #expect(recorder.current?.from == "A")
    }

    @Test func aRideGoesOnAfterARestartBeforeItsStopsAreKnown() {
        var recorder = TripRecorder()
        let trip = Trip(train: "ICE 4711", from: "A", to: "B", start: t0, end: t0.addingTimeInterval(900), distance: 50, topSpeed: 200)
        let resumed = recorder.resume(trip, with: status(at: 55, stops: false), at: t0.addingTimeInterval(1000))
        #expect(resumed)
        #expect(recorder.current?.from == "A")
    }
}
