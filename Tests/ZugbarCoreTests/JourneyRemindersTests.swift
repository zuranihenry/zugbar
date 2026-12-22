import Foundation
import Testing
@testable import ZugbarCore

struct JourneyRemindersTests {
    let start = utc("2026-06-12T16:00:00Z")

    func minutes(_ value: Double) -> Date { start.addingTimeInterval(value * 60) }

    func train(departs: Double = 20, arrives: Double = 60, delay: Double = 0, passed: Bool = false, provider: String = "Transitous") -> TrainStatus {
        let online = provider == "Transitous"
        return TrainStatus(provider: provider, trainName: online ? "ICE 503" : "ICE503", stops: [
            Stop(id: online ? "a" : "8001", name: "Astadt Hbf", scheduledDeparture: minutes(departs), expectedDeparture: minutes(departs + delay),
                 track: "7", passed: passed),
            Stop(id: online ? "b" : "8002", name: online ? "Bstadt Hauptbahnhof" : "Bstadt Hbf", scheduledArrival: minutes(arrives),
                 expectedArrival: minutes(arrives + delay), track: "8"),
        ])
    }

    var plan: JourneyPlan { JourneyPlan(trainName: "ICE 503", boardingStopID: "a", destinationStopID: "b") }

    /// The minutes at which something was said, looking once a second.
    private func said(from: Double = 0, to: Double, _ reminders: inout JourneyReminders, settings: NotificationSettings = .init(),
                      plan: JourneyPlan? = nil, train: (Double) -> TrainStatus?) -> [String] {
        stride(from: from * 60, through: to * 60, by: 1).flatMap { second -> [String] in
            let now = start.addingTimeInterval(second)
            return reminders.due(train(second / 60), plan: plan ?? self.plan, settings: settings, at: now).map { event -> String in
                switch event {
                case .departingSoon(let stop, let minutes, _): "\(Int(second / 60)): on at \(stop) in \(minutes)"
                case .arrivingSoon(let stop, let minutes, _): "\(Int(second / 60)): off at \(stop) in \(minutes)"
                default: "?"
                }
            }
        }
    }

