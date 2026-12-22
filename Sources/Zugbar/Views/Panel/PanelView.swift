import SwiftUI
import ZugbarCore

/// What the menu bar icon opens: a sheet with what matters in the situation, over the map or on its own.
struct PanelView: View {
    let monitor: TrainMonitor
    /// The sheet's height, which the map keeps the train clear of. A plain `State` value: the `@State` macro needs
    /// a plugin the Command Line Tools lack.
    private var sheetHeight = State<CGFloat>(initialValue: 300)
    @AppStorage("showLandmarks") private var showLandmarks = true
    @Environment(\.strings) private var strings

    static let width: CGFloat = 364
    private static let mapStrip: CGFloat = 196

    /// Spelled out: older compilers make the memberwise one private because of `sheetHeight`.
    init(monitor: TrainMonitor) {
        self.monitor = monitor
    }

    var body: some View {
        let situation = monitor.situation
        Group {
            if monitor.panel.editing != nil {
                CustomizeView(monitor: monitor).padding(16)
            } else if let status = monitor.status, monitor.panel.route(in: situation) == .map {
                overMap(status, situation)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if let status = monitor.status { TitleRow(monitor: monitor, status: status) }
                    sheet(situation)
                }
                .padding(16)
            }
        }
        .frame(width: Self.width)
        .modifier(ClassicBackground())
        .onAppear {
            monitor.refreshNotificationPermission()
            monitor.lookAgain()
        }
    }

    private func overMap(_ status: TrainStatus, _ situation: Situation) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                TrainPill(monitor: monitor, status: status)
                Spacer()
            }
            .padding(10)
            .frame(height: Self.mapStrip, alignment: .top)
            .overlay(alignment: .bottomLeading) { landmark.padding(10) }
            VStack(alignment: .leading, spacing: 12) { sheet(situation) }
                .padding(14)
                .glassSheet()
                .padding(8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetHeight.wrappedValue = $0 }
        }
        .background {
            TrainMap(monitor: monitor, status: status, covered: EdgeInsets(top: 0, leading: 0, bottom: sheetHeight.wrappedValue, trailing: 0))
                .ignoresSafeArea()
        }
    }

    @ViewBuilder private var landmark: some View {
        if showLandmarks, let landmark = monitor.landmark { LandmarkPill(landmark: landmark) }
    }

    @ViewBuilder
    private func sheet(_ situation: Situation) -> some View {
        // Everything but the buttons scrolls once it's more than the screen holds.
        ScrollView {
            Group {
                if situation == .planning {
                    PlannerView(monitor: monitor)
                } else if let status = monitor.status {
                    TrainDetails(monitor: monitor, status: status, situation: situation, hasMap: monitor.panel.route(in: situation) == .map)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollClipDisabled()
        .frame(maxHeight: maximumHeight)
        .fixedSize(horizontal: false, vertical: true)
        ActionBar(monitor: monitor, situation: situation)
    }

    private var maximumHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        let map = monitor.status != nil && monitor.panel.route(in: monitor.situation) == .map ? Self.mapStrip : 40
        return max(screen - map - 130, 240)
    }
}

/// The headline and the modules switched on for the situation, wherever they're shown.
struct TrainDetails: View {
    let monitor: TrainMonitor
    let status: TrainStatus
    let situation: Situation
    /// There's a map with it that shows the train.
    let hasMap: Bool
    @Environment(\.strings) private var strings

    var body: some View {
        let modules = monitor.panel.configuration.modules(in: situation)
        let sections = modules.filter { !$0.isFigure && $0 != .coaches && ModuleSection.hasContent($0, monitor, status) }
        VStack(alignment: .leading, spacing: 12) {
            if let headline = monitor.headline(strings) { HeadlineView(headline: headline) }
            if !hasMap {
                if situation == .transfer, monitor.journey.plan?.connection?.track != nil, monitor.journey.destination?.track != nil {
                    PlatformChange(monitor: monitor)
                } else if !sections.contains(.stops) {
                    // Without the timetable and its line, the bit of it the train is on.
                    trainOnLine
                }
            }
            FigureGrid(monitor: monitor, modules: modules.filter(\.isFigure))
            if modules.contains(.coaches), ModuleSection.hasContent(.coaches, monitor, status) { CoachesModule(monitor: monitor) }
            ForEach(sections, id: \.self) { module in
                if module != sections.first || modules.contains(where: { $0.isFigure || $0 == .coaches }) { Divider() }
                ModuleSection(module: module, monitor: monitor, status: status, hasMap: hasMap)
            }
            if monitor.journey.plan != nil { PermissionNotice(monitor: monitor, compact: true) }
            Notice(monitor: monitor)
        }
    }

    @ViewBuilder private var trainOnLine: some View {
        if let place = monitor.place, !place.isStanding {
            let (from, to) = (status.stops[place.from], status.stops[place.next]), estimate = monitor.estimate(for: to)
            SectionLine(from: from.name, departure: from.departure, to: to.name, arrival: estimate?.arrival ?? to.arrival,
                        delay: estimate == nil ? to.delayMinutes : nil, progress: place.progress, text: monitor.wayLeft(place, strings, hasMap: false))
        } else if status.stops.isEmpty, let progress = status.progress {
            ProgressView(value: progress)
        }
    }
}

/// What became of something pasted, for a few seconds.
struct Notice: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings

    var body: some View {
        if let notice = monitor.sharedNotice.map(strings.sharedNotice) {
            Text(notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One module that's more than a figure.
struct ModuleSection: View {
    let module: PanelModule
    let monitor: TrainMonitor
    let status: TrainStatus
    var hasMap = false
    @Environment(\.strings) private var strings

    static func hasContent(_ module: PanelModule, _ monitor: TrainMonitor, _ status: TrainStatus) -> Bool {
        switch module {
        case .coaches:
            let name = monitor.situation == .transfer ? monitor.journey.plan?.connection?.name ?? status.trainName : status.trainName
            return CoachSequence.numbersCoaches(name)
        case .approach: return ApproachModule.approach(monitor, status, Strings(.system)) != nil
        case .stops: return !status.stops.isEmpty
        case .connection: return ConnectionModule.hasContent(monitor)
        case .charts: return (monitor.trips.live?.samples?.count ?? 0) > 1
        case .vehicle: return status.vehicle != nil || status.family != nil
        case .wifi: return monitor.wifiNews(Strings(.system)) != nil
        case .data: return DataSaver.shared.allowance != nil || DataSaver.shared.isOn
        default: return false
        }
    }

    var body: some View {
        switch module {
        case .coaches: CoachesModule(monitor: monitor)
        case .approach: ApproachModule(monitor: monitor, status: status)
        case .stops: StopsModule(monitor: monitor, status: status, hasMap: hasMap)
        case .connection: ConnectionModule(monitor: monitor)
        case .charts: if let ride = monitor.trips.live { RideCharts(trip: ride) }
        case .vehicle: VehicleModule(status: status)
        case .wifi:
            if let news = monitor.wifiNews(strings) {
                IconRow(icon: "wifi.exclamationmark") { Text(news).font(.callout).foregroundStyle(.secondary) } trailing: { EmptyView() }
                    .help(monitor.wifiDetails(strings))
                    .accessibilityElement(children: .combine)
            }
        case .data: DataModule(saver: DataSaver.shared)
        default: EmptyView()
        }
    }
}

struct VehicleModule: View {
    let status: TrainStatus

    var body: some View {
        HStack(spacing: 10) {
            if let vehicle = status.vehicle { Text(vehicle).lineLimit(2) }
            Spacer(minLength: 4)
            if let family = status.family { TrainSilhouette(family: family, height: 18) }
        }
        .padding(.vertical, 2)
    }
}

/// What's left of the Wi-Fi's data limit, and whether Zugbar holds back because of it.
struct DataModule: View {
    let saver: DataSaver
    @Environment(\.strings) private var strings

    var body: some View {
        Group {
            if let allowance = saver.allowance {
                VStack(alignment: .leading, spacing: 5) {
                    Text(strings.allowanceLeft(allowance) + (saver.isOn ? " · " + strings.savingData : ""))
                    ProgressView(value: min(max(1 - allowance.fractionUsed, 0), 1))
                        .tint(allowance.fractionUsed >= AllowanceWarning.threshold ? .orange : .accentColor)
                }
            } else {
                Label(strings.savingData, systemImage: "leaf")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .help(strings.dataSavingHint)
    }
}

/// The train and where it goes, on a sheet of its own.
struct TitleRow: View {
    let monitor: TrainMonitor
    let status: TrainStatus
    @Environment(\.strings) private var strings

    var body: some View {
        Button { PopUpMenu.show(TrainMenu.trainItems(monitor, strings)) } label: {
            HStack(spacing: 5) {
                Text(status.trainName ?? "–").fontWeight(.semibold)
                if let destination = status.destination { Text(strings.to(destination)).foregroundStyle(.secondary) }
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(status.provider)
    }
}

/// The train's name on the map, with what can be done about it.
struct TrainPill: View {
    let monitor: TrainMonitor
    let status: TrainStatus
    @Environment(\.strings) private var strings

    var body: some View {
        Button { PopUpMenu.show(TrainMenu.trainItems(monitor, strings)) } label: {
            HStack(spacing: 7) {
                Image(systemName: monitor.situation == .transfer ? "arrow.triangle.swap" : "tram.fill").font(.callout)
                Text(monitor.situation == .transfer ? strings.transferTitle : status.trainName ?? "–").fontWeight(.semibold)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 13)
            .frame(height: 34)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glass(in: Capsule(), interactive: true)
        .help([status.trainName, status.destination.map(strings.to), status.provider].compactMap { $0 }.joined(separator: " · "))
    }
}

struct LandmarkPill: View {
    let landmark: Landmark
    @Environment(\.strings) private var strings

    var body: some View {
        Label(strings.landmark(landmark), systemImage: "mountain.2.fill")
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .glass(in: Capsule())
    }
}

/// What can be done in a situation.
struct ActionBar: View {
    let monitor: TrainMonitor
    let situation: Situation
    var isWindow = false
    @Environment(\.strings) private var strings
    @Environment(\.appActions) private var actions

    var body: some View {
        BottomBar { action } tools: {
            if situation == .planning {
                ToolButton(icon: "dice", help: strings.surpriseMe) { monitor.surpriseMe() }
                    .disabled(monitor.picker.liveTrains.isEmpty)
                if let route = monitor.planner.selectedRoute, monitor.canFollowOthers {
                    let isKept = monitor.saved.contains(route)
                    ToolButton(icon: isKept ? "bookmark.fill" : "bookmark", help: isKept ? strings.unkeep : strings.keep) { monitor.saved.toggle(route) }
                }
            } else {
                ToolButton(icon: monitor.journey.notificationSettings[keyPath: reminders].isEmpty ? "bell" : "bell.fill", help: strings.reminders) {
                    PopUpMenu.show(reminderItems)
                }
                .disabled(monitor.journey.plan == nil)
                if !isWindow {
                    let isMap = monitor.panel.route(in: situation) == .map
                    ToolButton(icon: isMap ? "map.fill" : "map", help: strings.map) {
                        monitor.panel.configuration.set(isMap ? .band : .map, in: situation)
                    }
                    .accessibilityAddTraits(isMap ? .isSelected : [])
                }
                ToolButton(icon: "square.and.arrow.up", help: strings.share) { TrainMenu.share(monitor, strings) }
            }
            if !isWindow { ToolButton(icon: "macwindow", help: strings.openWindow) { actions.openWindow() } }
            MoreButton(monitor: monitor, isWindow: isWindow)
        }
    }

    @ViewBuilder private var action: some View {
        if situation == .planning {
            let action = PlannerView.action(monitor, strings)
            Button(action.title) { action.run() }
                .buttonStyle(TextButtonStyle(isProminent: true))
                .disabled(!action.isEnabled)
                .keyboardShortcut(.defaultAction)
        } else if situation == .transfer, let route = alternative {
            Button(strings.take(route.first?.departure?.formatted(.dateTime.hour().minute()) ?? "")) { monitor.journey.chooseRoute(route) }
                .buttonStyle(TextButtonStyle(isProminent: true))
        } else {
            Button(strings.stop) { monitor.endTracking() }
                .buttonStyle(TextButtonStyle())
                .help(strings.endTracking)
        }
    }

    /// Another train to take, once the planned change looks shaky.
    private var alternative: [Connection]? {
        guard let transfer = monitor.journey.plan?.connection?.transfer(after: monitor.journey.destination.flatMap(monitor.bestArrival)),
              transfer.severity > 0
        else { return nil }
        return monitor.alternatives.routes.first { $0.first?.cancelled == false }
    }

    private var reminders: WritableKeyPath<NotificationSettings, Set<Int>> { situation == .waiting ? \.departureReminders : \.arrivalReminders }

    /// Minutes before departure or arrival, any of them on.
    private var reminderItems: [PopUpMenu.Item] {
        let path = reminders
        let chosen = monitor.journey.notificationSettings[keyPath: path]
        return [.header(situation == .waiting ? strings.departureReminders : strings.arrivalReminders)]
            + NotificationSettings.reminderChoices.sorted(by: >).map { minutes in
                .init(title: strings.minutesBefore(minutes), isOn: chosen.contains(minutes)) {
                    if chosen.contains(minutes) { monitor.journey.notificationSettings[keyPath: path].remove(minutes) }
                    else { monitor.journey.notificationSettings[keyPath: path].insert(minutes) }
                }
            }
    }
}

/// "…", at the end of every bar.
struct MoreButton: View {
    let monitor: TrainMonitor
    let isWindow: Bool
    @Environment(\.strings) private var strings
    @Environment(\.appActions) private var actions

    var body: some View {
        ToolButton(icon: "ellipsis", help: strings.moreOptions) { PopUpMenu.show(TrainMenu.items(monitor, strings, actions, isWindow: isWindow)) }
    }
}

/// The menus behind the train's name and the "…" button, the same in the panel and the window.
@MainActor
enum TrainMenu {
    static func share(_ monitor: TrainMonitor, _ strings: Strings) {
        guard let status = monitor.status else { return }
        SharePicker.show(strings.shareText(status, destination: monitor.journey.destination, connection: monitor.journey.plan?.connection,
                                           waitingAt: monitor.boardingStop, pickingUp: monitor.situation == .pickUp), copyTitle: strings.copy)
    }

    static func trainItems(_ monitor: TrainMonitor, _ strings: Strings) -> [PopUpMenu.Item] {
        var items: [PopUpMenu.Item] = []
        // The one thing the data can't tell: whether the user is on that train.
        if monitor.tracking == .online, monitor.boardingStop == nil, !monitor.isAboardOnline {
            items += [Situation.onBoard, .pickUp].map { situation in
                .init(title: situation == .onBoard ? strings.iRide : strings.iPickUp, icon: situation.icon, isOn: monitor.situation == situation) {
                    monitor.chosenSituation = situation
                }
            }
            items.append(.separator)
        }
        items += (monitor.status?.links ?? []).map { link in
            .init(title: strings.title(of: link.kind), icon: "safari") { NSWorkspace.shared.open(link.url) }
        }
        items.append(.separator)
        items.append(.init(title: strings.endTracking, icon: "stop.fill") { monitor.endTracking() })
        return items
    }

    static func items(_ monitor: TrainMonitor, _ strings: Strings, _ actions: AppActions, isWindow: Bool) -> [PopUpMenu.Item] {
        var items: [PopUpMenu.Item] = []
        if let release = monitor.updates.available {
            items.append(.init(title: strings.updateAvailable(release.version), icon: "arrow.down.circle.fill") { NSWorkspace.shared.open(release.url) })
            items.append(.separator)
        }
        if isWindow {
            let isOnTop = UserDefaults.standard.bool(forKey: "alwaysOnTop")
            items.append(.init(title: strings.alwaysOnTop, icon: "pin", isOn: isOnTop) { UserDefaults.standard.set(!isOnTop, forKey: "alwaysOnTop") })
        }
        items.append(.init(title: strings.customize, icon: "slider.horizontal.3") { monitor.panel.editing = monitor.situation })
        items.append(.init(title: strings.settings, icon: "gearshape") { actions.openSettings() })
        items.append(.separator)
        if let plan = monitor.journey.plan, plan.connection != nil || (monitor.isOnline && plan.boardingStopID != nil) {
            items.append(.init(title: strings.takeNextTrain, icon: "arrow.right.circle") { monitor.takeNextTrain() })
        }
        if !monitor.demoMode {
            items.append(.init(title: strings.openTicket, icon: "ticket") { openTicket(monitor, strings) })
        }
        if monitor.status != nil {
            items.append(.init(title: strings.reload, icon: "arrow.clockwise") { monitor.refresh() })
        }
        items.append(.separator)
        items.append(.init(title: strings.quit, icon: "power") { NSApp.terminate(nil) })
        return items
    }

    /// Reads where the user sits from a ticket's PDF.
    private static func openTicket(_ monitor: TrainMonitor, _ strings: Strings) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .plainText]
        panel.message = strings.openTicketHint
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        monitor.importTicket(url)
    }
}

extension Situation {
    var icon: String {
        switch self {
        case .planning: "calendar"
        case .waiting: "figure.walk"
        case .onBoard: "tram.fill"
        case .transfer: "arrow.triangle.swap"
        case .pickUp: "person.fill"
        }
    }
}
