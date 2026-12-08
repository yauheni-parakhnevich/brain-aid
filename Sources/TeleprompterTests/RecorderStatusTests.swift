import TeleprompterCore

func recorderStatusTests() {
    let started = LiveEvent(event: "started", folder: "/r/a", micOnly: false)
    let stopped = LiveEvent(event: "stopped", folder: "/r/a")
    let idleState = LiveEvent(event: "state", recording: false)

    suite("RecorderStatus basics") {
        var s = RecorderStatus()
        expectEqual(s.statusText, "hearingaid not running")
        expect(!s.canStart && !s.canStop)
        s.connected(); s.apply(idleState)
        expectEqual(s.statusText, "idle")
        expect(s.canStart && !s.canStop)
        s.apply(started)
        expectEqual(s.phase, .recording(folder: "/r/a", micOnly: false))
        expect(!s.canStart && s.canStop)
    }

    suite("RecorderStatus command in flight") {
        var s = RecorderStatus()
        s.connected(); s.apply(idleState)
        let t = s.begin(.start)
        expect(t != nil)
        expectEqual(s.statusText, "waiting for hearingaid…")
        expect(!s.canStart && !s.canStop, "buttons disabled while a command is out")
        expect(s.begin(.startMicOnly) == nil, "one command at a time")
        s.replied(t!, gotReply: false)
        expectEqual(s.statusText, "idle", "a failure releases the buttons")
        expect(s.canStart)

        // `started` releases a command whose reply never comes; the late reply is ignored.
        let t2 = s.begin(.start)!
        s.apply(started)
        expect(s.pending == nil && s.canStop, "started clears in-flight")
        let t3 = s.begin(.stop)!
        s.replied(t2, gotReply: true)
        expectEqual(s.pending, .stop, "stale reply doesn't clear the newer command")
        // A replayed `state` (reconnect) clears it too.
        s.apply(idleState)
        expect(s.pending == nil, "state clears in-flight")
        s.replied(t3, gotReply: true)
        expectEqual(s.statusText, "idle")
    }

    suite("RecorderStatus transcribing after stop") {
        // Stop from the app: transcribing until the stop reply.
        var s = RecorderStatus()
        s.connected(); s.apply(started)
        let t = s.begin(.stop)!
        s.apply(stopped)
        expectEqual(s.statusText, "transcribing last call…")
        expect(!s.shouldProbe, "own stop reply is the signal: no probe")
        expect(!s.canStart && !s.canStop)
        s.replied(t, gotReply: true)
        expectEqual(s.phase, .idle)
        expect(s.canStart)

        // Stop from elsewhere: probe with `status` until it answers.
        s.apply(started)
        s.apply(stopped)
        expectEqual(s.statusText, "transcribing last call…")
        expect(!s.canStart, "start waits for post-processing")
        expect(s.shouldProbe)
        let e = s.probeStarted()
        expect(!s.shouldProbe, "one probe at a time")
        s.probeFinished(e, gotReply: false)
        expectEqual(s.phase, .transcribing, "failed probe: still transcribing")
        expect(s.shouldProbe, "retry")
        let e2 = s.probeStarted()
        s.probeFinished(e2, gotReply: true)
        expectEqual(s.phase, .idle, "status answered: free")

        // A probe from an earlier stop doesn't end a later one.
        s.apply(started); s.apply(stopped)
        let old = s.probeStarted()
        s.apply(started); s.apply(stopped)
        s.probeFinished(old, gotReply: true)
        expectEqual(s.phase, .transcribing, "stale probe ignored")

        // `started` and disconnect leave the phase.
        s.apply(started)
        expectEqual(s.phase, .recording(folder: "/r/a", micOnly: false))
        s.apply(stopped)
        s.disconnected()
        expectEqual(s.statusText, "hearingaid not running")
        s.connected(); s.apply(idleState)
        expectEqual(s.statusText, "idle")
        // A replayed `state` doesn't end transcribing.
        s.apply(started); s.apply(stopped); s.apply(idleState)
        expectEqual(s.phase, .transcribing)
    }
}
