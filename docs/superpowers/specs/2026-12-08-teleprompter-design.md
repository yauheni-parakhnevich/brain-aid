# Teleprompter — live call transcript with vault-grounded suggestions

Date: 2026-12-08
Status: approved design, pending implementation plan

## Goal

A macOS app that shows a near-realtime transcript of the current call and,
using an Obsidian vault plus a per-conversation context (folder + prompt),
proposes:

1. **Answers** — replies to questions the other side just asked;
2. **Questions** — follow-ups for the user to ask;
3. **Facts** — relevant notes/reminders from the vault, linked to the note.

Success: transcript lines appear within ~1–3 s of speech; a suggestion set
appears within ~10 s of a detected question or a hotkey press; the existing
hearingaid batch transcript and summary keep working unchanged.

## Decisions

| Topic | Decision |
| --- | --- |
| Audio source | Extend hearingaid (`../recorder`) with a live PCM stream; it keeps capture and TCC permissions |
| Live STT | WhisperLiveKit (`wlk`, v0.2.28+, Apache-2.0), `--pcm-input`, MLX backend, English only |
| LLM | `claude -p` (same as hearingaid summaries), no tools |
| Context | Context folder inlined whole (size-capped) + ripgrep keyword search over the wider vault |
| Trigger | Auto on a committed `Others` line that looks like a question, plus hotkey/button |
| UI | Native SwiftUI floating panel, SwiftPM + Command Line Tools, assembled into a signed `.app` |
| Languages | English only |

Out of scope (YAGNI): per-person diarization, non-English calls, embeddings,
editing vault notes, persistent claude session (noted as a later latency fix).

## Architecture

```
hearingaid daemon (existing, extended)
  MicCapture ──┐                         ┌─ you.raw.wav / others.raw.wav (unchanged)
  SystemCapture┴─ LiveTap (16k s16le) ───┴─ audio.sock  (new, streaming)
                                                │
teleprompter.app                                ▼
  RecorderLink ── control.sock (start/stop/status) + audio.sock subscriber
       │ PCM per track
  LiveTranscriber ── 2 × WebSocket ws://127.0.0.1:<port>/asr ── WLKService (child: wlk)
       │ TranscriptTimeline (committed + partial, You/Others)
  Trigger ──► Suggester ◄── ContextStore (folder + prompt) + VaultSearch (rg)
       │                         │
       ▼                         ▼
  SwiftUI panel              claude -p  →  JSON {answers, questions, facts}
```

## Part 1 — hearingaid change: live audio stream

**Why a separate socket.** `ControlServer` serves one client at a time,
synchronously, closing after one reply. A long-lived stream on it would block
`start`/`stop`. The stream gets its own Unix socket,
`~/Library/Application Support/hearingaid/audio.sock`, with its own accept
thread.

**`LiveTap`** (new, `HearingAidCore`):
- Fed from the mic tap closure and the system IOProc, after the buffer is
  interpreted with its *actual* current format (the same format
  `RateAdaptingWriter` uses), so Bluetooth HFP rate flips convert correctly.
- Converts each buffer with `AVAudioConverter` to 16 kHz, mono, Int16.
  One converter per track, rebuilt when the source format changes.
- Hands frames to `AudioBroadcaster`, which holds subscriber connections. Each
  subscriber has a bounded queue (~5 s of audio); when full, the oldest chunks
  are dropped and a warning is logged. Capture threads never block on a
  socket write.
- When there are no subscribers, `LiveTap` does no conversion work.

**Wire format** (`audio.sock`, server → client only):

```
frame := track:UInt8  length:UInt32 (big-endian)  payload:[UInt8; length]
track := 0 = you | 1 = others | 2 = room (mic-only)
payload := PCM s16le, 16 kHz, mono
```

Plus one control frame type: `track = 255`, payload = UTF-8 JSON
`{"event":"started","folder":"…","micOnly":false}` or `{"event":"stopped"}`.
That way the subscriber learns about recording boundaries. A client may
connect while idle and simply waits.

**Unchanged:** wav writing, `stop` pipeline, summaries, CLI commands, config.

**Tests (HearingAidTests):** frame encoding/decoding; broadcaster drop-oldest
behaviour with a slow subscriber; conversion of 48 kHz float stereo and
24 kHz mono buffers to 16 kHz s16 mono (length within ±1 frame, non-silent).

## Part 2 — teleprompter app

New SwiftPM package in this repo: `TeleprompterCore` (library, all logic),
`Teleprompter` (SwiftUI executable), `TeleprompterTests` (dependency-free
runner, same pattern as hearingaid since Command Line Tools ships no XCTest).
`scripts/make-app.sh` builds and signs `dist/Teleprompter.app`.

### Components

**`RecorderLink`** — `ControlClient`-style calls to `control.sock`
(`start`, `startMicOnly`, `stop`, `status`) and a subscriber for `audio.sock`
that decodes frames and publishes `(track, pcm)` and start/stop events. If the
socket vanishes it reconnects every 2 s.

**`WLKService`** — owns the WhisperLiveKit server process:
- Launch: `wlk --pcm-input --language en --backend mlx-whisper --model <model>
  --host 127.0.0.1 --port <port>`, binary path from config (installed via
  `uv tool install "whisperlivekit[mlx-whisper]"`).
- Readiness: polls `http://127.0.0.1:<port>/` until it answers (model load
  takes a while on first run).
- Restarts on unexpected exit, with backoff. stderr goes to
  `~/Library/Logs/teleprompter-wlk.log`.
- Started on app launch, terminated on app quit.

**`LiveTranscriber`** — per active track, one WebSocket
(`URLSessionWebSocketTask`) to `/asr`:
- Waits for the server's `config` message, checks `useAudioWorklet == true`
  (i.e. PCM input), then streams PCM chunks (~0.5 s).
