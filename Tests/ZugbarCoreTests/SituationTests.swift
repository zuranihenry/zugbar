import Foundation
import Testing
@testable import ZugbarCore

private let now = Date(timeIntervalSince1970: 1_780_000_000)

private func stop(_ name: String, _ minutes: Double, passed: Bool = false, track: String? = nil, delay: Double = 0,
                  coordinate: Coordinate? = nil) -> Stop {
    let time = now.addingTimeInterval(minutes * 60)
    return Stop(id: name, name: name, scheduledArrival: time.addingTimeInterval(-delay * 60), expectedArrival: time,
                scheduledDeparture: time.addingTimeInterval(120 - delay * 60), expectedDeparture: time.addingTimeInterval(120),
                track: track, passed: passed, coordinate: coordinate)
}

private func train(online: Bool, stops: [Stop]? = nil) -> TrainStatus {
    TrainStatus(provider: online ? "Transitous" : "Portal", trainName: "ICE 1234",
                stops: stops ?? [stop("Astadt", -30, passed: true), stop("Bstadt", 20, track: "7", delay: 4), stop("Cstadt", 60)])
}

private func connection(leaving minutes: Double, track: String? = "12") -> Connection {
    Connection(tripID: "x", name: "RE 5 (4711)", headsign: "Dstadt", station: "Bstadt", scheduledDeparture: now.addingTimeInterval(minutes * 60),
               expectedDeparture: nil, track: track)
}

@Suite struct SituationTests {
    @Test func nothingFollowedIsPlanning() {
        #expect(Situation.of(nil, plan: nil, onBoard: false, now: now) == .planning)
    }

    @Test func waitingUntilTheTrainLeaves() {
        let plan = JourneyPlan(trainName: "ICE 1234", boardingStopID: "Bstadt", destinationStopID: "Cstadt")
        #expect(Situation.of(train(online: true), plan: plan, onBoard: false, now: now) == .waiting)
        #expect(Situation.of(train(online: true), plan: plan, onBoard: false, now: now.addingTimeInterval(30 * 60)) == .onBoard)
        // On board already, whatever stop was picked.
        #expect(Situation.of(train(online: false), plan: plan, onBoard: true, now: now) == .onBoard)
    }

    @Test func changingTrainsShortlyBeforeTheChange() {
        let plan = JourneyPlan(trainName: "ICE 1234", destinationStopID: "Bstadt", connection: connection(leaving: 32))
        #expect(Situation.of(train(online: false), plan: plan, onBoard: true, now: now) == .onBoard)
        #expect(Situation.of(train(online: false), plan: plan, onBoard: true, now: now.addingTimeInterval(11 * 60)) == .transfer)
        // Later than reported: not yet.
        #expect(Situation.of(train(online: false), plan: plan, onBoard: true, arrival: now.addingTimeInterval(40 * 60),
                             now: now.addingTimeInterval(11 * 60)) == .onBoard)
        #expect(Situation.of(train(online: false), plan: plan, onBoard: true, now: now.addingTimeInterval(50 * 60)) == .onBoard)
    }

    @Test func someoneElsesTrain() {
        var plan = JourneyPlan(trainName: "ICE 1234", destinationStopID: "Cstadt")
        #expect(Situation.of(train(online: true), plan: plan, onBoard: false, now: now) == .pickUp)
        #expect(Situation.of(train(online: true), plan: plan, onBoard: false, chosen: .onBoard, now: now) == .onBoard)
        plan.boarded = now.addingTimeInterval(-3600)
        #expect(Situation.of(train(online: true), plan: plan, onBoard: false, now: now) == .onBoard)
        #expect(Situation.of(train(online: true), plan: plan, onBoard: false, chosen: .pickUp, now: now) == .pickUp)
        #expect(Situation.of(train(online: true), plan: nil, onBoard: false, now: now) == .onBoard)
    }

    /// A chosen train ends at the user's destination; whoever picks someone up sees it go on.
    @Test func whoRidesTheTrainThemselves() {
        var plan = JourneyPlan(trainName: "ICE 1234", destinationStopID: "Cstadt")
        #expect(!plan.isRidden(at: now))
        #expect(plan.isRidden(at: now, chosen: .onBoard))
        plan.boardingStopID = "Bstadt"
        #expect(plan.isRidden(at: now))
        #expect(!plan.isRidden(at: now, chosen: .pickUp))
        #expect(JourneyPlan(trainName: "ICE 1234", destinationStopID: "Bstadt", connection: connection(leaving: 32)).isRidden(at: now))
    }
}

