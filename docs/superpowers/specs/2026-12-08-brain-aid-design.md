# BrainAid — live call transcript with vault-grounded suggestions

Date: 2026-12-08
Status: stages 1–3 built. This document describes what was built; the
stage-3 real-`claude` smoke test and end-to-end check are pending.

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
| Context | Context folder (in the vault or anywhere on disk) inlined whole, or searched when larger than the cap, + ripgrep keyword search over the vault |
| Trigger | Auto on an other-side sentence of 2+ words ending in `?` after 2 s of quiet, plus hotkey/button |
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
brain-aid.app                                ▼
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

## Part 2 — brain-aid app

New SwiftPM package in this repo: `BrainAidCore` (library, all logic),
`BrainAid` (SwiftUI executable), `BrainAidTests` (dependency-free
runner, same pattern as hearingaid since Command Line Tools ships no XCTest).
`scripts/make-app.sh` builds and signs `dist/BrainAid.app`.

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
  `~/Library/Logs/brain-aid-wlk.log`.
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
- A **context folder** anywhere on disk, and a **context prompt** (free text:
  what the user wants from the conversation).
- **Inside the vault** (or with the vault as an ancestor): every `.md`,
  recursively, keyed by vault-relative path. Facts link to these notes with
  `obsidian://`, and the folder is excluded from vault search (its notes are
  already in the prompt in full).
- **Outside the vault** (or with no vault): `.md`, `.markdown` and `.txt`,
  keyed by `<folder name>/<path in folder>`, skipping `node_modules`,
  `.build`, `build`, `dist`, `vendor`, `Pods` and `DerivedData`. Facts linked
  to these notes open the file in its default app.
- Hidden files and folders are always skipped. When the notes add up to at
  most `contextCapBytes` (default 60 KB), they are all sent whole with every
  call. A larger folder is searched instead, like the vault: each call lists
  every note path and adds the up to 10 notes ripgrep ranks best for the
  conversation: whole, best first, while they fit in `contextCapBytes`, the
  rest as excerpts (ignore files are not honoured, so search sees exactly the
  notes listed). Only notes whose text the model was shown can become links.
- `_prompt.md` at the folder's root is not a note: it pre-fills an empty
  prompt field (when the folder is chosen, and when it is loaded).
- Stored in config as vault-relative when inside the vault, else absolute.
  The vault root itself is refused as a context folder (it is searched
  anyway), whether chosen with Choose… or typed by hand.
- Loading runs off the main thread. A folder that loads is remembered in
  `recentContexts` (most recent first, one entry per folder, at most five);
  the most recent one is re-applied at launch.

**`VaultSearch`** — wider-vault retrieval per suggestion:
- Query terms come from the last 3 transcript turns: lower-cased words of
  4+ letters, minus stop words and numbers. They are ranked **rarest in the
  transcript window first**, ties broken by the most recently said; the top
  8 are used.
- Runs `rg` (path from `rgBinary`) with the vault as its working directory:
  `-i -F`, `*.md` only, excluding `.obsidian/` and the context folder when it
  is a vault subfolder (glob metacharacters escaped). Output is plain, one
  line per match (`--only-matching --null --line-number`, at most 200
  matching lines per file), which is much smaller than `--json`. rg is
  stopped after 1.5 s (SIGTERM, then SIGKILL) and whatever it printed by then
  is used; a cut-off last line is dropped.
- Scores files by distinct terms matched and returns the top 5, each with a
  snippet: the first matching line (capped at 300 characters around the
  term) plus up to 3 lines either side within an 800-character budget.
- Never fails a suggestion: no `rg`, no vault or no terms gives no snippets.

**`Trigger`** (`QuestionTrigger`):
- Auto: works on the other side's text deltas (`Others`, or `Room` in
  mic-only mode), kept as a rolling tail of recent text. The latest
  completed sentence ending in `?` is the candidate. A question word at the
  start is **not** enough on its own: those words (is, do, can, when…) are
  too common in ordinary lines.
- The candidate fires after 2 s with no further other-side text, so a
  multi-sentence question fires once, after it ends. The timer ticks every
  0.5 s in the run loop's common modes, so it keeps firing while a menu,
  open panel or window resize is active.
- **Revisions.** WLK rewrites text in place; a revision replaces the tail's
  last characters. The candidate is recomputed after every delta, so a
  revision that removes the `?` cancels it.
- **Fires once.** After firing, a question is not fired again, including
  when WLK later revises it; only a `?` that ends a sentence starting after
  it can fire. A new recording resets the trigger.
- Manual: global hotkey (default ⌃⌥Space, configurable; ⌥⌘Space is macOS's
  Finder search) registered with Carbon `RegisterEventHotKey`, which needs no
  Accessibility permission. Plus a **Suggest** button. A hotkey that cannot
  be parsed or registered is reported in the window.

