import SwiftUI
import ZugbarCore

extension CoachSequence.Feature {
    var icon: String {
        switch self {
        case .restaurant: "fork.knife"
        case .quiet: "speaker.slash.fill"
        case .family: "figure.2.and.child.holdinghands"
        case .infants: "stroller.fill"
        case .bikes: "bicycle"
        case .wheelchair: "figure.roll"
        case .comfort: "star.fill"
        }
    }
}

extension CoachSequence.Coach {
    /// In the order the features are listed, whatever set order says.
    var listedFeatures: [CoachSequence.Feature] { CoachSequence.Feature.allCases.filter(features.contains) }

    func details(_ strings: Strings, sector shows: Bool) -> String {
        var parts = [strings.coach(number)]
        if closed { parts.append(strings.coachClosed) }
        if firstClass { parts.append(secondClass ? strings.bothClasses : strings.firstClass) } else if secondClass { parts.append(strings.secondClass) }
        parts += listedFeatures.map(strings.name(of:))
        if shows, let sector { parts.append(strings.sector(sector)) }
        return parts.joined(separator: " · ")
    }
}

/// The train from the side: each coach a block, the user's in color, over the platform's sectors. A click on a coach
/// says that's where the user sits.
struct CoachPlan: View {
    let sequence: CoachSequence
    let seat: Seat?
    /// Whether the sectors are those of the platform that matters now.
    let showsSectors: Bool
    var height: CGFloat = 26
    let choose: (CoachSequence.Coach) -> Void
    @Environment(\.strings) private var strings