@Suite struct PanelConfigurationTests {
    @Test func everyStandardModuleIsAvailable() {
        for situation in Situation.allCases {
            let available = PanelModule.available(in: situation)
            #expect(Set(available).count == available.count)
            #expect(PanelModule.standard(in: situation) == available.filter(PanelModule.standard(in: situation).contains))
            #expect(Set(MenuLayout.standard(in: situation).parts).isSubset(of: MenuPart.available(in: situation)))
        }
        // No module that can't be switched on anywhere.
        #expect(Set(Situation.allCases.flatMap(PanelModule.available)) == Set(PanelModule.allCases))
    }

    @Test func switchingKeepsTheOrderAndTheOtherSituations() {
        var configuration = PanelConfiguration()
        configuration.set(.speed, shown: false, in: .onBoard)
        #expect(!configuration.modules(in: .onBoard).contains(.speed))
        #expect(configuration.hidden(in: .onBoard).first == .speed)
        #expect(configuration.modules(in: .pickUp).contains(.speed))
        configuration.set(.speed, shown: true, in: .onBoard)
        #expect(configuration.modules(in: .onBoard) == PanelModule.standard(in: .onBoard))
        // Not one that makes no sense there.
        configuration.set(.live, shown: true, in: .onBoard)
        #expect(!configuration.modules(in: .onBoard).contains(.live))
        #expect(configuration.isChanged(in: .onBoard))
        configuration.reset(.onBoard)
        #expect(!configuration.isChanged(in: .onBoard))
    }

    @Test func savedConfigurationsSurviveUnknownNames() throws {
        var configuration = PanelConfiguration()
        configuration.set(.charts, shown: true, in: .onBoard)
        configuration.set(.band, in: .waiting)
        var menu = MenuLayout.standard(in: .pickUp)
        menu.set(.track, shown: true, in: .pickUp)
        menu.changeStyle(of: .station)
        configuration.set(menu, in: .pickUp)
        #expect(try JSONDecoder().decode(PanelConfiguration.self, from: JSONEncoder().encode(configuration)) == configuration)

        let strange = #"{"modules":{"onBoard":["speed","teapot"],"asleep":["speed"]},"routes":{"waiting":"globe"},"menus":{"onBoard":{"parts":["speed","mood"],"stationStyle":"upside down"}}}"#
        let decoded = try JSONDecoder().decode(PanelConfiguration.self, from: Data(strange.utf8))
        #expect(decoded.modules(in: .onBoard) == [.speed])
        #expect(decoded.route(in: .waiting) == .map)
        #expect(decoded.menu(in: .onBoard) == MenuLayout(parts: [.speed]))
    }
}

@Suite struct MenuTextTests {
    private func source(_ status: TrainStatus, plan: JourneyPlan? = nil, boarding: Stop? = nil, speed: Int? = 248,
                        arrivals: [String: ArrivalEstimate] = [:], top: Bool = false, estimated: Int? = nil, at date: Date = now) -> MenuText.Source {
        MenuText.Source(status: status, plan: plan, now: date, boarding: boarding, speed: speed, isTopSpeed: top,
                        estimatedSpeed: estimated, arrivals: arrivals)
    }

    private func text(_ source: MenuText.Source, _ situation: Situation, _ layout: MenuLayout? = nil) -> String {
        MenuText(source, in: situation, layout: layout ?? .standard(in: situation)).text
    }

    @Test func onBoard() {
        let status = train(online: false)
        #expect(text(source(status), .onBoard) == "248 km/h · Bstadt · 20:00")
        #expect(text(source(status, speed: nil, estimated: 180), .onBoard) == "≈ 180 km/h · Bstadt · 20:00")
        #expect(MenuText(source(status, top: true), in: .onBoard, layout: .standard(in: .onBoard)).mark == .topSpeed)
        #expect(MenuText(source(status, speed: 0, top: true), in: .onBoard, layout: .standard(in: .onBoard)).mark == nil)
        var layout = MenuLayout(parts: [.speed, .countdown, .delay, .track], showsUnit: false, minutesOnly: true)
        #expect(text(source(status), .onBoard, layout) == "248 · 20′ · +4 · Pl. 7")
        layout.changeStyle(of: .countdown)
        #expect(text(source(status), .onBoard, layout) == "248 · 20:00 · +4 · Pl. 7")
        // Standing at the stop.
        #expect(text(source(status, speed: 0, at: now.addingTimeInterval(20 * 60 + 30)), .onBoard) == "0 km/h · Bstadt · now")
    }

