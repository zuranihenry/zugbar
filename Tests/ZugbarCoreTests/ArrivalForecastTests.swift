import Foundation
import Testing
@testable import ZugbarCore

/// Kilometers east and north of a made-up place.
private func at(_ east: Double, _ north: Double) -> Coordinate {
    Coordinate(latitude: 50 + north / 111.2, longitude: 8 + east / (111.32 * 0.6428))
}

private func minutes(_ value: Double) -> Date { utc("2026-03-02T12:00:00Z").addingTimeInterval(value * 60) }

struct ArrivalForecastTests {
    let route = Route(points: (0...100).map { at(0, Double($0)) })

    /// The timetable's line, and an older one 6 km to the side joining it again before B.
    static let tracks = TrackBundle(date: "2026-01-01", tracks: [
        TrackLimit(maxspeed: 160, nodes: [at(0, 0), at(0, 55), at(0, 100)]),
        TrackLimit(maxspeed: 100, nodes: [at(6, 5), at(6, 40), at(3, 48), at(0.3, 54), at(0, 55)]),
    ])

    func stop(_ id: String, _ north: Double, _ arrival: Double?, _ departure: Double?, delay: Double = 0, passed: Bool = false) -> Stop {
        Stop(id: id, name: id, scheduledArrival: arrival.map(minutes), expectedArrival: arrival.map { minutes($0 + delay) },
             scheduledDeparture: departure.map(minutes), expectedDeparture: departure.map { minutes($0 + delay) },
             passed: passed, coordinate: at(0, north))
    }

    /// 60 km in 28 minutes, which takes a little over 24 at best.
    func train(_ position: Coordinate, _ speed: Int, stops: [Stop]? = nil) -> TrainStatus {
        TrainStatus(
            provider: "Test", trainName: "IC 1", speed: speed,
            stops: stops ?? [stop("A", 0, nil, 0, passed: true), stop("B", 60, 28, 30), stop("C", 100, 50, nil)],
            position: position, route: route
        )
    }

    func forecast() -> ArrivalForecast { ArrivalForecast { Self.tracks } }

    func near(_ found: Date?, _ expected: Date, _ seconds: Double) -> Bool {
        found.map { abs($0.timeIntervalSince(expected)) <= seconds } ?? false
    }

    @Test func onTime() async {
        let found = await forecast().update(train(at(0, 30), 150), heading: 0, at: minutes(14))
        #expect(found.map(\.stopID) == ["B", "C"])
        #expect(near(found.first?.arrival, minutes(28), 70))
        #expect(near(found.last?.arrival, minutes(50), 60))
        #expect(found.first?.verdict(on: minutes(28)) == .fits)
        #expect(found.last?.verdict(on: minutes(50)) == .fits)
    }

    @Test func lateAlthoughReportedOnTime() async throws {
        // Ten minutes behind where the timetable has it.
        let found = await forecast().update(train(at(0, 30), 150), heading: 0, at: minutes(24))
        try #require(found.count == 2)
        #expect((minutes(35)...minutes(38.5)).contains(found[0].arrival))
        #expect(found[0].verdict(on: minutes(28)) == .outOfReach)
        // It makes up a part on the way, never more than its delay.
        #expect((180...600).contains(found[1].arrival.timeIntervalSince(minutes(50))))
    }

    @Test func standingInTheOpenCostsMoreTheLongerItLasts() async throws {
        let forecast = forecast()
        var last = minutes(0)
        for minute in 15...25 {
            let found = await forecast.update(train(at(0, 30), 0), heading: 0, at: minutes(Double(minute)))
            let arrival = try #require(found.first?.arrival)
            #expect(arrival > last)
            last = arrival
        }
        // Ten minutes so far, thirty kilometers to go, and nobody knows how much longer.
        #expect(last > minutes(25 + 13 + 5))
    }

    @Test func crawling() async throws {
        let slow = forecast()
        // 40 km/h for four minutes where the train could do 160.
        for step in 0...24 {
            _ = await slow.update(train(at(0, 27.3 + Double(step) * 0.111), 40), heading: 0, at: minutes(14 + Double(step) / 6))
        }
        let found = try #require(await slow.update(train(at(0, 30), 40), heading: 0, at: minutes(18.1)).first)
        let other = try #require(await forecast().update(train(at(0, 30), 40), heading: 0, at: minutes(18.1)).first)
        #expect(found.arrival.timeIntervalSince(other.arrival) > 45)
    }

    @Test func diverted() async throws {
        let found = try #require(await forecast().update(train(at(6, 20), 95), heading: 0, at: minutes(12)).first)
        // 40 km more, most of it at 100 km/h: at least 23 minutes.
        #expect((minutes(35)...minutes(42)).contains(found.arrival))
        #expect(found.verdict(on: minutes(28)) == .outOfReach)
    }

