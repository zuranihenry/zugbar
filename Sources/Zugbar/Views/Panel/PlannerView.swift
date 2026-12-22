import SwiftUI
import ZugbarCore

/// Finding a train or a way: from a station anywhere, from a station to another, or a train by its number.
struct PlannerView: View {
    let monitor: TrainMonitor
    /// The window lists more, and the chosen way stop by stop.
    var isWindow = false
    @Environment(\.strings) private var strings
    @AppStorage("regionalTrains") private var regionalTrains = true
    @AppStorage("minTransferMinutes") private var minTransfer = 0
    private var showsOptions = State(initialValue: false)

    /// Spelled out: older compilers make the memberwise one private because of `showsOptions`.
    init(monitor: TrainMonitor, isWindow: Bool = false) {
        self.monitor = monitor
        self.isWindow = isWindow
    }

    struct Action {
        var title: String
        var isEnabled = true
        var run: () -> Void = {}
    }

    /// What the button at the bottom does with what's entered.
    static func action(_ monitor: TrainMonitor, _ strings: Strings) -> Action {
        let planner = monitor.planner
        if let route = planner.selectedRoute, let first = route.first {
            let isKept = monitor.saved.contains(route)
            // On board a train its portal leads: the way there can only be kept for later.
            guard monitor.canFollowOthers else {
                return Action(title: isKept ? strings.kept : strings.keep) { monitor.saved.toggle(route) }
            }
            return Action(title: strings.follow(TransitousClient.lineName(from: first.name))) { monitor.follow(route) }
        }
        if let train = TrainQuery.train(in: monitor.picker.query) {
            return Action(title: strings.follow(train)) {
                monitor.trainDraft = train
                monitor.trackTrain()
            }
        }
        return Action(title: strings.followButton, isEnabled: false)
    }

