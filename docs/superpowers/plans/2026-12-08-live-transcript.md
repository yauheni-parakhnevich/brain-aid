# Teleprompter Stage 2 — Live Transcript App Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A floating macOS SwiftUI window that shows a near-realtime You/Others transcript of the current call. Audio comes from hearingaid's `audio.sock`; text comes from a locally managed WhisperLiveKit server.

**Architecture:** `AudioSubscriber` reads framed PCM and events from `audio.sock` into an `AsyncStream`. The `LiveTranscriber` actor opens one WhisperLiveKit `/asr` WebSocket per track, streams 0.5 s chunks, and turns WLK's grow-in-place `lines` into wall-clock-anchored `Utterance`s and appended-text `TextDelta`s, through `TrackTranscript`. Lines are archived per session, so reconnects never wipe text. `Timeline` interleaves tracks into turns for display. `WLKService` launches and supervises `wlk`. A `@MainActor` `AppModel` drives the SwiftUI view.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI/AppKit (macOS 14.4+), `URLSessionWebSocketTask`, POSIX Unix sockets, WhisperLiveKit 0.2.28 (`wlk --pcm-input`, mlx-whisper backend), dependency-free test runner `swift run TeleprompterTests`.

**Spec:** `docs/superpowers/specs/2026-12-08-teleprompter-design.md` (Part 2, components RecorderLink, WLKService, LiveTranscriber, transcript UI). Suggestions, vault, context and hotkey belong to the stage-3 plan.

**Depends on:** the recorder plan `../recorder/docs/superpowers/plans/2026-12-08-live-audio-stream.md`. Tasks 1–11 here do not need it: they run against `scripts/fake-recorder.py`. Task 12 needs it.

**Execution notes:**
- Plan code has not been compiled. Fix compile errors freely. When a *test* fails, check the expectation's arithmetic before changing the implementation.
- Fixture times are binary-exact (0.5, 1.5, …) on purpose: `5.0 + 1.44 != 6.44` in Swift.
- **Never** run `hearingaid start`/`stop`/`install` while `hearingaid status` says `recording` — a real call may be in progress. Stop and ask the user.

**Known facts from the spike (do not re-derive):**
- `wlk --backend mlx-whisper --model <m> --language en --pcm-input --host 127.0.0.1 --port <p>` starts the server directly (no subcommand). It is ready when `GET /` returns 200.
- The first message on `/asr` is `{"type":"config","useAudioWorklet":true,...}`. Updates have no `type`: `{"status":"active_transcription","lines":[{"speaker":1,"text":" Um,","start":"0:00:00.86","end":"0:00:01.44"}],"buffer_transcription":"",...}`. The full `lines` list is resent every time, and text grows in place inside the last line. `speaker == -2` with empty text marks silence. An empty binary frame ends the stream, after which the server sends `{"type":"ready_to_stop"}`.

---

## File structure

| File | Responsibility |
| --- | --- |
| `Package.swift` | Targets: `TeleprompterCore` (lib), `Teleprompter` (SwiftUI exe), `TeleprompterTests` (runner) |
| `Sources/TeleprompterCore/Config.swift` | `TeleprompterConfig`, defaults for missing keys, path expansion |
| `Sources/TeleprompterCore/LiveFrame.swift` | Decoder for hearingaid's `audio.sock` frames (mirror of recorder's `LiveFrame.swift`) |
| `Sources/TeleprompterCore/UnixSocket.swift` | `connect(path:)`, `writeAll` |
| `Sources/TeleprompterCore/AudioSubscriber.swift` | Reader thread → `AsyncStream<SubscriberEvent>`, reconnect every 2 s |
| `Sources/TeleprompterCore/RecorderControl.swift` | `start`/`startMicOnly`/`stop` on hearingaid's control socket |
| `Sources/TeleprompterCore/WLKMessage.swift` | Parse WLK JSON messages |
| `Sources/TeleprompterCore/TrackTranscript.swift` | Per-track sessions, anchors, archive, deltas |
| `Sources/TeleprompterCore/Timeline.swift` | Sentence split, interleave tracks into turns |
| `Sources/TeleprompterCore/WLKSession.swift` | `TranscriptionSession` protocol + WebSocket implementation |
| `Sources/TeleprompterCore/LiveTranscriber.swift` | Actor: events + audio → sessions → utterances/deltas |
| `Sources/TeleprompterCore/WLKService.swift` | Launch/supervise `wlk`, readiness, restart with backoff |
| `Sources/Teleprompter/TeleprompterApp.swift` | `@main` app, floating window |
| `Sources/Teleprompter/AppModel.swift` | `@MainActor` state wiring |
| `Sources/Teleprompter/ContentView.swift` | Header + transcript |
| `Sources/Teleprompter/Info.plist` | Bundle plist |
| `Sources/TeleprompterTests/*.swift` | Harness + suites |
| `scripts/make-app.sh` | Build + ad hoc sign `dist/Teleprompter.app` |
| `scripts/fake-recorder.py` | Serves a recording over an `audio.sock`-compatible socket for development |
| `.gitignore`, `README.md` | |

---

### Task 1: Package scaffold and test harness

**Files:**
- Create: `Package.swift`, `.gitignore`, `Sources/TeleprompterCore/Config.swift`, `Sources/TeleprompterTests/Expect.swift`, `Sources/TeleprompterTests/main.swift`, `Sources/TeleprompterTests/ConfigTests.swift`, `Sources/Teleprompter/TeleprompterApp.swift` (placeholder window, replaced in Task 11)

- [ ] **Step 1: Package and ignore files**

`Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "teleprompter",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "TeleprompterCore"),
        .executableTarget(name: "Teleprompter", dependencies: ["TeleprompterCore"],
                          exclude: ["Info.plist"]),
        // Dependency-free runner (Command Line Tools has no XCTest/swift-testing).
        // Run with: swift run TeleprompterTests
        .executableTarget(name: "TeleprompterTests", dependencies: ["TeleprompterCore"]),
    ]
)
```

`.gitignore`:

```
.build/
dist/
.DS_Store
*.xcodeproj
.swiftpm/
```

`Sources/Teleprompter/Info.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.teleprompter.app</string>
    <key>CFBundleName</key><string>Teleprompter</string>
    <key>CFBundleExecutable</key><string>Teleprompter</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.4</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
```

Placeholder `Sources/Teleprompter/TeleprompterApp.swift`:

```swift
import SwiftUI

@main
struct TeleprompterApp: App {
    var body: some Scene { WindowGroup { Text("Teleprompter") } }
}
```

- [ ] **Step 2: Test harness** (same pattern as hearingaid). `Sources/TeleprompterTests/Expect.swift`:

```swift
import Foundation

// Minimal dependency-free assertion harness: Command Line Tools ships neither
// XCTest nor swift-testing.
enum TestState {
    nonisolated(unsafe) static var checks = 0
    nonisolated(unsafe) static var failures = 0
}

func expect(_ condition: Bool, _ message: @autoclosure () -> String = "",
            file: StaticString = #file, line: UInt = #line) {
    TestState.checks += 1
    if !condition {
        TestState.failures += 1
        FileHandle.standardError.write(Data("FAIL [\(file):\(line)] \(message())\n".utf8))
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                               file: StaticString = #file, line: UInt = #line) {
    expect(actual == expected,
           "\(message.isEmpty ? "" : message + " — ")got \(actual), expected \(expected)",
           file: file, line: line)
}

func suite(_ name: String, _ body: () throws -> Void) {
    do { try body() } catch {
        TestState.failures += 1
        FileHandle.standardError.write(Data("FAIL [\(name)] threw: \(error)\n".utf8))
    }
}

func asyncSuite(_ name: String, _ body: () async throws -> Void) async {
    do { try await body() } catch {
        TestState.failures += 1
        FileHandle.standardError.write(Data("FAIL [\(name)] threw: \(error)\n".utf8))
    }
}

/// Polls `condition` until true or timeout; for checking async effects.
func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

/// Thread-safe collector for callbacks in async tests.
final class Collector<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [T] = []
    func add(_ item: T) { lock.lock(); _items.append(item); lock.unlock() }
    var items: [T] { lock.lock(); defer { lock.unlock() }; return _items }
}

func finishTests() -> Never {
    let passed = TestState.checks - TestState.failures
    print("\(passed)/\(TestState.checks) checks passed")
    exit(TestState.failures == 0 ? 0 : 1)
}
```

