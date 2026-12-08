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
appears within ~10 s of a detected question (spike: ~7 s for the
`claude -p` call) or a hotkey press; the existing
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

Specified separately in the recorder repo:
`recorder/docs/superpowers/specs/2026-12-08-live-audio-stream-design.md`.
Summary: a new `audio.sock` streams framed PCM s16le 16 kHz mono per track
(`you`/`others`/`room`), plus `started`/`stopped` events. `stopped` fires when
capture ends, before whisper post-processing.

## Spike findings (2026-12-08, this machine)

WhisperLiveKit 0.2.28 installed with `uv tool install --python 3.12
"whisperlivekit[mlx-whisper]"`. It was run as `wlk --backend mlx-whisper
--model base.en --language en --pcm-input`, with two concurrent `/asr`
sessions fed a real 2-minute recording at real-time pace.

- Server ready ~14 s after launch (first-run model download included).
- Text trails audio by ~0.3–0.5 s. Both sessions ran concurrently without
  falling behind.
- With the default SimulStreaming policy, `buffer_transcription` stayed
  empty. **Committed text grows in place inside the last `lines` entry.** A
  new entry appears only after a long pause (~30–40 s), and silence shows up
  as entries with `speaker: -2` and empty text. `lines` are paragraphs, not
  utterances.
- `base.en` garbled names noticeably. The model is a config value; compare
  `small.en` / `large-v3-turbo` during implementation.
- `claude -p --model sonnet`, flags as in hearingaid's `Summarizer`, ~53 KB
  input: **6.5–6.8 s** per call. Valid JSON came back, but items arrived as
  `{"text": …}` objects, not strings.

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
  `uv tool install --python 3.12 "whisperlivekit[mlx-whisper]"`).
- Readiness: polls `http://127.0.0.1:<port>/` until it answers (model load
  takes a while on first run).
- Restarts on unexpected exit, with backoff. stderr goes to
  `~/Library/Logs/teleprompter-wlk.log`.
- Started on app launch, terminated on app quit.
- The child's pid goes to `wlk.pid` in the app's support folder. On launch,
  a live process from that pidfile whose command line is `wlk` on our port
  (left by an app that was killed) is terminated (SIGTERM, then SIGKILL) and
  replaced.
- A server on the port that the app did not launch is used, but polled
  every 5 s; when it stops answering, the app launches its own.
- Readiness only counts while our own child is running, so a server that
  dies before it is ready grows the backoff.

**`LiveTranscriber`** — per active track, one WebSocket
(`URLSessionWebSocketTask`) to `/asr`:
- Waits for the server's `config` message, checks `useAudioWorklet == true`
  (i.e. PCM input), then streams PCM chunks (~0.5 s).
- Parses updates: `lines[]` = committed, `buffer_transcription` = partial
  (usually empty, see spike). The full `lines` list is resent each time, so
  the parser replaces the *current session's* list for that track. Entries
  with `speaker == -2` or empty text are skipped.
- **Sessions and reconnects.** Every WebSocket connection is a session that
  starts at `0:00:00` with empty `lines`. Each session records a wall-clock
  anchor: the recording's `startedAt` plus the audio already streamed on
  that track before the session opened. Line times = anchor + `start`.
  When a session ends (reconnect, recording stop), its lines are frozen into
  the track's archive. A new session never overwrites the archive. This
  covers subscribing mid-recording, WLK restarts and dropped audio.
- **Deltas.** Since text grows inside a line, the transcriber diffs each
  update against the previous text of the same session line and emits
  `appended(track, text, at)` for the new suffix. Everything downstream
  (UI, trigger) consumes deltas, never "new line" events.
- On recording stop: sends an empty binary frame, waits for
  `{"type":"ready_to_stop"}`, then closes.
- `TranscriptTimeline` merges both tracks' committed lines by start time
  (`H:MM:SS`, track-relative; both tracks start together, so offsets are
  comparable) and exposes the current partial per track. For display it
  splits paragraphs into sentences, and it starts a new visual turn when the
  other track spoke in between.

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
- Auto: works on `Others` deltas (`room` in mic-only mode). A sentence that
  ends with `?` is a candidate. A question word at the start is **not** enough
  on its own: those words (is, do, can, when…) are too common in ordinary
  lines. The trigger fires after 2 s with no further `Others` text, so a
  multi-sentence question fires once, after it ends.
- Manual: global hotkey (default ⌃⌥Space, configurable; ⌥⌘Space is macOS's
  Finder search) registered with Carbon `RegisterEventHotKey`, which needs no
  Accessibility permission. Plus a button.

