import Foundation

/// Reminds of getting on and off once it's time. By the clock and the last known times, so a reminder also comes in
/// a tunnel, or while the train's Wi-Fi has no internet, and each only once.
public struct JourneyReminders: Sendable {
    /// Already sent, so a delay or a source switch crossing the same mark again doesn't repeat them.
    private var sent: Set<String> = []
    /// Seconds that were left before each stop when last looked at.
    private var left: [String: TimeInterval] = [:]

    public init() {}

    /// `status`: the plan's train as last seen. When several are due at once, only the closest one is worth saying.
    public mutating func due(_ status: TrainStatus?, plan: JourneyPlan?, settings: NotificationSettings, at now: Date) -> [JourneyEvent] {
        var left: [String: TimeInterval] = [:]
        var events: [JourneyEvent] = []
        for stop in Self.ahead(status, plan: plan, settings: settings) where stop.time > now {
            let seconds = stop.time.timeIntervalSince(now)
            left[stop.key] = seconds
            guard let before = self.left[stop.key],
                  let minutes = stop.minutes.first(where: { before > TimeInterval($0 * 60) && seconds <= TimeInterval($0 * 60) })
            else { continue }
            let isNew = !sent.contains(stop.mark(minutes))
            sent.formUnion(stop.minutes.filter { $0 >= minutes }.map { stop.mark($0) })
            // After a gap, e.g. asleep, the mark may be long past: then what's really left.
            let shown = seconds < TimeInterval(minutes * 60 - 60) ? Int((seconds / 60).rounded(.up)) : minutes
            if isNew { events.append(stop.event(shown)) }
        }
        self.left = left
        return events
    }

    /// After the user changed the plan: a mark that's past by then isn't news.
    public mutating func planned() { left = [:] }

    /// A stop the user gets on or off at, and the minutes before that when to say so, closest first.
    private struct Ahead {
        let key: String
        let time: Date
        let minutes: [Int]
        let event: (Int) -> JourneyEvent

        func mark(_ minutes: Int) -> String { "\(key):\(minutes)" }
    }

    private static func ahead(_ status: TrainStatus?, plan: JourneyPlan?, settings: NotificationSettings) -> [Ahead] {
        guard let status, let plan, let name = status.trainName, TrainName.same(plan.trainName, name) else { return [] }
        func stop(_ id: String?) -> Stop? { status.stops.first { $0.id == id && !$0.passed && !$0.cancelled } }
        var stops: [Ahead] = []
        // By name: a stop has another ID online than on board.
        if let boarding = stop(plan.boardingStopID), let time = boarding.departure {
            stops.append(Ahead(key: "departure:" + StationName.comparable(boarding.name), time: time, minutes: settings.departureReminders.sorted()) {
                .departingSoon(stop: boarding.name, minutes: $0, track: boarding.track)
            })
        }
        if let destination = stop(plan.destinationStopID), let time = destination.arrival {
            stops.append(Ahead(key: "arrival:" + StationName.comparable(destination.name), time: time, minutes: settings.arrivalReminders.sorted()) {
                .arrivingSoon(stop: destination.name, minutes: $0, track: destination.track)
            })
        }
        return stops
    }
}