- [ ] **Step 3: Write the failing config test.** `Sources/TeleprompterTests/ConfigTests.swift`:

```swift
import Foundation
import TeleprompterCore

func configTests() {
    suite("Config") {
        let d = TeleprompterConfig()
        expectEqual(d.wlkModel, "small.en")
        expectEqual(d.wlkBackend, "mlx-whisper")
        expectEqual(d.wlkPort, 8765)

        // Missing keys fall back to defaults; present keys win.
        let partial = Data(#"{"wlkPort": 9000}"#.utf8)
        let c = try JSONDecoder().decode(TeleprompterConfig.self, from: partial)
        expectEqual(c.wlkPort, 9000)
        expectEqual(c.wlkModel, "small.en")

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        expectEqual(TeleprompterConfig.expand("~/x"), home + "/x")
        expectEqual(TeleprompterConfig.expand("/abs"), "/abs")
        expect(d.audioSocketPath.hasSuffix("/Library/Application Support/hearingaid/audio.sock"))
        expect(d.controlSocketPath.hasSuffix("/hearingaid/hearingaidd.sock"))
    }
}
```

`Sources/TeleprompterTests/main.swift`:

```swift
import TeleprompterCore

// Test registry. Each task adds its suite call before finishTests().
configTests()
finishTests()
```

- [ ] **Step 4: Run** `swift run TeleprompterTests`. Expected: build error `cannot find 'TeleprompterConfig'`.

- [ ] **Step 5: Implement** `Sources/TeleprompterCore/Config.swift`:

```swift
import Foundation

/// `~/Library/Application Support/teleprompter/config.json`. Every key is
/// optional in the file; missing ones take the defaults below.
public struct TeleprompterConfig: Codable, Equatable, Sendable {
    public var wlkBinary = "~/.local/bin/wlk"
    public var wlkModel = "small.en"
    public var wlkBackend = "mlx-whisper"
    public var wlkPort = 8765
    /// hearingaid's support dir: holds `hearingaidd.sock` and `audio.sock`.
    /// Point it elsewhere to develop against `scripts/fake-recorder.py`.
    public var recorderSupportDir = "~/Library/Application Support/hearingaid"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TeleprompterConfig()
        wlkBinary = try c.decodeIfPresent(String.self, forKey: .wlkBinary) ?? d.wlkBinary
        wlkModel = try c.decodeIfPresent(String.self, forKey: .wlkModel) ?? d.wlkModel
        wlkBackend = try c.decodeIfPresent(String.self, forKey: .wlkBackend) ?? d.wlkBackend
        wlkPort = try c.decodeIfPresent(Int.self, forKey: .wlkPort) ?? d.wlkPort
        recorderSupportDir = try c.decodeIfPresent(String.self, forKey: .recorderSupportDir) ?? d.recorderSupportDir
    }

    public static func expand(_ path: String) -> String {
        guard path.hasPrefix("~/") else { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path + String(path.dropFirst(1))
    }

    public var audioSocketPath: String { Self.expand(recorderSupportDir) + "/audio.sock" }
    public var controlSocketPath: String { Self.expand(recorderSupportDir) + "/hearingaidd.sock" }

    public static var supportDir: URL {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/teleprompter", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Loads the config file; a missing or unreadable file gives the defaults.
    public static func load() -> TeleprompterConfig {
        let url = supportDir.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(TeleprompterConfig.self, from: data) else { return .init() }
        return c
    }
}
```

- [ ] **Step 6: Run** `swift run TeleprompterTests`. Expected: `N/N checks passed`. Also `swift build`: success.

- [ ] **Step 7: Commit**

```bash
git add Package.swift .gitignore Sources
git commit -m "feat: package scaffold, test harness and config"
```

---

### Task 2: audio.sock frame decoder

**Files:**
- Create: `Sources/TeleprompterCore/LiveFrame.swift`
- Test: `Sources/TeleprompterTests/LiveFrameTests.swift`, `main.swift`

The wire format is defined in `../recorder/docs/superpowers/specs/2026-12-08-live-audio-stream-design.md`. The decoder is a deliberate copy of the recorder's (~60 lines). Sharing a package across the two repos isn't worth the coupling.

- [ ] **Step 1: Failing test**

```swift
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
```

(1_796_720_400 = 2026-12-08T09:00:00Z.) Register `liveFrameTests()` in `main.swift`.

- [ ] **Step 2: Run** `swift run TeleprompterTests`. Expected: build error `cannot find 'LiveFrameDecoder'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/LiveFrame.swift`:

```swift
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
```

- [ ] **Step 4: Run** `swift run TeleprompterTests`. Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources
git commit -m "feat: decode hearingaid audio.sock frames"
```

---

### Task 3: WLK message parser

**Files:**
- Create: `Sources/TeleprompterCore/WLKMessage.swift`
- Test: `Sources/TeleprompterTests/WLKMessageTests.swift`, `main.swift`

- [ ] **Step 1: Failing test** (fixtures are real spike messages, trimmed):

```swift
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
```

Register `wlkMessageTests()`.

- [ ] **Step 2: Run.** Expected: build error `cannot find 'WLKMessage'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/WLKMessage.swift`:

```swift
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
```

- [ ] **Step 4: Run.** Expected: all pass.

- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: parse WhisperLiveKit messages"`

---

### Task 4: TrackTranscript (sessions, anchors, deltas)

**Files:**
- Create: `Sources/TeleprompterCore/TrackTranscript.swift`
- Test: `Sources/TeleprompterTests/TrackTranscriptTests.swift`, `main.swift`

- [ ] **Step 1: Failing test**

```swift
import Foundation
import TeleprompterCore

func trackTranscriptTests() {
    suite("TrackTranscript") {
        var t = TrackTranscript(track: .others)
        t.beginSession(anchor: 5)

        // Text grows in place inside one line → deltas are the appended suffixes.
        var d = t.apply([WLKLine(speaker: 1, text: " Um,", start: 0.5, end: 1.5)])
        expectEqual(d, [TextDelta(track: .others, text: "Um,", at: 6.5)])
        d = t.apply([WLKLine(speaker: 1, text: " Um, can you hear me?", start: 0.5, end: 3.0)])
        expectEqual(d.map(\.text), [" can you hear me?"])
        let u = t.utterances
        expectEqual(u.map(\.text), ["Um, can you hear me?"])
        expectEqual(u.first?.start, 5.5)
        expectEqual(u.first?.end, 8.0)
        // Marks record when each appended piece began: the previous update's end.
        expectEqual(u.first?.marks, [TextMark(offset: 0, time: 5.5), TextMark(offset: 3, time: 6.5)])

        // Silence entries are ignored; a new line after silence yields its own delta.
        d = t.apply([WLKLine(speaker: 1, text: " Um, can you hear me?", start: 0.5, end: 3.0),
                     WLKLine(speaker: -2, text: "", start: 3.0, end: 40),
                     WLKLine(speaker: 1, text: " Next.", start: 40, end: 41)])
        expectEqual(d, [TextDelta(track: .others, text: "Next.", at: 46)])
        expectEqual(t.utterances.count, 2)
        expectEqual(t.utterances.first?.marks.count, 2, "unchanged line keeps its marks")

        // A revision (not a prefix extension) updates text but emits no delta;
        // marks past the common prefix are dropped.
        d = t.apply([WLKLine(speaker: 1, text: " Um, can you hear me?", start: 0.5, end: 3.0),
                     WLKLine(speaker: 1, text: " Next one.", start: 40, end: 41.5)])
        expectEqual(d, [])
        expectEqual(t.utterances.last?.text, "Next one.")
        expectEqual(t.utterances.last?.marks, [TextMark(offset: 0, time: 45)])

        // A new session (reconnect) starts at 0:00 — earlier text is archived, not lost.
        t.beginSession(anchor: 100)
        d = t.apply([WLKLine(speaker: 1, text: " Back.", start: 0.5, end: 1)])
        expectEqual(d, [TextDelta(track: .others, text: "Back.", at: 101)])
        expectEqual(t.utterances.map(\.text), ["Um, can you hear me?", "Next one.", "Back."])
        expectEqual(t.utterances.last?.start, 100.5)
    }
}
```