    @Test func anEstimateReplacesATimeThatDoesntFit() {
        let status = train(online: false)
        let late = now.addingTimeInterval(36 * 60)
        let estimate = ArrivalEstimate(stopID: "Bstadt", arrival: late, earliest: late.addingTimeInterval(-60), latest: late.addingTimeInterval(120),
                                       fastest: late.addingTimeInterval(-120))
        #expect(text(source(status, arrivals: ["Bstadt": estimate]), .onBoard) == "248 km/h · Bstadt · ≈ 36′")
    }

    @Test func waitingAndChanging() {
        let status = train(online: true)
        #expect(text(source(status, boarding: status.stops[1]), .waiting) == "22:00 · +4 · Pl. 7")
        var gone = status.stops[1]
        gone.cancelled = true
        #expect(text(source(status, boarding: gone), .waiting) == "cancelled")
        #expect(text(source(status, boarding: gone), .waiting, MenuLayout(parts: [.station, .time, .track])) == "Bstadt · cancelled")
        #expect(text(source(status), .waiting) == "")

        let plan = JourneyPlan(trainName: "ICE 1234", destinationStopID: "Bstadt", connection: connection(leaving: 3.9))
        #expect(text(source(status, plan: plan), .transfer) == "RE 5 · 3′ · Pl. 12")
    }

    @Test func pickingSomeoneUpCountsForTheirStop() {
        let plan = JourneyPlan(trainName: "ICE 1234", destinationStopID: "Cstadt")
        #expect(text(source(train(online: true), plan: plan), .pickUp, MenuLayout(parts: [.station, .countdown], minutesOnly: true)) == "Cstadt · 60′")
    }

    @Test func longNamesAreShortenedToFit() {
        let status = train(online: false, stops: [stop("A", -5, passed: true), stop("Musterstadt Flughafen Fernbahnhof", 20)])
        let fitted = { MenuText.fitted(source(status), in: .onBoard, layout: .standard(in: .onBoard), maxWidth: $0) { Double($0.count) }.text }
        #expect(fitted(100) == "248 km/h · Musterstadt Flughafen Fernbahnhof · 20:00")
        #expect(fitted(40) == "248 km/h · Musterstadt Flugh. · 20:00")
        #expect(fitted(30) == "248 km/h · Musterstadt… · 20:00")
    }
}

@Suite struct TrainPlaceTests {
    private let line = Route(points: (0...100).map { Coordinate(latitude: 50 + Double($0) / 100, longitude: 10) })

    private func at(_ latitude: Double) -> Coordinate { Coordinate(latitude: latitude, longitude: 10.0001) }

    /// Left Astadt half an hour ago, Bstadt in 20 minutes, a quarter of the way along, Cstadt in an hour.
    private func status(route: Bool = true, online: Bool = true, first: Double = -32, passed: Bool = true) -> TrainStatus {
        var status = train(online: online, stops: [
            stop("Astadt", first, passed: passed, coordinate: Coordinate(latitude: 50, longitude: 10)),
            stop("Bstadt", 20, coordinate: Coordinate(latitude: 50.25, longitude: 10)),
            stop("Cstadt", 60, coordinate: Coordinate(latitude: 51, longitude: 10)),
        ])
        if route { status.route = line }
        return status
    }

    @Test func theTrainIsWhereTheGPSHasIt() throws {
        let place = try #require(status().place(at: now, position: at(50.1)))
        #expect((place.from, place.next, place.isStanding) == (0, 1, false))
        #expect(abs(place.progress - 0.4) < 0.01)
        #expect(abs((status().kilometers(from: place, to: 1) ?? 0) - 16.7) < 0.2)
        #expect(abs((status().kilometers(from: place, to: 2) ?? 0) - 100.1) < 0.5)
        #expect(abs((status().along(line, place) ?? 0) - line.length * 0.1) < 200)
    }

    @Test(arguments: [true, false]) func theWayLeftIsKnownWithoutTheTrack(route: Bool) throws {
        let place = try #require(status(route: route).place(at: now))
        #expect(abs(place.progress - 0.6) < 0.01)
        #expect(abs((status(route: route).kilometers(from: place, to: 1) ?? 0) - 11.1) < 0.2)
    }

    @Test func withoutCoordinatesByTheTimes() throws {
        let place = try #require(train(online: true).place(at: now))
        #expect(place.progress > 0 && place.progress < 1)
        #expect(train(online: true).kilometers(from: place, to: place.next) == nil)
    }

