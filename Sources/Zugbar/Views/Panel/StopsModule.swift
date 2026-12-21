import SwiftUI
import ZugbarCore

/// The stops with the train between them, and where the user gets on and off; a click sets the destination.
struct StopsModule: View {
    let monitor: TrainMonitor
    let status: TrainStatus
    /// The map shows what the train is passing.
    var hasMap = false
    @Environment(\.strings) private var strings
    @AppStorage("showPassedStops") private var showPassedStops = false
    @AppStorage("showAllStops") private var showAllStops = false

    private enum Entry: Identifiable {
        /// By its place in the trip: a train can come through a station twice.
        case stop(Int, Stop)
        case train(TrainPlace)
        case more(Int)

        var id: Int {
            switch self {
            case .stop(let index, _): index
            case .train: -1
            case .more: -2
            }
        }
    }

    var body: some View {
        let place = monitor.place
        // The last stop the train has got to.
        let reached = place?.from ?? status.stops.lastIndex(where: \.passed) ?? -1
        let passed = max(reached, 0)
        VStack(alignment: .leading, spacing: 0) {
            if passed > 0 {
                fold(strings.passedStops(passed), open: showPassedStops, line: showPassedStops ? .none : .done) { showPassedStops.toggle() }
            }
            ForEach(entries(from: showPassedStops ? 0 : passed, reached: reached, place: place)) { entry in
                switch entry {
                case .stop(let index, let stop): row(stop, at: index, reached: reached, place: place)
                case .train(let place): TrainRow(progress: place.progress, text: monitor.wayLeft(place, strings, hasMap: hasMap))
                case .more(let count): fold(strings.moreStops(count), open: showAllStops, line: .ahead) { showAllStops.toggle() }
                }
            }
        }
    }

    /// All stops from `start` on, those in the middle of a long list folded away, but not the user's own; and the train
    /// between two.
    private func entries(from start: Int, reached: Int, place: TrainPlace?) -> [Entry] {
        let stops = status.stops
        let plan = monitor.journey.plan
        let own = [plan?.destinationStopID, plan?.boardingStopID]
        let foldable = stops.count - 1 - reached > 6
            ? stops.indices.filter { $0 > reached + 3 && $0 < stops.count - 1 && !own.contains(stops[$0].id) } : []
        var entries: [Entry] = []
        for index in stops.indices.dropFirst(start) {
            if index == foldable.first { entries.append(.more(foldable.count)) }
            if !showAllStops, foldable.contains(index) { continue }
            entries.append(.stop(index, stops[index]))
            if let place, !place.isStanding, place.from == index { entries.append(.train(place)) }
        }
        return entries
    }

    private func fold(_ title: String, open: Bool, line: TimetableLine.Part, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy) { action() } } label: {
            SheetRow {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.callout)
            } label: {
                Text(title).font(.callout)
            } trailing: { EmptyView() }
                .foregroundStyle(.secondary)
                .onLine(above: line, below: line)
        }
        .buttonStyle(.plain)
    }

    private func row(_ stop: Stop, at index: Int, reached: Int, place: TrainPlace?) -> some View {
        let isHere = place?.isStanding == true && index == reached
        let isBehind = index < reached || index == reached && !isHere
        let role = role(of: stop, isHere: isHere, isBehind: isBehind, isNext: place.map { $0.next == index } ?? (stop.id == status.nextStop?.id))
        // A button rather than a tap gesture, so the keyboard and VoiceOver can reach it too.
        return Button { monitor.journey.toggleDestination(stop) } label: {
            // The train on the line says it's the next one.
            StopRow(stop: stop, role: role, estimate: monitor.estimate(for: stop), isHere: isHere, saysNext: place == nil)
                .onLine {
                    let above: TimetableLine.Part = index == 0 ? .none : index <= reached ? .done : .ahead
                    let below: TimetableLine.Part = index == status.stops.count - 1 ? .none : isBehind ? .done : .ahead
                    if isHere {
                        ZStack {
                            TimetableLine(above: above, below: below)
                            TrainMark(size: 20)
                        }
                    } else {
                        TimetableLine(above: above, below: below, mark: role == .destination || role == .boarding ? .main : isBehind ? .passed : .ahead)
                    }
                }
        }
        .buttonStyle(RowButtonStyle())
        .disabled(stop.passed)
        .contextMenu { menu(for: stop) }
    }

    private func role(of stop: Stop, isHere: Bool, isBehind: Bool, isNext: Bool) -> StopRow.Role {
        let plan = monitor.journey.plan
        if stop.id == plan?.destinationStopID { return .destination }
        if stop.id == plan?.boardingStopID { return .boarding }
        if isHere { return .here }
        if stop.passed || isBehind { return .passed }
        return isNext ? .next : .plain
    }

    @ViewBuilder
    private func menu(for stop: Stop) -> some View {
        if !stop.passed {
            let isDestination = stop.id == monitor.journey.plan?.destinationStopID
            Button(isDestination ? strings.removeDestination : strings.getOffHere) { monitor.journey.toggleDestination(stop) }
            // Only useful before boarding, i.e. when following a train online.
            if monitor.isOnline {
                let isBoarding = stop.id == monitor.journey.plan?.boardingStopID
                Button(isBoarding ? strings.removeBoarding : strings.getOnHere) { monitor.journey.toggleBoarding(stop) }
            }
        }
    }
}