    @Test func atThePlatform() async {
        let found = await forecast().update(train(at(0, 59.8), 0), heading: 0, at: minutes(27.5))
        #expect(found.map(\.stopID) == ["C"])
        #expect(near(found.first?.arrival, minutes(50), 60))
        // Some portals call a stop passed as soon as the train is there: that's no halt in the open.
        let stops = [stop("A", 0, nil, 0, passed: true), stop("B", 60, 28, 30, passed: true), stop("C", 100, 50, nil)]
        let forecast = forecast()
        _ = await forecast.update(train(at(0, 60.1), 0, stops: stops), heading: 0, at: minutes(27.5))
        let later = await forecast.update(train(at(0, 60.1), 0, stops: stops), heading: 0, at: minutes(29.5))
        #expect(later.map(\.stopID) == ["C"])
        #expect(near(later.first?.arrival, minutes(50), 60))
    }

    @Test func justPastTheStop() async throws {
        // Ten minutes late and 200 m out of B, which isn't marked as passed yet.
        let found = await forecast().update(train(at(0, 60.2), 60), heading: 0, at: minutes(40))
        #expect(found.map(\.stopID) == ["C"])
        #expect((minutes(55)...minutes(60)).contains(try #require(found.first).arrival))
        let last = [stop("A", 0, nil, 0, passed: true), stop("B", 60, 28, 30)]
        #expect(await forecast().update(train(at(0, 60.2), 60, stops: last), heading: 0, at: minutes(40)).isEmpty)
    }

    @Test func worksReportedAheadCount() async {
        // The source knows the section takes ten minutes longer today.
        let stops = [stop("A", 0, nil, 0, passed: true), stop("B", 60, 28, 30), stop("C", 100, 50, nil, delay: 10)]
        var status = train(at(0, 30), 150, stops: stops)
        let found = await forecast().update(status, heading: 0, at: minutes(14))
        #expect(near(found.last?.arrival, minutes(60), 60))
        // Not when it only has the timetable.
        status.hasLiveData = false
        let bare = await forecast().update(status, heading: 0, at: minutes(14))
        #expect(near(bare.last?.arrival, minutes(50), 60))
    }

    @Test func nothingWithoutTracksRouteOrPosition() async {
        #expect(await ArrivalForecast { nil }.update(train(at(0, 30), 150), heading: 0, at: minutes(14)).isEmpty)
        var status = train(at(0, 30), 150)
        status.route = nil
        #expect(await forecast().update(status, heading: 0, at: minutes(14)).isEmpty)
        status = train(at(0, 30), 150)
        status.position = nil
        #expect(await forecast().update(status, heading: 0, at: minutes(14)).isEmpty)
        // Far from any track.
        #expect(await forecast().update(train(at(30, 30), 150), heading: 0, at: minutes(14)).isEmpty)
    }

    @Test func verdicts() {
        let estimate = ArrivalEstimate(stopID: "B", arrival: minutes(10), earliest: minutes(8.5), latest: minutes(13), fastest: minutes(7))
        #expect(estimate.verdict(on: minutes(9)) == .fits)
        #expect(estimate.verdict(on: minutes(8)) == .later)
        #expect(estimate.verdict(on: minutes(6.5)) == .later)
        #expect(estimate.verdict(on: minutes(5)) == .outOfReach)
        #expect(estimate.verdict(on: minutes(12.5)) == .fits)
        #expect(estimate.verdict(on: minutes(15)) == .earlier)
    }

    @Test func madeUp() {
        #expect(ArrivalForecast.madeUp(planned: 1000, possible: 800, late: 30) == 0)
        #expect(abs(ArrivalForecast.madeUp(planned: 1000, possible: 800, late: 600) - 60) < 0.1)
        #expect(ArrivalForecast.madeUp(planned: 1000, possible: 800, late: 3000) == 0)
        // Never more than the delay, however long a night train would have waited.
        #expect(abs(ArrivalForecast.madeUp(planned: 6000, possible: 2400, late: 600) - 600) < 0.1)
    }

    @Test func runningTime() throws {
        let traction = Traction.of("IC 1")
        let run = try #require(RunningTime(length: 60_000, limits: Array(repeating: 160, count: 601), traction: traction))
        // 22.5 minutes at 160 km/h, plus speeding up and braking.
        #expect((1380...1560).contains(run.total))
        #expect(abs(run.speed(at: 30_000) - 160) < 1)
        // A slow stretch holds the train until its end has left it.
        let limits = (0...600).map { (300...310).contains($0) ? 60 : 160 }
        let slow = try #require(RunningTime(length: 60_000, limits: limits, traction: traction))
        #expect(slow.total > run.total + 60)
        #expect(abs(slow.speed(at: 31_200) - 60) < 2)
        #expect(RunningTime(length: 0, limits: [160, 160, 160], traction: traction) == nil)
    }

    @Test func detourFollowsTheTracks() throws {
        let found = try #require(Detour.find(from: at(6, 20), heading: 0, to: at(0, 60), in: Self.tracks))
        #expect((40_000...45_000).contains(found.length))
        #expect(found.projection(of: at(6, 30)).offset < 0.05)
        // Going the other way, that line ends without leading back.
        #expect(Detour.find(from: at(6, 20), heading: 180, to: at(0, 60), in: Self.tracks) == nil)
    }
}
