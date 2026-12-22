import AppKit
import SwiftUI
import ZugbarCore

/// `Zugbar --screenshots <dir>` renders the README's pictures with demo data (kept as WebP in docs/screenshots: `cwebp -q 90`,
/// the window 1512 pixels wide), `--design-screenshots <dir>` every state of the panel, the window and the settings, to
/// look over.
///
/// Real windows, out of sight, photographed as the system draws them: Liquid Glass and maps don't show in a view
/// that's drawn into a picture.
@MainActor
enum Screenshots {
    // MARK: What's shown

    /// A fixed afternoon, so the timetable reads naturally: 18 minutes for the 85 km that are left.
    private static let now = try! Date("2026-06-12T16:47:00Z", strategy: .iso8601)

    private static let ice: TrainStatus = {
        var ice = try! ICEPortal.parse(status: DemoProvider.resource("demo_db_status"), trip: DemoProvider.resource("demo_db_trip"), now: now)
        ice.speed = 287
        ice.vehicle = "ICE 4 (BR 412)"
        ice.family = .ice4
        ice.route = ice.route ?? DemoProvider.route
        ice.position = ice.route.flatMap { route in ice.position.flatMap { route.coordinate(at: route.projection(of: $0).along) } }
        return ice
    }()

    private static let goal = ice.stops.first { $0.name == "Nürnberg Hbf" }!

    private static func connection(minutes: Double = 14) -> Connection {
        let leaves = goal.scheduledArrival!.addingTimeInterval(minutes * 60)
        return Connection(tripID: "demo\(minutes)", name: "RE 1", headsign: "Regensburg Hbf", station: goal.name, scheduledDeparture: leaves,
                          expectedDeparture: leaves, track: "12", finalStop: "Regensburg Hbf", finalArrival: leaves.addingTimeInterval(3600))
    }

    /// The demo train as it looks in each situation.
    private static func monitor(_ situation: Situation, panel: PanelConfiguration = PanelConfiguration()) -> TrainMonitor {
        guard situation != .planning else { return planning() }
        var status = ice, date = now
        var plan = JourneyPlan(trainName: ice.trainName!, destinationStopID: goal.id, connection: connection())
        plan.seat = Seat(coach: "7", number: "61")
        switch situation {
        case .waiting:
            plan = JourneyPlan(trainName: ice.trainName!, destinationStopID: ice.stops.last!.id, connection: nil)
            plan.seat = Seat(coach: "7", number: "61")
            plan.boardingStopID = goal.id
            status.speed = nil
        case .transfer:
            plan.connection = connection(minutes: 6)
            date = goal.arrival!.addingTimeInterval(-4 * 60)
        case .pickUp:
            plan.connection = nil
            plan.seat = nil
        case .planning, .onBoard: break
        }
        let monitor = TrainMonitor(snapshot: status, topSpeed: 300, now: date, plan: plan, panel: panel, staged: situation, coaches: true,
                                   ride: madeUpRide(start: now.addingTimeInterval(-90 * 60)))
        if situation == .transfer { monitor.alternatives.show([[connection(minutes: 20)], [connection(minutes: 36)]]) }
        return monitor
    }

    private static func planning(routes: Bool = false, time: Date? = nil) -> TrainMonitor {
        var history = TrainHistory()
        for day in 1...4 {
            let date = Date().addingTimeInterval(Double(-day) * 86_400)
            history.record(.train("ICE 123"), at: date)
            history.record(.train("ICE 1513"), at: date.addingTimeInterval(-3600))
        }
        let monitor = TrainMonitor(snapshot: nil, now: now, history: history)
        monitor.picker.show(nil, live: liveTrains)
        guard routes else { return monitor }
        func leg(_ name: String, _ from: String, _ to: String, _ start: Double, _ minutes: Double, _ track: String, late: Double = 0, id: String? = nil) -> Connection {
            let leaves = goal.scheduledArrival!.addingTimeInterval(start * 60)
            return Connection(tripID: id ?? "\(name)\(start)", name: name, headsign: to, station: from, scheduledDeparture: leaves,
                              expectedDeparture: leaves.addingTimeInterval(late * 60), track: track, finalStop: to,
                              finalArrival: leaves.addingTimeInterval((minutes + late) * 60))
        }
        // Before there's anywhere to go, else it would look for real trains.
        monitor.planner.time = time
        monitor.picker.show(ice.stops[0].name, live: liveTrains)
        let (start, end) = (ice.stops[0], ice.stops.last!)
        let direct = Connection(tripID: "ice", name: ice.trainName!, headsign: end.name, station: start.name, scheduledDeparture: start.scheduledDeparture,
                                expectedDeparture: start.departure, track: start.track, finalStop: end.name, finalArrival: end.arrival)
        monitor.planner.show([
            [direct],
            [leg("ICE 1601", start.name, "Erfurt Hbf", -120, 105, "3", late: 4), leg("ICE 1007", "Erfurt Hbf", end.name, 0, 145, "9")],
            [leg("ICE 507", start.name, end.name, -60, 240, "14")],
        ], to: end.name, details: ["ice": ice])
        return monitor
    }

