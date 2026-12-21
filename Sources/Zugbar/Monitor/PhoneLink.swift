import AppKit
import CoreBluetooth
import Foundation
import Observation
import ZugbarCore

/// The phone paired with this Mac: looks for it, keeps the connection, and passes on what each has that the other
/// lacks. Does nothing until the user pairs one.
@MainActor
@Observable
final class PhoneLink {
    private struct Paired: Codable {
        var secret: Data
        var name: String
    }

    /// The paired phone's name.
    var phoneName: String? { paired?.name }
    private(set) var isConnected = false
    /// The QR code to show, while pairing.
    private(set) var qrText: String?

    /// Called with each position from the phone.
    @ObservationIgnored var onFix: ((Icomera.Fix) -> Void)?
    /// Called when the phone got on a train's Wi-Fi.
    @ObservationIgnored var onTrain: (() -> Void)?

    private var paired: Paired?
    @ObservationIgnored private var pairingSecret: PairingSecret?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var link: SecureLink?
    @ObservationIgnored private var lastFix: Date?
    @ObservationIgnored private var train: (status: TrainStatus, at: Date)?
    @ObservationIgnored private var heard = Date.distantPast
    @ObservationIgnored private var wants = (position: false, train: false)
    @ObservationIgnored private var phoneWantsTrain = false
    @ObservationIgnored private var shared: (status: TrainStatus?, at: Date)?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    /// Readable by this user only. Not in the keychain, which would ask again after every update of an app that isn't
    /// signed with a developer certificate.
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Zugbar", isDirectory: true).appendingPathComponent("phone.json")

    /// The user turned Bluetooth off for Zugbar in System Settings.
    var bluetoothDenied: Bool { CBCentralManager.authorization == .denied }

    init() {}

    /// For screenshots.
    init(phoneName: String?, isConnected: Bool, qrText: String? = nil) {
        paired = phoneName.map { Paired(secret: Data(), name: $0) }
        self.isConnected = isConnected
        self.qrText = qrText
    }

    func start() {
        paired = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode(Paired.self, from: $0) }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // The phone gave up on a sleeping Mac long ago.
            MainActor.assumeIsolated { self?.search() }
        }
        search()
    }

    // MARK: - Pairing

    func startPairing() {
        let secret = PairingSecret.random()
        pairingSecret = secret
        qrText = secret.qrText
        search()
    }

    func cancelPairing() {
        pairingSecret = nil
        qrText = nil
        search()
    }

    func unpair() {
        forget()
        guard let link else { return search() }
        Task {
            try? await link.send(.unpair)
            link.close()
            // Searching again drops the connection at once; the message needs a moment to get out.
            try? await Task.sleep(for: .milliseconds(500))
            search()
        }
    }

    private func forget() {
        paired = nil
        try? FileManager.default.removeItem(at: Self.file)
    }

    private func remember(_ phone: Paired) {
        paired = phone
        pairingSecret = nil
        qrText = nil
        guard let data = try? JSONEncoder().encode(phone) else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: Self.file)
        manager.createFile(atPath: Self.file.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    // MARK: - Connection

    private var secret: PairingSecret? { pairingSecret ?? paired.flatMap { PairingSecret(bytes: $0.secret) } }

    private func search() {
        task?.cancel()
        disconnected()
        task = nil
        guard secret != nil else { return }
        task = Task { [weak self] in
            var delay = 5.0
            while !Task.isCancelled, let secret = self?.secret {
                let finder = PhoneFinder(secret: secret)
                for await open in finder.candidates {
                    if let link = try? await Self.connect(open, secret: secret) {
                        finder.stop()
                        if await self?.talk(over: link) == true { delay = 5 }
                        break
                    }
                    finder.stop(after: 20)
                }
                finder.stop()
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 60)
            }
        }
    }

    private nonisolated static func connect(_ open: PhoneFinder.Open, secret: PairingSecret) async throws -> SecureLink {
        let channel = try await open()
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            channel.close()
        }
        defer { deadline.cancel() }
        do {
            return try await SecureLink.connect(over: channel, secret: secret)
        } catch {
            channel.close()
            throw error
        }
    }

    /// Until the connection ends. Returns whether the phone introduced itself, i.e. it worked at all.
    private func talk(over link: SecureLink) async -> Bool {
        defer { link.close() }
        guard (try? await link.send(.hello(name: Host.current().localizedName ?? "Mac"))) != nil,
              case .hello(let name)? = try? await link.receive(), !Task.isCancelled
        else { return false }
        // The phone has kept the new secret by the time it says hello.
        if pairingSecret != nil { remember(Paired(secret: link.next.bytes, name: name)) }
        self.link = link
        heard = Date()
        isConnected = true
        send(.want(position: wants.position, train: wants.train))
        let pings = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled else { return }
                // Out of range, neither side is told.
                if Date().timeIntervalSince(heard) > 60 { return link.close() }
                try? await link.send(.ping)
            }
        }
        defer { pings.cancel() }
        while let message = try? await link.receive(), !Task.isCancelled {
            heard = Date()
            handle(message)
        }
        if self.link === link { disconnected() }
        return true
    }

    private func disconnected() {
        link?.close()
        link = nil
        isConnected = false
        phoneWantsTrain = false
        shared = nil
        train = nil
        lastFix = nil
    }

    private func send(_ message: PairingMessage) {
        guard let link else { return }
        Task { try? await link.send(message) }
    }

    private func handle(_ message: PairingMessage) {
        switch message {
        case .want(_, let train):
            phoneWantsTrain = train
            if train, let shared { send(.train(shared.status)) }
        case .position(let shared):
            guard wants.position, let fix = shared.fix else { return }
            lastFix = Date()
            onFix?(fix)
        case .train(let status):
            let isNew = freshTrain == nil && status != nil
            train = status.map { ($0, Date()) }
            if isNew, wants.train { onTrain?() }
        case .unpair:
            forget()
            search()
        case .hello, .ping, .unknown: break
        }
    }

    // MARK: - What each has

    /// Tells the phone what this Mac could use, when that changes.
    func want(position: Bool, train: Bool) {
        guard wants != (position, train) else { return }
        wants = (position, train)
        send(.want(position: position, train: train))
    }

    /// The phone's GPS is standing in for the train router's.
    func sendsPosition(at now: Date) -> Bool { lastFix.map { now.timeIntervalSince($0) < 10 } ?? false }

    /// The phone had a position on this connection, and is still here: at most in a tunnel.
    func isAlong(at now: Date) -> Bool { isConnected && lastFix.map { now.timeIntervalSince($0) < 15 * 60 } ?? false }

    /// The train whose Wi-Fi the phone is on.
    private var freshTrain: TrainStatus? { train.flatMap { Date().timeIntervalSince($0.at) < PairedTrain.lasts ? $0.status : nil } }
    @ObservationIgnored private(set) lazy var trainProvider = PairedTrain { [weak self] in await self?.freshTrain }

    /// The train whose Wi-Fi this Mac is on, for a phone that isn't; `nil` once it's off it. A train standing around
    /// is only sent now and then, to show it's still there.
    func share(_ status: TrainStatus?) {
        guard status != nil || shared?.status != nil else { return }
        var status = status
        status?.route = nil
        status?.internet = nil
        if phoneWantsTrain, shared.map({ $0.status != status || Date().timeIntervalSince($0.at) > PairedTrain.lasts / 2 }) ?? true {
            send(.train(status))
            shared = (status, Date())
        } else if !phoneWantsTrain {
            shared = (status, Date())
        }
    }
}