**`Suggester`**:
- At most one in-flight call (~7 s each, per spike). While an **auto** call
  runs, further auto triggers collapse into a single pending trigger that
  runs when it finishes, using the then-current transcript. A **manual**
  trigger pre-empts: it cancels the running process and runs immediately.
- Prompt = system prompt (role, output contract, "only use the provided
  context; say so when unsure") + context prompt + context folder notes +
  vault snippets + last ~5 minutes of transcript (You/Others labelled).
  Delivered on stdin. Arguments mirror hearingaid's `Summarizer`: `-p`, model
  from config (default `sonnet`, for speed), no tools, no MCP, no user
  settings/hooks, `--output-format text`.
- Output contract: a single JSON object
  `{"answers":[string], "questions":[string], "facts":[{"text":string,"note":string|null}]}`,
  0–3 items each. The parser takes the first `{…}` block and accepts items
  either as strings or as `{"text": …}` objects. A fact's `note` is kept only
  if it matches a path actually supplied in the prompt (context folder or
  vault snippet); otherwise it is shown without a link. If parsing fails, the
  raw text is shown in the Answers card.
- Every result is appended to `suggestions.md` in the active recording
  folder (timestamp, trigger, items).

### UI

A single regular `NSWindow` (SwiftUI `Window` scene) made floating from its
hosting view: level `.floating`, joins all Spaces and full-screen Spaces
(`canJoinAllSpaces`, `fullScreenAuxiliary`), does not hide on deactivate;
resizable.
- **Header:** recording state, Start / Start mic-only / Stop (via
  `RecorderLink`), WLK status dot, context picker (folder + prompt).
  Recording state comes from `audio.sock` events, not from polling
  `control.sock`, which blocks while hearingaid post-processes. Commands are
  sent from a background thread and wait for the reply without a timeout
  (hearingaid runs a queued command anyway once it is free). While one is
  out, the header says "waiting for hearingaid…" and the buttons are
  disabled; a `started` or `state` event also releases them. After any
  `stopped` event, wherever the stop came from, the header shows
  "transcribing last call…" until hearingaid answers again: the reply to our
  own `stop`, or else a `status` request sent for the purpose (retried every
  5 s if it fails).
- **Left:** transcript, as turns labelled You/Others: WLK lines (which can
  run for minutes) are split into sentences and interleaved across tracks by
  time (`Timeline.turns`). Text grows in place as WLK revises it; there is no
  separate partial styling in stage 2. An explicit **Follow** toggle keeps the view scrolled
  to the newest turn (SwiftUI on macOS 14 cannot reliably read the scroll
  position, so "unless the user has scrolled up" is not detected).
- **Right:** three cards, Answers / Ask / Facts, with the last suggestion's
  time and trigger, and a spinner while a call runs. Clicking a fact opens
  `obsidian://open?vault=<name>&file=<path>`. Clicking an answer or question
  copies it.

### Configuration

`vaultPath` defaults to null. The first-run picker lists the vaults in
`~/Library/Application Support/obsidian/obsidian.json` (two on this machine)
and stores the choice. The vault name used in `obsidian://` links is the
folder name.

`~/Library/Application Support/teleprompter/config.json`. Missing keys fall
back to defaults:

```json
{
  "vaultPath": null,
  "wlkBinary": "~/.local/bin/wlk",
  "wlkModel": "small.en",
  "wlkPort": 8765,
  "claudeBinary": "~/.local/bin/claude",
  "suggestionModel": "sonnet",
  "contextCapBytes": 60000,
  "transcriptWindowSeconds": 300,
  "hotkey": "ctrl+opt+space",
  "recentContexts": []
}
```

## Error handling

| Failure | Behaviour |
| --- | --- |
| hearingaid daemon not running/installed | Banner "recorder unavailable"; Start disabled; reconnect loop |
| `wlk` missing / fails to start | Banner with log path; transcript pane empty; recording still works (batch transcript unaffected) |
| WebSocket drops mid-call | Reconnect; audio during the gap is lost from the live view only |
| WLK keeps closing sessions without transcribing | After 3 such drops in a row on a track, a banner points to the WLK log |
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

1. hearingaid: `LiveTap` + `AudioBroadcaster` + `audio.sock`, with its own
   spec and plan in the recorder repo.
2. teleprompter: `RecorderLink`, `WLKService`, `LiveTranscriber`, transcript UI
   (usable as a live-transcript app on its own).
3. `ContextStore`, `VaultSearch`, `Trigger`, `Suggester`, suggestion cards.

## Later

Persistent `claude -p --input-format stream-json` session to cut cold-start
latency; per-person diarization via `wlk --diarization` on the `others`
track.