Register `trackTranscriptTests()`.

- [ ] **Step 2: Run.** Expected: build error `cannot find 'TrackTranscript'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/TrackTranscript.swift`:

```swift
import Foundation

/// Character `offset` in an utterance's text began at recording time `time`.
public struct TextMark: Equatable, Sendable {
    public var offset: Int
    public var time: Double
    public init(offset: Int, time: Double) { self.offset = offset; self.time = time }
}

/// A committed stretch of speech, in seconds from the recording's start.
/// `marks` remember when each appended piece of text arrived, so sentence
/// times stay fixed as a WLK line keeps growing (re-interpolating over the
/// line's moving end would make turn order flicker).
public struct Utterance: Equatable, Sendable {
    public var track: LiveTrack
    public var start: Double
    public var end: Double
    public var text: String
    public var marks: [TextMark]
    public init(track: LiveTrack, start: Double, end: Double, text: String, marks: [TextMark] = []) {
        self.track = track; self.start = start; self.end = end; self.text = text
        self.marks = marks.isEmpty ? [TextMark(offset: 0, time: start)] : marks
    }

    /// Time at which the character at `offset` was spoken (best estimate).
    public func time(at offset: Int) -> Double {
        marks.last { $0.offset <= offset }?.time ?? start
    }
}

/// Text newly appended to a track; `at` is the line's end time (recording seconds).
public struct TextDelta: Equatable, Sendable {
    public var track: LiveTrack
    public var text: String
    public var at: Double
    public init(track: LiveTrack, text: String, at: Double) {
        self.track = track; self.text = text; self.at = at
    }
}

/// One track's transcript across WLK sessions. Each session's line times
/// start at 0, so a session carries an anchor: its offset from the recording
/// start. Ended sessions are archived and never overwritten by a later
/// session's resent `lines`.
public struct TrackTranscript: Sendable {
    public let track: LiveTrack
    private var archive: [Utterance] = []
    private var current: [Utterance] = []
    private var anchor: Double = 0

    public init(track: LiveTrack) { self.track = track }

    public mutating func beginSession(anchor: Double) {
        endSession()
        self.anchor = anchor
    }

    public mutating func endSession() {
        archive += current
        current = []
    }

    /// Replaces the current session's lines with `lines` (WLK resends all of
    /// them) and returns the text appended since the previous update.
    public mutating func apply(_ lines: [WLKLine]) -> [TextDelta] {
        let next = lines
            .filter { $0.speaker != -2 }
            .map { ($0, $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.1.isEmpty }
            .map { line, text in
                Utterance(track: track, start: anchor + line.start, end: anchor + line.end, text: text)
            }
        var deltas: [TextDelta] = []
        var updated: [Utterance] = []
        for (i, var u) in next.enumerated() {
            guard i < current.count else {                       // brand-new line
                deltas.append(TextDelta(track: track, text: u.text, at: u.end))
                updated.append(u)
                continue
            }
            let old = current[i]
            if u.text.hasPrefix(old.text) {
                let suffix = String(u.text.dropFirst(old.text.count))
                u.marks = old.marks
                if !suffix.trimmingCharacters(in: .whitespaces).isEmpty {
                    u.marks.append(TextMark(offset: old.text.count, time: old.end))
                    deltas.append(TextDelta(track: track, text: suffix, at: u.end))
                }
            } else {                                             // revised, not extended
                let common = zip(u.text, old.text).prefix { $0 == $1 }.count
                let kept = old.marks.filter { $0.offset < common }
                u.marks = kept.isEmpty ? [TextMark(offset: 0, time: u.start)] : kept
            }
            updated.append(u)
        }
        current = updated
        return deltas
    }

    public var utterances: [Utterance] { archive + current }
}
```

- [ ] **Step 4: Run.** Expected: all pass.

- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: per-track transcript with session anchors and deltas"`

---

### Task 5: Timeline (interleave into turns)

**Files:**
- Create: `Sources/TeleprompterCore/Timeline.swift`
- Test: `Sources/TeleprompterTests/TimelineTests.swift`, `main.swift`

WLK lines are paragraphs that can span 40 s, so sorting by line start would put a whole `Others` paragraph before `You` speech that happened inside it. The timeline splits paragraphs into sentences, takes each sentence's time from the utterance's `marks` (when that text arrived, recorded by `TrackTranscript`), sorts, then merges consecutive same-track sentences into turns. Times never move as a line grows, so turn order and ids stay stable.

- [ ] **Step 1: Failing test**

```swift
import Foundation
import TeleprompterCore

func timelineTests() {
    suite("Timeline") {
        expectEqual(Timeline.sentences("Hi there. How are you? Fine!  ok"),
                    ["Hi there.", "How are you?", "Fine!", "ok"])
        expectEqual(Timeline.sentences("v1.2 is out."), ["v1.2 is out."], "no split inside a token")

        // Others speaks 0–20 s in one paragraph; the second sentence arrived at
        // 7 s (mark at its offset, 21). You answers at 5 s, in between.
        let others = Utterance(track: .others, start: 0, end: 20,
                               text: "First question here? Then a long explanation follows now.",
                               marks: [TextMark(offset: 0, time: 0), TextMark(offset: 21, time: 7)])
        let you = Utterance(track: .you, start: 5, end: 6, text: "Yes.")
        let turns = Timeline.turns([others, you])
        expectEqual(turns.map(\.track), [.others, .you, .others])
        expectEqual(turns.map(\.text), ["First question here?", "Yes.", "Then a long explanation follows now."])
        expectEqual(turns.first?.time, 0)

        // Consecutive same-track sentences merge into one turn.
        let merged = Timeline.turns([Utterance(track: .you, start: 0, end: 4, text: "One. Two.")])
        expectEqual(merged.count, 1)
        expectEqual(merged.first?.text, "One. Two.")
        expectEqual(merged.first?.id, "you-0.000")

        // Stability: as a line grows, earlier sentences keep their time and order.
        var tt = TrackTranscript(track: .others)
        tt.beginSession(anchor: 0)
        _ = tt.apply([WLKLine(speaker: 1, text: " Is it done?", start: 0.5, end: 2)])
        // You speaks at 1.5 s: after the first sentence (0.5 s), before the appended one (2 s).
        let youLine = Utterance(track: .you, start: 1.5, end: 1.75, text: "Almost.")
        let before = Timeline.turns(tt.utterances + [youLine])
        _ = tt.apply([WLKLine(speaker: 1, text: " Is it done? Then ship it now please.", start: 0.5, end: 30)])
        let after = Timeline.turns(tt.utterances + [youLine])
        expectEqual(before.map(\.text), ["Is it done?", "Almost."])
        expectEqual(after.map(\.text), ["Is it done?", "Almost.", "Then ship it now please."])
        expectEqual(after.first?.time, before.first?.time, "first sentence time is stable")
        expectEqual(after.last?.time, 2, "appended sentence starts at the previous end")
    }
}
```

Register `timelineTests()`.