    var body: some View {
        let planner = monitor.planner
        VStack(alignment: .leading, spacing: 12) {
            fields
            changedOptions
            if let message = monitor.lookupMessage {
                Text(strings.message(message)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Notice(monitor: monitor)
            if !planner.routes.isEmpty || planner.isSearching || planner.message != nil {
                routes
            } else if monitor.picker.selectedStation != nil {
                departures
            } else if monitor.picker.query.isEmpty {
                ideas
            }
        }
        .onAppear {
            monitor.picker.loadLiveTrains()
            planner.searchIfOptionsChanged()
        }
        // Wherever they were changed.
        .onChange(of: minTransfer) { planner.searchIfOptionsChanged() }
        .onChange(of: regionalTrains) { planner.searchIfOptionsChanged() }
    }

    // MARK: Where from, where to

    private var fields: some View {
        @Bindable var origin = monitor.picker
        @Bindable var planner = monitor.planner
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                VStack(spacing: 0) {
                    field("circle", strings.fromPlaceholder, text: $origin.query, isSet: monitor.picker.selectedStation != nil, canPaste: true) {
                        if TrainQuery.train(in: origin.query) != nil, monitor.picker.selectedStation == nil {
                            Self.action(monitor, strings).run()
                        } else if let first = monitor.picker.stations.first {
                            monitor.picker.choose(first)
                        }
                    }
                    Divider().padding(.leading, 26)
                    field("circle.fill", strings.toPlaceholder, text: $planner.query, isSet: planner.target != nil, canPaste: !origin.query.isEmpty) {
                        if let first = planner.targets.first { planner.choose(first) }
                    }
                }
                VStack(spacing: 7) {
                    ToolButton(icon: "arrow.up.arrow.down", help: strings.swapDirection) { monitor.planner.swap() }
                        .disabled(monitor.picker.selectedStation == nil && planner.target == nil)
                    ToolButton(icon: "slider.horizontal.3", help: strings.searchOptions) { showsOptions.wrappedValue.toggle() }
                        .foregroundStyle(hasChangedOptions ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                        .popover(isPresented: showsOptions.projectedValue, arrowEdge: .bottom) { SearchOptions(planner: planner, now: monitor.now) }
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .background(.quaternary, in: .rect(cornerRadius: 10, style: .continuous))
            if monitor.picker.selectedStation == nil {
                StationSuggestions(stations: Array(monitor.picker.stations.prefix(5))) { monitor.picker.choose($0) }
            }
            if planner.target == nil {
                StationSuggestions(stations: Array(planner.targets.prefix(5))) { planner.choose($0) }
            }
            if let message = monitor.picker.message, planner.routes.isEmpty, !planner.isSearching {
                Text(strings.message(message)).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
        }
    }

    private func field(_ icon: String, _ placeholder: String, text: Binding<String>, isSet: Bool, canPaste: Bool = false, submit: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.callout).foregroundStyle(isSet ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary)).frame(width: 16)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .fontWeight(isSet ? .semibold : .regular)
                .onSubmit(submit)
            if !text.wrappedValue.isEmpty {
                ClearButton { text.wrappedValue = "" }
            } else if canPaste, !monitor.demoMode {
                // The system's own paste button: the clipboard is read only when it's clicked.
                PasteButton(payloadType: String.self) { texts in
                    if let text = texts.first { monitor.pasteShared(text) }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .help(strings.pasteShared)
                .accessibilityLabel(strings.pasteShared)
            }
        }
        .frame(height: 36)
    }

    /// What's set other than usual, as it leaves trains out or shows others than the next.
    @ViewBuilder private var changedOptions: some View {
        let planner = monitor.planner
        if hasChangedOptions {
            WrappingRow {
                if let time = planner.time {
                    changed((planner.arrives ? strings.arriveBy : strings.departAt) + " " + strings.dayAndTime(time)) { planner.leaveNow() }
                }
                if minTransfer > 0 { changed(strings.transferFrom(minTransfer)) { minTransfer = 0 } }
                if !regionalTrains { changed(strings.withoutRegional) { regionalTrains = true } }
            }
        }
    }

    private var hasChangedOptions: Bool { monitor.planner.time != nil || minTransfer > 0 || !regionalTrains }

    /// The words open the options, the cross takes this one back.
    private func changed(_ title: String, reset: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button { showsOptions.wrappedValue = true } label: {
                Text(title).padding(.leading, 10).padding(.vertical, 4).contentShape(Rectangle())
            }
            .help(strings.searchOptions)
            Button(action: reset) {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    .padding(.leading, 6).padding(.trailing, 10).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .help(strings.reset)
            .accessibilityLabel(strings.reset + ": " + title)
        }
        .buttonStyle(.plain)
        .font(.callout.weight(.medium))
        .lineLimit(1)
        .fixedSize()
        .pressable()
    }

    // MARK: Results

    private var routes: some View {
        let planner = monitor.planner
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(planner.routes.map { (id: ConnectionSearch.id($0), trains: $0) }, id: \.id) { route in
                let isSelected = route.id == planner.selected
                Button { planner.selected = route.id } label: { RouteRow(route: route.trains) }
                    .buttonStyle(RowButtonStyle(isSelected: isSelected))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .simultaneousGesture(TapGesture(count: 2).onEnded { monitor.follow(route.trains) })
                    .contextMenu {
                        Button(monitor.saved.contains(route.trains) ? strings.unkeep : strings.keep) { monitor.saved.toggle(route.trains) }
                    }
                if isSelected {
                    if isWindow { WayView(route: route.trains, details: planner.details).padding(.vertical, 8) } else { RouteLegs(route: route.trains) }
                }
            }
            if planner.isSearching {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 10)
            } else if let message = planner.message {
                HStack {
                    Text(strings.message(message)).foregroundStyle(.secondary)
                    if message == .regionalOff {
                        Spacer()
                        Button(strings.enableRegional) { regionalTrains = true }.buttonStyle(ChipStyle())
                    }
                }
                .font(.callout)
            } else if !planner.routes.isEmpty {
                Button(strings.laterConnections) { planner.later() }.buttonStyle(.borderless).padding(.vertical, 6)
            }
        }
    }

