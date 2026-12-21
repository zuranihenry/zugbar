import SwiftUI
import ZugbarCore

extension Connection.Transfer {
    var tone: Tone {
        switch self {
        case .comfortable: .quiet
        case .tight: .warning
        case .atRisk, .cancelled: .bad
        }
    }
}

extension Connection {
    /// Where it takes the user, else where it goes.
    var goal: String { finalStop ?? headsign ?? "" }
}

/// The trains after this one: the connection, others to take instead when it comes to changing, and those after it.
struct ConnectionModule: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings

    var body: some View {
        let journey = monitor.journey
        VStack(alignment: .leading, spacing: 0) {
            if let connection = journey.plan?.connection {
                ConnectionRow(connection: connection, arrival: journey.destination.flatMap(monitor.bestArrival), isNext: monitor.situation == .transfer) {
                    journey.removeConnection()
                }
                if monitor.situation == .transfer {
                    ForEach(monitor.alternatives.routes.map { (id: ConnectionSearch.id($0), trains: $0) }, id: \.id) { route in
                        Button { journey.chooseRoute(route.trains) } label: { AlternativeRow(route: route.trains) }
                            .buttonStyle(RowButtonStyle())
                            .help(strings.takeSuggestion)
                    }
                }
                let route = journey.plan?.route ?? []
                ForEach(Array(zip(route, route.dropFirst())), id: \.1.tripID) { before, leg in
                    OnwardRow(leg: leg, arrival: before.finalArrival)
                }
            } else if journey.destination != nil, journey.connections.isAdding {
                ConnectionPicker(monitor: monitor)
            } else if journey.destination != nil {
                if let suggestion = monitor.calendarSuggestion { CalendarSuggestionRow(monitor: monitor, suggestion: suggestion) }
                Button { journey.connections.isAdding = true } label: {
                    IconRow(icon: "plus.circle") { Text(strings.addConnection).foregroundStyle(.secondary) } trailing: { EmptyView() }
                }
                .buttonStyle(RowButtonStyle())
            } else if let suggestion = monitor.calendarSuggestion {
                CalendarSuggestionRow(monitor: monitor, suggestion: suggestion)
            }
        }
    }

    /// Whether there's anything to show.
    static func hasContent(_ monitor: TrainMonitor) -> Bool {
        monitor.journey.plan?.connection != nil || monitor.journey.destination != nil || monitor.calendarSuggestion != nil
    }
}

/// A booked connection from the calendar, offered for the train shown; nothing changes until the user takes it.
struct CalendarSuggestionRow: View {
    let monitor: TrainMonitor
    let suggestion: CalendarJourney.Suggestion
    @Environment(\.strings) private var strings

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar").foregroundStyle(.secondary)
            Text(strings.calendarSuggestion(suggestion)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(strings.takeSuggestion) { monitor.journey.take(suggestion) }.buttonStyle(ChipStyle(selected: true))
            Button { monitor.calendar.dismiss(suggestion) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help(strings.dismissSuggestion)
                .accessibilityLabel(strings.dismissSuggestion)
        }
        .padding(.vertical, 5)
    }
}

private struct ConnectionRow: View {
    let connection: Connection
    let arrival: Date?
    /// While changing, the time leads the row like those of the other trains to take.
    let isNext: Bool
    let remove: () -> Void
    @Environment(\.strings) private var strings