    @Test func atItsFirstStop() {
        // On board it's there; followed online, only shortly before it leaves.
        #expect(status(online: false, first: 40, passed: false).place(at: now) == .at(0))
        #expect(status(first: 5, passed: false).place(at: now) == .at(0))
        #expect(status(first: 40, passed: false).place(at: now) == nil)
    }

    @Test func atItsLastStop() throws {
        var after = status()
        for index in after.stops.indices { after.stops[index].passed = true }
        let place = try #require(after.place(at: now))
        #expect(place == .at(2))
        #expect(abs((after.along(line, place) ?? 0) - line.length) < 1)
    }

    @Test(arguments: [20.5, 45, 61, 90]) func cutShortItStaysAtTheLastStopItServes(minutes: Double) {
        var short = status()
        short.stops[2].cancelled = true
        #expect(short.place(at: now.addingTimeInterval(minutes * 60)) == .at(1))
    }

    @Test func standsAtAStopOnlyIfItGotThere() throws {
        let arrived = now.addingTimeInterval(20 * 60 + 30), gone = now.addingTimeInterval(28 * 60)
        #expect(status().place(at: arrived) == .at(1))
        // By GPS it's late: still on its way, whatever the times say, also after it should have left again.
        for date in [arrived, gone] {
            let place = try #require(status().place(at: date, position: at(50.2), late: ["Bstadt"]))
            #expect((place.from, place.next) == (0, 1))
            #expect(abs(place.progress - 0.8) < 0.01)
        }
        #expect(status().place(at: gone)?.from == 1)
    }

    @Test func leavingEarlyItIsntAtTheStopAnyMore() throws {
        var early = status(online: false)
        early.stops[1].passed = true
        let arrived = now.addingTimeInterval(20 * 60 + 30)
        #expect(early.place(at: arrived, position: at(50.251)) == .at(1))
        let place = try #require(early.place(at: arrived, position: at(50.4)))
        #expect((place.from, place.next) == (1, 2))
        #expect(abs(place.progress - 0.2) < 0.01)
    }

    @Test func aCancelledStopIsPassedBy() throws {
        var status = status()
        status.stops[1].cancelled = true
        let before = try #require(status.place(at: now, position: at(50.125)))
        #expect((before.from, before.next) == (0, 2))
        #expect(abs(before.progress - 0.5) < 0.01)
        let after = try #require(status.place(at: now, position: at(50.4)))
        #expect((after.from, after.next) == (1, 2))
        #expect(abs(after.progress - 0.2) < 0.01)
        #expect(abs((status.kilometers(from: after, to: 2) ?? 0) - 66.7) < 0.5)
        #expect(abs((status.along(line, after) ?? 0) - line.length * 0.4) < 200)
    }

    @Test func aStationItComesThroughTwice() throws {
        // To the end of a branch and back.
        let there = (0...20).map { Coordinate(latitude: 50 + Double($0) / 100, longitude: 10) }
        let branch = Coordinate(latitude: 50.1, longitude: 10)
        var loop = train(online: false, stops: [
            stop("Astadt", -60, passed: true, coordinate: there[0]), stop("Bstadt", -30, passed: true, coordinate: branch),
            stop("Kstadt", 10, coordinate: there[20]), stop("Bstadt", 30, coordinate: branch), stop("Dstadt", 50, coordinate: there[0]),
        ])
        loop.route = Route(points: there + there.reversed().dropFirst())
        #expect(loop.place(at: now)?.from == 1)
        loop.stops[2].passed = true
        let back = try #require(loop.place(at: now.addingTimeInterval(20 * 60)))
        #expect((back.from, back.next) == (2, 3))
        #expect((loop.along(try #require(loop.route), back) ?? 0) > 22_000)
    }

    @Test func aPieceOfTheLineEndsWhereAsked() throws {
        let piece = line.piece(from: line.length * 0.105, to: line.length * 0.205)
        #expect(abs(try #require(piece.first).latitude - 50.105) < 0.0001)
        #expect(abs(try #require(piece.last).latitude - 50.205) < 0.0001)
        #expect(piece.count == 12)
        #expect(line.piece(from: 5, to: 5).isEmpty)
        #expect(Route(points: []).piece(from: 0, to: 10).isEmpty)
    }
}

