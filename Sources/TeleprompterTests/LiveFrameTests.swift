import Foundation
import TeleprompterCore

private func frame(_ track: UInt8, _ payload: Data) -> Data {
    let n = UInt32(payload.count)
    return Data([track, UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]) + payload
}

func liveFrameTests() {
    suite("LiveFrame") {
        let startedJSON = Data(#"{"event":"started","folder":"/r/x","micOnly":false,"startedAt":"2026-12-08T09:00:00.250Z"}"#.utf8)
        var stream = frame(255, Data(#"{"event":"state","recording":false}"#.utf8))
        stream += frame(255, startedJSON)
        stream += frame(1, Data([1, 2, 3, 4]))
        stream += frame(9, Data([0]))                       // unknown: skipped
        stream += frame(255, Data(#"{"event":"stopped","folder":"/r/x"}"#.utf8))

        var dec = LiveFrameDecoder()
        var items: [LiveFrameDecoder.Item] = []
        for b in stream { items += try dec.feed(Data([b])) }   // byte by byte
        expectEqual(items.count, 4)
        guard items.count == 4 else { return }
        expectEqual(items[0], .event(LiveEvent(event: "state", recording: false)))
        if case .event(let e) = items[1] {
            expectEqual(e.event, "started")
            expectEqual(e.folder, "/r/x")
            expectEqual(e.startedDate, Date(timeIntervalSince1970: 1_796_720_400.25))
        } else { expect(false, "second item is started") }
        expectEqual(items[2], .audio(.others, Data([1, 2, 3, 4])))
        expectEqual(items[3], .event(LiveEvent(event: "stopped", folder: "/r/x")))
    }
}
