import CoreBluetooth
import Foundation
import Network
import ZugbarCore

/// Looks for the paired phone on the network and over Bluetooth at once; whichever answers first is used.
final class PhoneFinder: Sendable {
    typealias Open = @Sendable () async throws -> any PairingChannel

    /// Ways to reach the phone as they turn up.
    let candidates: AsyncStream<Open>
    private let continuation: AsyncStream<Open>.Continuation
    private let network: NWBrowser
    private let bluetooth: BluetoothFinder

    init(secret: PairingSecret) {
        let (candidates, continuation) = AsyncStream<Open>.makeStream()
        self.candidates = candidates
        self.continuation = continuation
        network = NWBrowser(for: .bonjour(type: "_zugbar._tcp", domain: nil), using: .tcp)
        bluetooth = BluetoothFinder(secret: secret) { channel in continuation.yield { channel } }
        network.browseResultsChangedHandler = { _, changes in
            for case .added(let result) in changes {
                guard case .service(let name, _, _, _) = result.endpoint, secret.matches(serviceName: name, at: Date()) else { continue }
                continuation.yield { try await NetworkChannel(to: result.endpoint) }
            }
        }
        network.start(queue: .global(qos: .utility))
    }

    func stop() {
        network.cancel()
        bluetooth.stop()
        continuation.finish()
    }

    /// Ends the search a little later, for whatever else turns up until then: nothing is found twice.
    func stop(after delay: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in self?.stop() }
    }
}

/// Finds the phone by the Bluetooth service it announces, reads from it where to connect, and opens a channel there.
/// Everything happens on `queue`.
final class BluetoothFinder: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    /// Same as in the Android app's `BluetoothServer.kt`.
    static var service: CBUUID { CBUUID(string: "7A756762-6172-4D61-6300-50686F6E6531") }
    /// The hint, then the channel's number (2 bytes, big-endian).
    static var contact: CBUUID { CBUUID(string: "7A756762-6172-4D61-6300-50686F6E6532") }

    private let secret: PairingSecret
    private let found: @Sendable (any PairingChannel) -> Void
    private let queue = DispatchQueue(label: "zugbar.pairing.bluetooth")
    private var central: CBCentralManager?
    /// The phone being connected to; one at a time.
    private var peripheral: CBPeripheral?
    private var channel: StreamChannel?
    /// Other people's phones, and ones that didn't answer.
    private var skipped: Set<UUID> = []
    private var isStopped = false

    init(secret: PairingSecret, found: @escaping @Sendable (any PairingChannel) -> Void) {
        self.secret = secret
        self.found = found
        super.init()
        queue.async { self.central = CBCentralManager(delegate: self, queue: self.queue, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
    }

    /// Stops looking. A channel already handed out stays, and keeps this object until it ends.
    func stop() {
        queue.async {
            self.isStopped = true
            if self.central?.state == .poweredOn { self.central?.stopScan() }
            if self.channel == nil { self.giveUp() }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn, !isStopped else { return }
        central.scanForPeripherals(withServices: [Self.service])
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard !isStopped, self.peripheral == nil, !skipped.contains(peripheral.identifier) else { return }
        // Without the hint yet, it's read once connected.
        if let hint = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?[Self.service], !secret.matches(hint: hint, at: Date()) { return }
        self.peripheral = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
        // Bluetooth itself keeps trying forever.
        let id = peripheral.identifier
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.peripheral?.identifier == id, channel == nil else { return }
            giveUp()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) { peripheral.discoverServices([Self.service]) }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { giveUp() }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        channel?.close()
        channel = nil
        self.peripheral = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { return giveUp() }
        peripheral.discoverCharacteristics([Self.contact], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let contact = service.characteristics?.first(where: { $0.uuid == Self.contact }) else { return giveUp() }
        peripheral.readValue(for: contact)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value, value.count == 10, secret.matches(hint: Data(value.prefix(8)), at: Date()) else { return giveUp() }
        peripheral.openL2CAPChannel(value.suffix(2).reduce(0) { $0 << 8 | CBL2CAPPSM($1) })
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel, let input = channel.inputStream, let output = channel.outputStream, !isStopped else { return giveUp() }
        // The closure keeps the Bluetooth objects for as long as the streams are in use. They may be gone a moment
        // before the last bytes are out.
        nonisolated(unsafe) let kept = channel
        let stream = StreamChannel(input: input, output: output) {
            self.queue.asyncAfter(deadline: .now() + 0.5) {
                withExtendedLifetime(kept) { self.giveUp() }
            }
        }
        self.channel = stream
        found(stream)
    }

    private func giveUp() {
        channel = nil
        guard let peripheral else { return }
        self.peripheral = nil
        skipped.insert(peripheral.identifier)
        if central?.state == .poweredOn { central?.cancelPeripheralConnection(peripheral) }
    }
}