- Parses updates: `lines[]` = committed, `buffer_transcription` = partial.
  The full `lines` list is resent each time, so the parser replaces the
  track's committed list. It does not append.
- On recording stop: sends an empty binary frame, waits for
  `{"type":"ready_to_stop"}`, then closes.
- `TranscriptTimeline` merges both tracks' committed lines by start time
  (`H:MM:SS`, track-relative; both tracks start together, so offsets are
  comparable) and exposes the current partial per track. It emits a
  `committedLine(track, text, start)` event for new lines.

**`ContextStore`** — the session's context:
- `contextFolder` (a folder inside the vault) and `contextPrompt` (free text;
  if the folder holds `_prompt.md`, it pre-fills the field).
- Loads all `.md` files in the folder, recursively, until a size cap
  (default 60 KB). Larger folders are truncated, with a visible warning.
- Recent folder/prompt pairs are remembered in config.

**`VaultSearch`** — wider-vault retrieval per suggestion:
- Query terms come from the last ~3 committed lines: lower-cased words, stop
  words and words under 4 chars removed, top 8 by rarity in the transcript.
- Runs `rg --json -i -F -e term… <vault>` limited to `*.md`, excluding the
  context folder and `.obsidian/`, with a timeout of 1.5 s.
- Scores files by distinct terms matched, returns the top 5 with ±3-line
  snippets and the vault-relative path.

**`Trigger`**:
- Auto: a new committed `Others` line (or `room` line in mic-only mode) that
  ends with `?`, or starts with a question word (what, why, how, when, where,
  who, which, can, could, would, should, do, does, did, is, are, will, have,
  has). Debounced 2 s so a multi-sentence question fires once, after its last
  line.
- Manual: global hotkey (default ⌥⌘Space, configurable) and a button.
  Manual triggers ignore the debounce.

**`Suggester`**:
- At most one in-flight call. A new trigger cancels the running `claude`
  process.
- Prompt = system prompt (role, output contract, "only use the provided
  context; say so when unsure") + context prompt + context folder notes +
  vault snippets + last ~5 minutes of transcript (You/Others labelled).
  Delivered on stdin. Arguments mirror hearingaid's `Summarizer`: `-p`, model
  from config (default `sonnet`, for speed), no tools, no MCP, no user
  settings/hooks, `--output-format text`.
- Output contract: a single JSON object
  `{"answers":[string], "questions":[string], "facts":[{"text":string,"note":string|null}]}`,
  0–3 items each. The parser takes the first `{…}` block. If parsing fails,
  the raw text is shown in the Answers card.
- Every result is appended to `suggestions.md` in the active recording
  folder (timestamp, trigger, items).

### UI

A floating `NSPanel`-backed window: always on top, resizable, translucent.
- **Header:** recording state, Start / Start mic-only / Stop (via
  `RecorderLink`), WLK status dot, context picker (folder + prompt).
- **Left:** transcript. Committed lines labelled You/Others. Current partials
  in grey italics. Auto-scrolls unless the user has scrolled up.
- **Right:** three cards, Answers / Ask / Facts, with the last suggestion's
  time and trigger, and a spinner while a call runs. Clicking a fact opens
  `obsidian://open?vault=<name>&file=<path>`. Clicking an answer or question
  copies it.

### Configuration

`~/Library/Application Support/teleprompter/config.json`. Missing keys fall
back to defaults:

```json
{
  "vaultPath": "~/Obsidian/Vault",
  "wlkBinary": "~/.local/bin/wlk",
  "wlkModel": "base.en",
  "wlkPort": 8765,
  "claudeBinary": "~/.local/bin/claude",
  "suggestionModel": "sonnet",
  "contextCapBytes": 60000,
  "transcriptWindowSeconds": 300,
  "hotkey": "opt+cmd+space",
  "recentContexts": []
}
```

## Error handling

| Failure | Behaviour |
| --- | --- |
| hearingaid daemon not running/installed | Banner "recorder unavailable"; Start disabled; reconnect loop |
| `wlk` missing / fails to start | Banner with log path; transcript pane empty; recording still works (batch transcript unaffected) |
| WebSocket drops mid-call | Reconnect; audio during the gap is lost from the live view only |
| Slow consumer | Daemon drops oldest audio for that subscriber; capture never blocks |
| `claude` fails / times out (30 s) | Cards show the error; next trigger retries |
| Vault search timeout | Suggest without vault snippets |

## Privacy

Audio and transcription stay local. Suggestion calls send the transcript
window, context-folder notes and vault snippets to Anthropic via `claude -p`,
the same exposure hearingaid summaries already have.

## Testing

Unit (TeleprompterTests): audio frame decoder; WLK message parser
(full-mode `lines` replace, partial buffer, `ready_to_stop`); timeline merge
across tracks; question detector + debounce (injected clock); vault query
term extraction and scoring (fixture vault); context loading with cap;
prompt builder; suggestion JSON parsing (clean, fenced, garbage).

Integration (manual script): stream a recorded wav into a fake `audio.sock`
server → real `wlk` → check transcript lines appear; then one real
`claude -p` suggestion against a fixture vault.

## Build order

1. hearingaid: `LiveTap` + `AudioBroadcaster` + `audio.sock`.
2. teleprompter: `RecorderLink`, `WLKService`, `LiveTranscriber`, transcript UI
   (usable as a live-transcript app on its own).
3. `ContextStore`, `VaultSearch`, `Trigger`, `Suggester`, suggestion cards.

## Later

Persistent `claude -p --input-format stream-json` session to cut cold-start
latency; per-person diarization via `wlk --diarization` on the `others`
track.
