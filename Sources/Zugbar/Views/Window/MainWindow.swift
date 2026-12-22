import AppKit
import SwiftUI
import ZugbarCore

/// What's open in the window.
@MainActor
@Observable
final class WindowState {
    enum Page: String, CaseIterable {
        case train, plan, map, trips

        func title(_ strings: Strings) -> String {
            switch self {
            case .train: strings.trainPanel
            case .plan: strings.name(of: Situation.planning)
            case .map: strings.liveMap
            case .trips: strings.trips
            }
        }

        var icon: String {
            switch self {
            case .train: "tram.fill"
            case .plan: "magnifyingglass"
            case .map: "dot.radiowaves.left.and.right"
            case .trips: "clock.arrow.circlepath"
            }
        }
    }

    enum Filter: CaseIterable { case all, late, fast }

    var page = Page.plan
    /// Counts the clicks on the icon of the page that's already open.
    var pageClicks = 0
    /// The trip looked at among those recorded.
    var trip: UUID?
    /// The train looked at on the live map, and which ones are on it.
    var liveTrain: LiveTrain?
    var filter = Filter.all
    var search = ""
    @ObservationIgnored let shape = WindowShape()
    /// Shown instead of the user's own, for screenshots.
    @ObservationIgnored var madeUpTrips: TripLog?

    func trips(_ monitor: TrainMonitor) -> TripLog {
        // Demo mode shows made-up trips, so the page has something on it without a ride.
        madeUpTrips ?? (monitor.demoMode ? DemoTrips.log : monitor.trips.log)
    }

    func liveTrains(_ monitor: TrainMonitor) -> [LiveTrain] {
        let text = search.trimmingCharacters(in: .whitespaces).lowercased()
        return monitor.picker.liveTrains.filter { train in
            switch filter {
            case .all: break
            case .late: guard train.delayMinutes >= 6 else { return false }
            case .fast: guard !train.isShortHop, train.averageSpeed >= 200 else { return false }
            }
            return text.isEmpty || [train.name, train.from, train.to].contains { $0.lowercased().contains(text) }
        }
    }
}

/// The app's window: the panel as a column, and the map beside it. Narrow, or with the map off, it's just the column.
struct MainWindow: View {
    let monitor: TrainMonitor
    @Bindable var window: WindowState
    @AppStorage("windowShowMap") private var showsMap = true
    @AppStorage("alwaysOnTop") private var alwaysOnTop = false
    @Environment(\.strings) private var strings

    private var hasMap: Bool { showsMap && !DataSaver.shared.isOn }

    var body: some View {
        GeometryReader { geometry in
            if hasMap, geometry.size.width >= WindowShape.narrowestWithMap {
                NavigationSplitView {
                    WindowColumn(monitor: monitor, window: window, hasMap: true)
                        .frame(minWidth: 340)
                        .toolbar(removing: .sidebarToggle)
                        .toolbar {
                            ToolbarItem { Spacer() }
                            ToolbarItemGroup { pages }
                        }
                        // With the map's 320 that's the narrowest window.
                        .navigationSplitViewColumnWidth(min: 340, ideal: 360, max: 380)
                        .background(FixedSidebar())
                } detail: {
                    WindowMap(monitor: monitor, window: window)
                        .frame(minWidth: 320, minHeight: 360)
                        .toolbar { toolbar(isShown: true) }
                }
            } else {
                WindowColumn(monitor: monitor, window: window, hasMap: false)
                    // Full screen without the map, it's in the middle.
                    .frame(maxWidth: WindowShape.widestColumn)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .toolbar {
                        // Over the column, which is in the middle.
                        ToolbarItemGroup(placement: .principal) { pages }
                        toolbar(isShown: false)
                    }
            }
        }
        .windowTitle(window.page == .train ? monitor.status?.trainName ?? "Zugbar" : window.page.title(strings))
        .onAppear {
            monitor.refreshNotificationPermission()
            if monitor.status != nil, window.page == .plan { window.page = .train }
        }
        .onChange(of: alwaysOnTop, initial: true) { _, isOn in window.shape.setFloating(isOn) }
        .onChange(of: hasMap, initial: true) { _, isOn in window.shape.setMap(isOn) }
        // Not when the planner itself comes and goes: between wide and narrow, the new one comes before the old one goes.
        .onChange(of: window.page, initial: true) { _, page in monitor.planner.showsDetails = page == .plan }
        .onChange(of: monitor.status == nil) { _, isGone in
            // A train to show: that's what the window is for. Without one there's only finding the next.
            if isGone, window.page == .train { window.page = .plan } else if !isGone, window.page == .plan { window.page = .train }
        }
    }

    /// Everything there is in the window, an icon each: beside the window's buttons they take no room from the page.
    private var pages: some View {
        ForEach(WindowState.Page.allCases.filter { $0 != .train || monitor.status != nil }, id: \.self) { page in
            Toggle(isOn: Binding(get: { window.page == page }, set: { isOn in
                window.page = page
                if !isOn { window.pageClicks += 1 }
            })) {
                Label { Text(page.title(strings)) } icon: {
                    // The tram is taller than the others at the same size.
                    Image(systemName: page.icon).font(.system(size: page == .train ? 13 : 15)).frame(width: 22)
                }
            }
            .help(page.title(strings))
            // Before macOS 26 a click on the open page's button switches it off by itself: that takes new ones.
            .id("\(page.rawValue) \(window.pageClicks)")
        }
    }

