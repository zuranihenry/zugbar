import Foundation
import Testing
@testable import ZugbarCore

/// All ICEs share a Wi-Fi name: the Mac joins the one across the platform, too.
struct OtherTrainTests {
    let start = utc("2026-06-12T16:00:00Z")
    let astadt = Coordinate(latitude: 50.0, longitude: 10.0)

    func minutes(_ value: Double) -> Date { start.addingTimeInterval(value * 60) }

    func ice(_ name: String = "ICE 9203", speed: Int? = nil, at position: Coordinate? = nil, passed: Bool = false) -> TrainStatus {
        TrainStatus(provider: "DB", trainName: name, speed: speed, stops: [
            Stop(id: "a", name: "Astadt", scheduledDeparture: minutes(15), passed: passed),
            Stop(id: "b", name: "Bstadt", scheduledArrival: minutes(30)),
        ], position: position)
    }

    var plan: JourneyPlan {
        var plan = JourneyPlan(trainName: "ICE 9201", boardingStopID: "x", destinationStopID: "y")
        plan.connection = Connection(tripID: "t", name: "RB 9202", headsign: nil, station: "Bstadt",
                                     scheduledDeparture: minutes(40), expectedDeparture: nil, track: nil)
        return plan
    }

    @Test func aRideCountsByTimeAndDistance() {
        func isRidden(_ first: TrainStatus, _ status: TrainStatus, after: Double) -> Bool {
            var other = OtherTrain(first, name: "ICE 9203", at: start)
            return other.isRidden(status, at: minutes(after))
        }
        let far = Coordinate(latitude: 50.1, longitude: 10.0)
        #expect(!isRidden(ice(at: astadt), ice(at: far), after: 4))
        #expect(isRidden(ice(at: astadt), ice(at: far), after: 5))
        #expect(!isRidden(ice(at: astadt), ice(speed: 100, at: astadt), after: 20))
        // Without a place, by its stops or speed.
        #expect(!isRidden(ice(), ice(), after: 20))
        #expect(isRidden(ice(), ice(passed: true), after: 20))
        #expect(isRidden(ice(), ice(speed: 100), after: 20))
    }

