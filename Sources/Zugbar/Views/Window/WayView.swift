import SwiftUI
import ZugbarCore

/// The part of a train's stops a planned leg uses.
enum Leg {
    static func part(of status: TrainStatus, _ leg: Connection) -> [Stop]? {
        func close(_ a: Date?, _ b: Date?) -> Bool { a.flatMap { a in b.map { abs(a.timeIntervalSince($0)) < 60 } } ?? false }
        guard let start = status.stops.firstIndex(where: { close($0.scheduledDeparture, leg.scheduledDeparture) || $0.name == leg.station }) else { return nil }
        let end = status.stops[start...].dropFirst().firstIndex { $0.name == leg.finalStop || close($0.arrival, leg.finalArrival) } ?? status.stops.count - 1
        return end > start ? Array(status.stops[start...end]) : nil
    }

    /// Along the track where it's known, else straight from stop to stop.
    static func line(of status: TrainStatus, _ leg: Connection) -> [Coordinate]? {
        guard let part = part(of: status, leg) else { return nil }
        let stops: [Coordinate] = part.compactMap(\.coordinate)
        guard stops.count > 1 else { return nil }
        return status.route?.part(from: stops[0], to: stops[stops.count - 1]) ?? stops
    }

    /// The tracks of the trains taken, from where the user gets on to where they get off.
    static func lines(_ route: [Connection]?, _ details: [String: TrainStatus]) -> [[Coordinate]] {
        (route ?? []).compactMap { leg in details[leg.tripID].flatMap { line(of: $0, leg) } }
    }

    static func places(_ route: [Connection]?, _ details: [String: TrainStatus]) -> [OverviewMap.Place] {
        var places: [OverviewMap.Place] = []
        for leg in route ?? [] {
            guard let status = details[leg.tripID], let part = part(of: status, leg) else { continue }
            for (index, stop) in part.enumerated() {
                guard let coordinate = stop.coordinate, !places.contains(where: { $0.isMain && $0.name == stop.name }) else { continue }
                places.append(.init(name: stop.name, coordinate: coordinate, isMain: index == 0 || index == part.count - 1))
            }
        }
        return places
    }
}

/// A planned way from top to bottom, on a line like the timetable's: each train with its stops, and the time to change
/// in between.
struct WayView: View {
    let route: [Connection]
    let details: [String: TrainStatus]
    @Environment(\.strings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(route.enumerated()), id: \.offset) { index, leg in
                if index > 0, let transfer = leg.transfer(after: route[index - 1].finalArrival) {
                    IconRow(icon: "figure.walk") {
                        Text(strings.transfer(transfer)).font(.callout).foregroundStyle(transfer.tone.color)
                    } trailing: { EmptyView() }
                }
                LegView(leg: leg, status: details[leg.tripID])
            }
        }
        .monospacedDigit()
    }
}

private struct LegView: View {
    let leg: Connection
    let status: TrainStatus?
    /// A plain `State` value: the `@State` macro needs a plugin the Command Line Tools lack.
    private var showsStops = State(initialValue: false)
    @Environment(\.strings) private var strings

    /// Spelled out: older compilers make the memberwise one private because of `showsStops`.
    init(leg: Connection, status: TrainStatus?) {
        self.leg = leg
        self.status = status
    }

    var body: some View {
        let part = status.flatMap { Leg.part(of: $0, leg) }
        let between = part.map { Array($0.dropFirst().dropLast()) } ?? []
        VStack(alignment: .leading, spacing: 0) {
            stop(leg.departure, leg.station, track: leg.track, delay: leg.delayMinutes).onLine(above: .none, below: .ahead, mark: .main)
            SheetRow { EmptyView() } label: {
                Text(leg.name).fontWeight(.semibold)
                if let headsign = leg.headsign { Text(strings.to(headsign)).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                if leg.cancelled { Text(strings.cancelled).font(.callout).foregroundStyle(.red) }
                if !between.isEmpty {
                    Button { withAnimation(.snappy) { showsStops.wrappedValue.toggle() } } label: {
                        Label(strings.stopsBetween(between.count), systemImage: showsStops.wrappedValue ? "chevron.down" : "chevron.right")
                            .font(.callout).foregroundStyle(.secondary).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } trailing: { EmptyView() }
                .onLine(above: .ahead, below: .ahead)
            if showsStops.wrappedValue {
                ForEach(between) { between in
                    stop(between.arrival ?? between.departure, between.name, track: between.track, delay: between.delayMinutes)
                        .font(.callout)
                        .onLine(above: .ahead, below: .ahead, mark: .between)
                }
            }
            stop(leg.finalArrival, leg.finalStop ?? leg.headsign ?? "", track: part?.last?.track, delay: part?.last?.delayMinutes)
                .onLine(above: .ahead, below: .none, mark: .main)
        }
    }

    private func stop(_ time: Date?, _ name: String, track: String?, delay: Int?) -> some View {
        SheetRow {
            if let time { Text(time, format: .dateTime.hour().minute()) }
        } label: {
            HStack(spacing: 5) {
                Text(name).lineLimit(1)
                DelayBadge(minutes: delay).font(.callout)
            }
        } trailing: {
            if let track { Text(strings.shortTrack(track)) }
        }
    }
}
