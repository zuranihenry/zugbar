import SwiftUI
import ZugbarCore

/// Every long-distance train on the move, to look through beside the map.
struct LiveTrainList: View {
    let monitor: TrainMonitor
    @Bindable var window: WindowState
    @Environment(\.strings) private var strings

    var body: some View {
        let trains = sorted
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(strings.searchTrains, text: $window.search).textFieldStyle(.plain)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(.quaternary, in: .rect(cornerRadius: 10, style: .continuous))
            HStack(spacing: 6) {
                ForEach(WindowState.Filter.allCases, id: \.self) { choice in
                    Button(name(of: choice)) { window.filter = choice }.buttonStyle(ChipStyle(selected: window.filter == choice))
                        .accessibilityAddTraits(window.filter == choice ? .isSelected : [])
                }
                Spacer(minLength: 0)
                if !trains.isEmpty { Text(trains.count, format: .number).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        list(trains)
        ColumnBar {
            BottomBar {
                Button(window.liveTrain.map { strings.follow($0.name) } ?? strings.followButton) {
                    guard let train = window.liveTrain else { return }
                    monitor.follow(train)
                    window.page = .train
                }
                .buttonStyle(TextButtonStyle(isProminent: true))
                .disabled(window.liveTrain == nil || !monitor.canFollowOthers)
            } tools: {
                MoreButton(monitor: monitor, isWindow: true)
            }
        }
        .task {
            // Megabytes a refresh would be too much; it's a few hundred kilobytes, and only while this page is open.
            while !Task.isCancelled {
                await monitor.picker.loadLiveTrains(olderThan: 150)?.value
                try? await Task.sleep(for: .seconds(monitor.picker.liveTrainsPause))
            }
        }
        .onChange(of: monitor.picker.liveTrains) { _, trains in
            // On its way between the next two stops, or done.
            if let chosen = window.liveTrain { window.liveTrain = trains.first { $0.id == chosen.id } }
        }
    }

    private var sorted: [LiveTrain] {
        let trains = window.liveTrains(monitor)
        switch window.filter {
        case .all:
            let ranks = Dictionary(trains.map { ($0.id, rank($0)) }) { first, _ in first }
            return trains.sorted { a, b in
                let first = ranks[a.id] ?? 99, second = ranks[b.id] ?? 99
                return first == second ? a.name.localizedStandardCompare(b.name) == .orderedAscending : first < second
            }
        case .late: return trains.sorted { $0.delayMinutes > $1.delayMinutes }
        case .fast: return trains.sorted { $0.averageSpeed > $1.averageSpeed }
        }
    }

    /// The kinds of trains around here first; the data reaches from London to Budapest.
    private func rank(_ train: LiveTrain) -> Int {
        ["ICE", "IC", "EC", "ECE", "RJ", "RJX", "NJ", "EN", "FLX", "TGV"].firstIndex { train.name.hasPrefix($0 + " ") } ?? 99
    }

    private func name(of filter: WindowState.Filter) -> String {
        switch filter {
        case .all: strings.allTrains
        case .late: strings.lateTrains
        case .fast: strings.fastTrains
        }
    }

    @ViewBuilder
    private func list(_ trains: [LiveTrain]) -> some View {
        if monitor.picker.liveTrains.isEmpty {
            Group {
                if DataSaver.shared.isOn { Text(strings.savingData) } else { ProgressView().controlSize(.small) }
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(trains) { row($0).id($0.id) } }.padding(.horizontal, 16)
                }
                .onChange(of: window.liveTrain?.id) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id) } }
                }
            }
        }
    }

    private func row(_ train: LiveTrain) -> some View {
        let isChosen = train.id == window.liveTrain?.id
        return Button { window.liveTrain = isChosen ? nil : train } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(train.name).fontWeight(.semibold)
                        if !isChosen { Text(strings.between(train.from, train.to)).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    if window.filter == .fast {
                        Text(strings.averageSpeed(train.averageSpeed)).font(.callout).foregroundStyle(.secondary)
                    } else {
                        DelayBadge(minutes: train.delayMinutes)
                    }
                }
                if isChosen {
                    TimelineView(.periodic(from: .now, by: 10)) { timeline in
                        SectionLine(from: train.from, departure: train.departure, to: train.to, arrival: train.arrival, progress: train.progress(at: timeline.date) ?? 0,
                                    text: train.isShortHop || window.filter == .fast ? nil : strings.averageSpeed(train.averageSpeed))
                    }
                }
            }
            .monospacedDigit()
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(isSelected: isChosen))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