@Suite struct SeatReservationTests {
    @Test func readsCoachAndSeats() {
        let ticket = """
        Astadt Hbf 01.02. ab 10:00 4 ICE 1234 Wg. 7, Pl. 41, 1 Fenster, Tisch, Großraum
        Bstadt Hbf 01.02. an 11:00 9
        ICE 987
        Wagen 24
        Sitzplätze 61, 62
        Res.Nr. 8001 2345 6789 01
        """
        #expect(SeatReservation.all(in: ticket) == [
            SeatReservation(train: "ICE 1234", seat: Seat(coach: "7", number: "41")),
            SeatReservation(train: "ICE 987", seat: Seat(coach: "24", number: "61, 62")),
        ])
        #expect(SeatReservation.all(in: "IC 2099 · Coach 12, Seat 5").first?.seat == Seat(coach: "12", number: "5"))
    }

    @Test func takesNothingThatIsntOne() {
        #expect(SeatReservation.all(in: "Wg. 7, Pl. 41").isEmpty) // For no train.
        #expect(SeatReservation.all(in: "ICE 1234, Gleis 7, ab 10:41").isEmpty)
        #expect(SeatReservation.all(in: "ICE 1234 ist der Wagen 7 wert und Platz für 41 Leute").isEmpty)
        #expect(SeatReservation.all(in: "ICE 1234 Wagen 7 Platz 41 10:30 Uhr").first?.seat.number == "41")
    }

    @Test func seatsGoToTheirTrains() {
        var plan = JourneyPlan(trainName: "ICE 1234", connection: connection(leaving: 30))
        plan.connection?.name = "ICE 987"
        let reservations = SeatReservation.all(in: "ICE 987 Wg. 2, Pl. 3 ICE 1234 Wg. 7, Pl. 41 IC 1 Wg. 9, Pl. 9")
        #expect(plan.take(reservations) == 2)
        #expect(plan.seat == Seat(coach: "7", number: "41"))
        #expect(plan.connection?.seat == Seat(coach: "2", number: "3"))
        #expect(plan.take([]) == 0)
        #expect(plan.seat != nil)
    }
}

@Suite struct CoachFeatureTests {
    @Test func readsClassesFeaturesAndParts() throws {
        let answer = """
        {"departurePlatform":"7","platform":{"sectors":[{"name":"A","start":0,"end":70},{"name":"B","start":70,"end":140},{"name":"","start":1,"end":2}]},
        "groups":[{"transport":{"destination":{"name":"Dstadt"}},"vehicles":[
          {"wagonIdentificationNumber":39,"status":"OPEN","platformPosition":{"start":20,"end":47.9,"sector":"A"},
           "type":{"category":"CONTROLCAR_FIRST_CLASS","hasFirstClass":true,"hasEconomyClass":false},"amenities":[{"type":"ZONE_QUIET"},{"type":"INFO"}]},
          {"wagonIdentificationNumber":"38","status":"OPEN","type":{"category":"HALFDININGCAR_ECONOMY_CLASS","hasEconomyClass":true},
           "amenities":[{"type":"BIKE_SPACE"},{"type":"CABIN_INFANT"},{"type":"WHEELCHAIR_SPACE"}]}]},
         {"transport":{"destination":{"name":"Estadt"}},"vehicles":[{"wagonIdentificationNumber":21}]}]}
        """
        let sequence = try CoachSequenceClient.parse(Data(answer.utf8))
        #expect(sequence.coaches.map(\.number) == ["39", "38", "21"])
        #expect(sequence.coaches[0].firstClass && !sequence.coaches[0].secondClass)
        #expect(sequence.coaches[0].features == [.quiet])
        #expect(sequence.coaches[1].features == [.restaurant, .bikes, .infants, .wheelchair])
        #expect(sequence.coaches.map(\.part) == [0, 0, 1])
        #expect(sequence.sectors.map(\.name) == ["A", "B"])
        #expect(sequence.coaches[0].start == 20)
        #expect(sequence.separateDestinations == ["Dstadt", "Estadt"])
    }

    @Test func aTrainOnTheMapIsWhereItsTimesHaveIt() {
        let train = LiveTrain(tripID: "x", name: "ICE 1", from: "A", to: "B", averageSpeed: 200, delayMinutes: 0,
                              stretch: Route(points: [Coordinate(latitude: 50, longitude: 10), Coordinate(latitude: 51, longitude: 10)]),
                              departure: now, arrival: now.addingTimeInterval(1000))
        #expect(abs((train.position(at: now.addingTimeInterval(250))?.latitude ?? 0) - 50.25) < 0.001)
        #expect(abs((train.position(at: now.addingTimeInterval(5000))?.latitude ?? 0) - 51) < 0.001)
    }
}