- [ ] **Step 2: Run.** Expected: build error `cannot find 'Timeline'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/Timeline.swift`:

```swift
import Foundation

public struct TimelineEntry: Equatable, Sendable, Identifiable {
    public var track: LiveTrack
    public var time: Double          // recording seconds
    public var text: String
    /// Stable while text grows: a turn keeps its first sentence's track and time.
    public var id: String { "\(track)-\(String(format: "%.3f", time))" }
    public init(track: LiveTrack, time: Double, text: String) {
        self.track = track; self.time = time; self.text = text
    }
}

public enum Timeline {
    /// Splits after `.`, `?` or `!` when followed by whitespace or the end.
    public static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            cur.append(c)
            let atBoundary = ".?!".contains(c) && (i + 1 == chars.count || chars[i + 1].isWhitespace)
            if atBoundary {
                let s = cur.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { out.append(s) }
                cur = ""
            }
        }
        let rest = cur.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { out.append(rest) }
        return out
    }

    /// All tracks' utterances as display turns, in time order.
    public static func turns(_ utterances: [Utterance]) -> [TimelineEntry] {
        var pieces: [TimelineEntry] = []
        for u in utterances {
            let chars = Array(u.text)
            var cursor = 0
            for p in sentences(u.text) {
                // Find where this sentence starts in the text (sentences are trimmed).
                let first = p.first!
                while cursor < chars.count && chars[cursor] != first { cursor += 1 }
                pieces.append(TimelineEntry(track: u.track, time: u.time(at: cursor), text: p))
                cursor += p.count
            }
        }
        // Stable sort: ties keep insertion order.
        let sorted = pieces.enumerated()
            .sorted { $0.element.time != $1.element.time ? $0.element.time < $1.element.time : $0.offset < $1.offset }
            .map(\.element)
        var turns: [TimelineEntry] = []
        for p in sorted {
            if let last = turns.last, last.track == p.track {
                turns[turns.count - 1].text += " " + p.text
            } else {
                turns.append(p)
            }
        }
        return turns
    }
}
```

- [ ] **Step 4: Run.** Expected: all pass.

- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: interleave tracks into display turns"`

---

### Task 6: TranscriptionSession and LiveTranscriber

**Files:**
- Create: `Sources/TeleprompterCore/WLKSession.swift`, `Sources/TeleprompterCore/LiveTranscriber.swift`
- Test: `Sources/TeleprompterTests/LiveTranscriberTests.swift`, `main.swift`

- [ ] **Step 1: Protocol + WebSocket session.** `Sources/TeleprompterCore/WLKSession.swift`:

```swift
import Foundation

/// One streaming transcription session (one WLK `/asr` WebSocket).
public protocol TranscriptionSession: AnyObject, Sendable {
    /// Ends when the connection closes or fails.
    var messages: AsyncStream<WLKMessage> { get }
    func send(_ pcm: Data) async throws
    /// Signals end of audio; the server drains and sends `readyToStop`.
    func finish() async
    func cancel()
}

public final class WLKSession: TranscriptionSession, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    public let messages: AsyncStream<WLKMessage>

    public init(port: Int) {
        let ws = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/asr")!)
        let (stream, cont) = AsyncStream.makeStream(of: WLKMessage.self)
        task = ws
        messages = stream
        ws.resume()
        Task {
            while true {
                do {
                    switch try await ws.receive() {
                    case .string(let s): cont.yield(WLKMessage.parse(Data(s.utf8)))
                    case .data(let d): cont.yield(WLKMessage.parse(d))
                    @unknown default: break
                    }
                } catch {
                    cont.finish()
                    return
                }
            }
        }
    }

    public func send(_ pcm: Data) async throws { try await task.send(.data(pcm)) }

    public func finish() async { try? await task.send(.data(Data())) }

    public func cancel() { task.cancel(with: .normalClosure, reason: nil) }
}
```

- [ ] **Step 2: Failing test.** `Sources/TeleprompterTests/LiveTranscriberTests.swift`:

```swift
import Foundation
import TeleprompterCore

final class FakeSession: TranscriptionSession, @unchecked Sendable {
    let messages: AsyncStream<WLKMessage>
    let cont: AsyncStream<WLKMessage>.Continuation
    private let lock = NSLock()
    private var _sent = Data()
    private var _finished = false
    init() { (messages, cont) = AsyncStream.makeStream(of: WLKMessage.self) }
    var sent: Data { lock.lock(); defer { lock.unlock() }; return _sent }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return _finished }
    func send(_ pcm: Data) async throws { lock.lock(); _sent += pcm; lock.unlock() }
    func finish() async { lock.lock(); _finished = true; lock.unlock() }
    func cancel() { cont.finish() }
}

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func set(_ d: Date) { lock.lock(); t = d; lock.unlock() }
}

func liveTranscriberTests() async {
    await asyncSuite("LiveTranscriber") {
        let t0 = Date(timeIntervalSince1970: 1_796_720_400)
        let clock = FakeClock(t0)
        let sessions = Collector<(LiveTrack, FakeSession)>()
        let updates = Collector<[Utterance]>()
        let deltas = Collector<TextDelta>()
        let lt = LiveTranscriber(
            makeSession: { track in let s = FakeSession(); sessions.add((track, s)); return s },
            clock: { clock.now },
            onUtterances: { updates.add($0) },
            onDelta: { deltas.add($0) })

        let started = LiveEvent(event: "started", folder: "/r/x", micOnly: false,
                                startedAt: "2026-12-08T09:00:00.000Z")
        await lt.handle(.event(started))

        // Under 0.5 s buffered: no session yet. The first full chunk, 5 s in,
        // opens a session anchored at 5 s.
        clock.set(t0.addingTimeInterval(5))
        await lt.handle(.audio(.others, Data(repeating: 1, count: 10_000)))
        expectEqual(sessions.items.count, 0, "nothing sent below one chunk")
        await lt.handle(.audio(.others, Data(repeating: 1, count: 10_000)))
        expectEqual(sessions.items.count, 1)
        expectEqual(sessions.items.first?.0, .others)
        let s1 = sessions.items[0].1
        expectEqual(s1.sent.count, 16_000, "0.5 s chunks; 4000 bytes stay pending")

        s1.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Is it ready?", start: 1, end: 2)], buffer: ""))
        expect(await waitUntil { updates.items.last?.first?.start == 6 }, "line anchored: 5 + 1 s")
        expect(await waitUntil { deltas.items.count == 1 }, "delta emitted")
        expectEqual(deltas.items.first?.text, "Is it ready?")

        // The session drops; the next audio opens a new one anchored at 30 s.
        s1.cont.finish()
        try await Task.sleep(nanoseconds: 100_000_000)   // let the consumer observe the end
        clock.set(t0.addingTimeInterval(30))
        await lt.handle(.audio(.others, Data(repeating: 1, count: 16_000)))   // 4000 + 16000 pending
        expectEqual(sessions.items.count, 2, "reconnected")
        let s2 = sessions.items[1].1
        s2.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Yes.", start: 0.5, end: 1)], buffer: ""))
        expect(await waitUntil { updates.items.last?.count == 2 }, "archive kept + new line")
        expectEqual(updates.items.last?.map(\.text), ["Is it ready?", "Yes."])
        expectEqual(updates.items.last?.last?.start, 30.5)

        // Stop flushes and finishes open sessions.
        await lt.handle(.audio(.others, Data(repeating: 1, count: 100)))
        await lt.handle(.event(LiveEvent(event: "stopped", folder: "/r/x")))
        expect(s2.finished, "session finished on stop")
        // s2 got one 16000 chunk; 4000 + 100 bytes were pending → flushed.
        expectEqual(s2.sent.count, 20_100, "tail flushed on stop")

        // A server without --pcm-input is reported, not silently used.
        let problems = Collector<String>()
        let lt2 = LiveTranscriber(makeSession: { _ in let s = FakeSession(); sessions.add((.you, s)); return s },
                                  clock: { clock.now }, onUtterances: { _ in }, onDelta: { _ in },
                                  onProblem: { problems.add($0) })
        await lt2.handle(.event(started))
        await lt2.handle(.audio(.you, Data(repeating: 0, count: 16_000)))
        sessions.items.last?.1.cont.yield(.config(pcmInput: false))
        expect(await waitUntil { problems.items.count == 1 }, "non-PCM server reported")

        // A new recording clears the transcript.
        await lt.handle(.event(started))
        expect(await waitUntil { updates.items.last?.isEmpty == true }, "reset on started")
    }
}
```

