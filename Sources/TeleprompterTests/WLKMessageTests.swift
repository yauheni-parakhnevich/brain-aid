import Foundation
import TeleprompterCore

func wlkMessageTests() {
    suite("WLKMessage") {
        let config = Data(#"{"type":"config","useAudioWorklet":true,"mode":"full","context":{"supported":true}}"#.utf8)
        expectEqual(WLKMessage.parse(config), .config(pcmInput: true))

        let update = Data(#"""
        {"status":"active_transcription","lines":[
          {"speaker":-2,"text":"","start":"0:00:00.00","end":"0:00:39.39"},
          {"speaker":1,"text":" Um, as you'll see","start":"0:00:00.86","end":"0:00:02.56"},
          {"speaker":1,"text":" stuff for me.","start":"0:01:45.18","end":"0:01:55.52"}],
         "buffer_transcription":"and","buffer_diarization":"","remaining_time_transcription":0.4}
        """#.utf8)
        guard case .update(let lines, let buffer) = WLKMessage.parse(update) else {
            expect(false, "update parsed"); return
        }
        expectEqual(lines.count, 3)
        expectEqual(lines[0].speaker, -2)
        expectEqual(lines[1], WLKLine(speaker: 1, text: " Um, as you'll see", start: 0.86, end: 2.56))
        expect(abs(lines[2].start - 105.18) < 0.001, "H:MM:SS.ss → seconds")
        expectEqual(buffer, "and")

        expectEqual(WLKMessage.parse(Data(#"{"type":"ready_to_stop"}"#.utf8)), .readyToStop)
        expectEqual(WLKMessage.parse(Data(#"{"status":"error","error":"decoder failed","lines":[]}"#.utf8)),
                    .error("decoder failed"))
        expectEqual(WLKMessage.parse(Data("not json".utf8)), .other)
        expectEqual(WLKMessage.seconds("1:02:03.5"), 3723.5)
        expectEqual(WLKMessage.seconds("garbage"), 0)
    }
}