struct StopRow: View {
    enum Role { case plain, next, here, boarding, destination, passed }

    let stop: Stop
    let role: Role
    let estimate: ArrivalEstimate?
    /// The train stands here.
    let isHere: Bool
    var saysNext = true
    @Environment(\.strings) private var strings

    var body: some View {
        let isOwn = role == .destination || role == .boarding
        SheetRow {
            time.font(isOwn ? .body.weight(.semibold) : .body)
        } label: {
            HStack(spacing: 5) {
                Text(stop.name).fontWeight(isOwn ? .semibold : .regular).strikethrough(stop.cancelled).lineLimit(1)
                if !stop.cancelled { DelayBadge(minutes: delay).font(.callout) }
                if let tag { Text(tag).font(.callout).foregroundStyle(.secondary) }
            }
            if stop.cancelled {
                Text(strings.cancelled).font(.callout).foregroundStyle(.red)
            } else if role == .next, saysNext {
                Text(strings.nextStopShort).font(.callout).foregroundStyle(.secondary)
            }
        } trailing: {
            if let track = stop.track, !stop.cancelled {
                Text(strings.shortTrack(track)).foregroundStyle(stop.trackChanged ? .orange : .secondary)
                    .help(strings.track(of: stop) ?? "")
            }
        }
        .monospacedDigit()
        .opacity(role == .passed ? 0.5 : 1)
        .help(([stop.name, stop.cancelled ? strings.noStopHere : nil, reported] + stop.delayReasons
            + [stop.passed || stop.cancelled ? nil : role == .destination ? strings.removeDestination : strings.getOffHere]).compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.spokenStop(stop, isHere: isHere, isNext: role == .next, isDestination: role == .destination, isBoarding: role == .boarding,
                                               estimate: estimate))
        .accessibilityHint(stop.passed ? "" : role == .destination ? strings.removeDestination : strings.getOffHere)
    }

    /// The time that counts there: departure where the user gets on, else arrival.
    private var due: Date? {
        role == .boarding ? stop.departure ?? stop.arrival : stop.arrival ?? stop.departure
    }

    /// By Zugbar's own estimate where that's the time in front.
    private var delay: Int? {
        if role == .boarding { return stop.departureDelayMinutes }
        guard let estimate else { return stop.delayMinutes }
        return stop.scheduledArrival.map { Int((estimate.arrival.timeIntervalSince($0) / 60).rounded()) }
    }

    private var reported: String? { estimate == nil ? nil : stop.arrival.map { strings.reported($0.formatted(.dateTime.hour().minute())) } }

    @ViewBuilder private var time: some View {
        if let estimate {
            Text(estimate.arrival, format: .dateTime.hour().minute())
        } else if let due {
            Text(due, format: .dateTime.hour().minute())
                .strikethrough(stop.cancelled)
                .foregroundStyle(stop.cancelled ? .secondary : .primary)
        } else {
            Text("–").foregroundStyle(.secondary)
        }
    }

    private var tag: String? {
        switch role {
        case .destination: strings.destinationShort
        case .boarding: strings.boardingShort
        case .here: strings.trainIsHere
        case .plain, .next, .passed: nil
        }
    }
}

/// How far the train still is from where the user, or whoever is waiting, stands.
struct ApproachModule: View {
    let monitor: TrainMonitor
    let status: TrainStatus
    @Environment(\.strings) private var strings

    struct Approach {
        var text: String
        var detail: String?
        var distance: String?
    }

    static func approach(_ monitor: TrainMonitor, _ status: TrainStatus, _ strings: Strings) -> Approach? {
        let now = monitor.now
        guard let stop = monitor.focusStop, !stop.cancelled, !stop.passed else { return nil }
        if stop.isCurrent(at: now), monitor.arrivals[stop.id] == nil { return Approach(text: strings.trainAtPlatform) }
        guard let count = status.stopsBefore(stop, at: now) else { return nil }
        let index = status.stops.lastIndex { $0.id == stop.id }
        let kilometers = monitor.place.flatMap { place in index.flatMap { status.kilometers(from: place, to: $0) } }
        let distance = kilometers.flatMap { $0 >= 1 ? "\(Int($0.rounded())) km" : nil }
        let text: String
        if count == 0, let arrival = stop.arrival {
            text = strings.trainArrives(MenuTitle.countdown(to: arrival, from: now, nowLabel: strings.now))
        } else if count > 0 {
            text = strings.stopsBefore(count)
        } else if distance != nil {
            text = strings.onTheWay
        } else {
            return nil
        }
        return Approach(text: text, detail: status.lastStop(before: stop, at: now).map { strings.lastStop($0.name) }, distance: distance)
    }

    var body: some View {
        if let approach = Self.approach(monitor, status, strings) {
            IconRow(icon: "location.fill") {
                Text(approach.text).monospacedDigit().lineLimit(1)
                if let detail = approach.detail { Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            } trailing: {
                if let distance = approach.distance { Text(distance).monospacedDigit() }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