In `main.swift`, add `await liveTranscriberTests()` before `finishTests()`. Top-level `await` is allowed in `main.swift`.

- [ ] **Step 3: Run.** Expected: build error `cannot find 'LiveTranscriber'`.

- [ ] **Step 4: Implement** `Sources/TeleprompterCore/LiveTranscriber.swift`:

```swift
import Foundation

/// Turns hearingaid's live stream into transcript updates. One WLK session
/// per track, opened lazily on that track's first audio and reopened after a
/// drop. Each session is anchored at (now − recording start) when it opens.
public actor LiveTranscriber {
    public typealias SessionFactory = @Sendable (LiveTrack) -> TranscriptionSession

    /// 0.5 s of 16 kHz s16 mono.
    public static let chunkBytes = 16_000

    private let makeSession: SessionFactory
    private let clock: @Sendable () -> Date
    private let onUtterances: @Sendable ([Utterance]) -> Void
    private let onDelta: @Sendable (TextDelta) -> Void
    private let onProblem: @Sendable (String) -> Void

    private var startedAt: Date?
    private var transcripts: [LiveTrack: TrackTranscript] = [:]
    private var sessions: [LiveTrack: TranscriptionSession] = [:]
    private var pending: [LiveTrack: Data] = [:]

    public init(makeSession: @escaping SessionFactory,
                clock: @escaping @Sendable () -> Date = { Date() },
                onUtterances: @escaping @Sendable ([Utterance]) -> Void,
                onDelta: @escaping @Sendable (TextDelta) -> Void,
                onProblem: @escaping @Sendable (String) -> Void = { _ in }) {
        self.makeSession = makeSession
        self.clock = clock
        self.onUtterances = onUtterances
        self.onDelta = onDelta
        self.onProblem = onProblem
    }

    public func handle(_ item: LiveFrameDecoder.Item) async {
        switch item {
        case .event(let e) where e.event == "started":
            closeAll()
            startedAt = e.startedDate ?? clock()
            transcripts = [:]
            pending = [:]
            publish()
        case .event(let e) where e.event == "stopped":
            await finishAll()
            startedAt = nil
        case .event:
            break
        case .audio(let track, let pcm):
            guard startedAt != nil else { return }      // audio without a recording: ignore
            pending[track, default: Data()].append(pcm)
            await sendChunks(track)
        }
    }

    /// The subscriber lost hearingaid: sessions can't continue meaningfully.
    public func disconnected() {
        closeAll()
        startedAt = nil
    }

    private func sendChunks(_ track: LiveTrack) async {
        while let buf = pending[track], buf.count >= Self.chunkBytes {
            let session = sessionFor(track)
            let chunk = Data(buf.prefix(Self.chunkBytes))
            pending[track] = Data(buf.dropFirst(Self.chunkBytes))
            do { try await session.send(chunk) } catch { sessionEnded(track, session) }
        }
    }

    private func sessionFor(_ track: LiveTrack) -> TranscriptionSession {
        if let s = sessions[track] { return s }
        let s = makeSession(track)
        sessions[track] = s
        let anchor = startedAt.map { clock().timeIntervalSince($0) } ?? 0
        transcripts[track, default: TrackTranscript(track: track)].beginSession(anchor: max(0, anchor))
        Task { [weak self] in
            for await message in s.messages {
                await self?.received(message, track: track, from: s)
            }
            await self?.sessionEnded(track, s)
        }
        return s
    }

    private func received(_ message: WLKMessage, track: LiveTrack, from s: TranscriptionSession) {
        guard sessions[track] === s else { return }     // stale session
        switch message {
        case .update(let lines, _):
            guard var t = transcripts[track] else { return }
            let deltas = t.apply(lines)
            transcripts[track] = t
            deltas.forEach(onDelta)
            publish()
        case .readyToStop:
            s.cancel()
        case .config(let pcmInput) where !pcmInput:
            // Something on the port that wasn't started with --pcm-input would
            // try to ffmpeg-decode raw PCM and produce nothing.
            onProblem("WhisperLiveKit on this port was not started with --pcm-input — stop it and let Teleprompter launch its own")
            s.cancel()
        case .error(let why):
            onProblem("WhisperLiveKit: \(why)")
        default:
            break
        }
    }

    private func sessionEnded(_ track: LiveTrack, _ s: TranscriptionSession) {
        guard sessions[track] === s else { return }
        sessions[track] = nil
        transcripts[track]?.endSession()
    }

    private func finishAll() async {
        for (track, s) in sessions {
            if let tail = pending[track], !tail.isEmpty { try? await s.send(tail) }
            await s.finish()
        }
        pending = [:]
        // Sessions stay registered until WLK sends ready_to_stop or closes,
        // so the final lines still arrive.
    }

    private func closeAll() {
        for (track, s) in sessions {
            s.cancel()
            transcripts[track]?.endSession()
        }
        sessions = [:]
    }

    private func publish() {
        let all = transcripts.values.flatMap(\.utterances).sorted { $0.start < $1.start }
        onUtterances(all)
    }
}
```

- [ ] **Step 5: Run** `swift run TeleprompterTests`. Expected: all pass. If the "reconnected" check fails, the consumer task has not yet observed the stream end. Raise the sleep before `clock.set(t0 + 30)` to 300 ms rather than changing the logic.

- [ ] **Step 6: Commit** `git add Sources && git commit -m "feat: LiveTranscriber streams tracks to WLK sessions"`

---

### Task 7: WLKService (launch and supervise `wlk`)

**Files:**
- Create: `Sources/TeleprompterCore/WLKService.swift`
- Test: `Sources/TeleprompterTests/WLKServiceTests.swift`, `main.swift`

- [ ] **Step 1: Failing test** (pure parts: arguments and backoff):

```swift
import Foundation
import TeleprompterCore

func wlkServiceTests() {
    suite("WLKService") {
        var c = TeleprompterConfig()
        c.wlkModel = "base.en"; c.wlkPort = 9001
        expectEqual(WLKService.arguments(c),
                    ["--backend", "mlx-whisper", "--model", "base.en", "--language", "en",
                     "--pcm-input", "--host", "127.0.0.1", "--port", "9001"])
        expectEqual((0..<7).map(WLKService.backoff), [2, 4, 8, 16, 30, 30, 30])
    }
}
```

Register `wlkServiceTests()`.

- [ ] **Step 2: Run.** Expected: build error `cannot find 'WLKService'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/WLKService.swift`:

