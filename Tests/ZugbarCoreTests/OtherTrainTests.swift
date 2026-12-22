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

    /// Known to be in at minute 30, and then nothing got through or the lid was closed.
    @Test func theTrainToChangeFromIsLookedUpLaterToo() {
        func isLookedUp(at minute: Double, plan: JourneyPlan?, leavesOut: Bool = false) -> Bool {
            let last = TrainStatus(provider: "Transitous", trainName: "ICE 9201",
                                   stops: [Stop(id: "y", name: "Bstadt", scheduledArrival: minutes(30), cancelled: leavesOut)])
            return Handover.isLookedUp("ICE 9201", until: minutes(45), plan: plan, last: last, now: minutes(minute))
        }
        #expect(isLookedUp(at: 44, plan: nil))
        #expect(isLookedUp(at: 60, plan: plan))
        // Nothing to change to, not any more, or the train doesn't get there.
        #expect(!isLookedUp(at: 60, plan: nil))
        #expect(!isLookedUp(at: 60, plan: JourneyPlan(trainName: "ICE 9201", destinationStopID: "y")))
        #expect(!isLookedUp(at: 120, plan: plan))
        #expect(!isLookedUp(at: 60, plan: plan, leavesOut: true))
    }

    /// Not found any more, and in at minute 30 when it was last seen, before the lid was closed.
    @Test func theConnectionsTurnAWhileAfterTheLastKnownArrival() {
        for provider in ["DB", "Transitous"] {
            let last = TrainStatus(provider: provider, trainName: "ICE 9201", stops: [
                Stop(id: "y", name: "Bstadt", scheduledArrival: minutes(30)), Stop(id: "z", name: "Cstadt", scheduledArrival: minutes(90)),
            ])
            #expect(!Handover.isOverdue(plan: plan, last: last, now: minutes(44)))
            #expect(Handover.isOverdue(plan: plan, last: last, now: minutes(46)))
            // Nothing to change to any more, or nothing known.
            #expect(!Handover.isOverdue(plan: plan, last: last, now: minutes(120)))
            #expect(!Handover.isOverdue(plan: JourneyPlan(trainName: "ICE 9201", destinationStopID: "y"), last: last, now: minutes(46)))
        }
        #expect(!Handover.isOverdue(plan: plan, last: nil, now: minutes(46)))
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

    /// Due at the destination, Astadt, at minute 0, by the last that was known.
    var toAstadt: JourneyPlan {
        var plan = JourneyPlan(trainName: "ICE 9201", destinationStopID: "y")
        plan.noteArrival(in: TrainStatus(provider: "DB", trainName: "ICE 9201", stops: [
            Stop(id: "x", name: "Zstadt", scheduledDeparture: minutes(-30)), Stop(id: "y", name: "Astadt", scheduledArrival: start),
        ]))
        plan.boarded = minutes(-5)
        return plan
    }

    /// Another train through Astadt: there from `arrives` to `leaves`, before or after Mstadt.
    func through(arrives: Double, leaves: Double, speed: Int? = 0, passed: Bool = false, cancelled: Bool = false) -> TrainStatus {
        TrainStatus(provider: "DB", trainName: "ICE 9203", speed: speed, stops: [
            Stop(id: "m", name: "Mstadt", scheduledDeparture: minutes(arrives - 60), passed: true),
            Stop(id: "a", name: "Astadt", scheduledArrival: minutes(arrives), scheduledDeparture: minutes(leaves), passed: passed, cancelled: cancelled),
            Stop(id: "b", name: "Bstadt", scheduledArrival: minutes(leaves + 90)),
        ])
    }

    func gotOff(at portal: TrainStatus, plan: JourneyPlan?, target: String? = nil, chosen: Situation? = nil, now: Date) -> Bool {
        Handover.gotOff(at: portal, target: target, plan: plan, chosen: chosen, now: now)
    }

    /// Got off at the destination: the next train is the one the user is on now, wherever they take it after a while, and
    /// right away where they got off.
    @Test func aRideThatsDoneIsntKeptNextToTheNextTrain() {
        var done = toAstadt
        #expect(Handover.isOnPlanned(done, trains: ["ICE 9201"], now: minutes(10)))
        #expect(!Handover.isOnPlanned(done, trains: ["ICE 9201"], now: minutes(20)))
        #expect(!Handover.isOnPlanned(done, trains: [nil, nil], now: minutes(20)))
        // One that starts there, waits, has been there all along, or was seen only once it left.
        #expect(gotOff(at: ice(), plan: done, now: minutes(8)))
        #expect(gotOff(at: through(arrives: 7, leaves: 10), plan: done, now: minutes(8)))
        #expect(gotOff(at: through(arrives: -4, leaves: 10), plan: done, now: minutes(8)))
        #expect(gotOff(at: through(arrives: 7, leaves: 10, passed: true), plan: done, now: minutes(8)))
        #expect(gotOff(at: through(arrives: 7, leaves: 10, speed: 120, passed: true), plan: done, now: minutes(12)))
        // Its train is just getting in, or never called there.
        #expect(!gotOff(at: ice(), plan: done, now: minutes(1)))
        #expect(!gotOff(at: through(arrives: 7, leaves: 10, cancelled: true), plan: done, now: minutes(8)))
        // Still to change, e.g. to a train that waits.
        done.connection = plan.connection
        #expect(Handover.isOnPlanned(done, trains: [nil, nil], now: minutes(20)))
        #expect(!gotOff(at: ice(), plan: done, now: minutes(8)))
    }

    /// The own train is held for longer than was known, next to one that goes to its destination as well, or comes from there.
    @Test func aHeldTrainsPlanIsKeptNextToAnother() {
        #expect(!gotOff(at: through(arrives: 25, leaves: 27), plan: toAstadt, now: minutes(8)))
        #expect(!gotOff(at: through(arrives: -20, leaves: -18, passed: true), plan: toAstadt, now: minutes(8)))
        #expect(!gotOff(at: through(arrives: 1, leaves: 2, passed: true), plan: toAstadt, now: minutes(12)))
        #expect(!gotOff(at: through(arrives: -20, leaves: -18, speed: 120, passed: true), plan: toAstadt, now: minutes(8)))
        #expect(Handover.isOnPlanned(toAstadt, trains: ["ICE 9201", nil], now: minutes(8)))
    }

    /// Who waits at Astadt for someone on the train is there all along: the train may just be late.
    @Test func whoWaitsForTheTrainDidntGetOff() {
        var awaited = toAstadt
        awaited.boarded = nil
        #expect(!gotOff(at: ice(), plan: awaited, now: minutes(8)))
        #expect(gotOff(at: ice(), plan: awaited, chosen: .onBoard, now: minutes(8)))
        awaited.boardingStopID = "x"
        #expect(gotOff(at: ice(), plan: awaited, now: minutes(8)))
        #expect(!gotOff(at: ice(), plan: awaited, chosen: .pickUp, now: minutes(8)))
        #expect(!gotOff(at: ice(), plan: nil, now: minutes(8)))
        // Another train was chosen since.
        #expect(gotOff(at: ice(), plan: awaited, target: "ICE 9201 → Bstadt", now: minutes(8)))
        #expect(!gotOff(at: ice(), plan: awaited, target: "ICE 9204", now: minutes(8)))
    }

    /// The next train's portal leads right away, also when it answered before the one followed was due.
    @Test func theNextTrainIsntPutAside() {
        var watch = OtherTrainWatch()
        #expect(watch.met(ice(), follows: true, isMeant: false, isPlanned: false, gotOff: true, at: minutes(3)) == .leads)
        var early = OtherTrainWatch()
        #expect(early.met(ice(), follows: true, isMeant: false, isPlanned: false, at: minutes(1)) == .putAside)
        #expect(early.met(ice(), follows: false, isMeant: false, isPlanned: false, gotOff: true, at: minutes(3)) == .leads)
        // From then on that's the train followed.
        #expect(early.met(ice(), follows: false, isMeant: false, isPlanned: false, at: minutes(4)) == .leads)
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