    /// Trains spread over the demo train's line and around it.
    private static let liveTrains: [LiveTrain] = {
        guard let points = ice.route?.points, points.count > 100 else { return [] }
        let names = ["Berlin Hbf", "Halle (Saale) Hbf", "Erfurt Hbf", "Nürnberg Hbf", "München Hbf"]
        return (0..<60).map { index -> LiveTrain in
            let shift = Double((index * 37) % 13 - 6) * 0.45
            let start = (index * 97) % (points.count * 3 / 4)
            let line = points[start..<min(start + points.count / 6, points.count)].map {
                Coordinate(latitude: $0.latitude + shift * 0.25, longitude: $0.longitude + shift)
            }
            return LiveTrain(tripID: "\(index)", name: index % 4 == 0 ? "IC \(2010 + index)" : "ICE \(500 + index * 7)", from: names[index % 4],
                             to: names[index % 4 + 1], averageSpeed: 110 + (index * 53) % 170, delayMinutes: index % 3 == 0 ? (index * 11) % 47 : 0,
                             stretch: Route(points: line), departure: Date().addingTimeInterval(-900), arrival: Date().addingTimeInterval(1500))
        }
    }()

    /// Made-up arrival estimates, `minutes` behind what's reported.
    private static func estimates(_ minutes: Double) -> [ArrivalEstimate] {
        ice.stops.filter { !$0.passed }.enumerated().compactMap { index, stop -> ArrivalEstimate? in
            guard let time = stop.arrival?.addingTimeInterval(index < 3 ? minutes * 60 : 60) else { return nil }
            return ArrivalEstimate(stopID: stop.id, arrival: time, earliest: time.addingTimeInterval(-100), latest: time.addingTimeInterval(200),
                                   fastest: time.addingTimeInterval(index == 0 ? -120 : -1200))
        }
    }

    /// 90 minutes with two stops, a stretch at 280 km/h, a Wi-Fi gap and a delay that grows after a reason comes up.
    private static func madeUpRide(start: Date) -> Trip {
        func speed(_ minute: Double) -> Int? {
            switch minute {
            case 40..<45: nil
            case ..<3: Int(minute / 3 * 160)
            case ..<20: 160
            case ..<25: 160 + Int((minute - 20) / 5 * 120)
            case ..<35, 38..<52: 280
            case ..<38: 200
            case ..<58: Int((58 - minute) / 6 * 280)
            case ..<60: 0
            case ..<66: Int((minute - 60) / 6 * 230)
            case ..<85: 230
            default: Int(max(0, 90 - minute) / 5 * 230)
            }
        }
        var distance = 0.0
        let samples = stride(from: 0.5, through: 90, by: 0.5).compactMap { minute -> RideSample? in
            guard let kmh = speed(minute) else { return nil }
            distance += Double(kmh) / 120
            let delay = minute < 36 ? 2 : minute < 50 ? 5 : minute < 70 ? 7 : 6
            return RideSample(time: Int(minute * 60), distance: distance, speed: kmh, delay: delay,
                              reasons: minute == 36 ? ["Signal fault"] : nil)
        }
        return Trip(train: "ICE 1", from: "A", to: "B", start: start, end: start.addingTimeInterval(90 * 60),
                    distance: distance, topSpeed: 283, arrivalDelay: 6, samples: samples)
    }

    // MARK: Pictures

    @MainActor
    private struct Look {
        var directory: URL
        var language = AppLanguage.german
        var isDark = true
        var defaults = settings()
    }