```swift
import Foundation

public enum WLKState: Equatable, Sendable {
    case starting
    case ready
    case failed(String)
}

/// Owns the WhisperLiveKit server process: start, readiness, restart with
/// backoff, stop on quit. If something already answers on the port (e.g. a
/// `wlk` started by hand), it is used as-is and not supervised.
public final class WLKService: @unchecked Sendable {
    private let config: TeleprompterConfig
    private let onState: @Sendable (WLKState) -> Void
    private let lock = NSLock()
    private var process: Process?
    private var stopping = false
    private var failures = 0

    public static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/teleprompter-wlk.log")
    }

    public init(config: TeleprompterConfig, onState: @escaping @Sendable (WLKState) -> Void) {
        self.config = config
        self.onState = onState
    }

    public static func arguments(_ c: TeleprompterConfig) -> [String] {
        ["--backend", c.wlkBackend, "--model", c.wlkModel, "--language", "en",
         "--pcm-input", "--host", "127.0.0.1", "--port", String(c.wlkPort)]
    }

    /// Seconds to wait before restart attempt `n` (0-based).
    public static func backoff(_ n: Int) -> Int { min(30, 2 << min(n, 4)) }

    public func start() {
        Task {
            if await isReady() { onState(.ready); return }
            launch()
        }
    }

    public func stop() {
        lock.lock(); stopping = true; let p = process; lock.unlock()
        p?.terminate()
    }

    private func launch() {
        let binary = TeleprompterConfig.expand(config.wlkBinary)
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            onState(.failed("no wlk at \(binary) — uv tool install --python 3.12 \"whisperlivekit[mlx-whisper]\""))
            return
        }
        onState(.starting)
        FileManager.default.createFile(atPath: Self.logURL.path, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = Self.arguments(config)
        if let log = try? FileHandle(forWritingTo: Self.logURL) {
            p.standardOutput = log
            p.standardError = log
        }
        p.terminationHandler = { [weak self] _ in self?.exited() }
        do { try p.run() } catch {
            onState(.failed("wlk failed to start: \(error)"))
            return
        }
        lock.lock(); process = p; lock.unlock()
        Task { await waitForReady() }
    }

    /// Polls for as long as the process lives: the first launch of a model
    /// downloads it, which can take minutes. If it dies, `exited()` takes over.
    private func waitForReady() async {
        var waited = 0
        while isAlive {
            if await isReady() {
                lock.lock(); failures = 0; lock.unlock()
                onState(.ready)
                return
            }
            waited += 1
            if waited == 60 { onState(.starting) }   // still loading (e.g. model download)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private var isAlive: Bool {
        lock.lock(); defer { lock.unlock() }
        return process?.isRunning == true && !stopping
    }

    private func exited() {
        lock.lock()
        process = nil
        let stop = stopping
        let n = failures
        failures += 1
        lock.unlock()
        guard !stop else { return }
        let wait = Self.backoff(n)
        onState(.failed("wlk exited — restarting in \(wait)s (log: \(Self.logURL.path))"))
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(wait)) { [weak self] in self?.launch() }
    }

    private func isReady() async -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(config.wlkPort)/")!)
        req.timeoutInterval = 1
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}
```

- [ ] **Step 4: Run.** Expected: all pass.

- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: WLKService launches and supervises wlk"`

---

### Task 8: AudioSubscriber and RecorderControl

**Files:**
- Create: `Sources/TeleprompterCore/UnixSocket.swift`, `Sources/TeleprompterCore/AudioSubscriber.swift`, `Sources/TeleprompterCore/RecorderControl.swift`
- Test: `Sources/TeleprompterTests/AudioSubscriberTests.swift`, `main.swift`

- [ ] **Step 1: Socket helpers.** `Sources/TeleprompterCore/UnixSocket.swift`:

```swift
import Foundation

public enum UnixSocket {
    static func address(_ path: String) -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let size = MemoryLayout.size(ofValue: addr.sun_path)
        _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            path.withCString { strncpy(UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: CChar.self), $0, size - 1) }
        }
        return addr
    }

    public static func connect(path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = address(path)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0 else { close(fd); return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    /// For tests and tools: bind + listen, unlinking any stale file.
    public static func listen(path: String) -> Int32? {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = address(path)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard ok == 0, Darwin.listen(fd, 4) == 0 else { close(fd); return nil }
        return fd
    }

    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = write(fd, p, left)
                if n < 0 { if errno == EINTR { continue }; return false }
                left -= n; p += n
            }
            return true
        }
    }
}
```

- [ ] **Step 2: Failing test.** `Sources/TeleprompterTests/AudioSubscriberTests.swift`:

```swift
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
```

In `main.swift` add `await audioSubscriberTests()`.

- [ ] **Step 3: Run.** Expected: build error `cannot find 'AudioSubscriber'`.

- [ ] **Step 4: Implement** `Sources/TeleprompterCore/AudioSubscriber.swift`:

```swift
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
    private var fd: Int32 = -1

    public init(socketPath: String, retryInterval: TimeInterval = 2) {
        self.socketPath = socketPath
        self.retryInterval = retryInterval
        (events, cont) = AsyncStream.makeStream(of: SubscriberEvent.self, bufferingPolicy: .unbounded)
    }

    public func start() {
        lock.lock(); running = true; lock.unlock()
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
```

- [ ] **Step 5: Implement** `Sources/TeleprompterCore/RecorderControl.swift` (blocking; call from a background task):

```swift
import Foundation

/// hearingaid's control reply (`ControlProtocol.swift` there).
public struct RecorderReply: Codable, Equatable, Sendable {
    public var ok: Bool
    public var state: String
    public var message: String
    public var folder: String?
}

public enum RecorderControl {
    public enum Command: String, Sendable { case start, startMicOnly, stop, status }

    /// Sends one command and waits for the reply. `stop` blocks until
    /// hearingaid has finished transcribing — minutes — so never call this on
    /// the main actor.
    public static func send(_ cmd: Command, socketPath: String) -> Result<RecorderReply, Error> {
        guard let fd = UnixSocket.connect(path: socketPath) else {
            return .failure(NSError(domain: "teleprompter", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey: "hearingaid is not running"]))
        }
        defer { close(fd) }
        _ = UnixSocket.writeAll(fd, Data("\"\(cmd.rawValue)\"\n".utf8))
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &buf, buf.count)
        guard n > 0 else {
            return .failure(NSError(domain: "teleprompter", code: 2,
                                    userInfo: [NSLocalizedDescriptionKey: "no reply from hearingaid"]))
        }
        var data = Data(buf[0..<n])
        if data.last == UInt8(ascii: "\n") { data.removeLast() }
        return Result { try JSONDecoder().decode(RecorderReply.self, from: data) }
    }
}
```

- [ ] **Step 6: Run** `swift run TeleprompterTests`. Expected: all pass.

- [ ] **Step 7: Commit** `git add Sources && git commit -m "feat: audio.sock subscriber and recorder control client"`

---

### Task 9: Fake recorder for development

**Files:**
- Create: `scripts/fake-recorder.py`

- [ ] **Step 1: Write the script** (stdlib + ffmpeg):

```python
#!/usr/bin/env python3
"""Serve a finished hearingaid recording over an audio.sock-compatible socket,
at real-time pace, so teleprompter can be developed without a live call.

Usage: scripts/fake-recorder.py <recording-folder> [--dir DIR] [--seconds N]
  DIR defaults to /tmp/fake-hearingaid; point teleprompter's
  "recorderSupportDir" at it.
"""
import argparse, datetime, json, os, socket, struct, subprocess, threading, time

p = argparse.ArgumentParser()
p.add_argument("folder")
p.add_argument("--dir", default="/tmp/fake-hearingaid")
p.add_argument("--seconds", type=float, default=300)
a = p.parse_args()

def pcm(name):
    path = os.path.join(a.folder, name)
    for ext in (".m4a", ".raw.wav", ".wav"):
        if os.path.exists(path + ext):
            return subprocess.run(["ffmpeg", "-v", "error", "-t", str(a.seconds), "-i", path + ext,
                                   "-ac", "1", "-ar", "16000", "-f", "s16le", "-"],
                                  capture_output=True, check=True).stdout
    return None

tracks = [(t, d) for t, d in ((0, pcm("you")), (1, pcm("others")), (2, pcm("room"))) if d]
frame = lambda t, b: struct.pack(">BI", t, len(b)) + b
event = lambda e: frame(255, json.dumps(e).encode())

os.makedirs(a.dir, exist_ok=True)
path = os.path.join(a.dir, "audio.sock")
if os.path.exists(path): os.unlink(path)
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); srv.bind(path); srv.listen(4)
print(f"serving {a.folder} on {path} — tracks {[t for t, _ in tracks]}")

def serve(c):
    try:
        c.sendall(event({"event": "state", "recording": False}))
        time.sleep(1)
        now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        c.sendall(event({"event": "started", "folder": a.folder, "micOnly": tracks[0][0] == 2, "startedAt": now}))
        CH, n = 3200, max(len(d) for _, d in tracks)      # 0.1 s chunks
        t0 = time.time()
        for i in range(0, n, CH):
            for t, d in tracks:
                if i < len(d): c.sendall(frame(t, d[i:i + CH]))
            time.sleep(max(0, t0 + (i + CH) / 32000 - time.time()))
        c.sendall(event({"event": "stopped", "folder": a.folder}))
        time.sleep(30)
    except (BrokenPipeError, ConnectionResetError):
        pass
    finally:
        c.close()

while True:
    c, _ = srv.accept()
    threading.Thread(target=serve, args=(c,), daemon=True).start()
```

