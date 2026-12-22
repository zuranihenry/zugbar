import SwiftUI
import ZugbarCore

/// Setting up the panel in the panel: for each situation what the menu bar says and what's shown; and the options that
/// matter in it.
struct CustomizeView: View {
    let monitor: TrainMonitor
    /// The window has the bar at the bottom of its column.
    var isWindow = false
    @Environment(\.strings) private var strings

    private var panel: PanelStore { monitor.panel }

    var body: some View {
        @Bindable var panel = monitor.panel
        let situation = panel.editing ?? .planning
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(strings.customize).font(.headline)
                Spacer()
                MenuButton(title: strings.name(of: situation)) {
                    Situation.allCases.map { choice in
                        .init(title: strings.name(of: choice), icon: choice.icon, isOn: choice == situation) { panel.editing = choice }
                    }
                }
            }
            Picker(strings.customize, selection: $panel.showsOptions) {
                Text(strings.appearance).tag(false)
                Text(strings.options).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if panel.showsOptions {
                SituationOptions(monitor: monitor, situation: situation)
            } else {
                appearance(situation)
            }
            if !isWindow { CustomizeBar(monitor: monitor) }
        }
    }

    @ViewBuilder
    private func appearance(_ situation: Situation) -> some View {
        let menu = panel.configuration.menu(in: situation)
        let available = MenuPart.allCases.filter(MenuPart.available(in: situation).contains)
        if !available.isEmpty {
            section(strings.menuBar) {
                VStack(spacing: 0) {
                    ForEach(menu.parts + menu.hidden(in: situation), id: \.self) { part in
                        HStack {
                            check(strings.name(of: part), menu.parts.contains(part)) { shown in edit(situation) { $0.set(part, shown: shown, in: situation) } }
                            Spacer()
                            if menu.parts.contains(part) { sample(part, menu, situation) }
                        }
                        .frame(height: 24)
                    }
                }
            }
        }
        section(strings.modules) {
            let shown = panel.configuration.modules(in: situation)
            let all = PanelModule.allCases.filter { (shown + panel.configuration.hidden(in: situation)).contains($0) }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 0) {
                // The window has a button of its own for its map.
                if situation != .planning, !isWindow {
                    check(strings.map, panel.configuration.route(in: situation) == .map) {
                        panel.configuration.set($0 ? .map : .band, in: situation)
                    }
                    .frame(height: 24)
                }
                ForEach(all, id: \.self) { module in
                    check(strings.name(of: module), shown.contains(module)) { panel.configuration.set(module, shown: $0, in: situation) }
                        .frame(height: 24)
                }
            }
        }
    }

    private func check(_ title: String, _ isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: set)).toggleStyle(.checkbox).lineLimit(1)
    }

    private func edit(_ situation: Situation, _ change: (inout MenuLayout) -> Void) {
        var menu = panel.configuration.menu(in: situation)
        change(&menu)
        panel.configuration.set(menu, in: situation)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            content()
        }
    }

    /// How a part looks in the menu bar; the ones that can look different change with a click.
    @ViewBuilder
    private func sample(_ part: MenuPart, _ menu: MenuLayout, _ situation: Situation) -> some View {
        let changed = { var other = menu; other.changeStyle(of: part); return other }()
        if changed != menu {
            Button { edit(situation) { $0.changeStyle(of: part) } } label: {
                HStack(spacing: 4) {
                    Text(text(part, menu))
                    Image(systemName: "arrow.triangle.2.circlepath").font(.caption2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        } else {
            Text(text(part, menu)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func text(_ part: MenuPart, _ menu: MenuLayout) -> String {
        switch part {
        case .speed: menu.showsUnit ? "287 km/h" : "287"
        case .train: "ICE 503"
        case .station:
            switch menu.stationStyle {
            case .automatic: strings.automatic
            case .full: "Nürnberg Hbf"
            case .compact, .short: MenuTitle.shorten("Nürnberg Hbf", style: menu.stationStyle)
            }
        case .time: "19:21"
        case .countdown: menu.minutesOnly ? "25′" : "25:00"
        case .delay: "+4"
        case .track: strings.shortTrack("8")
        }
    }
}

/// A value that opens a menu. A native one: SwiftUI's own closes with the first click in a popover.
struct MenuButton: View {
    let title: String
    let items: () -> [PopUpMenu.Item]

    var body: some View {
        Button { PopUpMenu.show(items()) } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A setting and what it's set to.
struct OptionRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            control()
        }
        .frame(minHeight: 32)
    }
}

struct OptionToggle: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        OptionRow(title: title) { Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.small).labelsHidden() }
    }
}

/// The least time there should be to change trains.
struct TransferTimeRow: View {
    @Binding var minutes: Int
    @Environment(\.strings) private var strings

    var body: some View {
        OptionRow(title: strings.minTransfer) {
            MenuButton(title: strings.minTransferChoice(minutes)) {
                [0, 5, 10, 15, 20].map { choice in .init(title: strings.minTransferChoice(choice), isOn: choice == minutes) { minutes = choice } }
            }
        }
    }
}

/// The settings that make a difference in one situation. The same ones as everywhere: they're only listed where
/// they matter.
struct SituationOptions: View {
    @Bindable var monitor: TrainMonitor
    let situation: Situation
    @Environment(\.strings) private var strings
    @AppStorage("regionalTrains") private var regionalTrains = true
    @AppStorage("minTransferMinutes") private var minTransfer = 0
    @AppStorage("estimatedSpeed") private var estimatedSpeed = true
    @AppStorage("showLandmarks") private var showLandmarks = true
    @AppStorage("notifications") private var notifications = true
    @AppStorage("wifiAlerts") private var wifiAlerts = false
    /// What the Wi-Fi forecast comes from.
    @AppStorage("learnSpeeds") private var learnSpeeds = true

    var body: some View {
        @Bindable var journey = monitor.journey
        VStack(alignment: .leading, spacing: 0) {
            switch situation {
            case .planning:
                toggle(strings.regionalTrains, $regionalTrains)
                TransferTimeRow(minutes: $minTransfer)
                calendar
            case .waiting:
                reminders(strings.departureReminders, \.departureReminders)
                delay
                toggle(strings.trackChanges, $journey.notificationSettings.trackChanges).disabled(!notifications)
                speed
            case .onBoard:
                reminders(strings.arrivalReminders, \.arrivalReminders)
                delay
                toggle(strings.trackChanges, $journey.notificationSettings.trackChanges).disabled(!notifications)
                toggle(strings.wifiAlerts, $wifiAlerts).help(strings.wifiAlertsHint).disabled(!notifications || !learnSpeeds)
                toggle(strings.passengerRightsHint, $journey.notificationSettings.passengerRights).disabled(!notifications)
                speed
                toggle(strings.landmarks, $showLandmarks)
                calendar
            case .transfer:
                toggle(strings.connectionAlerts, $journey.notificationSettings.connectionAlerts).disabled(!notifications)
                toggle(strings.trackChanges, $journey.notificationSettings.trackChanges).disabled(!notifications)
                TransferTimeRow(minutes: $minTransfer)
                toggle(strings.regionalTrains, $regionalTrains)
            case .pickUp:
                reminders(strings.arrivalReminders, \.arrivalReminders)
                delay
                toggle(strings.trackChanges, $journey.notificationSettings.trackChanges).disabled(!notifications)
                speed
            }
            PermissionNotice(monitor: monitor, compact: true).padding(.top, 8)
        }
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>) -> some View { OptionToggle(title: title, isOn: isOn) }

    private var speed: some View { toggle(strings.estimatedSpeedSetting, $estimatedSpeed).help(strings.estimatedHelp) }

    private var calendar: some View {
        toggle(strings.calendarJourney, Binding(get: { monitor.calendar.isOn }, set: { monitor.calendar.set($0) }))
            .help(strings.calendarJourneyHint)
            .disabled(!monitor.calendar.isAvailable)
    }

    private var delay: some View {
        OptionRow(title: strings.delayThreshold) {
            MenuButton(title: strings.minutesBefore(monitor.journey.notificationSettings.delayThreshold)) {
                NotificationSettings.thresholdChoices.map { minutes in
                    .init(title: strings.minutesBefore(minutes), isOn: minutes == monitor.journey.notificationSettings.delayThreshold) {
                        monitor.journey.notificationSettings.delayThreshold = minutes
                    }
                }
            }
        }
        .disabled(!notifications)
    }

    private func reminders(_ title: String, _ path: WritableKeyPath<NotificationSettings, Set<Int>>) -> some View {
        OptionRow(title: title) {
            HStack(spacing: 5) {
                ForEach(NotificationSettings.reminderChoices.sorted(by: >), id: \.self) { minutes in
                    let isOn = monitor.journey.notificationSettings[keyPath: path].contains(minutes)
                    Button {
                        if isOn { monitor.journey.notificationSettings[keyPath: path].remove(minutes) }
                        else { monitor.journey.notificationSettings[keyPath: path].insert(minutes) }
                    } label: {
                        Text(verbatim: "\(minutes)").font(.callout.weight(.medium)).monospacedDigit().frame(width: 26, height: 26)
                            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.minutesBefore(minutes))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .disabled(!notifications)
    }
}

struct CustomizeBar: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings
    @Environment(\.appActions) private var actions

    var body: some View {
        let panel = monitor.panel, situation = panel.editing ?? .planning
        BottomBar {
            Button(strings.done) { panel.editing = nil }
                .buttonStyle(TextButtonStyle(isProminent: true))
                .keyboardShortcut(.defaultAction)
        } tools: {
            if panel.configuration.isChanged(in: situation), !panel.showsOptions {
                ToolButton(icon: "arrow.uturn.backward", help: strings.reset) { panel.configuration.reset(situation) }
            }
            ToolButton(icon: "gearshape", help: strings.settings) { actions.openSettings() }
        }
    }
}
