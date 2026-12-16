# Brain Aid

A floating macOS window that shows a near-realtime "You" / "Others" transcript of your current call, and suggests answers, follow-up questions and facts from your notes. Audio comes from hearingaid via its `audio.sock` live stream. Transcription runs locally in a WhisperLiveKit (WLK) server that the app launches and supervises itself. Suggestions come from `claude -p`, grounded in a context folder and your Obsidian vault.

Status: stage 2 (live transcript) is built and working. Stage 3 (suggestions) is built and unit-tested; the smoke test against real `claude` and the end-to-end check with a recording are still pending (`docs/superpowers/plans/2026-12-08-suggestions.md`, Tasks 12–13).

Verified end to end with real hearingaid in mic-only mode, and with the fake recorder on two tracks (transcript lag median ~1.9 s, p90 ~2.9 s with `small.en`).

## Requirements

- macOS 14.4+, Swift 6 toolchain (Command Line Tools are enough).
- hearingaid with `audio.sock` support (recorder repo, master).
- WhisperLiveKit 0.2.28 at `~/.local/bin/wlk`:

  ```
  uv tool install --python 3.12 "whisperlivekit[mlx-whisper]"
  ```

- For suggestions: Claude Code's `claude` CLI at `~/.local/bin/claude` (signed in), and ripgrep at `/opt/homebrew/bin/rg` (`brew install ripgrep`). Without `rg` suggestions still work, without vault snippets.

## Build and run

```
scripts/make-app.sh      # builds and ad hoc signs dist/BrainAid.app
scripts/make-icon.sh     # redraws Resources/AppIcon.icns (only after editing make-icon.swift)
open dist/BrainAid.app
```

