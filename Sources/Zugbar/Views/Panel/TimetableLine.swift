import SwiftUI
import ZugbarCore

/// The line a timetable runs along, in the gap between its times and its names. One piece a row, from edge to edge, so
/// the rows make up the whole.
struct TimetableLine: View {
    enum Part { case none, done, ahead }
    enum Mark { case none, passed, ahead, main, between }

    /// Its middle, from a `SheetRow`'s left edge.
    static let place = TimeColumn.width - 2
    static let width: CGFloat = 20

    var above = Part.none
    var below = Part.none
    var mark = Mark.none

    var body: some View {
        VStack(spacing: 0) {
            Self.piece(above)
            dot
            Self.piece(below)
        }
        .frame(width: Self.width)
    }

    /// A shape: a color on its own turns gray in a disabled row.
    static func piece(_ part: Part) -> some View { Rectangle().fill(color(part)).frame(width: 3).frame(maxHeight: .infinity) }

    private static func color(_ part: Part) -> Color {
        switch part {
        case .none: .clear
        case .done: .accentColor
        case .ahead: .primary.opacity(0.24)
        }
    }

    @ViewBuilder private var dot: some View {
        switch mark {
        case .none: EmptyView()
        case .passed: Circle().fill(Color.accentColor).frame(width: 9, height: 9)
        case .ahead: Circle().strokeBorder(.secondary, lineWidth: 2).frame(width: 10, height: 10)
        // A symbol: on glass, a filled shape would be dimmer than the text beside it.
        case .main: Image(systemName: "circle.fill").resizable().foregroundStyle(.primary).frame(width: 11, height: 11)
        case .between: Circle().fill(.secondary).frame(width: 7, height: 7)
        }
    }
}

extension View {
    func onLine(above: TimetableLine.Part, below: TimetableLine.Part, mark: TimetableLine.Mark = .none) -> some View {
        onLine { TimetableLine(above: above, below: below, mark: mark) }
    }

    func onLine(@ViewBuilder _ content: () -> some View) -> some View {
        overlay(alignment: .leading) {
            content().offset(x: TimetableLine.place - TimetableLine.width / 2).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// A row above or below the timetable, its icon in line with the stops.
struct IconRow<Label: View, Trailing: View>: View {
    let icon: String
    @ViewBuilder let label: () -> Label
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        SheetRow { EmptyView() } label: { label() } trailing: { trailing() }
            .onLine { RowIcon(name: icon) }
    }
}

struct RowIcon: View {
    let name: String

    /// Small enough to stay clear of the text beside it.
    var body: some View { Image(systemName: name).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: TimetableLine.width) }
}

/// The train on the line, on its way from the stop above to the one below. Not animated: it moves less than a point a
/// second, and an animation would keep the screen busy all the time.
struct TrainRow: View {
    let progress: Double
    var text: String?
    private static let height: CGFloat = 40

    var body: some View {
        // Clear of the dots above and below.
        let place = 9 + (Self.height - 18) * progress
        SheetRow { EmptyView() } label: {
            Text(text ?? "").fontWeight(.semibold).monospacedDigit().lineLimit(1).padding(.leading, 4).help(text ?? "")
        } trailing: { EmptyView() }
            .offset(y: place - Self.height / 2)
            .frame(height: Self.height)
            .onLine {
                VStack(spacing: 0) {
                    TimetableLine.piece(.done).frame(height: place)
                    TimetableLine.piece(.ahead)
                }
                .frame(width: TimetableLine.width)
                .overlay(alignment: .top) { TrainMark(size: 20).offset(y: place - 10) }
            }
    }
}

/// The train, as on the map.
struct TrainMark: View {
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: "tram.fill")
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.accentColor, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: size * 0.085))
            .shadow(color: .black.opacity(0.35), radius: size * 0.1, y: size * 0.03)
    }
}

/// Just the last stop, the train and the next stop.
struct SectionLine: View {
    let from: String
    let departure: Date?
    let to: String
    let arrival: Date?
    var delay: Int?
    let progress: Double
    var text: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(from, departure).opacity(0.5).onLine(above: .none, below: .done, mark: .passed)
            TrainRow(progress: progress, text: text)
            row(to, arrival, delay: delay).onLine(above: .ahead, below: .none, mark: .ahead)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func row(_ name: String, _ time: Date?, delay: Int? = nil) -> some View {
        SheetRow {
            if let time { Text(time, format: .dateTime.hour().minute()) }
        } label: {
            HStack(spacing: 5) {
                Text(name).lineLimit(1)
                DelayBadge(minutes: delay).font(.callout)
            }
        } trailing: { EmptyView() }
    }
}

/// From one platform to the other, while changing trains.
struct PlatformChange: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings

    var body: some View {
        if let from = monitor.journey.destination?.track, let to = monitor.journey.plan?.connection?.track {
            HStack(spacing: 14) {
                sign(from, isGoal: false)
                Image(systemName: "figure.walk").foregroundStyle(.secondary)
                Line().stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.5, 6])).foregroundStyle(.secondary).frame(height: 2)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                sign(to, isGoal: true)
            }
            .padding(.vertical, 4)
            .accessibilityElement()
            .accessibilityLabel("\(strings.track(from)) → \(strings.track(to))")
        }
    }

    private func sign(_ track: String, isGoal: Bool) -> some View {
        Text(track)
            .font(.title2.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .foregroundStyle(isGoal ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(isGoal ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 10, style: .continuous))
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}
