import Foundation

/// Where on its trip a train is: at a stop, or between two. Stops are given by their index, as some trains come through
/// the same station twice.
public struct TrainPlace: Equatable, Sendable {
    /// The last stop it got to, or went by if it's cancelled.
    public var from: Int
    /// The next one it stops at; the same as `from` while it stands there.
    public var next: Int
    /// 0 at `from`, 1 at the stop after it.
    public var progress: Double

    public var isStanding: Bool { from == next }

    static func at(_ stop: Int) -> TrainPlace { TrainPlace(from: stop, next: stop, progress: 0) }
}

extension TrainStatus {
    /// Before that long, a train followed online isn't at its first stop yet.
    private static let waitsAtStart: TimeInterval = 15 * 60
    /// Closer than this it's still at the stop.
    private static let stationRadius = 0.5

    /// `position`: where the map has the train; without one it's placed by the times. `late`: stops it hasn't got to yet,
    /// whatever their times say. Nil long before it starts.
    public func place(at now: Date, position: Coordinate? = nil, late: Set<String> = []) -> TrainPlace? {
        let served = stops.indices.filter { !stops[$0].cancelled }
        guard let last = served.last else { return nil }
        let isAhead = { (stop: Stop) in
            !stop.passed && (late.contains(stop.id) || !self.isOnline || (stop.departure ?? stop.arrival).map { $0 > now } ?? true)
        }
        guard let next = served.first(where: { isAhead(stops[$0]) }) else { return .at(last) }
        if stops[next].isCurrent(at: now), !late.contains(stops[next].id) { return .at(next) }
        guard let previous = served.last(where: { $0 < next }) else {
            let isThere = !isOnline || stops[next].departure.map { $0.timeIntervalSince(now) < Self.waitsAtStart } ?? false
            return isThere ? .at(next) : nil
        }
        let from = stops[previous], to = stops[next]
        let isNear = position.flatMap { position in from.coordinate.map { $0.distance(to: position) < Self.stationRadius } } ?? true
        // Marked as left, but it isn't time to leave: only if it's really still there.
        if from.departure != nil, from.isCurrent(at: now), isNear { return .at(previous) }

        var progress = 0.0
        if let position, let route, route.length > 0, let start = stopAlongs(on: route)[previous], let end = stopAlongs(on: route)[next], end > start {
            progress = (route.along(of: position, from: start) - start) / (end - start)
        } else if let position, let a = from.coordinate, let b = to.coordinate, a.distance(to: b) > 0 {
            progress = a.distance(to: position) / max(a.distance(to: position) + position.distance(to: b), 0.001)
        } else if let departure = from.departure, let arrival = to.arrival, arrival > departure {
            progress = now.timeIntervalSince(departure) / arrival.timeIntervalSince(departure)
        }
        progress = min(max(progress, 0), 1)
        guard next - previous > 1 else { return TrainPlace(from: previous, next: next, progress: progress) }
        // Cancelled stops in between: which has it gone by?
        let meters = stopDistances
        let marks = (previous...next).map { index in
            meters.map { ($0[index] - $0[previous]) / max($0[next] - $0[previous], 1) } ?? Double(index - previous) / Double(next - previous)
        }
        let gap = min(marks.lastIndex { $0 <= progress } ?? 0, marks.count - 2)
        return TrainPlace(from: previous + gap, next: next, progress: min(max((progress - marks[gap]) / max(marks[gap + 1] - marks[gap], 0.001), 0), 1))
    }

    /// How far it still is along the track to a stop ahead, where that's known.
    public func kilometers(from place: TrainPlace, to stop: Int) -> Double? {
        guard let meters = stopDistances, stop > place.from else { return nil }
        let train = place.isStanding ? meters[place.from] : meters[place.from] + (meters[place.from + 1] - meters[place.from]) * place.progress
        return max(meters[stop] - train, 0) / 1000
    }

    /// Meters along `route` to the train.
    public func along(_ route: Route, _ place: TrainPlace) -> Double? {
        let alongs = stopAlongs(on: route)
        guard let start = alongs[place.from] else { return nil }
        guard !place.isStanding, let end = alongs[place.from + 1] else { return start }
        return start + (end - start) * place.progress
    }

    /// Meters of each stop from the first one: along the route, else in straight lines between the stops. Nil if some
    /// have no coordinate.
    private var stopDistances: [Double]? {
        guard stops.count > 1 else { return nil }
        if let route, route.length > 0 {
            let alongs = stopAlongs(on: route)
            if let first = alongs.first ?? nil, alongs.allSatisfy({ $0 != nil }) {
                let distances = alongs.map { ($0 ?? 0) - first }
                if let last = distances.last, last > 0 { return distances }
            }
        }
        let coordinates = stops.compactMap(\.coordinate)
        guard coordinates.count == stops.count else { return nil }
        var distances = [0.0]
        for (a, b) in zip(coordinates, coordinates.dropFirst()) { distances.append(distances[distances.count - 1] + a.distance(to: b) * 1000) }
        return distances
    }
}