The window floats above other apps, including full-screen ones, on every Space. The header shows a WLK status dot (green ready, yellow starting, red failed), the recorder state, Start / Mic only / Stop buttons (sent to hearingaid's control socket) and a Follow checkbox that auto-scrolls to the newest text.

The app starts WLK itself:

```
wlk --backend mlx-whisper --model small.en --language en --pcm-input --host 127.0.0.1 --port 8765
```

It restarts WLK with backoff if it dies and stops it on quit. The child's pid is kept in `~/Library/Application Support/brain-aid/wlk.pid`: if the app was killed without quitting, the next launch terminates the leftover `wlk` and starts a fresh one. A WLK server the app did not start (for example one you run by hand on the same port) is used as-is and checked every 5 s; if it stops answering, the app starts its own.

hearingaid handles one control command at a time, and `stop` only replies once its post-processing (whisper) is done, which can take minutes. The app therefore waits for every reply: while a command is out, the header says "waiting for hearingaid…" and the buttons are disabled. After any stop, including one issued outside the app (for example `hearingaid stop` in a terminal), the header shows "transcribing last call…" until hearingaid answers a `status` request, then "idle".

## Suggestions

The right side of the window is a feed of suggestions, newest on top. Earlier ones stay below it; a new recording clears the feed. Each card shows its time mark and what triggered it (`Q: <question>` or `manual`), then one of:

- **Answers**: what you could say in reply to the question just asked. A detected question always gets answers.
- **Ask**: follow-up questions that serve your goal. A manual request (Suggest or the hotkey) gets answers if the other side's latest turn is waiting for a reply, and questions to ask otherwise. Never both.

Below that come up to three facts from your notes that matter right now, in grey.

Time marks, in the feed and in the transcript, count from the start of the recording (`mm:ss`, or `h:mm:ss` after an hour). Before any recording, a suggestion shows the clock time instead. With **Follow** on, the feed scrolls to each new card.

Click an answer, a question or a fact without a link to copy it. A fact with a link (underlined) opens its note: in Obsidian for a vault note, in the default app for a note from a context folder outside the vault. A fact only links to a note the model was actually shown. While the next suggestion is being prepared, the header says "Thinking…".

### Choosing a context

Click **Context…**:

- **Vault**: one of the vaults Obsidian knows. By default, the one open in Obsidian, else the most recently used one; `vaultPath` in the config overrides that.
- **Folder**: the notes for this conversation, sent in full when they add up to at most `contextCapBytes`. A larger folder is searched for each question instead: the call lists every note and adds the up to 10 best matches, sent whole while they fit in `contextCapBytes`, the rest as excerpts. It can be anywhere on disk. Inside the vault, it holds `.md` notes, is stored vault-relative and is left out of vault search, since it is sent or searched on its own. Outside the vault, `.md`, `.markdown` and `.txt` files are read, and build and dependency folders (`node_modules`, `build`, `dist`, …) are skipped. The vault root itself is refused: the vault is searched anyway.
- **Use**: which sources suggestions draw on during the call. **Context folder** sends or searches the folder; **Vault search** adds related notes from the vault. Untick Vault search to answer only from the folder (for example a Q&A on one scenario's materials). With the folder unticked, its notes are not sent, and if it is inside the vault, vault search no longer skips it. With both off, suggestions use only the prompt and the transcript. The switches are saved with each recent context, and the header of the suggestion feed shows what is in use ("Context: A + vault").
- **Prompt**: what you want from the conversation. A `_prompt.md` at the folder's root fills an empty prompt.

**Apply** loads the folder and remembers it under **Recent** (up to five). The most recent context is loaded again at launch. The **×** next to a recent folder removes it from the list (the context in use stays until you apply another). **Clear** empties the folder and prompt: Apply then leaves no context folder, so suggestions use only the vault.

### When suggestions run

- **Automatically**, when the other side finishes a sentence ending in `?` and then stays quiet for 2 s. A question needs at least two words, so a stray `?` or a lone "Right?" is ignored. A question fires once, even when the transcriber later revises it.
- **On demand**, with the global hotkey ⌃⌥Space (no Accessibility permission needed; change it with `hotkey`) or the **Suggest** button. A manual request cancels a running one and runs at once.

One call runs at a time. Questions asked meanwhile collapse into one follow-up call, built from the transcript as it is when that call starts. Each call takes the last `transcriptWindowSeconds` of the transcript, the context notes, and up to 5 snippets from the vault found by ripgrep with words from the last few lines (rarest first). A new recording or quitting the app cancels a running call.

### suggestions.md

Every suggestion is appended to `suggestions.md` in the recording's folder, next to hearingaid's files, under a heading with the time since the recording started and the trigger (`Q: <question>` or `manual`). Linked facts carry an Obsidian `[[wikilink]]`. Suggestions that arrive after Stop still go to that recording.


### Suggestion journal

Every suggestion call is also appended to `~/Library/Application Support/brain-aid/journal/YYYY-MM-DD.jsonl`, one JSON object per line, whether or not a recording is running. **File → Show Suggestion Journal** opens the folder. A call cancelled by a newer Suggest is not logged; a failed one is, with its `error`. Each line holds:

- `time` (when the trigger fired), `elapsed` (seconds since the current or last recording started) and `recordingFolder`;
- `trigger` (`question` or `manual`) and `question`;
- `contextFolder`, `contextPrompt` and `model`;
- `waitSeconds` (queued behind another call) and `callSeconds` (search plus `claude`);
- `transcript`: the conversation the model saw;
- `notesShown`: notes whose text the model saw;
- `answers`, `questions` and `facts` as shown, and `output`, the model's raw reply.

For example, `jq -r 'select(.trigger=="question") | [.elapsed, .question, .answers[0]] | @tsv' journal/2026-12-08.jsonl`.

## Configuration

Optional file: `~/Library/Application Support/brain-aid/config.json`. Every key is optional; a missing or empty file gives the defaults. Each key falls back to its default on its own, so one wrong value does not reset the others. A file that is not a JSON object is reported in the window, the app runs on defaults, and it never overwrites that file. The app writes `vaultPath` and `recentContexts` when you apply a context, keeping any other keys. The app was called Teleprompter: on first launch it moves an existing `~/Library/Application Support/teleprompter` folder to `brain-aid`, so your config and recent contexts carry over.

| Key | Default | Meaning |
| --- | --- | --- |
| `wlkBinary` | `~/.local/bin/wlk` | WhisperLiveKit executable |
| `wlkModel` | `small.en` | Whisper model |
| `wlkBackend` | `mlx-whisper` | WLK backend |
| `wlkPort` | `8765` | WLK port (bound to 127.0.0.1) |
| `recorderSupportDir` | `~/Library/Application Support/hearingaid` | Folder holding hearingaid's `audio.sock` and `hearingaidd.sock` |
| `vaultPath` | none | Obsidian vault. Unset: the vault open in Obsidian, else the most recently used one |
| `claudeBinary` | `~/.local/bin/claude` | `claude` CLI |
| `rgBinary` | `/opt/homebrew/bin/rg` | ripgrep (absolute: an app started from Finder has no Homebrew `PATH`) |
| `suggestionModel` | `sonnet` | Model for suggestions |
| `contextCapBytes` | `60000` | Largest context folder sent whole; bigger ones are searched, and their best matches sent whole up to this size |
| `transcriptWindowSeconds` | `300` | How much recent transcript is sent per call |
| `hotkey` | `ctrl+opt+space` | Suggest hotkey: modifiers (`ctrl`, `opt`, `cmd`, `shift`) + a letter, digit, `space`, `return` or `tab` |
| `recentContexts` | `[]` | Recent folder and prompt pairs, written by the app |

## Development with the fake recorder

`scripts/fake-recorder.py` serves a finished hearingaid recording over an `audio.sock`-compatible socket at real-time pace, so no live call is needed. It needs `ffmpeg`.

```
scripts/fake-recorder.py <recording-folder> [--dir /tmp/fake-hearingaid] [--seconds 300]
```

Then set `"recorderSupportDir": "/tmp/fake-hearingaid"` in the config and launch the app. The fake has no control socket, so Start/Stop buttons will report an error, and after its `stopped` event the header stays on "transcribing last call…" until the fake drops the connection.

## Tests

```
swift run BrainAidTests
```

A dependency-free runner. The opt-in integration run needs `wlk` running on the configured port and the fake recorder serving `/tmp/fake-hearingaid/audio.sock`:

```
BRAINAID_INTEGRATION=1 swift run BrainAidTests
```

Optional env vars: `BRAINAID_INTEGRATION_SECONDS` (default 25) and `BRAINAID_INTEGRATION_DUMP=<file>` to write the final transcript.

## Privacy

Audio and transcription stay on this machine: audio goes from hearingaid over a local Unix socket to WLK on 127.0.0.1.

Suggestions do send data to Anthropic, through `claude -p`: the transcript window (`transcriptWindowSeconds`, 5 minutes by default), the context folder's notes (whole up to `contextCapBytes`, else their paths and the best-matching notes within that size), your prompt, and up to 5 short vault snippets. `claude` runs with no tools, no MCP servers and none of your hooks or plugins. Audio and the vault as a whole are never sent. Automatic suggestions run whenever the other side asks a question, so any call the app transcribes can be sent this way.

## More

Design: `docs/superpowers/specs/2026-12-08-brain-aid-design.md`. Plans: `docs/superpowers/plans/`.
