# Ten4

Push-to-talk dictation with on-device speech-to-text, plus a voice front end for
[Claude Code](https://claude.com/claude-code). Menu-bar app for macOS, tray app for Windows.

- **Dictation:** hold a key, talk, let go: the text is pasted where your cursor is. Speech-to-text runs
  locally (NVIDIA's Parakeet TDT models: on the Neural Engine via [FluidAudio](https://github.com/FluidInference/FluidAudio)
  on macOS; sherpa-onnx on the CPU or OpenVINO on an Intel NPU on Windows). Spoken numbers become digits
  ("fifty percent" → 50%, "at four thirty" → 4:30) and "comma", "question mark" etc. become punctuation.
  Filler sounds ("um", "uh", "er") are left out of what's pasted; "like", "so" and "you know" stay.
- **Ask Claude:** a second hotkey (macOS) or "Hey Claude, …" (Windows) sends the request to the Claude Code CLI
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
the hotkeys). The speech model downloads from Hugging Face on first use.

- **Hold fn**: dictate into the focused app. **fn+Shift** (or add Shift while holding fn): lock, so it keeps
  listening after you let go; it stops after 2.5 s of quiet or at the next fn press.
- **Hold left ⌃⌥**: ask Claude. Double-tap for hands-free.
- Menu → output mode: **Local only** (paste the on-device text), **Claude polish** (Claude cleans up the text
  first, ~2 s), **Compare** (paste local, log Claude's version for the comparison report).
- Settings page: menu → Open Ten4… (served on `http://127.0.0.1:47823/`). Menu → Open config… / Reload config for the file below.

For "Ask Claude" and Claude polish, install [Claude Code](https://docs.claude.com/en/docs/claude-code/setup) and
sign in once in a terminal. Ten4 runs it with whatever account the CLI is signed into; it strips API-key and
provider environment variables from the child process so a key exported in your shell doesn't switch it to
API billing.

### Configuration

`~/Library/Application Support/Ten4/config.json` (written on first launch; every key is optional):

| Key | Default | Meaning |
|---|---|---|
| `outputMode` | `compare` | `local`, `claude` or `compare` |
| `speechModel` | `parakeet-v2` | `parakeet-v2`, `parakeet-v3`, `parakeet-ultra`, `phonon-2`, `parakeet-110m` |
| `preferredMic` | `""` | part of an input device's name; empty = the system default input |
| `claudePath` | `~/.local/bin/claude` | the Claude Code CLI |
| `polishModel`, `quickModel`, `agentModel` | `sonnet`, `haiku`, CLI default | models for polish, the quick agent tier and the full agent tier |
| `agentPermissionMode` | `auto` | Claude Code permission mode for voice requests |
| `replacements` | a few examples | whole-word, case-insensitive fixes applied to the local text, e.g. `{"cloud code": "Claude Code"}` |
| `removeFillers` | `true` | leave filler sounds out of pasted dictation (requests to Claude keep them) |
| `fillerWords` | `["um", "uh", "er", "erm", "ah", "hm", "hmm", "mm", "mhm"]` | whole words, any case; stretched ("ummm") and stuttered ("u-um") spellings match too. Words in capitals ("ER") and units after a number ("5 mm") are left alone |
| `vocabulary` | `["Claude", "Claude Code", "Home Assistant"]` | spellings the Claude polish should prefer (names, products) |
| `silenceStopSeconds` | `2.5` | hands-free recordings stop after this much quiet; 0 = off |
| `sounds` | `false` | start/stop sounds |
| `homeAssistantURL` | `""` | e.g. `http://homeassistant.local:8123`; empty = Home Assistant features off |
| `homeAssistantTokenFile` | `~/.config/ten4/ha-token` | file holding a Home Assistant long-lived access token (keep it `chmod 600`) |
| `maxColorTempKelvin` | `3500` | colour temperatures Ten4 sends to Home Assistant are capped here (warm light); 0 = no cap |

Every dictation is logged to `~/Library/Application Support/Ten4/log.jsonl` on your Mac (menu → Open comparison
report builds a page from it). Nothing is sent anywhere except to Claude Code when you use polish or Ask Claude,
and to your Home Assistant when configured.

### Home Assistant

With `homeAssistantURL` set, light commands Ten4 can match exactly (on/off, brightness, colour, warm/cool white
for a light, a room (area) or a light within a room) run straight against Home Assistant. Anything else goes to
Claude, which reaches Home Assistant only through Ten4's loopback proxy at `http://127.0.0.1:47823/api/ha/`
(`GET states?domain=&q=`, `GET states/<entity_id>`, `POST services/<domain>/<service>`, `POST template`; every call
needs the header `X-Ten4: 1`). Ten4 adds the token itself, so Claude never sees it. The proxy is bound to
127.0.0.1 and refuses browser pages (Host check plus a custom header that needs a CORS preflight, which is never
answered), but any process running as you can use it.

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
