import CryptoKit
import Foundation

/// What a paired Mac and phone share, and nobody else knows: 32 random bytes. The first one travels in the QR code and
/// is good for one connection only; that connection yields the one kept from then on.
public struct PairingSecret: Sendable, Equatable {
    public let bytes: Data

    static let size = 32
    /// The hint changes this often, so the phone can't be followed around by it.
    static let hintLasts: TimeInterval = 15 * 60
    private static let qrPrefix = "ZUGBAR:1:"

    public init?(bytes: Data) {
        guard bytes.count == Self.size else { return nil }
        self.bytes = Data(bytes)
    }

    public static func random() -> PairingSecret {
        PairingSecret(bytes: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })!
    }

    var key: SymmetricKey { SymmetricKey(data: bytes) }

    // MARK: - QR code

    /// Only characters of a QR code's alphanumeric mode, which keeps it small.
    public var qrText: String { Self.qrPrefix + Base32.encode(bytes) }

    public init?(qrText: String) {
        let text = qrText.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard text.hasPrefix(Self.qrPrefix), let bytes = Base32.decode(String(text.dropFirst(Self.qrPrefix.count))) else { return nil }
        self.init(bytes: bytes)
    }

    // MARK: - Finding each other

    /// What the phone announces itself with: means something only to the other side.
    public func hint(at date: Date) -> Data {
        hint(period: UInt64(max(0, date.timeIntervalSince1970) / Self.hintLasts))
    }

    /// Also just before and after, as clocks differ.
    public func matches(hint: Data, at date: Date) -> Bool {
        [-Self.hintLasts, 0, Self.hintLasts].contains { self.hint(at: date.addingTimeInterval($0)) == hint }
    }

    /// The phone's name on a shared network: its hint.
    public func matches(serviceName: String, at date: Date) -> Bool {
        Base32.decode(serviceName).map { matches(hint: $0, at: date) } ?? false
    }

    private func hint(period: UInt64) -> Data {
        let code = HMAC<SHA256>.authenticationCode(for: Data("zugbar hint".utf8) + period.bigEndianBytes, using: key)
        return Data(code).prefix(8)
    }
}

extension UInt64 {
    var bigEndianBytes: Data { withUnsafeBytes(of: bigEndian) { Data($0) } }
}

/// RFC 4648 without padding.
enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func encode(_ data: Data) -> String {
        var text = "", buffer = 0, bits = 0
        for byte in data {
            buffer = buffer << 8 | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                text.append(alphabet[buffer >> bits & 31])
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { text.append(alphabet[buffer << (5 - bits) & 31]) }
        return text
    }

    static func decode(_ text: String) -> Data? {
        var data = Data(), buffer = 0, bits = 0
        for character in text {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            buffer = buffer << 5 | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                data.append(UInt8(buffer >> bits & 255))
                buffer &= (1 << bits) - 1
            }
        }
        return data
    }
}
