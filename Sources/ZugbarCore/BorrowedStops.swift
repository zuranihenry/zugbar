import Foundation

/// Stops for an on-board train whose portal says which train it is, how fast and where, but has no trip: the ICE
/// portal's can be missing for a whole ride. They're borrowed from the last status of the same train that had any:
/// followed online until boarding, looked up online since, or from the portal itself before its trip went missing.
/// Where the train is among them comes from the portal's GPS, as the timetable of a late train can be well off.
public struct BorrowedStops: Sendable {
    private var source: TrainStatus?
    /// When the borrowed times were fetched.
    public private(set) var updated: Date?
    /// The last fix, for moments without one, and the train's heading there when it was moving.
    private var fix: (position: Coordinate, heading: Double?, at: Date)?

    /// How long the last fix says more about where the train is than the clock does.
    static let fixLasts: TimeInterval = 10 * 60

    public init() {}

    public func covers(_ trainName: String) -> Bool {
        source?.trainName.map { TrainName.same($0, trainName) } == true
    }

    /// Takes over the stops of `status`, fetched at `date`.
    public mutating func take(_ status: TrainStatus, at date: Date) {
        guard let name = status.trainName, !status.stops.isEmpty else { return }
        if !covers(name) { fix = nil }
        source = status
        updated = date
    }

    /// Fills in stops, destination and route for a status without any; `heading` tells the legs apart where the
    /// train comes back the same way.
    public mutating func fill(_ status: TrainStatus, heading: Double? = nil, at now: Date) -> TrainStatus {
        guard status.stops.isEmpty, let source, let name = status.trainName, covers(name) else { return status }
        var filled = status
        filled.stops = source.stops
        filled.destination = status.destination ?? source.destination
        filled.route = status.route ?? source.route
        filled.hasLiveData = source.hasLiveData

        if let position = status.position {
            fix = (position, (status.speed ?? 0) >= 20 ? heading : nil, now)
        }
        // Straight lines between the stops where the source has no shape.
        let line = filled.route ?? Route(points: source.stops.filter { !$0.cancelled }.compactMap(\.coordinate))
        if line.length > 0, let position = lastPosition(of: name, at: now) {
            let place = line.projection(of: position, heading: fix?.heading)
            // Further off, the train is diverted, or this isn't its line: then the clock decides.
            if place.offset < (place.pieceLength > 2_000 ? 30 : 5) {
                filled = filled.passingStops(at: place.along, on: line)
                filled.progress = min(max(place.along / line.length, 0), 1)
                return filled
            }
        }

        for index in filled.stops.indices {
            let stop = filled.stops[index]
            filled.stops[index].passed = (stop.departure ?? stop.arrival).map { $0 <= now } ?? stop.passed
        }
        filled.nextStopID = filled.stops.first { !$0.passed && !$0.cancelled }?.id
        if let start = filled.stops.first?.departure, let end = filled.stops.last?.arrival, end > start {
            filled.progress = min(max(now.timeIntervalSince(start) / end.timeIntervalSince(start), 0), 1)
        }
        return filled
    }

    /// Where the train was last seen, up to a few minutes ago; `nil` when its stops aren't borrowed.
    public func lastPosition(of trainName: String, at now: Date) -> Coordinate? {
        guard let fix, covers(trainName), now.timeIntervalSince(fix.at) < Self.fixLasts else { return nil }
        return fix.position
    }
}
