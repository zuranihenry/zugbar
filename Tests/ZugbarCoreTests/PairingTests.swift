import CryptoKit
import Foundation
import Network
import Testing
@testable import ZugbarCore

/// Two ends in memory. Hands the bytes on in odd pieces, as a network does.
private final class MemoryChannel: PairingChannel, @unchecked Sendable {
    private let incoming: AsyncThrowingStream<Data, Error>
    private let outgoing: AsyncThrowingStream<Data, Error>.Continuation
    private let own: AsyncThrowingStream<Data, Error>.Continuation
    /// Changes bytes on their way.
    var tamper: (@Sendable (Data) -> Data)?

    private init(incoming: AsyncThrowingStream<Data, Error>, own: AsyncThrowingStream<Data, Error>.Continuation,
                 outgoing: AsyncThrowingStream<Data, Error>.Continuation) {
        (self.incoming, self.own, self.outgoing) = (incoming, own, outgoing)
    }

    static func pair() -> (MemoryChannel, MemoryChannel) {
        let a = AsyncThrowingStream<Data, Error>.makeStream(), b = AsyncThrowingStream<Data, Error>.makeStream()
        return (MemoryChannel(incoming: a.stream, own: a.continuation, outgoing: b.continuation),
                MemoryChannel(incoming: b.stream, own: b.continuation, outgoing: a.continuation))
    }

    func send(_ data: Data) {
        var rest = tamper?(data) ?? data
        while !rest.isEmpty {
            outgoing.yield(Data(rest.prefix(7)))
            rest = Data(rest.dropFirst(7))
        }
    }

    func receive() async throws -> Data {
        for try await data in incoming { return data }
        throw PairingError.closed
    }

    func close() {
        outgoing.finish()
        own.finish()
    }
}

struct PairingTests {
    let secret = PairingSecret(bytes: Data(0..<32))!
    let now = utc("2026-03-02T12:00:00Z")

    private func linked(_ secret: PairingSecret) async throws -> (mac: SecureLink, phone: SecureLink, MemoryChannel, MemoryChannel) {
        let (a, b) = MemoryChannel.pair()
        async let phone = SecureLink.accept(over: b, secret: secret)
        let mac = try await SecureLink.connect(over: a, secret: secret)
        return (mac, try await phone, a, b)
    }

    // MARK: - Secret

    @Test func qrCodeRoundTrip() {
        #expect(secret.qrText == "ZUGBAR:1:AAAQEAYEAUDAOCAJBIFQYDIOB4IBCEQTCQKRMFYYDENBWHA5DYPQ")
        #expect(PairingSecret(qrText: secret.qrText) == secret)
        #expect(PairingSecret(qrText: " \(secret.qrText.lowercased())\n") == secret)
        for wrong in ["", "https://example.com", "ZUGBAR:1:", "ZUGBAR:2:" + secret.qrText.dropFirst(9), String(secret.qrText.dropLast(4)), secret.qrText + "1!"] {
            #expect(PairingSecret(qrText: wrong) == nil)
        }
        #expect(PairingSecret.random() != PairingSecret.random())
    }

    @Test func hintsChangeAndMatchOnlyTheirSecret() {
        let hint = secret.hint(at: now)
        #expect(hint.count == 8)
        #expect(secret.hint(at: now.addingTimeInterval(16 * 60)) != hint)
        // Clocks a few minutes apart.
        #expect(secret.matches(hint: hint, at: now.addingTimeInterval(14 * 60)))
        #expect(secret.matches(hint: hint, at: now.addingTimeInterval(-14 * 60)))
        #expect(!secret.matches(hint: hint, at: now.addingTimeInterval(60 * 60)))
        #expect(!PairingSecret.random().matches(hint: hint, at: now))
    }

    // MARK: - Link

