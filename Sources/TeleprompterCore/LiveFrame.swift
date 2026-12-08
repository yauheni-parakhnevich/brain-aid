import Foundation

/// Mirror of hearingaid's `LiveFrame.swift` (decode side only).
/// `frame := track:UInt8 length:UInt32(BE) payload`; tracks 0/1/2 carry PCM
/// s16le 16 kHz mono, track 255 a JSON `LiveEvent`.
public enum LiveTrack: UInt8, Sendable, Codable, CaseIterable {
    case you = 0, others = 1, room = 2

    public var label: String {
        switch self { case .you: "You"; case .others: "Others"; case .room: "Room" }
    }
}

public struct LiveEvent: Codable, Equatable, Sendable {
    public var event: String          // "state" | "started" | "stopped"
    public var recording: Bool?
    public var folder: String?
    public var micOnly: Bool?
    public var startedAt: String?

    public init(event: String, recording: Bool? = nil, folder: String? = nil,
                micOnly: Bool? = nil, startedAt: String? = nil) {
        self.event = event; self.recording = recording; self.folder = folder
        self.micOnly = micOnly; self.startedAt = startedAt
    }

    /// `startedAt` parsed (ISO-8601, fractional seconds optional).
    public var startedDate: Date? {
        guard let s = startedAt else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

public struct LiveFrameDecoder {
    public enum Item: Equatable, Sendable {
        case audio(LiveTrack, Data)
        case event(LiveEvent)
    }

    private var buffer = Data()
    public init() {}

    public mutating func feed(_ data: Data) throws -> [Item] {
        buffer.append(data)
        var items: [Item] = []
        while buffer.count >= 5 {
            let h = [UInt8](buffer.prefix(5))
            let len = Int(h[1]) << 24 | Int(h[2]) << 16 | Int(h[3]) << 8 | Int(h[4])
            guard buffer.count >= 5 + len else { break }
            let payload = Data(buffer.dropFirst(5).prefix(len))
            buffer = Data(buffer.dropFirst(5 + len))
            if h[0] == 255 {
                items.append(.event(try JSONDecoder().decode(LiveEvent.self, from: payload)))
            } else if let t = LiveTrack(rawValue: h[0]) {
                items.append(.audio(t, payload))
            }
        }
        return items
    }
}