    @Test func theNextTracksWiFiPutsTheOwnTrainAside() {
        var watch = OtherTrainWatch()
        func met(_ status: TrainStatus, isMeant: Bool = false, isPlanned: Bool = false, at minute: Double) -> OtherTrainWatch.Step {
            watch.met(status, follows: minute == 0, isMeant: isMeant, isPlanned: isPlanned, at: minutes(minute))
        }
        #expect(met(ice(speed: 0, at: astadt), at: 0) == .putAside)
        for minute in 1...20 { #expect(met(ice(speed: 0, at: astadt), at: Double(minute)) == .unchanged) }
        // Back on the own train's.
        #expect(met(ice("ICE 9201"), isMeant: true, at: 21) == .takeBack)
        #expect(met(ice("ICE 9201"), isMeant: true, at: 22) == .leads)
    }

    @Test func whoRidesOrPlansTheOtherTrainIsOnIt() {
        var ridden = OtherTrainWatch()
        #expect(ridden.met(ice(at: astadt), follows: true, isMeant: false, isPlanned: false, at: start) == .putAside)
        let far = Coordinate(latitude: 50.2, longitude: 10.0)
        #expect(ridden.met(ice(at: far), follows: false, isMeant: false, isPlanned: false, at: minutes(6)) == .leads)
        #expect(ridden.met(ice(at: far), follows: false, isMeant: false, isPlanned: false, at: minutes(7)) == .leads)

        var planned = OtherTrainWatch()
        #expect(planned.met(ice(), follows: true, isMeant: false, isPlanned: true, at: start) == .putAside)
        #expect(planned.met(ice(), follows: false, isMeant: false, isPlanned: true, at: minutes(1)) == .leads)
    }

    /// The other train's portal went away after the user planned on it, and a third one answers: now that's the other.
    @Test func thePlannedTrainIsPutAsideInTurn() {
        var watch = OtherTrainWatch()
        #expect(watch.met(ice(), follows: true, isMeant: false, isPlanned: false, at: start) == .putAside)
        watch.nothingAside()
        #expect(watch.met(ice("ICE 9204"), follows: true, isMeant: false, isPlanned: true, at: minutes(2)) == .putAside)
    }

    /// Nothing followed: the portal leads as before.
    @Test func thePortalLeadsWithoutAnythingFollowed() {
        var watch = OtherTrainWatch()
        #expect(watch.met(ice(), follows: false, isMeant: false, isPlanned: false, at: start) == .leads)
        var unnamed = ice()
        unnamed.trainName = nil
        #expect(watch.met(unnamed, follows: true, isMeant: false, isPlanned: false, at: start) == .unchanged)
    }

    /// Its Wi-Fi comes and goes on the way, and each time the own train is followed again.
    @Test func aRideCountsAcrossGapsInItsWiFi() {
        var watch = OtherTrainWatch()
        var steps: [OtherTrainWatch.Step] = []
        for minute in 0...3 {
            let place = Coordinate(latitude: 50.0 + Double(minute) * 0.05, longitude: 10.0)
            steps.append(watch.met(ice(at: place), follows: true, isMeant: false, isPlanned: false, at: minutes(Double(minute) * 2)))
            watch.tookBack()
        }
        #expect(steps == [.putAside, .putAside, .putAside, .leads])
    }

    /// The own train was due at minute 30 when last seen, and the other one's Wi-Fi is gone.
    @Test func theTimesFromBeforeDontDecideOnceThereAreNewOnes() {
        func last(isOnline: Bool) -> TrainStatus {
            TrainStatus(provider: isOnline ? "Transitous" : "DB", trainName: "ICE 9201",
                        stops: [Stop(id: "y", name: "Bstadt", scheduledArrival: minutes(30))])
        }
        var watch = OtherTrainWatch()
        _ = watch.met(ice(), follows: true, isMeant: false, isPlanned: false, at: start)
        #expect(!watch.isChangeDue(plan: plan, last: last(isOnline: false), now: minutes(31)))
        watch.tookBack()
        // Without a moment's leeway, however it was followed.
        #expect(!watch.isChangeDue(plan: plan, last: last(isOnline: false), now: minutes(29)))
        #expect(watch.isChangeDue(plan: plan, last: last(isOnline: false), now: minutes(31)))
        #expect(!watch.isChangeDue(plan: plan, last: last(isOnline: true), now: minutes(31)))
        #expect(watch.isChangeDue(plan: plan, last: last(isOnline: true), now: minutes(33)))
        // Held, says its portal or the lookup: that's what goes from then on, also when it's silent again.
        watch.updated()
        #expect(!watch.isChangeDue(plan: plan, last: last(isOnline: false), now: minutes(31)))
    }

    @Test func theTrainToChangeFromIsLookedUpOnceMore() {
        #expect(Handover.deadline(minutes(20), backWith: plan, now: minutes(25)) == minutes(40))
        #expect(Handover.deadline(minutes(45), backWith: plan, now: minutes(25)) == minutes(45))
        // Nothing to change to any more.
        #expect(Handover.deadline(minutes(20), backWith: plan, now: minutes(120)) == minutes(20))
        #expect(Handover.deadline(minutes(20), backWith: JourneyPlan(trainName: "ICE 9201"), now: minutes(25)) == minutes(20))
        #expect(Handover.deadline(minutes(20), backWith: nil, now: minutes(25)) == minutes(20))
    }

    @Test func theFollowedTrainAndThoseAfterItAreMeant() {
        #expect(Handover.isMeant("ICE 9201", target: "ICE 9201 → Bstadt", plan: nil, now: start))
        #expect(Handover.isMeant("ICE 9201", target: nil, plan: plan, now: start))
        #expect(Handover.isMeant("RB 9202", target: nil, plan: plan, now: start))
        #expect(!Handover.isMeant("ICE 9203", target: "ICE 9201", plan: plan, now: start))
        #expect(!Handover.isMeant("ICE 9203", target: nil, plan: nil, now: start))
    }

    /// By its portal, by GPS, or from before the app was started again.
    @Test func aPlanForTheTrainTheUserIsOnIsKept() {
        #expect(Handover.isOnPlanned(plan, trains: ["ICE9201", nil], now: start))
        #expect(Handover.isOnPlanned(plan, trains: [nil, "ICE 9201"], now: start))
        #expect(!Handover.isOnPlanned(plan, trains: [nil, "ICE 9203"], now: start))
        #expect(!Handover.isOnPlanned(nil, trains: ["ICE 9201"], now: start))
        var seen = plan
        seen.boarded = minutes(-20)
        #expect(Handover.isOnPlanned(seen, trains: [nil, nil], now: start))
        #expect(!Handover.isOnPlanned(seen, trains: [nil, nil], now: minutes(15)))
    }

    /// Got off at the destination, at minute 0: the next train is the one the user is on now.
    @Test func aRideThatsDoneIsntKeptNextToTheNextTrain() {
        var done = JourneyPlan(trainName: "ICE 9201", destinationStopID: "y")
        done.trainArrival = start
        done.boarded = minutes(5)
        #expect(Handover.isOnPlanned(done, trains: ["ICE 9201"], now: minutes(10)))
        #expect(!Handover.isOnPlanned(done, trains: ["ICE 9201"], now: minutes(20)))
        #expect(!Handover.isOnPlanned(done, trains: [nil, nil], now: minutes(20)))
        // Still to change, e.g. to a train that waits.
        done.connection = plan.connection
        #expect(Handover.isOnPlanned(done, trains: [nil, nil], now: minutes(20)))
    }

    @Test func aTrainStandingAtThePlatformDoesntTakeOver() {
        let awaited = TrainStatus(provider: "Transitous", trainName: "ICE 9201", stops: [
            Stop(id: "x", name: "Astadt", scheduledDeparture: minutes(15)), Stop(id: "y", name: "Bstadt", scheduledArrival: minutes(30)),
        ])
        func standsBy(_ portal: TrainStatus, at minute: Double = 0) -> Bool {
            Handover.isStandingBy(portal, shown: awaited, target: "ICE 9201", plan: plan, now: minutes(minute))
        }
        #expect(standsBy(ice(speed: 0)))
        #expect(standsBy(ice()))
        #expect(!standsBy(ice(speed: 60)))
        #expect(!standsBy(ice("ICE 9201", speed: 0)))
        // Without a speed: it left, or never calls here. Without stops either, there's nothing to tell by.
        #expect(!standsBy(ice(passed: true)))
        #expect(standsBy(ice(speed: 0, passed: true)))
        #expect(!standsBy(TrainStatus(provider: "DB", trainName: "ICE 9203", stops: [Stop(id: "c", name: "Cstadt")])))
        #expect(standsBy(TrainStatus(provider: "DB", trainName: "ICE 9203")))
        // The awaited train is gone.
        #expect(!standsBy(ice(speed: 0), at: 20))
    }
}
