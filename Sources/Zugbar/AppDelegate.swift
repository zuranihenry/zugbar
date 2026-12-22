import AppKit
import Observation
import SwiftUI
import UserNotifications
import ZugbarCore

/// Owns the app's window, the menu bar item with its popover, and the settings.
/// AppKit instead of SwiftUI's MenuBarExtra: NSPopover anchors to the icon, follows content size changes,
/// and picks up Liquid Glass on macOS 26 by itself.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let monitor = TrainMonitor()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var mainWindow: NSWindow?
    private let windowState = WindowState()
    private var settingsWindow: NSWindow?

    func applicationWillTerminate(_ notification: Notification) {
        monitor.trips.finish()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        NSApp.setActivationPolicy(.accessory)
        // Started by the user, the app shows itself; started with the Mac, it only takes its place in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isLoginItem = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        if Notifier.isAvailable { UNUserNotificationCenter.current().delegate = self }
        // A change made in System Settings shows when coming back.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.monitor.refreshNotificationPermission() } }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.target = self
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil
        )

        let actions = AppActions(
            openSettings: { [weak self] in self?.showSettings() },
            openWindow: { [weak self] in self?.showWindow() },
            closePopover: { [weak self] in self?.popover.close() }
        )
        let hosting = NSHostingController(rootView: AppEnvironment(actions: actions) { PanelView(monitor: self.monitor) })
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.animates = true

        self.actions = actions
        updateLabel()
        monitor.updates.start()
        if !isLoginItem { showWindow() }

        // Menu titles are AppKit items, so they follow a language change by hand.
        NotificationCenter.default.addObserver(
            self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil
        )
    }

    @objc private func defaultsChanged() {
        DispatchQueue.main.async { self.buildMainMenu() }
    }

    private var menuLanguage: String?

    /// Shown while a window is open; the shortcuts behind it (⌘C, ⌘V, ⌘A, ⌘Z in text fields, ⌘W, ⌘Q, ⌘,) also work in
    /// the popover, and only with one.
    private func buildMainMenu() {
        let language = UserDefaults.standard.string(forKey: "language") ?? ""
        guard language != menuLanguage else { return }
        menuLanguage = language
        let strings = Strings(AppLanguage(rawValue: language) ?? .system)
        let main = NSMenu()
        func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            return item
        }
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
        }
        add("Zugbar", [item(strings.settings, #selector(openSettingsFromMenu), ",", target: self), .separator(),
                       item(strings.quit, #selector(NSApplication.terminate(_:)), "q")])
        add(strings.menuEdit, [item(strings.menuUndo, Selector(("undo:")), "z"), item(strings.menuRedo, Selector(("redo:")), "Z"),
                               .separator(), item(strings.menuCut, #selector(NSText.cut(_:)), "x"),
                               item(strings.copy, #selector(NSText.copy(_:)), "c"), item(strings.menuPaste, #selector(NSText.paste(_:)), "v"),
                               item(strings.menuSelectAll, #selector(NSText.selectAll(_:)), "a")])
        let pages = WindowState.Page.allCases.enumerated().map { index, page in
            let entry = item(page.title(strings), #selector(openPage(_:)), "\(index + 1)", target: self)
            entry.tag = index
            return entry
        }
        add(strings.menuView, pages)
        add(strings.menuWindow, [item(strings.menuClose, #selector(NSWindow.performClose(_:)), "w"),
                                 item(strings.menuMinimize, #selector(NSWindow.performMiniaturize(_:)), "m"),
                                 item(strings.openWindow, #selector(openWindowFromMenu), "0", target: self)])
        NSApp.mainMenu = main
    }

    private var actions: AppActions!

    @objc private func openPage(_ sender: NSMenuItem) {
        let page = WindowState.Page.allCases[sender.tag]
        windowState.page = page == .train && monitor.status == nil ? .plan : page
        showWindow()
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    /// Opens the popover, or the window when the menu bar item is hidden behind a full menu bar.
    private func showTrip() {
        guard statusItem.button?.window?.isVisible == true else { return showWindow() }
        if !popover.isShown { togglePopover() }
    }

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.close()
        } else {
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            // Without this the first click inside (e.g. on a menu) only makes the popover key.
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showContextMenu() {
        let strings = Strings(AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .system)
        let menu = NSMenu()
        menu.addItem(withTitle: strings.openWindow, action: #selector(openWindowFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: strings.settings, action: #selector(openSettingsFromMenu), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: strings.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openWindowFromMenu() { showWindow() }
    @objc private func openSettingsFromMenu() { showSettings() }

    /// A Dock icon while a real window is open, menu bar only otherwise.
    private func updateActivationPolicy() {
        let hasWindow = [mainWindow, settingsWindow].contains { $0?.isVisible == true }
        NSApp.setActivationPolicy(hasWindow ? .regular : .accessory)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window == mainWindow || window == settingsWindow else { return }
        DispatchQueue.main.async { self.updateActivationPolicy() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWindow() }
        return true
    }

    /// Re-renders the menu bar text whenever the observed monitor state changes.
    private func updateLabel() {
        withObservationTracking {
            renderLabel()
        } onChange: {
            Task { @MainActor in self.updateLabel() }
        }
    }

    private func renderLabel() {
        guard let button = statusItem.button else { return }
        let strings = Strings(AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .system)
        guard let text = MenuTitle.text(monitor, strings) else { return clearLabel(button, icon: "tram") }
        guard !text.parts.isEmpty else { return clearLabel(button, icon: "tram.fill") }
        let icon = MenuTitle.icon(text)
        button.image = icon.isEmpty ? nil : NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.attributedTitle = NSAttributedString(string: (icon.isEmpty ? "" : " ") + text.text, attributes: [.font: MenuTitle.font])
        button.setAccessibilityLabel(strings.spokenMenuText(text))
    }

    private func clearLabel(_ button: NSStatusBarButton, icon: String) {
        button.attributedTitle = NSAttributedString()
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: "Zugbar")
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(nil)
    }

    private func showWindow() {
        // Not performClose, which does nothing while the search's options are open in it.
        popover.close()
        if mainWindow == nil {
            let hosting = NSHostingController(rootView: AppEnvironment(actions: actions) { MainWindow(monitor: self.monitor, window: self.windowState) })
            // The size is the window's; the toolbar comes from the page.
            hosting.sizingOptions = []
            hosting.sceneBridgingOptions = .toolbars
            let window = NSWindow(contentViewController: hosting)
            window.title = "Zugbar"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            // The map goes on under the title bar.
            window.titlebarAppearsTransparent = true
            // The column says what's shown; over the map a title would only stand among its labels.
            window.titleVisibility = .hidden
            window.setContentSize(NSSize(width: 1080, height: 720))
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("MainWindow")
            windowState.shape.window = window
            mainWindow = window
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        updateActivationPolicy()
        NSApp.activate()
    }

    private func showSettings() {
        popover.close()
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: AppEnvironment(actions: actions) { SettingsRoot(monitor: self.monitor) })
            // The size is the window's: sized by its content, it jumped around while switching pages.
            hosting.sizingOptions = []
            hosting.sceneBridgingOptions = .toolbars
            let window = NSWindow(contentViewController: hosting)
            window.title = Strings(AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .system).settingsTitle
            window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
            window.setContentSize(NSSize(width: 680, height: 540))
            window.contentMinSize = NSSize(width: 640, height: 420)
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        updateActivationPolicy()
        NSApp.activate()
    }
}

extension MenuTitle {
    /// The menu bar's font, which the settings preview measures with too.
    @MainActor static var font: NSFont { .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }

    /// What the menu bar says about the train; nil without one.
    @MainActor static func text(_ monitor: TrainMonitor, _ strings: Strings) -> MenuText? {
        guard let status = monitor.status else { return nil }
        let situation = monitor.situation, speed = monitor.shownSpeed
        let source = MenuText.Source(
            status: status, plan: monitor.journey.plan, now: monitor.now, boarding: monitor.boardingStop,
            speed: monitor.displaySpeed, isTopSpeed: monitor.isTopSpeed, estimatedSpeed: speed?.estimated == nil ? nil : speed?.value,
            arrivals: monitor.arrivals,
            words: MenuText.Words(now: strings.now, cancelled: strings.cancelled, track: { strings.shortTrack($0) })
        )
        return MenuText.fitted(source, in: situation, layout: monitor.panel.configuration.menu(in: situation), width: width)
    }

    /// The symbol in front of it, if there's one.
    static func icon(_ text: MenuText) -> String {
        switch text.mark {
        case .topSpeed: "gauge.with.dots.needle.100percent"
        case .waiting: Situation.waiting.icon
        case .transfer: Situation.transfer.icon
        case nil: ""
        }
    }

    @MainActor static func width(_ title: String) -> Double {
        NSAttributedString(string: title, attributes: [.font: font]).size().width
    }
}

/// Window and settings actions for views hosted outside SwiftUI scenes.
struct AppActions: Sendable {
    var openSettings: @MainActor @Sendable () -> Void = {}
    var openWindow: @MainActor @Sendable () -> Void = {}
    var closePopover: @MainActor @Sendable () -> Void = {}
}

private struct AppActionsKey: EnvironmentKey {
    static let defaultValue = AppActions()
}

extension EnvironmentValues {
    var appActions: AppActions {
        get { self[AppActionsKey.self] }
        set { self[AppActionsKey.self] = newValue }
    }
}

/// Applies language, locale and actions to every hosted root view.
struct AppEnvironment<Content: View>: View {
    let actions: AppActions
    @ViewBuilder let content: () -> Content
    @AppStorage("language") private var language = AppLanguage.system

    var body: some View {
        content()
            .environment(\.strings, Strings(language))
            .environment(\.locale, language.locale)
            .environment(\.appActions, actions)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// macOS hides notifications from the frontmost app unless told otherwise, e.g. while Settings is open.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    /// Opens the link a notification carries, e.g. the release page for an update.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let text = response.notification.request.content.userInfo["url"] as? String, let url = URL(string: text) else {
            // A journey notification: show the trip.
            await MainActor.run { self.showTrip() }
            return
        }
        await MainActor.run { _ = NSWorkspace.shared.open(url) }
    }
}