`chmod +x scripts/fake-recorder.py`.

- [ ] **Step 2: Smoke-test the script.** Run `scripts/fake-recorder.py ~/Recordings/2026-12-04_13-31-30 --seconds 20 &`, then:

```bash
python3 -c "
import socket,struct
s=socket.socket(socket.AF_UNIX); s.connect('/tmp/fake-hearingaid/audio.sock')
d=b''
while len(d)<200000: d+=s.recv(65536)
print('got', len(d), 'bytes; first track byte', d[0])"
kill %1
```

Expected: `got 2xxxxx bytes; first track byte 255`.

- [ ] **Step 3: Commit** `git add scripts && git commit -m "chore: fake recorder for development"`

---

### Task 10: Integration check against real WLK (no UI)

**Files:**
- Create: `Sources/TeleprompterTests/Integration.swift` (opt-in, guarded by env var)
- Modify: `main.swift`

- [ ] **Step 1: Write the opt-in check**

```swift
import Foundation
import TeleprompterCore

/// TELEPROMPTER_INTEGRATION=1 swift run TeleprompterTests
/// Needs `wlk` running on the config port and scripts/fake-recorder.py serving
/// /tmp/fake-hearingaid/audio.sock.
func integrationTests() async {
    guard ProcessInfo.processInfo.environment["TELEPROMPTER_INTEGRATION"] == "1" else { return }
    await asyncSuite("Integration") {
        let port = TeleprompterConfig().wlkPort
        let updates = Collector<[Utterance]>()
        let lt = LiveTranscriber(makeSession: { _ in WLKSession(port: port) },
                                 onUtterances: { updates.add($0) }, onDelta: { _ in })
        let sub = AudioSubscriber(socketPath: "/tmp/fake-hearingaid/audio.sock")
        sub.start()
        defer { sub.stop() }
        let seconds = Double(ProcessInfo.processInfo.environment["TELEPROMPTER_INTEGRATION_SECONDS"] ?? "25") ?? 25
        let t0 = Date()
        let deadline = t0.addingTimeInterval(seconds)
        for await e in sub.events {
            if case .item(let item) = e { await lt.handle(item) }
            if Date() > deadline { break }
        }
        let history = updates.items
        let last = history.last ?? []
        print("integration: \(last.count) utterances; tracks \(Set(last.map(\.track)))")
        last.prefix(4).forEach { print("  [\(Int($0.start))s \($0.track)] \($0.text.prefix(80))") }
        expect(!last.isEmpty, "WLK produced text from the fake recorder")

        // Text must never vanish: total committed characters per update never shrink
        // by more than a revision's worth. Catches WLK pruning/re-splitting `lines`,
        // which TrackTranscript (index-matched) would otherwise lose silently.
        let totals = history.map { $0.reduce(0) { $0 + $1.text.count } }
        let worstDrop = zip(totals, totals.dropFirst()).map { $0 - $1 }.max() ?? 0
        print("integration: largest drop in committed chars between updates: \(worstDrop)")
        expect(worstDrop < 40, "committed text never shrinks materially — drop \(worstDrop)")

        // Lag: last committed line end vs wall-clock audio position.
        let audioPos = Date().timeIntervalSince(t0) - 1      // fake recorder starts ~1 s after connect
        let lastEnd = last.map(\.end).max() ?? 0
        print("integration: audio at \(Int(audioPos))s, transcript at \(Int(lastEnd))s, lag \(Int(audioPos - lastEnd))s")
    }
}
```

Add `await integrationTests()` to `main.swift` before `finishTests()`.

- [ ] **Step 2: Run it**

```bash
wlk --backend mlx-whisper --model small.en --language en --pcm-input --host 127.0.0.1 --port 8765 > /tmp/wlk.log 2>&1 &
scripts/fake-recorder.py ~/Recordings/2026-12-04_13-31-30 --seconds 30 &
TELEPROMPTER_INTEGRATION=1 swift run TeleprompterTests
kill %2
# Long run: 10+ minutes on both tracks, checks text never vanishes and lag stays low.
scripts/fake-recorder.py ~/Recordings/2026-12-04_13-31-30 --seconds 660 &
TELEPROMPTER_INTEGRATION=1 TELEPROMPTER_INTEGRATION_SECONDS=630 swift run TeleprompterTests
kill %1 %2
```

The first `small.en` launch downloads the model. Wait for `Application startup complete` in `/tmp/wlk.log` before starting the fake recorder.

Expected: utterances printed for both `you` and `others`, with start times growing; all checks pass; lag ≤ 3 s on the long run. If the "never shrinks" check fails, WLK prunes or re-splits `lines` in long sessions. Stop and report: `TrackTranscript.apply` matches lines by index and must change (match by start time, or switch to `?mode=diff`). Record `small.en` quality vs the spike's `base.en` and the measured lag in the commit message.

- [ ] **Step 3: Commit** `git add Sources && git commit -m "test: opt-in integration run against real WLK"`

---

### Task 11: SwiftUI app

**Files:**
- Create: `Sources/Teleprompter/AppModel.swift`, `Sources/Teleprompter/ContentView.swift`
- Modify: `Sources/Teleprompter/TeleprompterApp.swift`
- Create: `scripts/make-app.sh`

- [ ] **Step 1: AppModel.** `Sources/Teleprompter/AppModel.swift`:

```swift
import Foundation
import SwiftUI
import TeleprompterCore

enum RecorderState: Equatable {
    case unavailable
    case idle
    case recording(folder: String, micOnly: Bool)
}

@MainActor
final class AppModel: ObservableObject {
    @Published var recorder: RecorderState = .unavailable
    @Published var stopping = false                  // control `stop` still running (whisper)
    @Published var wlk: WLKState = .starting
    @Published var turns: [TimelineEntry] = []
    @Published var follow = true
    @Published var lastError: String?

    let config = TeleprompterConfig.load()
    private var service: WLKService?
    private var subscriber: AudioSubscriber?
    private var transcriber: LiveTranscriber?

    func start() {
        let service = WLKService(config: config) { state in
            Task { @MainActor [weak self] in self?.wlk = state }
        }
        service.start()
        self.service = service

        let port = config.wlkPort
        let transcriber = LiveTranscriber(
            makeSession: { _ in WLKSession(port: port) },
            onUtterances: { utterances in
                let turns = Timeline.turns(utterances)
                Task { @MainActor [weak self] in self?.turns = turns }
            },
            onDelta: { _ in },        // stage 3: suggestion trigger
            onProblem: { problem in
                Task { @MainActor [weak self] in self?.lastError = problem }
            })
        self.transcriber = transcriber

        let subscriber = AudioSubscriber(socketPath: config.audioSocketPath)
        subscriber.start()
        self.subscriber = subscriber
        Task { [weak self] in
            for await event in subscriber.events {
                switch event {
                case .connected:
                    await MainActor.run { self?.recorder = .idle }
                case .disconnected:
                    await transcriber.disconnected()
                    await MainActor.run { self?.recorder = .unavailable }
                case .item(let item):
                    if case .event(let e) = item { await MainActor.run { self?.apply(e) } }
                    await transcriber.handle(item)
                }
            }
        }
    }

    func shutdown() {
        service?.stop()
        subscriber?.stop()
    }

    private func apply(_ e: LiveEvent) {
        switch e.event {
        case "started": recorder = .recording(folder: e.folder ?? "", micOnly: e.micOnly ?? false)
        case "stopped", "state": recorder = .idle
        default: break
        }
    }

    func startRecording(micOnly: Bool) { send(micOnly ? .startMicOnly : .start) }

    /// Returns at once: the UI follows `audio.sock` events. The control reply
    /// only arrives after hearingaid has transcribed, so `stopping` stays true
    /// until then and Start stays disabled.
    func stopRecording() {
        stopping = true
        send(.stop) { [weak self] in self?.stopping = false }
    }

    private func send(_ cmd: RecorderControl.Command, done: (@MainActor () -> Void)? = nil) {
        let path = config.controlSocketPath
        Task.detached {
            let result = RecorderControl.send(cmd, socketPath: path)
            await MainActor.run { [weak self] in
                switch result {
                case .success(let r) where !r.ok: self?.lastError = r.message
                case .failure(let e): self?.lastError = e.localizedDescription
                default: self?.lastError = nil
                }
                done?()
            }
        }
    }
}
```