    /// In a tunnel for the whole ride: nothing new comes, and it's still said in time.
    @Test func remindsWithoutAnUpdate() {
        var reminders = JourneyReminders()
        let only = train()
        #expect(said(to: 90, &reminders) { _ in only }
            == ["10: on at Astadt Hbf in 10", "45: off at Bstadt Hauptbahnhof in 15", "55: off at Bstadt Hauptbahnhof in 5"])
    }

    @Test func eachIsSaidOnce() {
        var reminders = JourneyReminders()
        // Late after the first reminder, on time again, and then from the train's portal with other IDs.
        let times = said(to: 50, &reminders) { minute in
            train(delay: minute >= 46 && minute < 48 ? 10 : 0, passed: minute > 20)
        }
        #expect(times == ["10: on at Astadt Hbf in 10", "45: off at Bstadt Hauptbahnhof in 15"])
        let onBoard = JourneyPlan(trainName: "ICE 503", destinationStopID: "8002")
        #expect(said(from: 50, to: 60, &reminders, plan: onBoard) { minute in
            train(delay: minute < 52 ? 10 : 0, passed: true, provider: "DB")
        } == ["55: off at Bstadt Hbf in 5"])
    }

    @Test func afterAGapItSaysTheMinutesLeft() {
        for (woken, expected) in [(54.0, 6), (58.0, 2)] {
            var reminders = JourneyReminders()
            #expect(reminders.due(train(passed: true), plan: plan, settings: .init(), at: minutes(40)).isEmpty)
            #expect(reminders.due(train(passed: true), plan: plan, settings: .init(), at: minutes(woken))
                == [.arrivingSoon(stop: "Bstadt Hauptbahnhof", minutes: expected, track: "8")])
        }
        // Slept past it.
        var reminders = JourneyReminders()
        _ = reminders.due(train(passed: true), plan: plan, settings: .init(), at: minutes(40))
        #expect(reminders.due(train(passed: true), plan: plan, settings: .init(), at: minutes(61)).isEmpty)
    }

    /// Asleep on the way, with another arrival than before once there's an update, or none at all.
    @Test func afterASleepItGoesByNewTimes() {
        func said(woken: Double, delay: Double, updated: Double?) -> [String] {
            var reminders = JourneyReminders(), gap = SleepGap()
            var said: [String] = []
            for second in 0...(100 * 60) {
                let minute = Double(second) / 60, now = start.addingTimeInterval(Double(second))
                guard minute < 20 || minute >= woken else { continue }
                let isUpdated = updated.map { minute >= $0 } == true
                guard !gap.isStale(seen: minute < 20 ? now : isUpdated ? now : minutes(20), at: now) else { continue }
                let status = train(delay: isUpdated ? delay : 0, passed: true)
                for case .arrivingSoon(_, let minutes, _) in reminders.due(status, plan: plan, settings: .init(), at: now) {
                    said.append("\(Int(minute)): \(minutes)")
                }
            }
            return said
        }
        // Later than it was: nothing about the old time, and both reminders for the new one.
        #expect(said(woken: 56, delay: 30, updated: 56.1) == ["75: 15", "85: 5"])
        // Past the old time.
        #expect(said(woken: 61, delay: 5, updated: 61.1) == ["61: 4"])
        #expect(said(woken: 47, delay: 0, updated: 47.1) == ["47: 13", "55: 5"])
        // Without network the old times have to do, after a minute.
        #expect(said(woken: 47, delay: 0, updated: nil) == ["48: 12", "55: 5"])
    }

    /// On another train's Wi-Fi from minute 40 to 56, whose portal was seen until then; the own train is late meanwhile.
    @Test func afterAnotherTrainsWiFiItGoesByNewTimes() {
        var reminders = JourneyReminders(), gap = SleepGap()
        var said: [String] = []
        for second in 0...(100 * 60) {
            let minute = Double(second) / 60, now = start.addingTimeInterval(Double(second))
            if minute == 56 { gap.tookBack(at: now) }
            let isUpdated = minute >= 56.5
            let isStale = gap.isStale(seen: isUpdated ? now : min(now, minutes(55.9)), at: now)
            guard !isStale, minute < 40 || minute >= 56 else { continue }
            let status = train(delay: isUpdated ? 30 : 0, passed: true)
            for case .arrivingSoon(_, let minutes, _) in reminders.due(status, plan: plan, settings: .init(), at: now) {
                said.append("\(Int(minute)): \(minutes)")
            }
        }
        #expect(said == ["75: 15", "85: 5"])
    }

    @Test func whatTheUserJustPlannedIsntNews() {
        var reminders = JourneyReminders()
        #expect(said(from: 57, to: 60, &reminders) { _ in train(passed: true) }.isEmpty)
        _ = reminders.due(train(passed: true), plan: plan, settings: .init(), at: minutes(40))
        reminders.planned()
        #expect(reminders.due(train(passed: true), plan: plan, settings: .init(), at: minutes(50)).isEmpty)
    }

    @Test func onlyForThePlansTrainAndStops() {
        func count(_ change: (inout TrainStatus) -> Void) -> Int {
            var reminders = JourneyReminders(), status = train()
            change(&status)
            return said(to: 60, &reminders) { _ in status }.count
        }
        #expect(count { _ in } == 3)
        #expect(count { $0.trainName = "ICE 504" } == 0)
        #expect(count { $0.stops[1].cancelled = true } == 1)
        #expect(count { $0.stops[1].passed = true } == 1)
        var reminders = JourneyReminders()
        #expect(said(to: 60, &reminders) { _ in nil }.isEmpty)
    }

    @Test func everyChosenReminderFires() {
        var settings = NotificationSettings()
        settings.arrivalReminders = [30, 2]
        settings.departureReminders = []
        var reminders = JourneyReminders()
        #expect(said(to: 60, &reminders, settings: settings) { _ in train() }
            == ["30: off at Bstadt Hauptbahnhof in 30", "58: off at Bstadt Hauptbahnhof in 2"])
    }
}