    @ToolbarContentBuilder
    private func toolbar(isShown: Bool) -> some ToolbarContent {
        ToolbarItem { Spacer() }
        ToolbarItem {
            Toggle(isOn: Binding(get: { isShown }, set: { isOn in
                showsMap = isOn
                // Dragged narrow, the window has the map switched on, just no room for it. Only once the map is there:
                // else the column would show in the middle of a wide window first.
                if isOn { Task { window.shape.widen() } }
            })) { Label(strings.map, systemImage: isShown ? "map.fill" : "map") }
                .help(strings.map)
                .disabled(DataSaver.shared.isOn)
        }
    }
}

/// The page chosen in the title bar.
private struct WindowColumn: View {
    let monitor: TrainMonitor
    let window: WindowState
    let hasMap: Bool

    var body: some View {
        VStack(spacing: 0) { page }
            .padding(.top, 4)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var page: some View {
        switch window.page {
        case .train where monitor.panel.editing != nil, .plan where monitor.panel.editing != nil:
            ColumnScroll { CustomizeView(monitor: monitor, isWindow: true) }
            ColumnBar { CustomizeBar(monitor: monitor) }
        case .train:
            if let status = monitor.status {
                ColumnScroll {
                    VStack(alignment: .leading, spacing: 12) {
                        TitleRow(monitor: monitor, status: status)
                        TrainDetails(monitor: monitor, status: status, situation: monitor.situation, hasMap: hasMap)
                    }
                }
                ColumnBar { ActionBar(monitor: monitor, situation: monitor.situation, isWindow: true) }
            }
        case .plan:
            ColumnScroll { PlannerView(monitor: monitor, isWindow: true) }
            ColumnBar { ActionBar(monitor: monitor, situation: .planning, isWindow: true) }
        case .map: LiveTrainList(monitor: monitor, window: window)
        case .trips: TripList(monitor: monitor, window: window)
        }
    }
}

struct ColumnScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct ColumnBar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            content().padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

/// The map that belongs to what's in the column.
private struct WindowMap: View {
    let monitor: TrainMonitor
    @Bindable var window: WindowState
    @AppStorage("showLandmarks") private var showLandmarks = true
    @Environment(\.strings) private var strings

    var body: some View {
        GeometryReader { geometry in
            let covered = geometry.safeAreaInsets
            switch window.page {
            case .train:
                if let status = monitor.status {
                    ZStack(alignment: .bottomLeading) {
                        TrainMap(monitor: monitor, status: status, covered: covered).ignoresSafeArea()
                        if showLandmarks, let landmark = monitor.landmark { LandmarkPill(landmark: landmark).padding(14).padding(.bottom, 14) }
                    }
                }
            case .plan:
                let route = monitor.planner.selectedRoute, details = monitor.planner.details
                OverviewMap(lines: Leg.lines(route, details), places: Leg.places(route, details), covered: covered).ignoresSafeArea()
            case .map:
                OverviewMap(trains: window.liveTrains(monitor), selected: window.liveTrain, covered: covered) { window.liveTrain = $0 }
                    .ignoresSafeArea()
            case .trips:
                let trips = window.trips(monitor).trips
                let network = TravelledNetwork(trips: trips.first { $0.id == window.trip }.map { [$0] } ?? trips)
                if network.isEmpty {
                    OverviewMap().ignoresSafeArea()
                } else {
                    TravelledMap(network: network, covered: covered).ignoresSafeArea().accessibilityLabel(strings.travelledMap)
                }
            }
        }
    }
}

/// Keeps the column from being dragged shut: there would be nothing to bring it back with.
private struct FixedSidebar: NSViewRepresentable {
    final class Finder: NSView {
        private weak var sidebar: NSSplitViewItem?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Once it's all put together.
            DispatchQueue.main.async { [weak self] in self?.fix() }
        }

        private func fix() {
            var view = superview
            while let current = view, !(current is NSSplitView) { view = current.superview }
            guard let split = (view as? NSSplitView)?.delegate as? NSSplitViewController, let sidebar = split.splitViewItems.first else { return }
            self.sidebar = sidebar
            sidebar.canCollapseFromWindowResize = false
            // SwiftUI allows it again whenever the window changes its size.
            observation = sidebar.observe(\.canCollapse, options: .initial) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.keepOpen() }
            }
        }

        private func keepOpen() {
            guard let sidebar else { return }
            if sidebar.canCollapse { sidebar.canCollapse = false }
            if sidebar.isCollapsed { sidebar.isCollapsed = false }
        }
    }

    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}
}

/// `navigationTitle` doesn't reach a window made by hand: it stays "Untitled".
private struct WindowTitle: NSViewRepresentable {
    let title: String

    final class TitleView: NSView {
        var title = "" { didSet { window?.title = title } }

        override func viewDidMoveToWindow() { window?.title = title }
    }

    func makeNSView(context: Context) -> TitleView { TitleView() }

    func updateNSView(_ view: TitleView, context: Context) { view.title = title }
}

extension View {
    func windowTitle(_ title: String) -> some View { background(WindowTitle(title: title)) }
}

