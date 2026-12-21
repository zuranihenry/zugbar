import SwiftUI
import ZugbarCore

/// The trips recorded on board: the year in figures, and each with its chart.
struct TripList: View {
    let monitor: TrainMonitor
    @Bindable var window: WindowState
    /// The year under review once the user stepped away from the default. A plain `State` value: the `@State`
    /// macro needs a plugin the Command Line Tools lack.
    private var chosenYear = State<Int?>(initialValue: nil)
    @Environment(\.strings) private var strings

    /// Spelled out: older compilers make the memberwise one private because of `chosenYear`.
    init(monitor: TrainMonitor, window: WindowState) {
        self.monitor = monitor
        self.window = window
    }

    var body: some View {
        let log = window.trips(monitor)
        if log.trips.isEmpty {
            Text(strings.noTrips).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ColumnScroll {
                VStack(alignment: .leading, spacing: 12) {
                    year(log)
                    Divider()
                    VStack(spacing: 0) { ForEach(log.trips) { row($0) } }
                }
            }
        }
        ColumnBar {
            BottomBar {
                Button(strings.exportCSV) { export(log) }.buttonStyle(TextButtonStyle()).disabled(log.trips.isEmpty)
            } tools: {
                MoreButton(monitor: monitor, isWindow: true)
            }
        }
    }

    @ViewBuilder
    private func year(_ log: TripLog) -> some View {
        // Latest first. This year, or the last one with trips; a chosen year stays until its trips are gone.
        let years = log.years()
        let year = chosenYear.wrappedValue.flatMap { years.contains($0) ? $0 : nil } ?? years.first ?? 0
        let index = years.firstIndex(of: year) ?? 0
        HStack(spacing: 2) {
            Text(String(year)).font(.title2.weight(.semibold)).monospacedDigit()
            Spacer()
            // Only years with trips, and no arrows while there is just one.
            if years.count > 1 {
                ToolButton(icon: "chevron.left", help: strings.earlierYear) { chosenYear.wrappedValue = years[index + 1] }
                    .disabled(index + 1 >= years.count)
                ToolButton(icon: "chevron.right", help: strings.laterYear) { chosenYear.wrappedValue = years[index - 1] }
                    .disabled(index == 0)
            }
        }
        YearReviewGrid(review: log.review(year: year))
    }

    @ViewBuilder
    private func row(_ trip: Trip) -> some View {
        let isChosen = trip.id == window.trip
        Button { withAnimation(.snappy) { window.trip = isChosen ? nil : trip.id } } label: { TripRow(trip: trip) }
            .buttonStyle(RowButtonStyle(isSelected: isChosen))
            .accessibilityAddTraits(isChosen ? .isSelected : [])
            .contextMenu {
                Button(strings.deleteTrip, role: .destructive) { monitor.trips.delete(trip.id) }
                    .disabled(window.madeUpTrips != nil || monitor.demoMode)
            }
        if isChosen, (trip.samples?.count ?? 0) > 1 { RideCharts(trip: trip).padding(.vertical, 10) }
    }

    private func export(_ log: TripLog) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Zugbar.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? log.csv().write(to: url, atomically: true, encoding: .utf8)
    }
}

/// A year in a few figures, three to a row. A figure without data behind it is left out.
private struct YearReviewGrid: View {
    let review: YearReview
    @Environment(\.strings) private var strings
    @Environment(\.locale) private var locale

    private struct Figure: Identifiable {
        let value: String
        let label: String
        var help: String?
        var id: String { label }
    }

    var body: some View {
        let figures = figures
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            ForEach(Array(stride(from: 0, to: figures.count, by: 3)), id: \.self) { row in
                GridRow {
                    ForEach(figures[row..<min(row + 3, figures.count)]) { cell($0) }
                }
            }
            // Two station names need the whole width.
            if let pair = review.mostRidden {
                cell(Figure(value: "\(pair.from) ↔ \(pair.to)", label: strings.reviewMostRidden(pair.count)))
                    .gridCellColumns(3)
            }
        }
        .padding(.vertical, 2)
    }

    private var number: IntegerFormatStyle<Int> { .number.locale(locale) }

    private var figures: [Figure] {
        var figures = [
            Figure(value: review.trips.formatted(number), label: strings.reviewTrips(review.trips)),
            Figure(value: "\(Int(review.distance.rounded()).formatted(number)) km", label: strings.reviewDistance),
            Figure(value: duration(review.duration), label: strings.reviewDuration),
        ]
        if let percent = review.onTimePercent {
            figures.append(Figure(value: strings.reviewPercent(percent), label: strings.reviewOnTime(of: review.tripsWithDelay),
                                  help: strings.reviewOnTimeHelp))
            figures.append(Figure(value: "\(review.delayMinutes.formatted(number)) min", label: strings.reviewDelay))
        }
        if let fastest = review.fastest {
            figures.append(Figure(value: "\(fastest.topSpeed) km/h", label: strings.reviewFastest(fastest.train)))
        }
        return figures
    }

    private func cell(_ figure: Figure) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(figure.value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(figure.label).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(figure.help ?? "")
        .accessibilityElement(children: .combine)
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds / 3600), minutes = Int(seconds / 60) % 60
        return hours > 0 ? "\(hours.formatted(number)) h \(minutes) min" : "\(minutes) min"
    }
}

private struct TripRow: View {
    let trip: Trip
    @Environment(\.strings) private var strings
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                // The origin gives way first: the destination is what tells trips apart.
                HStack(spacing: 0) {
                    Text("\(trip.train) · \(trip.from)").lineLimit(1)
                    Text(" → \(trip.to)").lineLimit(1).layoutPriority(1)
                }
                Text(details).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let refund = trip.refund, let delay = trip.arrivalDelay {
                // An hour or more late: part of the fare may be due back.
                Image(systemName: "eurosign.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help(strings.refundMarker(delay, percent: refund.rawValue))
                    .accessibilityLabel(strings.refundMarker(delay, percent: refund.rawValue))
            }
            DelayBadge(minutes: trip.arrivalDelay)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .help("\(trip.train) · \(trip.from) → \(trip.to)")
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        let date = trip.start.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
        let hours = Int(trip.duration / 3600), minutes = Int(trip.duration / 60) % 60
        let duration = hours > 0 ? "\(hours) h \(minutes) min" : "\(minutes) min"
        return "\(date) · \(Int(trip.distance.rounded())) km · \(duration) · \(strings.top(trip.topSpeed))"
    }
}
