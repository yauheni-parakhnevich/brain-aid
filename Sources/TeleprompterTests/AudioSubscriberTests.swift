import Foundation
import TeleprompterCore

private func frame(_ track: UInt8, _ payload: Data) -> Data {
    let n = UInt32(payload.count)
    return Data([track, UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]) + payload
}

/// accept() that gives up after `timeout` seconds (returns -1) instead of hanging.
private func acceptWithTimeout(_ server: Int32, _ timeout: TimeInterval = 3) -> Int32 {
    var p = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
    guard poll(&p, 1, Int32(timeout * 1000)) > 0 else { return -1 }
    return accept(server, nil, nil)
}

func audioSubscriberTests() async {
    await asyncSuite("AudioSubscriber") {
        let path = NSTemporaryDirectory() + "tas-\(getpid()).sock"
        guard let server = UnixSocket.listen(path: path) else { expect(false, "listen"); return }
        defer { close(server); unlink(path) }

        let sub = AudioSubscriber(socketPath: path, retryInterval: 0.1)
        sub.start()
        sub.start()   // idempotent
        defer { sub.stop() }
        let got = Collector<SubscriberEvent>()
        let drain = Task { for await e in sub.events { got.add(e) } }
        defer { drain.cancel() }

        let client = acceptWithTimeout(server)
        expect(client >= 0, "accept")
        guard client >= 0 else { return }
        expect(await waitUntil { got.items.contains(.connected) }, "connected")
        _ = UnixSocket.writeAll(client, frame(255, Data(#"{"event":"state","recording":false}"#.utf8)) + frame(0, Data([7, 7])))
        expect(await waitUntil { got.items.count >= 3 }, "items")
        expectEqual(Array(got.items.prefix(3)), [
            .connected,
            .item(.event(LiveEvent(event: "state", recording: false))),
            .item(.audio(.you, Data([7, 7]))),
        ])

        close(client)
        expect(await waitUntil { got.items.contains(.disconnected) }, "disconnected")
        let again = acceptWithTimeout(server)          // reconnects on its own
        expect(again >= 0, "reaccept")
        expect(await waitUntil { got.items.filter { $0 == .connected }.count == 2 }, "reconnected")
        if again >= 0 { close(again) }

        // Over-long socket paths are rejected, not truncated.
        expect(UnixSocket.connect(path: "/tmp/" + String(repeating: "a", count: 120)) == nil, "long path")
    }
}
