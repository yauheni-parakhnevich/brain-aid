import Foundation

public struct WLKLine: Equatable, Sendable {
    public var speaker: Int        // -2 = silence
    public var text: String
    public var start: Double       // seconds from session start
    public var end: Double
    public init(speaker: Int, text: String, start: Double, end: Double) {
        self.speaker = speaker; self.text = text; self.start = start; self.end = end
    }
}

/// Messages from WhisperLiveKit's native `/asr` endpoint (full mode).
public enum WLKMessage: Equatable, Sendable {
    case config(pcmInput: Bool)
    /// `lines` is the session's complete committed list, resent every time.
    case update(lines: [WLKLine], buffer: String)
    case readyToStop
    case error(String)
    case other

    public static func parse(_ data: Data) -> WLKMessage {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .other }
        switch obj["type"] as? String {
        case "config": return .config(pcmInput: obj["useAudioWorklet"] as? Bool ?? false)
        case "ready_to_stop": return .readyToStop
        case .some: return .other
        case nil: break
        }
        if obj["status"] as? String == "error" || obj["error"] is String {
            return .error(obj["error"] as? String ?? "unknown error")
        }
        guard let raw = obj["lines"] as? [[String: Any]] else { return .other }
        let lines = raw.map { l in
            WLKLine(speaker: l["speaker"] as? Int ?? 1,
                    text: l["text"] as? String ?? "",
                    start: seconds(l["start"] as? String ?? ""),
                    end: seconds(l["end"] as? String ?? ""))
        }
        return .update(lines: lines, buffer: obj["buffer_transcription"] as? String ?? "")
    }

    /// "H:MM:SS(.ss)" → seconds; 0 when unparseable.
    public static func seconds(_ s: String) -> Double {
        let parts = s.split(separator: ":").map { Double($0) }
        guard parts.count == 3, let h = parts[0], let m = parts[1], let sec = parts[2] else { return 0 }
        return h * 3600 + m * 60 + sec
    }
}
