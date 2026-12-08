import Foundation
import TeleprompterCore

/// A one-client-at-a-time control server like hearingaid's: replies to each
/// command after `delay` seconds. Records the commands it saw.
final class FakeControlServer: @unchecked Sendable {
    let path: String
    let seen = Collector<String>()
    private let fd: Int32

    init?(path: String, delay: TimeInterval, reply: String = #"{"ok":true,"state":"recording","message":"started"}"#) {
        guard let fd = UnixSocket.listen(path: path) else { return nil }
        self.path = path; self.fd = fd
        let t = Thread { [seen] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }                       // listener closed
                var buf = [UInt8](repeating: 0, count: 4096)
                let n = read(c, &buf, buf.count)
                if n > 0 { seen.add(String(decoding: buf[0..<n], as: UTF8.self)) }
                Thread.sleep(forTimeInterval: delay)
                var on: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                _ = UnixSocket.writeAll(c, Data((reply + "\n").utf8))
                Darwin.close(c)
            }
        }
        t.start()
    }

    func close() { shutdown(fd, SHUT_RDWR); Darwin.close(fd); unlink(path) }
}

func recorderControlTests() async {
    await asyncSuite("RecorderControl") {
        let missing = NSTemporaryDirectory() + "trc-none-\(getpid()).sock"
        expectEqual(RecorderControl.send(.status, socketPath: missing), .failure(.notRunning))

        // A busy daemon (post-processing) answers late: start waits for the
        // reply instead of reporting "no reply" while the command still runs.
        let path = NSTemporaryDirectory() + "trc-\(getpid()).sock"
        guard let server = FakeControlServer(path: path, delay: 5.5) else { expect(false, "listen"); return }
        defer { server.close() }
        let result = Collector<Result<RecorderReply, RecorderControlError>>()
        let thread = Collector<String>()
        RecorderControl.perform(.start, socketPath: path) { r in
            thread.add(Thread.current.name ?? "")
            result.add(r)
        }
        expect(await waitUntil(8) { !result.items.isEmpty }, "reply arrives after 5.5 s")
        expectEqual(result.items.first, .success(RecorderReply(ok: true, state: "recording", message: "started")))
        expectEqual(thread.items, ["teleprompter.control.start"], "ran on its own thread")
        expectEqual(server.seen.items, ["\"start\"\n"])
    }
}
