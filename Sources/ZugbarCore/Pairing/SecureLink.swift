import CryptoKit
import Foundation

/// A connection between Mac and phone, over Wi-Fi or Bluetooth: bytes in order, either way.
public protocol PairingChannel: Sendable {
    /// Queues the bytes; a failure ends the channel, and `receive` throws.
    func send(_ data: Data)
    /// The next bytes, at least one. Throws at the end.
    func receive() async throws -> Data
    func close()
}

public enum PairingError: Error, Equatable {
    case closed
    /// The other side doesn't have the same secret.
    case notPaired
    /// Not what this version understands, or tampered with.
    case malformed
}

/// Everything between Mac and phone goes through this, encrypted and authenticated, since anyone on the train's Wi-Fi
/// or within Bluetooth range can listen in and connect.
///
/// The Mac connects, the phone answers. Both prove they know the shared secret and agree on fresh keys:
///
///     Mac → phone    "ZGB1", ephemeral P-256 key, HMAC(secret, "zugbar mac" + those)
///     phone → Mac    ephemeral P-256 key, HMAC(confirm, transcript)
///
///     transcript = SHA-256 of all but the last HMAC
///     mac→phone, phone→mac, confirm, next = HKDF-SHA-256(ECDH, salt: secret, info: "zugbar pairing 1" + transcript)
///
/// Then each message is a frame of its length (4 bytes, big-endian) and AES-256-GCM of its JSON, with the count of
/// frames sent so far as the nonce. Someone who later learns the secret can't read what was recorded before.
/// The Kotlin side is `SecureLink.kt`; `PairingVectors.json` in both test suites keeps the two the same.
public actor SecureLink {
    /// The secret for later connections, after pairing by QR code.
    public nonisolated let next: PairingSecret

    private nonisolated let channel: any PairingChannel
    private let sealing: SymmetricKey
    private let opening: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var reader: FrameReader

    static let magic = Data("ZGB1".utf8)
    static let publicKeySize = 65
    static let maxFrame = 1 << 20

    struct Keys {
        let macToPhone, phoneToMac, confirm: SymmetricKey
        let next: PairingSecret

        init(shared: SharedSecret, secret: PairingSecret, transcript: Data) {
            let bytes = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: secret.bytes, sharedInfo: Data("zugbar pairing 1".utf8) + transcript, outputByteCount: 128
            ).withUnsafeBytes { Data($0) }
            macToPhone = SymmetricKey(data: bytes[0..<32])
            phoneToMac = SymmetricKey(data: bytes[32..<64])
            confirm = SymmetricKey(data: bytes[64..<96])
            next = PairingSecret(bytes: bytes[96..<128])!
        }
    }

    private init(channel: any PairingChannel, sealing: SymmetricKey, opening: SymmetricKey, next: PairingSecret, reader: FrameReader) {
        self.channel = channel
        self.sealing = sealing
        self.opening = opening
        self.next = next
        self.reader = reader
    }

    // MARK: - Handshake

    static func greeting(_ key: P256.KeyAgreement.PrivateKey, secret: PairingSecret) -> Data {
        let start = magic + key.publicKey.x963Representation
        return start + HMAC<SHA256>.authenticationCode(for: Data("zugbar mac".utf8) + start, using: secret.key)
    }

    static func answer(_ key: P256.KeyAgreement.PrivateKey, to greeting: Data, secret: PairingSecret) throws -> (answer: Data, keys: Keys) {
        let start = greeting.prefix(magic.count + publicKeySize)
        guard start.starts(with: magic) else { throw PairingError.malformed }
        guard HMAC<SHA256>.isValidAuthenticationCode(greeting.dropFirst(start.count), authenticating: Data("zugbar mac".utf8) + start, using: secret.key)
        else { throw PairingError.notPaired }
        let mac = try P256.KeyAgreement.PublicKey(x963Representation: start.dropFirst(magic.count))
        let own = key.publicKey.x963Representation
        let transcript = Data(SHA256.hash(data: greeting + own))
        let keys = Keys(shared: try key.sharedSecretFromKeyAgreement(with: mac), secret: secret, transcript: transcript)
        return (own + HMAC<SHA256>.authenticationCode(for: transcript, using: keys.confirm), keys)
    }

    static func finish(_ key: P256.KeyAgreement.PrivateKey, greeting: Data, answer: Data, secret: PairingSecret) throws -> Keys {
        let own = answer.prefix(publicKeySize)
        let phone = try P256.KeyAgreement.PublicKey(x963Representation: own)
        let transcript = Data(SHA256.hash(data: greeting + own))
        let keys = Keys(shared: try key.sharedSecretFromKeyAgreement(with: phone), secret: secret, transcript: transcript)
        guard HMAC<SHA256>.isValidAuthenticationCode(answer.dropFirst(publicKeySize), authenticating: transcript, using: keys.confirm)
        else { throw PairingError.notPaired }
        return keys
    }

    /// The Mac's side. Ends by itself when the other side doesn't answer in time only if the channel does.
    public static func connect(over channel: any PairingChannel, secret: PairingSecret) async throws -> SecureLink {
        let key = P256.KeyAgreement.PrivateKey()
        let greeting = greeting(key, secret: secret)
        channel.send(greeting)
        var reader = FrameReader(channel: channel)
        let answer = try await reader.read(publicKeySize + SHA256.byteCount)
        let keys = try finish(key, greeting: greeting, answer: answer, secret: secret)
        return SecureLink(channel: channel, sealing: keys.macToPhone, opening: keys.phoneToMac, next: keys.next, reader: reader)
    }

    /// The phone's side, for tests: on the phone it's the Kotlin one.
    static func accept(over channel: any PairingChannel, secret: PairingSecret) async throws -> SecureLink {
        var reader = FrameReader(channel: channel)
        let greeting = try await reader.read(magic.count + publicKeySize + SHA256.byteCount)
        let (answer, keys) = try answer(P256.KeyAgreement.PrivateKey(), to: greeting, secret: secret)
        channel.send(answer)
        return SecureLink(channel: channel, sealing: keys.phoneToMac, opening: keys.macToPhone, next: keys.next, reader: reader)
    }

    // MARK: - Messages

    static func seal(_ data: Data, count: UInt64, key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, nonce: nonce(count))
        let body = box.ciphertext + box.tag
        return withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
    }

    static func open(_ body: Data, count: UInt64, key: SymmetricKey) throws -> Data {
        guard body.count >= 16 else { throw PairingError.malformed }
        do {
            return try AES.GCM.open(.init(nonce: nonce(count), ciphertext: body.dropLast(16), tag: body.suffix(16)), using: key)
        } catch {
            throw PairingError.malformed
        }
    }

    private static func nonce(_ count: UInt64) throws -> AES.GCM.Nonce { try AES.GCM.Nonce(data: Data(count: 4) + count.bigEndianBytes) }

    /// Sealed and queued in one go, so messages go out in the order of their count.
    public func send(_ message: PairingMessage) throws {
        let data = try message.encoded()
        guard data.count + 16 <= Self.maxFrame else { throw PairingError.malformed }
        channel.send(try Self.seal(data, count: sent, key: sealing))
        sent += 1
    }

    /// The next message, for one caller at a time. Throws when the connection is over.
    public func receive() async throws -> PairingMessage {
        var reader = reader
        let size = try await reader.read(4).reduce(0) { $0 << 8 | Int($1) }
        guard size <= Self.maxFrame else { throw PairingError.malformed }
        let body = try await reader.read(size)
        self.reader = reader
        let data = try Self.open(body, count: received, key: opening)
        received += 1
        return try PairingMessage(decoding: data)
    }

    public nonisolated func close() { channel.close() }
}

/// Cuts the bytes as they come into pieces of the length asked for.
private struct FrameReader: Sendable {
    let channel: any PairingChannel
    private var buffer = Data()

    init(channel: any PairingChannel) { self.channel = channel }

    mutating func read(_ count: Int) async throws -> Data {
        while buffer.count < count { buffer.append(try await channel.receive()) }
        let piece = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return piece
    }
}
