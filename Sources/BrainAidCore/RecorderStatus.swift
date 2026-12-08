import Foundation

/// What the header shows about hearingaid, and which buttons work.
///
/// The recorder state comes from `audio.sock` events only. Control replies
/// never set it; they only clear the in-flight command and, for a `stop` or a
/// status probe, end the "transcribing last call" phase. hearingaid's control
/// server is serial and blocks inside `stop` until post-processing is done,
/// so a reply from it means it is free again.
public struct RecorderStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case unavailable
        case idle
        case recording(folder: String, micOnly: Bool)
        /// `stopped` seen; hearingaid is still post-processing.
        case transcribing
    }

    public private(set) var phase: Phase = .unavailable
    /// The command sent from the app whose reply hasn't arrived yet.
    public private(set) var pending: RecorderControl.Command?
    private var token = 0
    /// A `status` probe is out (or waiting to retry).
    public private(set) var probing = false
    /// Bumped on every `stopped`: a probe only ends the phase it was sent in.
    private var epoch = 0

    public init() {}

    public mutating func connected() {
        if phase == .unavailable { phase = .idle }   // hearingaid replays its state next
    }

    public mutating func disconnected() { phase = .unavailable }

    public mutating func apply(_ e: LiveEvent) {
        switch e.event {
        case "started":
            phase = .recording(folder: e.folder ?? "", micOnly: e.micOnly ?? false)
            pending = nil
        case "stopped":
            phase = .transcribing
            epoch += 1
        case "state":
            // Replayed on (re)connect. It also releases a command whose reply
            // may never come, so the buttons can't stay disabled for good.
            pending = nil
            if e.recording != true, phase != .transcribing { phase = .idle }   // `started` follows when recording
        default:
            break
        }
    }

    /// Marks `cmd` as in flight; returns the token to pass to `replied`, or
    /// nil if another command is still in flight.
    public mutating func begin(_ cmd: RecorderControl.Command) -> Int? {
        guard pending == nil else { return nil }
        token += 1
        pending = cmd
        return token
    }

    /// The control call for `token` returned. `gotReply` is false when it
    /// failed before hearingaid answered.
    public mutating func replied(_ token: Int, gotReply: Bool) {
        guard token == self.token, let cmd = pending else { return }   // stale: a newer state took over
        pending = nil
        if gotReply, cmd == .stop, phase == .transcribing { phase = .idle }
    }

    /// True when a `status` probe should be sent to learn when
    /// post-processing ends. Not while our own command is out: its reply is
    /// the same signal.
    public var shouldProbe: Bool { phase == .transcribing && pending == nil && !probing }

    /// Returns the epoch to pass to `probeFinished`.
    public mutating func probeStarted() -> Int {
        probing = true
        return epoch
    }

    public mutating func probeFinished(_ epoch: Int, gotReply: Bool) {
        probing = false
        if gotReply, epoch == self.epoch, phase == .transcribing { phase = .idle }
    }

    public var canStart: Bool { phase == .idle && pending == nil }

    public var canStop: Bool {
        if case .recording = phase { return pending == nil }
        return false
    }

    public var statusText: String {
        switch phase {
        case .unavailable: return "hearingaid not running"
        case .transcribing: return "transcribing last call…"
        case _ where pending != nil: return "waiting for hearingaid…"
        case .idle: return "idle"
        case .recording(_, let micOnly): return micOnly ? "recording (mic only)" : "recording"
        }
    }
}
