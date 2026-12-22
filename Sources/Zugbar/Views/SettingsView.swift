import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI
import ZugbarCore

enum SettingsTab: CaseIterable, Hashable {
    case general, notifications, phone, debug

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .notifications: "bell"
        case .phone: "iphone"
        case .debug: "hammer"
        }
    }

    func title(_ strings: Strings) -> String {
        switch self {
        case .general: strings.general
        case .notifications: strings.notifications
        case .phone: strings.phone
        case .debug: strings.debug
        }
    }

    @MainActor @ViewBuilder
    func view(monitor: TrainMonitor) -> some View {
        switch self {
        case .general: GeneralSettings(monitor: monitor)
        case .notifications: NotificationSettingsView(monitor: monitor)
        case .phone: PhoneSettings(phone: monitor.phone)
        case .debug: DebugSettings(monitor: monitor)
        }
    }
}

/// The settings window: a sidebar like System Settings', and the chosen page next to it.
struct SettingsRoot: View {
    let monitor: TrainMonitor
    /// A plain `State` value: the `@State` macro needs a plugin the Command Line Tools lack.
    private var selection: State<SettingsTab?>
    @Environment(\.strings) private var strings

    init(monitor: TrainMonitor, tab: SettingsTab = .general) {
        self.monitor = monitor
        selection = State(initialValue: tab)
    }

    var body: some View {
        let tab = selection.wrappedValue ?? .general
        NavigationSplitView {
            List(selection: selection.projectedValue) {
                ForEach(SettingsTab.allCases, id: \.self) { Label($0.title(strings), systemImage: $0.icon).tag($0) }
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 200, ideal: 210, max: 240)
        } detail: {
            tab.view(monitor: monitor)
                // Its own scroll position for each page.
                .id(tab)
                .windowTitle(tab.title(strings))
        }
    }
}

/// What every page is made of. Names speak for themselves; what doesn't fit into one is a tooltip.
private struct SettingsPane<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Form { content() }.formStyle(.grouped)
    }
}

