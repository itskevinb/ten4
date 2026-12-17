# Ten4

Push-to-talk dictation with on-device speech-to-text, plus a voice front end for
[Claude Code](https://claude.com/claude-code). Menu-bar app for macOS, tray app for Windows.

- **Dictation:** hold a key, talk, let go: the text is pasted where your cursor is. Speech-to-text runs
  locally (NVIDIA's Parakeet TDT models: on the Neural Engine via [FluidAudio](https://github.com/FluidInference/FluidAudio)
  on macOS; sherpa-onnx on the CPU or OpenVINO on an Intel NPU on Windows). Spoken numbers become digits
  ("fifty percent" → 50%, "at four thirty" → 4:30) and "comma", "question mark" etc. become punctuation.
  Filler sounds ("um", "uh", "er") are left out of what's pasted; "like", "so" and "you know" stay.
- **Ask Claude:** a second hotkey (macOS) or "Hey Claude, …" (both platforms) sends the request to the Claude Code CLI
  (`claude -p`) running on your machine, with your own Claude Code settings and connectors, and shows the
  reply in a small floating panel.
- **Optional Home Assistant (macOS):** simple light commands ("turn off the office lights", "set the living
  room to 40%") go straight to Home Assistant's REST API without Claude.

The Windows version lives in [`windows/`](windows/README.md) and has its own README.

## macOS

Requires macOS 14+, Apple Silicon, Xcode / Swift 6 toolchain.

```sh
swift build -c release          # binary at .build/release/Ten4
sh scripts/build.sh             # builds Ten4.app, signs it, installs it to ~/Applications and relaunches it
```

`scripts/build.sh` signs with `SIGN_ID` if you set it (a name or SHA-1 from `security find-identity -v -p codesigning`);
otherwise with the identity that signed the installed `~/Applications/Ten4.app`, otherwise with your only "Apple
Development" identity (with several it lists them and stops: set `SIGN_ID`). A stable signing identity keeps the
Microphone and Accessibility permissions across rebuilds; an ad-hoc build (`SIGN_ID=-`) works but macOS asks again
after every rebuild. On first launch, grant Microphone and Accessibility (used to paste and to read
the hotkeys). Ten4 loads cached speech models offline. New downloads use pinned Hugging Face revisions and are checked in a separate folder before installation.

- **Hold fn**: dictate into the focused app. **fn+Shift** (or add Shift while holding fn): lock, so it keeps
  listening after you let go; it stops after 2.5 s of quiet or at the next fn press.
- **Hold left ⌃⌥**: ask Claude. Double-tap for hands-free.
- Menu → output mode: **Local only** (paste the on-device text), **Claude polish** (Claude cleans up the text
  first, ~2 s, in dictation order), **Compare** (paste local, log Claude's version for the comparison report).
- Open settings from **Open Ten4…** in the menu. Reopen it there after restarting the app to authorize the tab.
  Use Open config… / Reload config after editing the file. If it cannot be read, Ten4 warns you and keeps
  your last valid settings or Local defaults. An unreadable file leaves Launch at login alone.
  Fix the file and reload before saving again. The menu link works once for one minute. History
  starts with the latest 2,000 entries. Loading older entries extends search and statistics.

Ten4 checks the app, window and focused control before sending paste. Where a control or window is
unavailable it uses the remaining identifiers. A redrawn or generic control in the same window
doesn't block dictation. A switch between live text fields leaves the result on the clipboard.
If both focus sources report only the login screen or Notification Centre at paste time,
Ten4 leaves the result on the clipboard. Use **Copy last result** to recover a failed paste. A sent keyboard shortcut cannot confirm insertion.

Local mode keeps ordinary dictation on device. The Ask Claude hotkey and spoken trigger still work.
Turn on **Disable spoken trigger** to dictate greetings literally. Misheard names only work after
“hey”, “hay”, “hate” or “heh”. The real “Claude” also works with “hi”, “okay”, “ok” and “yo”.

For “Hey Claude, rewrite this”, highlight text before speaking. Ten4 reads the selection through
Accessibility when recording starts. It includes the text only for requests that refer to it, such
as “explain this” or “fix the typos”. “Fix it” and “clean up my notes” use
a highlight if present and run normally without one. Naming a specific note lets Claude use
the highlight as context but prevents it from replacing the highlight. With a selection
visible to Accessibility, “what is this” asks about the text. Otherwise it asks what’s playing.
The panel shows when text is sent. Unrelated questions like
“what’s on my calendar this afternoon?” work as usual, even with a long selection.

If Accessibility cannot supply a selection, Ten4 may try Copy after recognition in the same app
and window. Leave the text highlighted until the edit arrives. If no text can be read, edits such as “rewrite this” and explicit
selection requests stop. Other questions run normally. A selection over 20,000 characters
stops a request that would include it. Selected requests start without tools.
A floating panel asks before allowing tools for that request. It cancels after one minute.
To answer by keyboard, navigate to Ten4 in the menu bar and choose **Allow tools once with
selected text** or **Cancel Claude request**.
You can keep dictating or say “Hey Claude, stop” while it’s open. Only a recognised spoken edit
can replace text. Ten4 checks the control, range and text again, or repeats Copy for a selection
read that way. If verification fails, or an edit was suggested without clear edit intent, the
result stays on the clipboard. Typing during verification cancels replacement. If you copy
something else during verification, use **Copy last result** to recover the edit. After a Copy
timeout, Ten4 watches for late non-empty text for about two seconds to restore the previous
clipboard. It stops watching on new input or another paste. A clipboard clear stays cleared.

If the microphone changes sample rate during recording, Ten4 converts each segment to 16 kHz
and joins them. On both platforms, spoken “ten four” becomes “10-4” even in a sentence, except
in times like “at ten four” and ages like “ten four year olds” (10 four-year-olds).
The digits “104” and “10 4” count only as standalone dictations.

For "Ask Claude" and Claude polish, install [Claude Code](https://docs.claude.com/en/docs/claude-code/setup) and
sign in once in a terminal. Ten4 runs it with whatever account the CLI is signed into; it strips API-key and
provider environment variables from the child process so a key exported in your shell doesn't switch it to
API billing.

### Configuration

`~/Library/Application Support/Ten4/config.json` (written on first launch; every key is optional):

| Key | Default | Meaning |
|---|---|---|
| `outputMode` | `local` | `local`, `claude` or `compare`. Existing files without this key retain Compare |
| `disableWake` | `false` | Ignore the spoken trigger |
| `keepFailedAudio` | `false` | Keep the latest failed recording, including Ask Claude, in `last-failed.wav` |
| `historyDays` | `0` | Keep history indefinitely. A positive day count enables expiry at startup and daily |
| `speechModel` | `parakeet-v2` | `parakeet-v2`, `parakeet-v3`, `parakeet-ultra`, `phonon-2`, `parakeet-110m` |
| `preferredMic` | `""` | part of an input device's name; empty = the system default input |
| `claudePath` | `~/.local/bin/claude` | the Claude Code CLI |
| `polishModel`, `quickModel`, `agentModel` | `sonnet`, `haiku`, CLI default | models for polish, the quick agent tier and the full agent tier |
| `agentPermissionMode` | `auto` | Claude Code permission mode for voice requests |
| `replacements` | a few examples | whole-word, case-insensitive fixes applied to the local text, e.g. `{"cloud code": "Claude Code"}` |
| `removeFillers` | `true` | leave filler sounds out of pasted dictation (requests to Claude keep them) |
| `fillerWords` | `["um", "uh", "er", "erm", "hm", "hmm", "mm", "mhm"]` | whole words, any case; stretched ("ummm") and stuttered ("u-um") spellings match too. Words in capitals ("ER") and units after a number ("5 mm") are left alone |
| `vocabulary` | `["Claude", "Claude Code", "Home Assistant"]` | spellings the Claude polish should prefer (names, products) |
| `silenceStopSeconds` | `2.5` | hands-free recordings stop after this much quiet; 0 = off |
| `sounds` | `false` | start/stop sounds |
| `homeAssistantURL` | `""` | e.g. `http://homeassistant.local:8123`; empty = Home Assistant features off |
| `homeAssistantTokenFile` | `~/.config/ten4/ha-token` | file holding a Home Assistant long-lived access token (keep it `chmod 600`) |
| `maxColorTempKelvin` | `3500` | colour temperatures Ten4 sends to Home Assistant are capped here (warm light); 0 = no cap |

Ten4 stores plaintext dictations, requests, replies and errors in the private app support folder
(`log.jsonl`). Open comparison report creates `report.html` there. **Delete history…** removes
the log, report and saved audio. Enabling expiry clears the report so it can be rebuilt from retained
entries. The settings page loads recent entries first. Search and statistics cover the loaded pages.

### Home Assistant

With `homeAssistantURL` set, light commands Ten4 can match exactly (on/off, brightness, colour, warm/cool white
for a light, a room (area) or a light within a room) run straight against Home Assistant. Anything else goes to
Claude. Ten4's loopback proxy adds the Home Assistant token to outbound requests. It grants the agent
a separate per-launch credential through its environment. The settings page uses its own credential.
Reload config to change or disable the connection. Decimal levels skip the direct command path.

### Offline checks

Run `swift test -j 4`, `dotnet run --project windows/Check -- test` and `node scripts/check-web.mjs`
from the repository root. They use synthetic inputs and temporary files.

### Testing without the mic

```sh
.build/release/Ten4 --transcribe file.wav [--polish]       # transcribe a WAV (and optionally polish it)
.build/release/Ten4 --ha-match "turn off the office lights"  # what the Home Assistant path would do; no service calls
.build/release/Ten4 --dictation "so, um, the plan"           # what a local dictation of a phrase pastes
.build/release/Ten4 --check-phrases test-phrases/fillers.tsv # shared phrase list; Windows' `check test` runs it too
```

## Windows

See [`windows/README.md`](windows/README.md). Short version: `dotnet publish` from `windows/App`, or
`sh scripts/package-windows.sh` to build the release zip (runs on macOS too).

## License

MIT, see [`LICENSE`](LICENSE). Third-party components, icons and speech models are listed in
[`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md).