**`Suggester`** (actor):
- At most one in-flight call. While a call runs, further **auto** triggers
  collapse into a single pending one (the latest) that starts when it
  finishes. The request is built when a call **starts**, not when it is
  triggered, so a queued call uses the then-current transcript, context and
  vault.
- A **manual** trigger pre-empts: it cancels the running process, drops the
  pending auto trigger and runs immediately. A pre-empted call is not
  reported as a failure.
- A new recording (a `started` event for another folder) and app quit cancel
  the running call and drop the pending one; on quit the app waits up to 1 s
  for `claude` to be killed.
- Prompt = system prompt (role, output contract, "only use what the notes
  and conversation support; say so when unsure") + context prompt + context
  folder notes + vault snippets (a context note that search also found is
  shown once, in full) + the last `transcriptWindowSeconds` (default 300) of
  transcript, You/Others labelled + what triggered the call.
- `claude -p` runs with: `--model <suggestionModel>` (default `sonnet`),
  `--setting-sources project` from a fresh temp working directory (so no
  user settings, hooks or plugins apply), `--strict-mcp-config` (no MCP),
  `--tools ""` (no tools), `--no-session-persistence`, and the system prompt
  via `--system-prompt`. The input goes on stdin. Timeout 30 s.
- Output contract: a single JSON object
  `{"answers":[string], "questions":[string], "facts":[{"text":string,"note":string|null}]}`,
  0–3 items each. The parser takes the first balanced `{…}` with a suggestion
  key and accepts items as strings or `{"text": …}` objects. **A fact's
  `note` becomes a link only if it is one of the notes the model was shown**
  (context notes and vault snippets; a missing `.md` is tolerated);
  otherwise the fact is shown without a link. If parsing fails, the raw text
  is shown in the Answers card.
- Every result is appended to `suggestions.md` in the current recording's
  folder, including results that arrive after Stop (the last questions still
  belong to that call); a new recording replaces the folder. Format:

  ```markdown
  # Suggestions

  ## [00:02:05] Q: How big is the cluster?

  **Answers**
  - Three brokers.

  **Ask**
  - Who owns it?

  **Facts**
  - Kafka 3.6 ([[Tech/kafka]])
  ```

  The time is when the trigger fired, relative to the recording start; the
  heading names the trigger (`Q: <question>` or `manual`). Empty sections
  are omitted, each item is kept on one line, and a linked fact carries an
  Obsidian wikilink. Appends are safe against concurrent writers and never
  affect the UI.
- **Journal:** `SuggestionJournal` appends every call that finished or
  failed (a cancelled one is skipped) to
  `~/Library/Application Support/brain-aid/journal/YYYY-MM-DD.jsonl`, one
  JSON object per line, with or without a recording: trigger and question,
  context folder, prompt, model, wait and call seconds, the transcript the
  model saw, the notes shown, what was shown and the raw output, or the
  error. `Suggester`'s `onRun` reports each call. File → Show Suggestion
  Journal opens the folder.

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
- **Left:** transcript, as turns labelled You/Others, each with its time
  mark (`Timeline.mark`: `mm:ss`, `h:mm:ss` from one hour): WLK lines (which can
  run for minutes) are split into sentences and interleaved across tracks by
  time (`Timeline.turns`). Text grows in place as WLK revises it; there is no
  separate partial styling in stage 2. An explicit **Follow** toggle keeps the view scrolled
  to the newest turn (SwiftUI on macOS 14 cannot reliably read the scroll
  position, so "unless the user has scrolled up" is not detected).
- **Right:** a feed of suggestions, newest on top (`SuggestionPanel.entries`,
  capped at 100); a new recording clears it. Each card shows its time mark
  (when the trigger fired, relative to the recording start, as in the log;
  the clock time if there is no recording), the trigger, then answers or
  questions (never both: `Suggestion.oneKind(for:)`: a detected question keeps
  answers only; a manual request keeps answers if any, else questions), then
  the facts. The prompt asks for the same. Above the feed: a spinner and
  "Thinking…" while a call runs, a failure line, and a **Suggest** button.
  With Follow on, the feed scrolls to each new card.
  Clicking an answer, a question or an unlinked fact copies it. Clicking a
  linked fact opens `obsidian://open?vault=<name>&file=<path>` (vault notes)
  or the file in its default app (context notes outside the vault).
- **Context… sheet:** vault picker (Obsidian's vaults), folder field
  (vault-relative or absolute) with Choose…, prompt editor, source switches (Context folder, Vault search; saved per recent context
  as `useFolder` / `useVault`, default on; a source switched off is left out
  of the request, and the journal records `sources`), recent contexts (each
  with × to remove it), Clear (no context folder),
  note count and size, and the cap warning.
- The window opens at 900×450 by default.

### Configuration

`~/Library/Application Support/brain-aid/config.json`. Every key is
optional:

| Key | Default | Meaning |
| --- | --- | --- |
| `wlkBinary` | `~/.local/bin/wlk` | WhisperLiveKit executable |
| `wlkModel` | `small.en` | Whisper model |
| `wlkBackend` | `mlx-whisper` | WLK backend |
| `wlkPort` | `8765` | WLK port (127.0.0.1) |
| `recorderSupportDir` | `~/Library/Application Support/hearingaid` | hearingaid's sockets |
| `vaultPath` | null | Obsidian vault; null → the vault open in Obsidian, else the most recently used one (from `~/Library/Application Support/obsidian/obsidian.json`) |
| `claudeBinary` | `~/.local/bin/claude` | `claude` executable |
| `rgBinary` | `/opt/homebrew/bin/rg` | ripgrep, absolute (an app launched from Finder has no Homebrew `PATH`) |
| `suggestionModel` | `sonnet` | model for `claude -p` |
| `contextCapBytes` | `60000` | context-folder text cap |
| `transcriptWindowSeconds` | `300` | transcript sent with each call |
| `hotkey` | `ctrl+opt+space` | modifiers (`ctrl`, `opt`/`alt`, `cmd`, `shift`) + a letter, digit, `space`, `return` or `tab` |
| `recentContexts` | `[]` | `[{"folder", "prompt"}]`, written by the app |

The vault name used in `obsidian://` links is the vault's folder name.
Applying a context saves `vaultPath` and `recentContexts`.

**Config safety.** Each key is decoded on its own: a missing or wrongly
typed key falls back to its default without resetting the others, and one
bad `recentContexts` entry is dropped, not the list. An empty file counts as
missing. A file that is not a JSON object is reported in the window, the app
runs on defaults, and the file is never overwritten. Saving re-reads the
file first (so edits made while the app runs survive), keeps keys this
version does not know, and writes atomically.

## Error handling

| Failure | Behaviour |
| --- | --- |
| hearingaid daemon not running/installed | Banner "recorder unavailable"; Start disabled; reconnect loop |
| `wlk` missing / fails to start | Banner with log path; transcript pane empty; recording still works (batch transcript unaffected) |
| WebSocket drops mid-call | Reconnect; audio during the gap is lost from the live view only |
| WLK keeps closing sessions without transcribing | After 3 such drops in a row on a track, a banner points to the WLK log |
| Slow consumer | Daemon drops oldest audio for that subscriber; capture never blocks |
| `claude` missing / fails / times out (30 s) | Cards keep the last suggestion and show the error; next trigger retries |
| Vault search timeout | Use the matches rg printed so far (possibly none) |
| `rg` missing | Suggest without vault snippets |
| Context folder unreadable, or the vault root | Message in the window; the folder is not remembered |
| `config.json` unparsable | Message in the window; defaults used; the file is not overwritten |
| Hotkey unparsable or taken | Message in the window; the Suggest button still works |

## Privacy

Audio and transcription stay local. Suggestion calls send the transcript
window, context-folder notes and vault snippets (at most 5, each a few lines)
to Anthropic via `claude -p`, run with no tools, MCP servers or hooks: the
same exposure hearingaid summaries already have. Audio and the vault as a
whole are never sent.

## Testing

Unit (BrainAidTests): audio frame decoder; WLK message parser
(full-mode `lines` replace, partial buffer, `ready_to_stop`); timeline merge
across tracks; question detector + debounce (injected clock); vault query
term extraction and scoring (fixture vault); context loading with cap;
prompt builder; suggestion JSON parsing (clean, fenced, garbage); suggester
policy (collapse, pre-empt, cancel) with a gated fake runner; `claude`
runner flags, timeout and cancellation with a fake binary; config per-key
decoding and safe saving; Obsidian vault list; hotkey parsing;
`suggestions.md` format and concurrent appends.

Integration (manual script): stream a recorded wav into a fake `audio.sock`
server → real `wlk` → check transcript lines appear; then one real
`claude -p` suggestion against a fixture vault.

## Build order

1. hearingaid: `LiveTap` + `AudioBroadcaster` + `audio.sock`, with its own
   spec and plan in the recorder repo.
2. brain-aid: `RecorderLink`, `WLKService`, `LiveTranscriber`, transcript UI
   (usable as a live-transcript app on its own).
3. `ContextStore`, `VaultSearch`, `Trigger`, `Suggester`, suggestion cards.

## Later

Persistent `claude -p --input-format stream-json` session to cut cold-start
latency; per-person diarization via `wlk --diarization` on the `others`
track.
