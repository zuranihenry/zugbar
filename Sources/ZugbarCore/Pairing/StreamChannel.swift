import Foundation

/// The connection to the phone over Bluetooth, which macOS hands out as a pair of streams. Everything happens on the
/// main thread, whose run loop the streams need.
public final class StreamChannel: NSObject, PairingChannel, StreamDelegate, @unchecked Sendable {
    private let input: InputStream
    private let output: OutputStream
    private let onClose: @Sendable () -> Void
    private var incoming = Data()
    private var outgoing = Data()
    private var waiting: CheckedContinuation<Data, Error>?
    private var isClosing = false
    private var isClosed = false

    /// `onClose` runs once, whoever ended it.
    public init(input: InputStream, output: OutputStream, onClose: @escaping @Sendable () -> Void) {
        self.input = input
        self.output = output
        self.onClose = onClose
        super.init()
        onMain {
            for stream in [self.input, self.output] {
                stream.delegate = self
                stream.schedule(in: .main, forMode: .common)
                stream.open()
            }
        }
    }

    public func send(_ data: Data) {
        onMain {
            guard !self.isClosing else { return }
            self.outgoing.append(data)
            self.flush()
        }
    }

    public func receive() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                onMain {
                    if !self.incoming.isEmpty {
                        continuation.resume(returning: self.incoming)
                        self.incoming = Data()
                    } else if self.isClosed || self.waiting != nil {
                        continuation.resume(throwing: PairingError.closed)
                    } else {
                        self.waiting = continuation
                    }
                }
            }
        } onCancel: {
            onMain { self.end() }
        }
    }

    /// What was sent just before still goes out.
    public func close() {
        onMain {
            self.isClosing = true
            if self.outgoing.isEmpty { self.end() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.end() }
    }

    public func stream(_ stream: Stream, handle event: Stream.Event) {
        switch event {
        case .hasBytesAvailable:
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = input.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return count < 0 ? end() : () }
            incoming.append(contentsOf: buffer[..<count])
            // Nobody who holds up their end sends this much unread.
            if incoming.count > 4 << 20 { return end() }
            if let waiting {
                self.waiting = nil
                waiting.resume(returning: incoming)
                incoming = Data()
            }
        case .hasSpaceAvailable: flush()
        case .endEncountered, .errorOccurred: stream === output ? cannotSend() : end()
        default: break
        }
    }

    private func flush() {
        while !outgoing.isEmpty, output.hasSpaceAvailable {
            let count = outgoing.withUnsafeBytes { output.write($0.bindMemory(to: UInt8.self).baseAddress!, maxLength: $0.count) }
            guard count > 0 else { return count < 0 ? cannotSend() : () }
            outgoing = Data(outgoing.dropFirst(count))
        }
        if isClosing, outgoing.isEmpty { end() }
    }

    /// The other side has gone, but what it sent before may still be on its way.
    private func cannotSend() {
        isClosing = true
        outgoing = Data()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.end() }
    }

    private func end() {
        guard !isClosed else { return }
        (isClosing, isClosed) = (true, true)
        for stream in [input, output] {
            stream.delegate = nil
            stream.close()
            stream.remove(from: .main, forMode: .common)
        }
        waiting?.resume(throwing: PairingError.closed)
        waiting = nil
        onClose()
    }

    private func onMain(_ work: @escaping @Sendable () -> Void) { DispatchQueue.main.async(execute: work) }
}
