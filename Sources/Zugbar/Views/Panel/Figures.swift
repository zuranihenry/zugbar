import SwiftUI
import ZugbarCore

/// A number with what it means under it.
struct Figure: Equatable {
    var value: String
    var caption: String
    var tone = Tone.plain
    var icon: String?
    var help = ""
    var spoken: String?
}

extension TrainMonitor {
    /// The connection's track while changing, else the one at the stop the headline is about.
    private var focusTrack: (track: String, instead: String?)? {
        if situation == .transfer, let track = journey.plan?.connection?.track { return (track, nil) }
        guard let stop = focusStop, !stop.cancelled, let track = stop.track else { return nil }
        return (track, stop.trackChanged ? stop.scheduledTrack : nil)
    }

    /// Nil when there's nothing to say, e.g. no seat known.
    func figure(_ module: PanelModule, _ strings: Strings) -> Figure? {
        guard let status else { return nil }
        switch module {
        case .speed:
            if let shown = shownSpeed {
                let estimated = shown.estimated != nil
                return Figure(value: (estimated ? "≈ " : "") + "\(shown.value)", caption: "km/h", tone: estimated ? .quiet : .plain,
                              icon: isTopSpeed && !estimated && shown.value > 0 ? "gauge.with.dots.needle.100percent" : nil,
                              help: shown.estimated.map { strings.estimateLabel($0) + "\n" + strings.estimateHelp($0) } ?? "",
                              spoken: estimated ? strings.spokenEstimate(shown.value, source: strings.estimated) : strings.spokenSpeed(shown.value))
            }
            return Figure(value: "–", caption: "km/h", tone: .quiet, help: status.isOnline ? strings.speedOnlyOnBoard : strings.noGPS,
                          spoken: status.isOnline ? strings.speedOnlyOnBoard : strings.noGPS)
        case .topSpeed:
            guard topSpeed > 0 else { return nil }
            return Figure(value: "\(topSpeed)", caption: strings.topCaption, icon: "gauge.with.dots.needle.100percent", help: strings.topHelp)
        case .track:
            guard let (track, instead) = focusTrack else { return nil }
            return Figure(value: track, caption: instead.map(strings.trackInstead) ?? strings.trackCaption, tone: instead == nil ? .plain : .warning)
        case .coach:
            guard let seat = seatShown else { return nil }
            return Figure(value: seat.coach, caption: seat.number.map(strings.coachWithSeat) ?? strings.coachField)
        case .sector:
            guard let seat = seatShown, coachesAreAtBoarding || situation == .transfer, let coach = coachesShownNow?.coach(seat.coach)
            else { return nil }
            if coach.closed { return Figure(value: "–", caption: strings.coachClosed, tone: .warning) }
            return coach.sector.map { Figure(value: $0, caption: strings.sectorCaption) }
        case .stopsLeft:
            guard let stop = focusStop, let index = status.stops.lastIndex(where: { $0.id == stop.id }) else { return nil }
            let left = status.stops[...index].dropFirst(place.map { $0.from + 1 } ?? 0).filter { !$0.passed && !$0.cancelled }.count
            return left > 0 ? Figure(value: "\(left)", caption: strings.stopsCaption(left)) : nil
        default:
            return nil
        }
    }

    /// The seat on the train that matters now: the next one while changing.
    var seatShown: Seat? {
        situation == .transfer && journey.plan?.connection != nil ? journey.plan?.connection?.seat : journey.plan?.seat
    }

    /// The coaches of the train that matters now.
    var coachesShownNow: CoachSequence? {
        guard situation == .transfer, let connection = journey.plan?.connection else { return coaches }
        if demoMode || madeUpCoaches { return CoachSequence.numbersCoaches(connection.name) ? DemoCoaches.sequence : nil }
        return journey.destination.flatMap { journey.coachSequence(at: $0, connection: connection) }
    }

    func wifiNews(_ strings: Strings) -> String? {
        status?.internet.flatMap { internet in
            strings.wifiNews(internet, measured: link.reading.flatMap { $0.quality == internet.current ? $0 : nil }, now: now)
        }
    }

    /// What Zugbar measured, and where the forecast comes from.
    func wifiDetails(_ strings: Strings) -> String {
        guard let internet = status?.internet else { return "" }
        var lines = [strings.wifi(internet.current, measured: link.reading.flatMap { $0.quality == internet.current ? $0 : nil })]
        if let measured = link.reading { lines.append(strings.wifiMeasured(measured)) }
        if internet.learned { lines.append(strings.wifiForecastHelp) }
        return lines.joined(separator: "\n")
    }
}

struct FigureView: View {
    let figure: Figure

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(figure.value)
                    .font(.title.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(figure.tone == .quiet ? .primary : figure.tone.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let icon = figure.icon { Image(systemName: icon).font(.callout).foregroundStyle(.orange) }
            }
            Text(figure.caption).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(figure.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(figure.spoken ?? "\(figure.caption) \(figure.value)")
    }
}

/// Figures three to a row, or two if that's all.
struct FigureGrid: View {
    let monitor: TrainMonitor
    let modules: [PanelModule]
    @Environment(\.strings) private var strings

    var body: some View {
        let shown = modules.compactMap { module in monitor.figure(module, strings).map { (module: module, figure: $0) } }
        let columns = min(max(shown.count, 2), 3)
        if !shown.isEmpty {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: shown.count, by: columns)), id: \.self) { row in
                    GridRow {
                        ForEach(shown[row..<min(row + columns, shown.count)], id: \.module) { FigureView(figure: $0.figure) }
                        // Keeps the columns where they are in a row with fewer.
                        ForEach(0..<max(0, row + columns - shown.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                    }
                }
            }
        }
    }
}