struct GeneralSettings: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings
    @AppStorage("language") private var language = AppLanguage.system
    @AppStorage(UpdateChecker.enabledKey) private var checkForUpdates = true
    @AppStorage(DataSaver.settingKey) private var dataSaving = DataSaving.automatic
    @AppStorage("estimatedSpeed") private var estimatedSpeed = true
    @AppStorage("trackProfiles") private var trackProfiles = false
    @AppStorage("learnSpeeds") private var learnSpeeds = true

    var body: some View {
        SettingsPane {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Zugbar").font(.title3.weight(.semibold))
                        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                            Text(version).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
            Section {
                Picker(strings.language, selection: $language) {
                    ForEach(AppLanguage.allCases) { Text(strings.name(of: $0)).tag($0) }
                }
                Toggle(strings.launchAtLogin, isOn: Binding(get: { LoginItem.shared.isEnabled }, set: { LoginItem.shared.set($0) }))
                Toggle(strings.checkForUpdates, isOn: $checkForUpdates)
                    .onChange(of: checkForUpdates) { _, enabled in if enabled { monitor.updates.check() } }
            }
            Section {
                Picker(strings.dataSaving, selection: $dataSaving) {
                    ForEach(DataSaving.allCases) { Text(strings.name(of: $0)).tag($0) }
                }
                .help(strings.dataSavingHint)
                Toggle(strings.trackProfiles, isOn: $trackProfiles).help(strings.trackProfilesHint).disabled(!estimatedSpeed)
                Toggle(strings.learnSpeeds, isOn: $learnSpeeds).help(strings.learnHint)
                LabeledContent(strings.storedData) {
                    Menu(strings.clear) {
                        Button(strings.suggestionHistory) { monitor.clearHistory() }
                        Button(strings.destinationAndConnection) { monitor.journey.clear() }
                        Button(strings.learnedSpeeds(monitor.estimates.learnedCellCount)) { monitor.estimates.clearLearnedSpeeds() }
                            .disabled(monitor.estimates.learnedCellCount == 0)
                        Button(strings.learnedWiFi(monitor.wifi.learnedCellCount)) { monitor.wifi.clear() }
                            .disabled(monitor.wifi.learnedCellCount == 0)
                    }
                    .fixedSize()
                }
            } footer: {
                Link("© OpenStreetMap", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

/// Pairing with the phone, by a QR code it scans.
struct PhoneSettings: View {
    let phone: PhoneLink
    @Environment(\.strings) private var strings

    var body: some View {
        if let text = phone.qrText {
            VStack(spacing: 16) {
                if let code = QRCode.image(text) {
                    Image(nsImage: code)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 200, height: 200)
                        .padding(14)
                        .background(.white, in: .rect(cornerRadius: 18, style: .continuous))
                        .accessibilityLabel(strings.scanWithPhone)
                }
                Text(strings.scanWithPhone).font(.title3.weight(.semibold))
                bluetooth
                Button(strings.cancel) { phone.cancelPairing() }.controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let name = phone.phoneName {
            SettingsPane {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: SettingsTab.phone.icon).font(.title).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.headline)
                            Text(phone.isConnected ? strings.phoneConnected : strings.phoneNotConnected).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(strings.unpair, role: .destructive) { phone.unpair() }
                    }
                }
                if phone.bluetoothDenied { Section { bluetooth } }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: SettingsTab.phone.icon).font(.system(size: 44, weight: .light)).foregroundStyle(.secondary)
                VStack(spacing: 3) {
                    Text(strings.pairPhone).font(.title3.weight(.semibold))
                    Text(strings.pairPhoneHint).foregroundStyle(.secondary)
                }
                Button(strings.pair) { phone.startPairing() }.buttonStyle(.borderedProminent).controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Off for Zugbar in System Settings; they then only connect on a shared network.
    @ViewBuilder private var bluetooth: some View {
        if phone.bluetoothDenied {
            HStack {
                Label(strings.bluetoothOff, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Button(strings.openSystemSettings) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
                }
            }
        }
    }
}

enum QRCode {
    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        // Drawn larger than shown, so its edges stay sharp.
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let image = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}

/// Mirrors the system's login item state, which SwiftUI can't observe. Only works from the bundled .app.
@MainActor
@Observable
final class LoginItem {
    static let shared = LoginItem()
    private(set) var isEnabled = SMAppService.mainApp.status == .enabled

    /// Reads the state back so the toggle shows what actually happened.
    func set(_ enabled: Bool) {
        let service = SMAppService.mainApp
        try? enabled ? service.register() : service.unregister()
        // Login items are switched off for Zugbar in System Settings; take the user there.
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        isEnabled = service.status == .enabled
    }
}

/// Which ones, and when, is set where they matter: for each situation, under "Customize".
struct NotificationSettingsView: View {
    let monitor: TrainMonitor
    @Environment(\.strings) private var strings
    @AppStorage("notifications") private var notifications = true

    var body: some View {
        SettingsPane {
            if monitor.notificationPermission != .allowed, monitor.notificationPermission != nil {
                Section { PermissionNotice(monitor: monitor, compact: false) }
            }
            Section { Toggle(strings.notifications, isOn: $notifications) }
            ForEach([Situation.waiting, .onBoard, .transfer], id: \.self) { situation in
                Section(strings.name(of: situation)) { NotificationRows(monitor: monitor, situation: situation) }
            }
            .disabled(!notifications)
        }
        .onAppear { monitor.refreshNotificationPermission() }
    }
}

/// The notifications of one situation as rows of a form.
private struct NotificationRows: View {
    @Bindable var monitor: TrainMonitor
    let situation: Situation
    @Environment(\.strings) private var strings
    @AppStorage("wifiAlerts") private var wifiAlerts = false
    /// What the Wi-Fi forecast comes from.
    @AppStorage("learnSpeeds") private var learnSpeeds = true

    var body: some View {
        @Bindable var journey = monitor.journey
        switch situation {
        case .waiting:
            LabeledContent(strings.departureReminders) { reminders(\.departureReminders) }.help(strings.departureRemindersHint)
        case .onBoard:
            LabeledContent(strings.arrivalReminders) { reminders(\.arrivalReminders) }
            Picker(strings.delayThreshold, selection: $journey.notificationSettings.delayThreshold) {
                ForEach(NotificationSettings.thresholdChoices, id: \.self) { Text(strings.minutesBefore($0)).tag($0) }
            }
            Toggle(strings.trackChanges, isOn: $journey.notificationSettings.trackChanges)
            Toggle(strings.wifiAlerts, isOn: $wifiAlerts).help(strings.wifiAlertsHint).disabled(!learnSpeeds)
            Toggle(strings.passengerRightsHint, isOn: $journey.notificationSettings.passengerRights)
        case .transfer:
            Toggle(strings.connectionAlerts, isOn: $journey.notificationSettings.connectionAlerts)
        case .planning, .pickUp:
            EmptyView()
        }
    }

    /// One button for each number of minutes; any of them can be on.
    private func reminders(_ reminders: WritableKeyPath<NotificationSettings, Set<Int>>) -> some View {
        HStack(spacing: 5) {
            ForEach(NotificationSettings.reminderChoices, id: \.self) { minutes in
                Toggle(isOn: Binding(
                    get: { monitor.journey.notificationSettings[keyPath: reminders].contains(minutes) },
                    set: { on in
                        if on { monitor.journey.notificationSettings[keyPath: reminders].insert(minutes) }
                        else { monitor.journey.notificationSettings[keyPath: reminders].remove(minutes) }
                    }
                )) { Text(verbatim: "\(minutes)").monospacedDigit().frame(minWidth: 18) }
                    .toggleStyle(.button)
                    .accessibilityLabel(strings.minutesBefore(minutes))
            }
            Text(strings.minutesShort).foregroundStyle(.secondary)
        }
    }
}

struct DebugSettings: View {
    @Bindable var monitor: TrainMonitor
    @Environment(\.strings) private var strings
    @AppStorage("classicDesign") private var classicDesign = false
    @AppStorage(PortalRecorder.enabledKey) private var recordPortals = false
    @AppStorage("debugNotification") private var selectedSample = 0

    var body: some View {
        SettingsPane {
            Section {
                Toggle(strings.demoMode, isOn: $monitor.demoMode)
                Picker(strings.demoSituation, selection: Binding(get: { monitor.stagedSituation }, set: { situation in demo { monitor.demoStage(situation) } })) {
                    Text(strings.automatic).tag(Situation?.none)
                    ForEach([Situation.waiting, .onBoard, .transfer, .pickUp], id: \.self) { Text(strings.name(of: $0)).tag(Optional($0)) }
                }
                HStack {
                    Button(strings.planDemoJourney) { demo(monitor.demoPlanJourney) }
                    Spacer()
                    Button(strings.resetDemo) { monitor.demoResetScenario() }
                }
                HStack {
                    Button(strings.addDelay) { demo(monitor.demoAddDelay) }
                    Button(strings.changeTrack) { demo(monitor.demoChangeTrack) }
                    Button(strings.skipAhead) { demo(monitor.demoSkipAhead) }
                }
            }
            Section(strings.state) {
                LabeledContent(strings.source, value: monitor.status?.provider ?? strings.none)
                LabeledContent(strings.lastUpdate, value: monitor.lastUpdate?.formatted(date: .omitted, time: .standard) ?? "–")
                LabeledContent(strings.permission, value: strings.permissionName(monitor.notificationPermission))
                LabeledContent(strings.trackProfiles, value: strings.profileStateName(monitor.estimates.profileState))
                if let error = monitor.lastError {
                    LabeledContent(strings.lastError, value: error).lineLimit(2)
                }
            }
            Section(strings.testNotifications) {
                HStack {
                    Picker(strings.testNotifications, selection: $selectedSample) {
                        ForEach(samples.indices, id: \.self) { index in
                            Text(strings.notification(samples[index]).0 + (index == 1 ? " + " + strings.connection : "")).tag(index)
                        }
                    }
                    .labelsHidden()
                    Button(strings.send) {
                        let index = min(selectedSample, samples.count - 1)
                        monitor.postTestNotification(samples[index], withConnection: index == 1)
                    }
                }
            }
            Section {
                Toggle(strings.recordPortals, isOn: $recordPortals).help(strings.recordPortalsHint)
                Button(strings.showRecordings) { PortalRecorder.showInFinder() }
            }
            Section {
                Toggle(strings.classicDesign, isOn: $classicDesign)
            }
        }
    }

    private var samples: [JourneyEvent] {
        [
            .arrivingSoon(stop: "Nürnberg Hbf", minutes: 5, track: "8"),
            .arrivingSoon(stop: "Nürnberg Hbf", minutes: 5, track: "8"),
            .departingSoon(stop: "Halle (Saale) Hbf", minutes: 10, track: "7"),
            .stopCancelled(stop: "Nürnberg Hbf"),
            .trainCancelled(name: "RB 17"),
            .delayChanged(stop: "Nürnberg Hbf", from: 2, to: 9),
            .trackChanged(stop: "Nürnberg Hbf", from: "8", to: "10"),
            .connectionDelayChanged(name: "RE 1", from: 0, to: 6),
            .connectionTrackChanged(name: "RE 1", from: "12", to: "14"),
            .transferChanged(name: "RE 1", .tight(minutes: 3)),
            .transferChanged(name: "RE 1", .cancelled),
        ]
    }

    private func demo(_ action: () -> Void) {
        if !monitor.demoMode { monitor.demoMode = true }
        action()
    }
}

/// Explains that notifications need permission, with a button to grant it.
struct PermissionNotice: View {
    let monitor: TrainMonitor
    let compact: Bool
    @Environment(\.strings) private var strings
    @AppStorage("notifications") private var notificationsOn = true

    var body: some View {
        // Zugbar's own switch is off: the system's permission doesn't matter.
        switch notificationsOn ? monitor.notificationPermission : .allowed {
        case .notAsked, .denied:
            let denied = monitor.notificationPermission == .denied
            HStack(spacing: 8) {
                Image(systemName: "bell.slash").foregroundStyle(.secondary)
                Text(strings.notificationsOff)
                    .font(.callout)
                Spacer(minLength: 4)
                Button(denied ? strings.openSystemSettings : strings.allow) { monitor.requestNotificationPermission() }
                    .controlSize(compact ? .small : .regular)
            }
        case .unavailable:
            Text(strings.notificationsUnavailable).font(.caption).foregroundStyle(.secondary)
        case .allowed, nil:
            EmptyView()
        }
    }
}
