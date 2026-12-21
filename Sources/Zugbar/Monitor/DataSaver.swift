import Foundation
import Network
import Observation
import ZugbarCore

/// Saves data where the Wi-Fi has a limit: reads the Mac's allowance from the train's router or the hotspot's
/// gateway, warns once when most of it is used, and tells the parts that download things whether to hold back.
@MainActor
@Observable
final class DataSaver {
    static let shared = DataSaver()
    static let settingKey = "dataSaving"

    private(set) var allowance: DataAllowance?
    private(set) var lowDataMode = false

    /// Read once and kept up to date, so whatever depends on it follows when it's changed.
    private var setting = DataSaver.storedSetting

    @ObservationIgnored private var checked: Date?
    @ObservationIgnored private var warning = AllowanceWarning()
    @ObservationIgnored private var router: String?
    /// Without any network since the last answer: the next one may be another with the same router address.
    @ObservationIgnored private var wasOffline = false
    @ObservationIgnored private var isConfirmed = false
    /// Only on a train does Zugbar ask a network's router about its allowance, not at home or in the office.
    @ObservationIgnored private var onTrain = false
    @ObservationIgnored private var gatewayTask: Task<Void, Never>?
    @ObservationIgnored private var confirmTask: Task<Void, Never>?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()

    private static var storedSetting: DataSaving {
        UserDefaults.standard.string(forKey: settingKey).flatMap(DataSaving.init) ?? .automatic
    }

    var isOn: Bool { setting.isOn(allowance: allowance, lowDataMode: lowDataMode) }

    private init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.networkChanged(isConnected: path.status == .satisfied, lowDataMode: path.isConstrained) }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.setting != Self.storedSetting else { return }
                self.setting = Self.storedSetting
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    /// After the train's router answered: asks it for the allowance, at most once a minute. The router is on board,
    /// so asking costs none of the allowance.
    func routerAnswered(_ router: Icomera) {
        if let checked, Date().timeIntervalSince(checked) < 60 { return }
        checked = Date()
        Task {
            let found: DataAllowance?
            do { found = try await router.allowance() } catch { return }
            update(found)
        }
    }

    /// Whether a train is followed, on board or online; checked every second.
    func followsTrain(_ onTrain: Bool) {
        guard onTrain != self.onTrain else { return }
        self.onTrain = onTrain
        watchGateway()
    }

    /// Path updates also come from lease renewals and VPNs; only another router is another network. A train's Wi-Fi
    /// drops all the time: while there's none, what was known about it stays.
    private func networkChanged(isConnected: Bool, lowDataMode: Bool) {
        guard isConnected else { return wasOffline = true }
        self.lowDataMode = lowDataMode
        let router = OnboardNetwork.router
        let isBack = wasOffline
        wasOffline = false
        guard router != self.router else {
            if isBack { confirmAllowance() }
            return
        }
        self.router = router
        allowance = nil
        checked = nil
        watchGateway()
    }

    /// The same address after a break is mostly the same train, but routers share addresses.
    private func confirmAllowance() {
        guard allowance != nil else { return }
        checked = nil
        isConfirmed = false
        // Just back, the first question may still get lost.
        watchGateway(tries: 4)
        confirmTask?.cancel()
        confirmTask = Task {
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled, !isConfirmed { allowance = nil }
        }
    }

    /// Asks a hotspot gateway for the session's allowance every minute. Before the login page there's no session
    /// yet, so a gateway is asked again for a while; any other router only once.
    private func watchGateway(tries: Int = 1) {
        gatewayTask?.cancel()
        gatewayTask = nil
        guard onTrain, let router else { return }
        var urls = HotspotGateway.statusURLs(router: router)
        gatewayTask = Task { [weak self] in
            var isGateway = false, waited = 0, failed = 0
            while !Task.isCancelled {
                var data: Data?
                for url in urls {
                    data = try? await URLSession.portal.loader(url)
                    // Once one answers like a gateway, only that one.
                    if let data, HotspotGateway.isGateway(data) { urls = [url]; break }
                }
                guard let self, !Task.isCancelled else { return }
                if let found = data.flatMap(HotspotGateway.parseStatus) {
                    isGateway = true
                    update(found)
                } else if let data, HotspotGateway.isGateway(data) {
                    isGateway = true
                    waited += 1
                    if waited > 15, allowance == nil { return }
                } else if !isGateway {
                    failed += 1
                    if failed >= tries { return }
                    try? await Task.sleep(for: .seconds(10))
                    continue
                }
                // A failed read keeps what was there.
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func update(_ found: DataAllowance?) {
        allowance = found
        isConfirmed = true
        guard let found, warning.check(found) else { return }
        let strings = Strings(AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .system)
        let (title, body) = strings.allowanceWarning(found)
        Notifier.post(title: title, body: body)
    }
}