    private var departures: some View {
        @Bindable var search = monitor.picker
        return VStack(alignment: .leading, spacing: 8) {
            if search.lines.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button(strings.allLines) { search.selectedLine = nil }.buttonStyle(ChipStyle(selected: search.selectedLine == nil))
                            .accessibilityAddTraits(search.selectedLine == nil ? .isSelected : [])
                        ForEach(search.lines, id: \.self) { line in
                            Button(line) { search.selectedLine = search.selectedLine == line ? nil : line }
                                .buttonStyle(ChipStyle(selected: search.selectedLine == line))
                                .accessibilityAddTraits(search.selectedLine == line ? .isSelected : [])
                        }
                    }
                }
            }
            DepartureList(monitor: monitor, fillsHeight: isWindow)
        }
    }

    // MARK: Before anything is entered

    @ViewBuilder private var ideas: some View {
        let shows = { (module: PanelModule) in isWindow || monitor.panel.shows(module, in: .planning) }
        let saved = monitor.saved.upcoming(at: monitor.now)
        if shows(.saved), !saved.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(saved) { journey in SavedRow(monitor: monitor, saved: journey) }
            }
        }
        if shows(.recent) { RecentChips(monitor: monitor) }
        if shows(.live), !monitor.picker.liveTrains.isEmpty {
            if !saved.isEmpty || !monitor.suggestions.isEmpty { Divider() }
            LiveNow(monitor: monitor)
        }
    }
}

/// When to go, and what the search is to leave out.
private struct SearchOptions: View {
    @Bindable var planner: RoutePlanner
    let now: Date
    @Environment(\.strings) private var strings
    @AppStorage("regionalTrains") private var regionalTrains = true
    @AppStorage("minTransferMinutes") private var minTransfer = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker(strings.time, selection: $planner.arrives) {
                Text(strings.departure).tag(false)
                Text(strings.arrivalTime).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fillsWidth()
            .padding(.bottom, 4)
            OptionRow(title: strings.time) {
                DatePicker(strings.time, selection: Binding(get: { planner.time ?? now }, set: { planner.time = $0 }))
                    .datePickerStyle(.field)
                    .labelsHidden()
                    .fixedSize()
                if planner.time != nil { ClearButton { planner.leaveNow() } }
            }
            TransferTimeRow(minutes: $minTransfer)
            OptionToggle(title: strings.regionalTrains, isOn: $regionalTrains)
        }
        // The time shown counts from then on: there's no arriving "now".
        .onChange(of: planner.arrives) { if planner.arrives, planner.time == nil { planner.time = now } }
        .padding(14)
        .frame(width: 320)
    }
}

/// Empties what it's in.
private struct ClearButton: View {
    let action: () -> Void
    @Environment(\.strings) private var strings

    var body: some View {
        Button(action: action) { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .help(strings.clear)
            .accessibilityLabel(strings.clear)
    }
}

/// Where each train of a way with several leaves.
private struct RouteLegs: View {
    let route: [Connection]
    @Environment(\.strings) private var strings

    var body: some View {
        if route.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(route.enumerated()), id: \.offset) { _, leg in
                    let time = leg.departure.map { $0.formatted(.dateTime.hour().minute()) } ?? ""
                    Text("\(time) \(leg.station)\(leg.track.map { " · " + strings.shortTrack($0) } ?? "")")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .padding(.leading, 60)
            .padding(.vertical, 4)
        }
    }
}

struct SavedRow: View {
    let monitor: TrainMonitor
    let saved: SavedJourneys.Saved
    @Environment(\.strings) private var strings

    var body: some View {
        if let first = saved.route.first {
            Button { monitor.follow(saved.route) } label: {
                SheetRow {
                    if let departure = saved.departure { Text(departure, format: .dateTime.hour().minute()).fontWeight(.semibold) }
                } label: {
                    Text("\(first.station) → \(saved.route.last?.goal ?? "")").lineLimit(1)
                    Text([saved.departure.map(strings.day), saved.route.map { TransitousClient.lineName(from: $0.name) }.joined(separator: " · ")]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                } trailing: {
                    Image(systemName: "bookmark.fill").font(.callout)
                }
                .monospacedDigit()
            }
            .buttonStyle(RowButtonStyle())
            .disabled(!monitor.canFollowOthers)
            .contextMenu { Button(strings.unkeep) { monitor.saved.remove(saved) } }
        }
    }
}

struct RecentChips: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings
    @AppStorage("regionalTrains") private var regionalTrains = true

    var body: some View {
        let items = monitor.suggestions.filter { item in
            if case .line = item { return regionalTrains }
            return true
        }
        if !items.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(items, id: \.self) { item in
                        Button(item.title) { monitor.open(item) }
                            .buttonStyle(ChipStyle())
                            .contextMenu { Button(strings.forget) { monitor.forget(item) } }
                    }
                }
            }
            .accessibilityLabel(strings.forYou)
        }
    }
}