    @Test func messagesGoBothWays() async throws {
        let (mac, phone, _, _) = try await linked(secret)
        #expect(mac.next == phone.next)
        #expect(mac.next != secret)
        try await mac.send(.hello(name: "Mac"))
        try await mac.send(.want(position: true, train: false))
        #expect(try await phone.receive() == .hello(name: "Mac"))
        #expect(try await phone.receive() == .want(position: true, train: false))
        for speed in 0..<50 { try await phone.send(.position(SharedFix(lat: 50, lon: 8, speed: speed, age: 0))) }
        for speed in 0..<50 { #expect(try await mac.receive() == .position(SharedFix(lat: 50, lon: 8, speed: speed, age: 0))) }
        // The next connection is made with the secret this one yielded, and has other keys again.
        let (later, _, _, _) = try await linked(mac.next)
        #expect(later.next != mac.next)
    }

    @Test func strangersAreTurnedAway() async throws {
        let (a, b) = MemoryChannel.pair()
        let mac = Task { try await SecureLink.connect(over: a, secret: .random()) }
        await #expect(throws: PairingError.notPaired) { try await SecureLink.accept(over: b, secret: secret) }
        b.close()
        await #expect(throws: PairingError.closed) { try await mac.value }
        // Someone answering without knowing the secret.
        let (c, d) = MemoryChannel.pair()
        d.send(P256.KeyAgreement.PrivateKey().publicKey.x963Representation + Data(count: 32))
        await #expect(throws: PairingError.notPaired) { try await SecureLink.connect(over: c, secret: secret) }
    }

    @Test func tamperedMessagesEndIt() async throws {
        let (mac, phone, a, _) = try await linked(secret)
        a.tamper = { data in
            var data = data
            data[data.count - 20] ^= 1
            return data
        }
        try await mac.send(.ping)
        await #expect(throws: PairingError.malformed) { try await phone.receive() }
    }

    @Test func replayedMessagesEndIt() async throws {
        let (mac, phone, a, _) = try await linked(secret)
        a.tamper = { $0 + $0 }
        try await mac.send(.ping)
        #expect(try await phone.receive() == .ping)
        await #expect(throws: PairingError.malformed) { try await phone.receive() }
    }

    @Test func oversizedFramesAreRefused() async throws {
        let (_, phone, a, _) = try await linked(secret)
        a.send(Data([0x7F, 0xFF, 0xFF, 0xFF]))
        await #expect(throws: PairingError.malformed) { try await phone.receive() }
    }

    @Test func closingEndsBothSides() async throws {
        let (mac, phone, _, _) = try await linked(secret)
        mac.close()
        await #expect(throws: PairingError.closed) { try await phone.receive() }
    }

    /// As over Bluetooth: a pair of streams for each side.
    @Test func worksOverStreams() async throws {
        func ends() -> (InputStream, OutputStream) {
            var input: InputStream?, output: OutputStream?
            // Small, so that writing has to wait for the other side to read.
            Stream.getBoundStreams(withBufferSize: 64, inputStream: &input, outputStream: &output)
            return (input!, output!)
        }
        let (toPhone, fromPhone) = (ends(), ends())
        try await confirmation(expectedCount: 2) { closed in
            let a = StreamChannel(input: fromPhone.0, output: toPhone.1) { closed() }
            let b = StreamChannel(input: toPhone.0, output: fromPhone.1) { closed() }
            async let accepted = SecureLink.accept(over: b, secret: secret)
            let mac = try await SecureLink.connect(over: a, secret: secret)
            let phone = try await accepted
            for _ in 0..<5 { try await mac.send(.train(Self.train)) }
            // Closed right after sending: everything still arrives.
            try await mac.send(.unpair)
            mac.close()
            for _ in 0..<5 { #expect(try await phone.receive() == .train(Self.train)) }
            #expect(try await phone.receive() == .unpair)
            await #expect(throws: PairingError.closed) { try await phone.receive() }
        }
    }

    @Test func pairedTrainIsThereOrNot() async throws {
        #expect(try await PairedTrain { Self.train }.fetch() == Self.train)
        await #expect(throws: ProviderError.missingResource("paired train")) { try await PairedTrain { nil }.fetch() }
    }

    // MARK: - Messages

    static let train: TrainStatus = {
        let start = utc("2026-03-02T12:00:00Z")
        var status = TrainStatus(
            provider: "Deutsche Bahn", trainName: "ICE 9701", destination: "Buchenweiler", speed: 248,
            stops: [
                Stop(id: "a", name: "Ahornstadt", scheduledDeparture: start, expectedDeparture: start.addingTimeInterval(300), track: "7",
                     scheduledTrack: "8", passed: true, coordinate: Coordinate(latitude: 50, longitude: 8)),
                Stop(id: "b", name: "Dornstadt", scheduledArrival: start.addingTimeInterval(1800), cancelled: true),
                Stop(id: "c", name: "Buchenweiler", scheduledArrival: start.addingTimeInterval(3600), expectedArrival: start.addingTimeInterval(3900.5),
                     delayReasons: ["Reparatur am Zug"], coordinate: Coordinate(latitude: 51, longitude: 8.5)),
            ],
            nextStopID: "c", progress: 0.4, vehicle: "ICE 4 · Tz 9018", family: .iceT, position: Coordinate(latitude: 50.4, longitude: 8.2)
        )
        status.hasLiveData = true
        return status
    }()

    @Test func messagesRoundTrip() throws {
        let messages: [PairingMessage] = [
            .hello(name: "Käthes Mac"), .want(position: false, train: true), .ping, .unpair, .train(nil), .train(Self.train),
            .position(SharedFix(lat: 50.123456, lon: 8.654321, speed: 199, heading: 12.5, age: 0.8)),
        ]
        for message in messages { #expect(try PairingMessage(decoding: message.encoded()) == message) }
    }

    @Test func whatStaysOnThisDevice() throws {
        var status = Self.train
        status.route = Route(points: [Coordinate(latitude: 50, longitude: 8), Coordinate(latitude: 51, longitude: 8.5)])
        status.internet = Internet(current: .good)
        #expect(try PairingMessage(decoding: PairingMessage.train(status).encoded()) == .train(Self.train))
    }

    @Test func toleratesNewerVersionsAndRefusesNonsense() throws {
        #expect(try PairingMessage(decoding: Data(#"{"t":"journey","plan":{}}"#.utf8)) == .unknown("journey"))
        #expect(try PairingMessage(decoding: Data(#"{"t":"ping","extra":[1]}"#.utf8)) == .ping)
        for wrong in ["", "[]", "{}", #"{"t":"position"}"#, #"{"t":"position","fix":{"lat":95,"lon":8,"speed":1,"age":0}}"#] {
            #expect(throws: PairingError.malformed) { try PairingMessage(decoding: Data(wrong.utf8)) }
        }
        #expect(SharedFix(lat: 50, lon: 8, speed: 9000, age: -3).fix == Icomera.Fix(coordinate: Coordinate(latitude: 50, longitude: 8), speed: 540, heading: nil, age: 0))
    }

    // MARK: - The Kotlin side

    /// The same file as in the Android app's tests: what each side makes of fixed keys.
    struct Vectors: Codable, Equatable {
        var secret, macKey, phoneKey: Data
        var hintAt: Double
        var hint: Data
        var qrText: String
        var greeting, answer, next: Data
        /// Second frame of each side, with the ping and the train above.
        var macFrame, phoneFrame: Data
        var train: String
    }

    static func vectors(secret: Data, macKey: Data, phoneKey: Data, train: String) throws -> Vectors {
        let shared = PairingSecret(bytes: secret)!
        let mac = try P256.KeyAgreement.PrivateKey(rawRepresentation: macKey), phone = try P256.KeyAgreement.PrivateKey(rawRepresentation: phoneKey)
        let greeting = SecureLink.greeting(mac, secret: shared)
        let (answer, keys) = try SecureLink.answer(phone, to: greeting, secret: shared)
        let own = try SecureLink.finish(mac, greeting: greeting, answer: answer, secret: shared)
        #expect(own.next == keys.next)
        return Vectors(
            secret: secret, macKey: macKey, phoneKey: phoneKey, hintAt: 1_772_452_800, hint: shared.hint(at: Date(timeIntervalSince1970: 1_772_452_800)),
            qrText: shared.qrText, greeting: greeting, answer: answer, next: keys.next.bytes,
            macFrame: try SecureLink.seal(Data(#"{"t":"ping"}"#.utf8), count: 1, key: own.macToPhone),
            phoneFrame: try SecureLink.seal(Data(train.utf8), count: 1, key: keys.phoneToMac), train: train
        )
    }

    @Test func matchesTheKotlinSide() throws {
        let file = try #require(Bundle.module.url(forResource: "PairingVectors", withExtension: "json", subdirectory: "Fixtures"))
        let known = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: file))
        #expect(try Self.vectors(secret: known.secret, macKey: known.macKey, phoneKey: known.phoneKey, train: known.train) == known)
        #expect(try PairingMessage(decoding: Data(known.train.utf8)) == .train(Self.train))
    }

    /// Talks to the Android side's `PairingInterop` test, started beforehand on the port in `ZUGBAR_INTEROP`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZUGBAR_INTEROP"] != nil))
    func talksToTheKotlinSide() async throws {
        let port = try #require(ProcessInfo.processInfo.environment["ZUGBAR_INTEROP"].flatMap(UInt16.init).flatMap(NWEndpoint.Port.init))
        var secret = secret
        // As when pairing: the second connection with what the first one yielded.
        for _ in 0..<2 {
            let link = try await SecureLink.connect(over: NetworkChannel(to: .hostPort(host: "127.0.0.1", port: port)), secret: secret)
            try await link.send(.hello(name: "Mac"))
            #expect(try await link.receive() == .hello(name: "Telefon"))
            try await link.send(.want(position: true, train: true))
            for speed in 0..<20 {
                guard case .position(let fix) = try await link.receive() else { Issue.record("no position"); break }
                #expect(fix.speed == speed && fix.heading == 12.5)
            }
            #expect(try await link.receive() == .train(Self.train))
            try await link.send(.train(Self.train))
            #expect(try await link.receive() == .ping)
            try await link.send(.unpair)
            secret = link.next
            link.close()
        }
    }
}