    static func render(to directory: URL) {
        prepare(directory)
        // Whole minutes: "18:00" could be taken for a time of day.
        var panel = PanelConfiguration()
        for situation in [Situation.waiting, .onBoard] {
            var menu = MenuLayout.standard(in: situation)
            menu.minutesOnly = true
            panel.set(menu, in: situation)
        }
        for dark in [false, true] {
            let look = Look(directory: directory, language: .english, isDark: dark), suffix = dark ? "-dark" : ""
            window(monitor(.onBoard), .train, "window" + suffix, look, size: NSSize(width: 780, height: 520))
            for situation in [Situation.waiting, .onBoard, .transfer] {
                shoot(MenuBarText(monitor: monitor(situation, panel: panel)), size: NSSize(width: 330, height: 40), "menu-\(situation)" + suffix, look, isBare: true)
            }
        }
        exit(0)
    }

    /// The menu bar's text as macOS draws it, without the menu bar.
    private struct MenuBarText: View {
        let monitor: TrainMonitor
        @Environment(\.strings) private var strings

        var body: some View {
            if let text = MenuTitle.text(monitor, strings) {
                let icon = MenuTitle.icon(text)
                HStack(spacing: 5) {
                    if !icon.isEmpty { Image(systemName: icon) }
                    Text(text.text).font(Font(MenuTitle.font))
                }
                .fixedSize()
            }
        }
    }

    /// `only`: the names to render, by their beginning; all without one.
    static func renderDesign(to directory: URL, only: String?) {
        prepare(directory)
        func wants(_ name: String) -> Bool { only.map { name.hasPrefix($0) } ?? true }
        for dark in [true, false] {
            let look = Look(directory: directory, isDark: dark), suffix = dark ? "" : "-light"
            var band = PanelConfiguration()
            for situation in Situation.allCases where situation != .planning { band.set(.band, in: situation) }
            for situation in Situation.allCases {
                if wants("panel-\(situation)") { popover(monitor(situation), "panel-\(situation)\(suffix)", look) }
                if situation != .planning, wants("band-\(situation)") {
                    popover(monitor(situation, panel: band), "band-\(situation)\(suffix)", look)
                }
                if wants("customize-\(situation)") {
                    let monitor = monitor(situation, panel: band)
                    monitor.panel.editing = situation
                    popover(monitor, "customize-\(situation)\(suffix)", look)
                }
            }
            if wants("options") {
                let monitor = monitor(.onBoard, panel: band)
                monitor.panel.editing = .onBoard
                monitor.panel.showsOptions = true
                popover(monitor, "options\(suffix)", look)
            }
            if wants("panel-routes") { popover(planning(routes: true), "panel-routes\(suffix)", look) }
            if wants("panel-late") {
                let plan = JourneyPlan(trainName: ice.trainName!, destinationStopID: goal.id)
                popover(TrainMonitor(snapshot: ice, topSpeed: 300, now: now, plan: plan, arrivals: estimates(16), staged: .onBoard), "panel-late\(suffix)", look)
            }
            if wants("window-train") { window(monitor(.onBoard), .train, "window-train\(suffix)", look) }
            let narrow = NSSize(width: 372, height: 620)
            if wants("column-train") { window(monitor(.onBoard), .train, "column-train\(suffix)", look, size: narrow) }
            if wants("column-transfer") { window(monitor(.transfer), .train, "column-transfer\(suffix)", look, size: narrow) }
            if wants("column-plan") { window(planning(routes: true), .plan, "column-plan\(suffix)", look, size: narrow) }
            if wants("column-map") { window(planning(), .map, "column-map\(suffix)", look, size: narrow) }
            if wants("column-trips") { window(planning(), .trips, "column-trips\(suffix)", look, size: narrow, trips: DemoTrips.log) }
            var bare = look
            bare.defaults = settings(["windowShowMap": false])
            if wants("window-bare") { window(monitor(.onBoard), .train, "window-bare\(suffix)", bare) }
            if wants("window-customize") {
                let monitor = monitor(.onBoard)
                monitor.panel.editing = .onBoard
                window(monitor, .train, "window-customize\(suffix)", look)
            }
            if wants("window-small") { window(monitor(.onBoard), .train, "window-small\(suffix)", look, size: NSSize(width: 780, height: 520)) }
            if wants("window-plan") { window(planning(routes: true), .plan, "window-plan\(suffix)", look) }
            if wants("window-options") {
                let monitor = planning(routes: true, time: goal.scheduledArrival!.addingTimeInterval(-3 * 3600))
                var changed = look
                changed.defaults = settings(["regionalTrains": false, "minTransferMinutes": 10])
                window(monitor, .plan, "window-options\(suffix)", changed)
            }
            if wants("window-map") { window(planning(), .map, "window-map\(suffix)", look) }
            if wants("window-trips") { window(planning(), .trips, "window-trips\(suffix)", look, trips: DemoTrips.log) }
            for tab in SettingsTab.allCases where wants("settings-\(tab)") {
                shoot(SettingsRoot(monitor: TrainMonitor(snapshot: nil), tab: tab), size: NSSize(width: 680, height: 540), "settings-\(tab)\(suffix)", look)
            }
            if wants("settings-pairing") {
                let phone = PhoneLink(phoneName: nil, isConnected: false, qrText: PairingSecret(bytes: Data(0..<32))!.qrText)
                shoot(SettingsRoot(monitor: TrainMonitor(snapshot: nil, phone: phone), tab: .phone), size: NSSize(width: 680, height: 540),
                      "settings-pairing\(suffix)", look)
            }
        }
        exit(0)
    }