    var body: some View {
        let transfer = connection.transfer(after: arrival)
        SheetRow {
            if isNext, let departure = connection.departure {
                Text(departure, format: .dateTime.hour().minute()).fontWeight(.semibold).monospacedDigit()
            }
        } label: {
            Text("\(Text(connection.name).fontWeight(.semibold)) \(Text(strings.to(connection.goal)))").lineLimit(1)
            HStack(spacing: 5) {
                if !isNext, let departure = connection.departure { Text(departure, format: .dateTime.hour().minute()).monospacedDigit() }
                DelayBadge(minutes: connection.delayMinutes)
                if let transfer { Text(strings.transfer(transfer)).foregroundStyle(transfer.tone.color) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if connection.live == false, !connection.cancelled {
                // The time above is the timetable's: nothing says the train is on time.
                Text(strings.timetableOnly).font(.callout).foregroundStyle(.secondary)
            }
        } trailing: {
            HStack(spacing: 8) {
                if let track = connection.track { Text(strings.shortTrack(track)).monospacedDigit() }
                Button(action: remove) { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(.borderless)
                    .help(strings.removeConnection)
                    .accessibilityLabel(strings.removeConnection)
            }
        }
        .onLine {
            if !isNext || connection.departure == nil { RowIcon(name: "arrow.triangle.swap") }
        }
    }
}

private struct AlternativeRow: View {
    let route: [Connection]
    @Environment(\.strings) private var strings

    var body: some View {
        if let first = route.first {
            SheetRow {
                if let departure = first.departure { Text(departure, format: .dateTime.hour().minute()).monospacedDigit() }
            } label: {
                HStack(spacing: 5) {
                    Text(route.map { TransitousClient.lineName(from: $0.name) }.joined(separator: " · ")).lineLimit(1)
                    DelayBadge(minutes: first.delayMinutes).font(.callout)
                }
                if let arrival = route.last?.finalArrival {
                    Text(strings.arrives(arrival.formatted(.dateTime.hour().minute())) + (route.count > 1 ? " · " + strings.changes(route.count - 1) : ""))
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
            } trailing: {
                if let track = first.track { Text(strings.shortTrack(track)).monospacedDigit() }
            }
        }
    }
}

/// A later train of the journey: when and where it leaves, where it takes the user, and the time to change.
private struct OnwardRow: View {
    let leg: Connection
    /// When the train before gets to where this one leaves.
    let arrival: Date?
    @Environment(\.strings) private var strings

    var body: some View {
        let transfer = leg.transfer(after: arrival)
        IconRow(icon: "arrow.turn.down.right") {
            Text("\(Text(leg.name).fontWeight(.semibold)) \(Text(strings.to(leg.goal)))").lineLimit(1)
            HStack(spacing: 5) {
                if let departure = leg.departure { Text(departure, format: .dateTime.hour().minute()).monospacedDigit() }
                DelayBadge(minutes: leg.delayMinutes)
                if let transfer { Text(strings.transfer(transfer)).foregroundStyle(transfer.tone.color) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        } trailing: {
            if let track = leg.track { Text(strings.shortTrack(track)).monospacedDigit() }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ConnectionPicker: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings

    var body: some View {
        @Bindable var search = monitor.journey.connections
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.swap").foregroundStyle(.secondary)
                TextField(strings.continueTo, text: $search.query)
                    .textFieldStyle(.plain)
                    .onSubmit { if let first = search.targets.first { search.choose(first) } }
                    .onExitCommand { search.isAdding = false }
                Button { search.isAdding = false } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(strings.cancel)
                    .accessibilityLabel(strings.cancel)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary, in: Capsule())

            StationSuggestions(stations: Array(search.targets.prefix(4))) { search.choose($0) }

            ForEach(search.options.map { (id: ConnectionSearch.id($0), trains: $0) }, id: \.id) { route in
                Button { monitor.journey.chooseRoute(route.trains) } label: { RouteRow(route: route.trains) }.buttonStyle(RowButtonStyle())
            }
            if search.hasLater, search.message == nil {
                Button(strings.laterConnections) { search.loadLater() }.buttonStyle(.borderless).padding(.vertical, 4)
            }
            if let message = search.message {
                HStack {
                    Text(strings.message(message)).foregroundStyle(.secondary)
                    if message == .regionalOff {
                        Spacer()
                        Button(strings.enableRegional) { search.enableRegionalAndRetry() }.buttonStyle(ChipStyle())
                    }
                }
                .font(.callout)
                .padding(.vertical, 4)
            }
        }
    }
}

struct StationSuggestions: View {
    let stations: [TransitousClient.Station]
    let choose: (TransitousClient.Station) -> Void

    var body: some View {
        ForEach(stations) { station in
            Button { choose(station) } label: {
                Label(station.name, systemImage: "building.columns")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
        }
    }
}

/// A way from A to B in one row: when it leaves, its trains, how long it takes, and when it's there.
struct RouteRow: View {
    let route: [Connection]
    @Environment(\.strings) private var strings

    var body: some View {
        if let first = route.first, let last = route.last {
            let cancelled = route.contains(where: \.cancelled)
            SheetRow {
                VStack(alignment: .leading, spacing: 1) {
                    if let departure = first.departure {
                        Text(departure, format: .dateTime.hour().minute()).fontWeight(.semibold).strikethrough(cancelled)
                    }
                    if let track = first.track { Text(strings.shortTrack(track)).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                }
            } label: {
                Text(route.map { TransitousClient.lineName(from: $0.name) }.joined(separator: " · ")).fontWeight(.medium).lineLimit(1)
                HStack(spacing: 5) {
                    Text(details(first, last, cancelled: cancelled)).foregroundStyle(cancelled ? .red : .secondary)
                    DelayBadge(minutes: first.delayMinutes)
                }
                .font(.callout)
                .lineLimit(1)
            } trailing: {
                if let arrival = last.finalArrival { Text(arrival, format: .dateTime.hour().minute()).foregroundStyle(.primary) }
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
        }
    }

    private func details(_ first: Connection, _ last: Connection, cancelled: Bool) -> String {
        if cancelled { return strings.cancelled }
        var parts = [route.count == 1 ? strings.direct : strings.changes(route.count - 1)]
        if let departure = first.departure, let arrival = last.finalArrival, arrival > departure {
            parts.append(strings.span(arrival.timeIntervalSince(departure)))
        }
        // The tightest change says whether the whole way works out.
        let worst = zip(route, route.dropFirst()).compactMap { $1.transfer(after: $0.finalArrival) }.max { $0.severity < $1.severity }
        if let worst, worst.severity > 0 { parts.append(strings.transfer(worst)) }
        return parts.joined(separator: " · ")
    }
}
