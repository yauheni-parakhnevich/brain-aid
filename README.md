# Teleprompter

A floating macOS window that shows a near-realtime "You" / "Others" transcript of your current call. Audio comes from hearingaid via its `audio.sock` live stream. Transcription runs locally in a WhisperLiveKit (WLK) server that the app launches and supervises itself.

Status: stage 2 (live transcript) is built and working. Stage 3 (suggestions from the Obsidian vault) is planned in `docs/superpowers/plans/2026-12-08-suggestions.md` and not built yet.

Verified end to end with real hearingaid in mic-only mode, and with the fake recorder on two tracks (transcript lag median ~1.9 s, p90 ~2.9 s with `small.en`).

## Requirements

- macOS 14.4+, Swift 6 toolchain (Command Line Tools are enough).
- hearingaid with `audio.sock` support (recorder repo, master).
- WhisperLiveKit 0.2.28 at `~/.local/bin/wlk`:

  ```
  uv tool install --python 3.12 "whisperlivekit[mlx-whisper]"
  ```

## Build and run

```
scripts/make-app.sh      # builds and ad hoc signs dist/Teleprompter.app
open dist/Teleprompter.app
```

The window floats above other apps, including full-screen ones, on every Space. The header shows a WLK status dot (green ready, yellow starting, red failed), the recorder state, Start / Mic only / Stop buttons (sent to hearingaid's control socket) and a Follow checkbox that auto-scrolls to the newest text.

The app starts WLK itself:

```
wlk --backend mlx-whisper --model small.en --language en --pcm-input --host 127.0.0.1 --port 8765
```

It restarts WLK with backoff if it dies and stops it on quit. The child's pid is kept in `~/Library/Application Support/teleprompter/wlk.pid`: if the app was killed without quitting, the next launch terminates the leftover `wlk` and starts a fresh one. A WLK server the app did not start (for example one you run by hand on the same port) is used as-is and checked every 5 s; if it stops answering, the app starts its own.

hearingaid handles one control command at a time, and `stop` only replies once its post-processing (whisper) is done, which can take minutes. The app therefore waits for every reply: while a command is out, the header says "waiting for hearingaid…" and the buttons are disabled. After any stop, including one issued outside the app (for example `hearingaid stop` in a terminal), the header shows "transcribing last call…" until hearingaid answers a `status` request, then "idle".

## Configuration

Optional file: `~/Library/Application Support/teleprompter/config.json`. Every key is optional; a missing or unreadable file gives the defaults.

| Key | Default | Meaning |
| --- | --- | --- |
| `wlkBinary` | `~/.local/bin/wlk` | WhisperLiveKit executable |
| `wlkModel` | `small.en` | Whisper model |
| `wlkBackend` | `mlx-whisper` | WLK backend |
| `wlkPort` | `8765` | WLK port (bound to 127.0.0.1) |
| `recorderSupportDir` | `~/Library/Application Support/hearingaid` | Folder holding hearingaid's `audio.sock` and `hearingaidd.sock` |

## Development with the fake recorder

`scripts/fake-recorder.py` serves a finished hearingaid recording over an `audio.sock`-compatible socket at real-time pace, so no live call is needed. It needs `ffmpeg`.

```
scripts/fake-recorder.py <recording-folder> [--dir /tmp/fake-hearingaid] [--seconds 300]
```

Then set `"recorderSupportDir": "/tmp/fake-hearingaid"` in the config and launch the app. The fake has no control socket, so Start/Stop buttons will report an error, and after its `stopped` event the header stays on "transcribing last call…" until the fake drops the connection.

## Tests

```
swift run TeleprompterTests
```

A dependency-free runner. The opt-in integration run needs `wlk` running on the configured port and the fake recorder serving `/tmp/fake-hearingaid/audio.sock`:

```
TELEPROMPTER_INTEGRATION=1 swift run TeleprompterTests
```

Optional env vars: `TELEPROMPTER_INTEGRATION_SECONDS` (default 25) and `TELEPROMPTER_INTEGRATION_DUMP=<file>` to write the final transcript.

## Privacy

Audio and transcription stay on this machine: audio goes from hearingaid over a local Unix socket to WLK on 127.0.0.1. Nothing is sent to any outside service in stage 2.

## More

Design: `docs/superpowers/specs/2026-12-08-teleprompter-design.md`. Plans: `docs/superpowers/plans/`.