    private static func prepare(_ directory: URL) {
        NSApplication.shared.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Takes a while the first time, longer than a picture has.
        _ = TrackBundle.shared
    }

    private static func settings(_ values: [String: Any] = [:]) -> UserDefaults {
        let name = "zugbar.screenshots" + (values.isEmpty ? "" : ".other")
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        for (key, value) in values { defaults.set(value, forKey: key) }
        return defaults
    }

    private static func window(_ monitor: TrainMonitor, _ page: WindowState.Page, _ name: String, _ look: Look,
                               size: NSSize = NSSize(width: 1240, height: 800), trips: TripLog? = nil) {
        let state = WindowState()
        state.page = page
        state.madeUpTrips = trips
        if page == .map { state.liveTrain = liveTrains.first { $0.delayMinutes > 20 } }
        shoot(MainWindow(monitor: monitor, window: state), size: size, name, look)
    }

    /// In a popover of its own, hanging off a window out of sight.
    private static func popover(_ monitor: TrainMonitor, _ name: String, _ look: Look) {
        // Its own material takes on what's behind it, and here that's nothing.
        let panel = PanelView(monitor: monitor).background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        let hosting = NSHostingController(rootView: styled(panel, look))
        hosting.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.contentViewController = hosting
        popover.animates = false
        // At the edge of nowhere its arrow would end up in a corner.
        popover.setValue(true, forKey: "shouldHideAnchor")
        popover.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        let anchor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 24), styleMask: .borderless, backing: .buffered, defer: false)
        anchor.setFrameOrigin(NSPoint(x: outOfSight, y: 1400))
        anchor.orderFrontRegardless()
        popover.show(relativeTo: anchor.contentView!.bounds, of: anchor.contentView!, preferredEdge: .minY)
        settle()
        // No text field with its text selected.
        hosting.view.window?.makeFirstResponder(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let window = hosting.view.window { photograph(window, name, look) }
        popover.close()
        anchor.orderOut(nil)
    }

    private static func shoot(_ content: some View, size: NSSize, _ name: String, _ look: Look, isBare: Bool = false) {
        let hosting = NSHostingController(rootView: styled(content, look))
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = .toolbars
        let window = OffscreenWindow(contentViewController: hosting)
        window.styleMask = isBare ? .borderless : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        if isBare {
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
        }
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titleVisibility = content is SettingsRoot ? .visible : .hidden
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: outOfSight, y: 100))
        window.orderFrontRegardless()
        settle()
        photograph(window, name, look)
        window.orderOut(nil)
    }

    private static func styled(_ content: some View, _ look: Look) -> some View {
        content
            .environment(\.strings, Strings(look.language))
            // Not with the region of whoever renders them.
            .environment(\.locale, Locale(identifier: look.language.isGerman ? "de_DE" : "en_GB"))
            .defaultAppStorage(look.defaults)
    }

    private static let outOfSight: CGFloat = -6000

    /// Stays where it's put instead of being moved onto a screen.
    private final class OffscreenWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// Time to lay out, load map tiles and draw.
    private static func settle() { RunLoop.main.run(until: Date().addingTimeInterval(2.5)) }

    private static func photograph(_ window: NSWindow, _ name: String, _ look: Look) {
        // The function is marked unavailable for the screens' contents; for an app's own windows it still does it.
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        let including: UInt32 = 1 << 3, bestResolution: UInt32 = 1 << 3
        guard let image = capture(.null, including, UInt32(window.windowNumber), bestResolution)?.takeRetainedValue() else { return print("No picture of \(name)") }
        let url = look.directory.appendingPathComponent("\(name).png")
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        print("Wrote \(url.path) (\(image.width)×\(image.height))")
    }
}
