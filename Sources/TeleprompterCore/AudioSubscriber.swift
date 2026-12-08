import Foundation

public enum SubscriberEvent: Equatable, Sendable {
    case connected
    case disconnected
    case item(LiveFrameDecoder.Item)
}

/// Reads hearingaid's `audio.sock` on a dedicated thread and yields events in
/// order. Reconnects every `retryInterval` while the socket is unavailable.
public final class AudioSubscriber: @unchecked Sendable {
    public let events: AsyncStream<SubscriberEvent>
    private let cont: AsyncStream<SubscriberEvent>.Continuation
    private let socketPath: String
    private let retryInterval: TimeInterval
    private let lock = NSLock()
    private var running = false
    private var started = false
    private var fd: Int32 = -1

    public init(socketPath: String, retryInterval: TimeInterval = 2) {
        self.socketPath = socketPath
        self.retryInterval = retryInterval
        (events, cont) = AsyncStream.makeStream(of: SubscriberEvent.self, bufferingPolicy: .unbounded)
        cont.onTermination = { [weak self] _ in self?.stop() }
    }

    public func start() {
        lock.lock()
        if started { lock.unlock(); return }
        started = true; running = true
        lock.unlock()
        let t = Thread { [self] in loop() }
        t.name = "teleprompter.audio.subscriber"
        t.start()
    }

    public func stop() {
        lock.lock(); running = false; let f = fd; lock.unlock()
        if f >= 0 { shutdown(f, SHUT_RDWR) }
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private func loop() {
        var buf = [UInt8](repeating: 0, count: 65536)
        while isRunning {
            guard let f = UnixSocket.connect(path: socketPath) else {
                Thread.sleep(forTimeInterval: retryInterval)
                continue
            }
            lock.lock(); fd = f; lock.unlock()
            cont.yield(.connected)
            var decoder = LiveFrameDecoder()
            while isRunning {
                let n = read(f, &buf, buf.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                guard let items = try? decoder.feed(Data(buf[0..<n])) else { break }
                items.forEach { cont.yield(.item($0)) }
            }
            close(f)
            lock.lock(); fd = -1; lock.unlock()
            cont.yield(.disconnected)
            if isRunning { Thread.sleep(forTimeInterval: retryInterval) }
        }
        cont.finish()
    }
}
