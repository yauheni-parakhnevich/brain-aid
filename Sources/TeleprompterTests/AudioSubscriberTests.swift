import Foundation
import TeleprompterCore

private func frame(_ track: UInt8, _ payload: Data) -> Data {
    let n = UInt32(payload.count)
    return Data([track, UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]) + payload
}

func audioSubscriberTests() async {
    await asyncSuite("AudioSubscriber") {
        let path = NSTemporaryDirectory() + "tas-\(getpid()).sock"
        guard let server = UnixSocket.listen(path: path) else { expect(false, "listen"); return }
        defer { close(server); unlink(path) }

        let sub = AudioSubscriber(socketPath: path, retryInterval: 0.1)
        sub.start()
        defer { sub.stop() }
        var it = sub.events.makeAsyncIterator()

        let client = accept(server, nil, nil)
        expectEqual(await it.next(), .connected)
        _ = UnixSocket.writeAll(client, frame(255, Data(#"{"event":"state","recording":false}"#.utf8)) + frame(0, Data([7, 7])))
        expectEqual(await it.next(), .item(.event(LiveEvent(event: "state", recording: false))))
        expectEqual(await it.next(), .item(.audio(.you, Data([7, 7]))))

        close(client)
        expectEqual(await it.next(), .disconnected)
        let again = accept(server, nil, nil)          // reconnects on its own
        expectEqual(await it.next(), .connected)
        close(again)
    }
}