/// The fastest and the latest trains on the move.
struct LiveNow: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings

    var body: some View {
        let fastest = LiveTrain.fastest(monitor.picker.liveTrains)
        let delayed = LiveTrain.mostDelayed(monitor.picker.liveTrains.filter { !fastest.contains($0) })
        VStack(alignment: .leading, spacing: 0) {
            ForEach(fastest) { row($0, icon: "speedometer", value: strings.averageSpeed($0.averageSpeed)).help(strings.fastestHelp) }
            ForEach(delayed) { row($0, icon: "clock.badge.exclamationmark", isLate: true, value: strings.delay($0.delayMinutes)).help(strings.delayedHelp) }
        }
    }

    private func row(_ train: LiveTrain, icon: String, isLate: Bool = false, value: String) -> some View {
        Button { monitor.follow(train) } label: {
            SheetRow(leadingWidth: 24) {
                Image(systemName: icon).foregroundStyle(.secondary)
            } label: {
                Text("\(Text(train.name).fontWeight(.semibold)) \(Text(train.to).foregroundStyle(.secondary))").lineLimit(1)
            } trailing: {
                Text(value).monospacedDigit().foregroundStyle(isLate ? Tone.delay(train.delayMinutes).color : .secondary)
            }
        }
        .buttonStyle(RowButtonStyle())
        .disabled(!monitor.canFollowOthers)
    }
}

/// As tall as its rows, up to a limit; or down to the bottom of the window's column, below what's entered.
private struct ListHeight: ViewModifier {
    let rows: Int
    let fills: Bool

    func body(content: Content) -> some View {
        if fills {
            content.containerRelativeFrame(.vertical) { height, _ in max(height - 160, 220) }
        } else {
            content.frame(height: min(CGFloat(max(rows, 1)) * 44, 300))
        }
    }
}

struct DepartureList: View {
    let monitor: TrainMonitor
    var fillsHeight = false

    var body: some View {
        let departures = monitor.picker.filteredDepartures
        let likely = monitor.picker.likelyDeparture(at: monitor.now)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(departures) { departure in
                        DepartureRow(departure: departure, now: monitor.now, isLikely: departure.id == likely?.id) { monitor.follow(departure) }
                            .id(departure.id)
                    }
                }
            }
            .padding(.horizontal, -8)
            .modifier(ListHeight(rows: departures.count, fills: fillsHeight))
            .onAppear { scroll(proxy, departures: departures, likely: likely) }
            .onChange(of: monitor.picker.selectedLine) {
                scroll(proxy, departures: monitor.picker.filteredDepartures, likely: monitor.picker.likelyDeparture(at: monitor.now))
            }
        }
    }

    /// Start at the train that just left, with upcoming ones below it.
    private func scroll(_ proxy: ScrollViewProxy, departures: [TransitousClient.Departure], likely: TransitousClient.Departure?) {
        let target = likely ?? departures.first { ($0.time ?? .distantFuture) > monitor.now }
        if let target { proxy.scrollTo(target.id, anchor: .top) }
    }
}

private struct DepartureRow: View {
    let departure: TransitousClient.Departure
    let now: Date
    let isLikely: Bool
    let action: () -> Void
    @Environment(\.strings) private var strings

    var body: some View {
        let departed = (departure.time ?? .distantFuture) <= now
        Button(action: action) {
            SheetRow {
                if let time = departure.time {
                    Text(time, format: .dateTime.hour().minute()).strikethrough(departure.cancelled)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(departure.line).fontWeight(.semibold)
                    Text(departure.headsign ?? "").strikethrough(departure.cancelled)
                    DelayBadge(minutes: departure.delayMinutes).font(.callout)
                }
                .lineLimit(1)
                if departed, let time = departure.time {
                    HStack(spacing: 5) {
                        Text(strings.departedAgo(Int(now.timeIntervalSince(time) / 60)))
                        if isLikely { Text(strings.likelyYours).fontWeight(.medium).foregroundStyle(.primary) }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            } trailing: {
                if let track = departure.track { Text(strings.shortTrack(track)) }
            }
            .monospacedDigit()
            .opacity(departed && !isLikely ? 0.55 : 1)
            .padding(.horizontal, 8)
        }
        .buttonStyle(RowButtonStyle())
        .help(strings.follow(departure.displayName))
    }
}