- [ ] **Step 2: ContentView.** `Sources/Teleprompter/ContentView.swift`:

```swift
import SwiftUI
import TeleprompterCore

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header.padding(8)
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).padding(.horizontal, 8)
            }
            if case .failed(let why) = model.wlk {
                Text(why).font(.caption).foregroundStyle(.orange).padding(.horizontal, 8)
            }
            Divider()
            transcript
        }
        .frame(minWidth: 380, minHeight: 300)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(wlkColor).frame(width: 8, height: 8).help(wlkHelp)
            Text(statusText).font(.callout).lineLimit(1)
            Spacer()
            switch model.recorder {
            case .recording:
                Button("Stop") { model.stopRecording() }
            case .idle:
                Button("Start") { model.startRecording(micOnly: false) }.disabled(model.stopping)
                Button("Mic only") { model.startRecording(micOnly: true) }.disabled(model.stopping)
            case .unavailable:
                EmptyView()
            }
            Toggle("Follow", isOn: $model.follow).toggleStyle(.checkbox)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.turns) { turn in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(turn.track.label)
                                .font(.caption.bold())
                                .foregroundStyle(turn.track == .you ? .blue : .green)
                                .frame(width: 48, alignment: .trailing)
                            Text(turn.text).textSelection(.enabled)
                        }
                        .id(turn.id)
                    }
                }
                .padding(8)
            }
            .onChange(of: model.turns.last?.text) {
                guard model.follow, let id = model.turns.last?.id else { return }
                proxy.scrollTo(id, anchor: .bottom)
            }
        }
    }

    private var statusText: String {
        switch model.recorder {
        case .unavailable: "hearingaid not running"
        case .idle: model.stopping ? "transcribing last call…" : "idle"
        case .recording(_, let micOnly): micOnly ? "recording (mic only)" : "recording"
        }
    }

    private var wlkColor: Color {
        switch model.wlk { case .ready: .green; case .starting: .yellow; case .failed: .red }
    }

    private var wlkHelp: String {
        switch model.wlk { case .ready: "WhisperLiveKit ready"; case .starting: "WhisperLiveKit starting"; case .failed(let w): w }
    }
}
```

Note: the spec says "auto-scrolls unless the user has scrolled up" and "NSPanel-backed". SwiftUI on macOS 14 has no reliable scroll-position read, so this uses an explicit **Follow** toggle. The window is a regular `NSWindow` made floating by `FloatingWindow` (Step 3). Update the spec's UI section to match in the same commit.

- [ ] **Step 3: App entry.** Replace `Sources/Teleprompter/TeleprompterApp.swift`:

```swift
import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.shutdown() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Reaches the hosting NSWindow once the view is in it, to make it float
/// above the call app — including a full-screen call (`fullScreenAuxiliary`)
/// and on every Space. `.onAppear` + `NSApp.windows` is unreliable because the
/// window may not exist yet.
struct FloatingWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.level = .floating
            w.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
            w.hidesOnDeactivate = false
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@main
struct TeleprompterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Teleprompter") {
            ContentView(model: model)
                .background(FloatingWindow())
                .onAppear {
                    delegate.model = model
                    model.start()
                }
        }
    }
}
```

- [ ] **Step 4: Bundle script.** `scripts/make-app.sh`:

```bash
#!/bin/bash
# Build Teleprompter and assemble an ad hoc signed dist/Teleprompter.app.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Teleprompter
APP=dist/Teleprompter.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Teleprompter "$APP/Contents/MacOS/Teleprompter"
cp Sources/Teleprompter/Info.plist "$APP/Contents/Info.plist"
codesign --force --deep --sign - --identifier com.teleprompter.app "$APP"
echo "built $APP"
```

`chmod +x scripts/make-app.sh`.

- [ ] **Step 5: Build and run against the fake recorder**

```bash
mkdir -p ~/Library/Application\ Support/teleprompter
echo '{"recorderSupportDir": "/tmp/fake-hearingaid"}' > ~/Library/Application\ Support/teleprompter/config.json
scripts/fake-recorder.py ~/Recordings/2026-12-04_13-31-30 --seconds 120 &
scripts/make-app.sh && open dist/Teleprompter.app
```

Expected: the window floats above others, including over a full-screen app (put any app full screen and check that the window is still visible on that Space). The WLK dot goes yellow, then green (the app launches `wlk` itself if nothing is on port 8765). The status shows "recording". You/Others turns appear within ~1 s of the audio position and interleave. Kill the fake recorder → the status shows "hearingaid not running"; restart it → transcription resumes from a fresh start. Quit the app → `pgrep -f "wlk --backend"` returns nothing.

- [ ] **Step 6: Commit**

```bash
git add Sources scripts docs
git commit -m "feat: floating SwiftUI live transcript window"
```

---

### Task 12: End-to-end with hearingaid

Needs the recorder plan completed and the daemon reinstalled.

- [ ] **Step 0:** Run `hearingaid status`. If it says `recording`, a real call may be in progress: stop here and ask the user when it is safe.
- [ ] **Step 1:** Remove the `recorderSupportDir` override: `rm ~/Library/Application\ Support/teleprompter/config.json`.
- [ ] **Step 2:** `open dist/Teleprompter.app`. Expected status: "idle".
- [ ] **Step 3:** Press **Start**, play a video with speech, and speak into the mic for 60 s. Expected: You and Others turns appear live. Status "recording".
- [ ] **Step 4:** Press **Stop**. Expected: status flips to "transcribing last call…" at once, the final words still appear, and Start is disabled until hearingaid's `transcript.md` is written. Then Start re-enables. Compare `transcript.md` with the live view for gross mismatches.
- [ ] **Step 5:** Quit Teleprompter during a hearingaid recording. Expected: the recording continues (`hearingaid status` → recording). Reopen → it joins mid-call, and turns appear with times relative to the recording start.

---

### Task 13: README

- [ ] **Step 1:** Write `README.md`: what it is, requirements (hearingaid with the live stream, `uv tool install --python 3.12 "whisperlivekit[mlx-whisper]"`), build (`scripts/make-app.sh`), config keys (table from `Config.swift`), development with `scripts/fake-recorder.py`, tests (`swift run TeleprompterTests`, integration env var), and the privacy note (stage 2 keeps everything local).
- [ ] **Step 2:** `git add README.md && git commit -m "docs: README"` and `git push`.