    var body: some View {
        let own = seat.flatMap { sequence.coach($0.coach) }
        VStack(spacing: 3) {
            CoachLayout(spans: spans) {
                ForEach(Array(sequence.coaches.enumerated()), id: \.offset) { index, coach in
                    block(coach, isOwn: coach == own, isFirst: isEnd(index, -1), isLast: isEnd(index, 1))
                }
            }
            .frame(height: height)
            if showsSectors, !letters.isEmpty {
                CoachLayout(spans: letters.map(\.span)) {
                    ForEach(letters, id: \.name) { letter in
                        Text(letter.name)
                            .font(.caption.weight(letter.name == own?.sector ? .bold : .regular))
                            .foregroundStyle(letter.name == own?.sector ? .primary : .secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 14)
                .accessibilityHidden(true)
            }
        }
    }

    private func isEnd(_ index: Int, _ step: Int) -> Bool {
        let next = index + step
        return !sequence.coaches.indices.contains(next) || sequence.coaches[next].part != sequence.coaches[index].part
    }

    private func block(_ coach: CoachSequence.Coach, isOwn: Bool, isFirst: Bool, isLast: Bool) -> some View {
        Button { choose(coach) } label: {
            VStack(spacing: 1) {
                Text(coach.number).font(.system(size: 10, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                if height >= 30 {
                    Image(systemName: coach.listedFeatures.first?.icon ?? "circle").font(.system(size: 9))
                        .opacity(coach.features.isEmpty ? 0 : 0.8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(isOwn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(isOwn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
            // First class is yellow on the coaches themselves, too.
            .overlay(alignment: .top) { if coach.firstClass { Rectangle().fill(.yellow).frame(height: 3) } }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: isFirst ? 9 : 3, bottomLeadingRadius: 3, bottomTrailingRadius: 3,
                                              topTrailingRadius: isLast ? 9 : 3, style: .continuous))
            .opacity(coach.closed ? 0.4 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(coach.details(strings, sector: showsSectors))
        .accessibilityLabel(coach.details(strings, sector: showsSectors))
        .accessibilityAddTraits(isOwn ? .isSelected : [])
    }

    /// Where each coach stands, as fractions of the whole; evenly spaced where the lengths aren't known.
    private var spans: [ClosedRange<Double>] {
        let coaches = sequence.coaches
        if let bounds {
            return coaches.map { (min($0.start!, $0.end!) - bounds.lowerBound) / bounds.span...(max($0.start!, $0.end!) - bounds.lowerBound) / bounds.span }
        }
        let count = Double(max(coaches.count, 1))
        return coaches.indices.map { Double($0) / count...Double($0 + 1) / count }
    }

    private var bounds: ClosedRange<Double>? {
        let ends = sequence.coaches.compactMap { coach in coach.start.flatMap { start in coach.end.map { (min(start, $0), max(start, $0)) } } }
        guard ends.count == sequence.coaches.count, let low = ends.map(\.0).min(), let high = ends.map(\.1).max(), high > low else { return nil }
        return low...high
    }

    private var letters: [(name: String, span: ClosedRange<Double>)] {
        // The platform's own sectors, cut to the train.
        if let bounds, !sequence.sectors.isEmpty {
            return sequence.sectors.compactMap { sector in
                let low = max(sector.start, bounds.lowerBound), high = min(sector.end, bounds.upperBound)
                guard high - low > bounds.span * 0.03 else { return nil }
                return (sector.name, (low - bounds.lowerBound) / bounds.span...(high - bounds.lowerBound) / bounds.span)
            }
        }
        var letters: [(name: String, span: ClosedRange<Double>)] = []
        for (coach, span) in zip(sequence.coaches, spans) {
            guard let sector = coach.sector else { continue }
            if letters.last?.name == sector { letters[letters.count - 1].span = letters[letters.count - 1].span.lowerBound...span.upperBound }
            else if !letters.contains(where: { $0.name == sector }) { letters.append((sector, span)) }
        }
        return letters
    }
}

private extension ClosedRange<Double> {
    var span: Double { upperBound - lowerBound }
}

/// Puts each view on its fraction of the width, with a hair between neighbors.
private struct CoachLayout: Layout {
    let spans: [ClosedRange<Double>]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 300, height: proposal.height ?? 26)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, span) in zip(subviews, spans) {
            view.place(at: CGPoint(x: bounds.minX + bounds.width * span.lowerBound, y: bounds.minY),
                       proposal: ProposedViewSize(width: max(bounds.width * span.span - 2, 1), height: bounds.height))
        }
    }
}

/// The coaches and where the user sits.
struct CoachesModule: View {
    let monitor: TrainMonitor
    var height: CGFloat = 26
    @Environment(\.strings) private var strings

    private var isConnection: Bool { monitor.situation == .transfer && monitor.journey.plan?.connection != nil }

    var body: some View {
        let sequence = monitor.coachesShownNow
        VStack(alignment: .leading, spacing: 6) {
            if let sequence {
                CoachPlan(sequence: sequence, seat: monitor.seatShown, showsSectors: monitor.coachesAreAtBoarding || isConnection, height: height) {
                    choose($0)
                }
                let goals = sequence.separateDestinations
                if !goals.isEmpty {
                    Label(strings.trainSplits(goals), systemImage: "arrow.triangle.branch").font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            SeatRow(editor: monitor.journey.seatEditor, field: isConnection ? .connection : .destination, seat: monitor.seatShown, sequence: sequence) {
                monitor.journey.setSeat($0, connection: isConnection)
            }
        }
    }

    private func choose(_ coach: CoachSequence.Coach) {
        let seat = monitor.seatShown
        // The same coach again: not there after all.
        let isOwn = seat.map { monitor.coachesShownNow?.coach($0.coach) == coach } == true
        monitor.journey.setSeat(isOwn ? nil : Seat(coach: coach.number, number: nil), connection: isConnection)
    }
}

/// The user's coach and seat in words, or fields to enter them.
struct SeatRow: View {
    @Bindable var editor: SeatEditor
    let field: SeatEditor.Field
    let seat: Seat?
    /// Where the train stops at the station in question, once DB's coach sequence is loaded.
    let sequence: CoachSequence?
    let save: (Seat?) -> Void
    @Environment(\.strings) private var strings

    var body: some View {
        if editor.editing == field {
            HStack(spacing: 6) {
                TextField(strings.coachField, text: $editor.coach).frame(width: 74)
                TextField(strings.seatField, text: $editor.number).frame(width: 74)
                Button(strings.save, action: commit).disabled(Seat(typedCoach: editor.coach, seat: editor.number) == nil)
                Button { editor.editing = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help(strings.cancel)
                    .accessibilityLabel(strings.cancel)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit(commit)
            .onExitCommand { editor.editing = nil }
        } else if let seat {
            HStack(spacing: 8) {
                Text(details(of: seat)).foregroundStyle(problem(with: seat) == nil ? Color.primary : .orange).lineLimit(1)
                Spacer(minLength: 4)
                Button { editor.edit(field, seat: seat) } label: { Image(systemName: "pencil") }
                    .help(strings.changeCoach)
                    .accessibilityLabel(strings.changeCoach)
                Button { save(nil) } label: { Image(systemName: "xmark") }
                    .help(strings.removeCoach)
                    .accessibilityLabel(strings.removeCoach)
            }
            .buttonStyle(.borderless)
            .font(.callout)
        } else {
            HStack(spacing: 8) {
                Button { editor.edit(field, seat: nil) } label: { Label(strings.addCoach, systemImage: "carseat.right.fill") }
                    .buttonStyle(.borderless)
                    .help(strings.coachHint)
                Spacer(minLength: 4)
            }
            .font(.callout)
        }
    }

    private func problem(with seat: Seat) -> String? {
        guard let sequence else { return nil }
        guard let coach = sequence.coach(seat.coach) else { return strings.coachMissing }
        return coach.closed ? strings.coachClosed : nil
    }

    private func details(of seat: Seat) -> String {
        let text = strings.seat(seat)
        if let problem = problem(with: seat) { return text + " · " + problem }
        guard let coach = sequence?.coach(seat.coach) else { return text }
        return ([text] + coach.listedFeatures.filter { $0 != .comfort }.map(strings.name(of:))).joined(separator: " · ")
    }

    private func commit() {
        guard let seat = Seat(typedCoach: editor.coach, seat: editor.number) else { return }
        save(seat)
        editor.editing = nil
    }
}
