# Ten4 for Windows

Push-to-talk dictation for Windows, ported from the Mac app (same speech model, same spoken-number and
punctuation rules), plus "Hey Claude" through the Claude Code CLI on whatever account it's logged into.
No Home Assistant or Spotify control on Windows yet.

## Use

- **Hold Right Ctrl, talk, let go.** The text is pasted where your cursor is.
  Right Ctrl still works as Ctrl: press another key while holding it (Ctrl+C…) and the recording is dropped.
- **"Hey Claude, …"** at the start of a dictation sends the rest to Claude instead of pasting it. The reply
  shows in the panel above the taskbar; click the panel to copy the reply. "Hey Claude, stop" cancels,
  as does the tray menu.
- **Tray → Disable spoken trigger** keeps spoken greetings in dictation. By default the trigger
  accepts misheard names only with “hey”, “hay”, “hate” or “heh”. “Claude” still accepts all greetings.
- If the foreground app, window or identifiable control changed, the result stays on the clipboard.
  Ten4 retries a missing foreground window during recording and briefly before paste. If either
  window is still unknown, it leaves the result on the clipboard.
  **Copy last result** retries copying after a failed paste. A sent shortcut cannot confirm insertion.
  If a press comes while the previous recording is stopping, the panel asks you to try again.
- **Tray → Speech model** picks the model (Parakeet v2, v3, Ultra) and where it runs (auto, NPU, Intel GPU,
  CPU), and shows what's actually running. The old model keeps working until the new one has loaded.
- Spoken numbers become digits ("four" → 4, "fifty percent" → 50%, "at four thirty" → 4:30, "forty
  dollars" → $40); "comma", "question mark", "exclamation point", "full stop" and sentence-end "period"
  become punctuation. Filler sounds ("um", "uh", "er") are left out of what's pasted (tray → Remove filler
  words); "Hey Claude" requests keep them.

## Install

1. Unzip `Ten4-windows-x64.zip` somewhere permanent, e.g. `%LOCALAPPDATA%\Programs\Ten4`.
2. Run `Ten4.exe`. It's unsigned, so SmartScreen may say "Windows protected your PC": More info → Run anyway.
3. First run downloads the speech model into `%LOCALAPPDATA%\Ten4\models`: on a PC with an Intel NPU that's
   FluidInference's OpenVINO build of Parakeet v2 (≈1.2 GB, HuggingFace), otherwise sherpa-onnx's int8 build
   (≈460 MB, GitHub releases). If the download is blocked, copy the unpacked folder there by hand.
   A stalled transfer times out after two minutes without data. Retry to reuse verified files and
   clear interrupted staging for that model. A CPU load error triggers repair only after a checksum
   mismatch. Ten4 rotates one .incomplete backup per model. For older archives with no recorded
   checksums, a load error alone leaves the existing files in place.
4. For "Hey Claude": install Claude Code (native installer, so `claude.exe` lands in `%USERPROFILE%\.local\bin`),
   run `claude` once in a terminal and sign in with the account you want it to use.
5. Tray menu → **Start with Windows** if you want it at login.

## Settings and files

- `%APPDATA%\Ten4\config.json` (tray → Settings file…): `speechModel` (`parakeet-v2`, `parakeet-v3`,
  `parakeet-ultra`), `speechDevice` (`auto`, `npu`, `gpu`, `cpu`), `agentModel` (null = CLI default),
  `agentPermissionMode` (`auto` by default; use `default` if your plan doesn't have auto mode),
  `replacements` (whole-word fixes, e.g. `"cloud code": "Claude Code"`), `removeFillers` (`true`), `fillerWords`
  (`um`, `uh`, `er`, `erm`, `hm`, `hmm`, `mm`, `mhm`; stretched spellings match too), `claudePath`, `modelsDir` (0.2's `modelDir`
  is read once and converted), `speechThreads` (CPU only). Set `disableWake` to `true` to disable voice requests.
  A key set to `null` means its default. Invalid files are preserved. A warning tells you when defaults
  are in use or a change could only be applied for this session. Restart Ten4 after editing by hand (the tray menu applies its own choices live).
- `%APPDATA%\Ten4\log.jsonl`: one line per dictation or Claude request, with timings and the speech model and
  device that heard it, plus a `"mode":"model"` line each time a model loads (what it runs on, why it fell back).
  History is private to your account and stored in plaintext. Use **Delete history…** to clear it.
  `historyDays` defaults to 0 (keep indefinitely). A positive value expires older entries at startup and daily.
  Failed recordings are never stored.

## Speech models and the NPU

| speechModel | CPU (sherpa-onnx int8) | NPU / Intel GPU (OpenVINO) |
|---|---|---|
| `parakeet-v2` (default) | ≈460 MB | FluidInference IR, fp16, ≈1.2 GB |
| `parakeet-v3` | ≈465 MB | FluidInference IR, fp16, ≈1.2 GB |
| `parakeet-ultra` | community export (leogaudin), ≈670 MB | experimental: only when `npu`/`gpu` is picked by name, ≈1.2 GB |

- `auto` = the NPU when OpenVINO sees one, else the CPU. Ultra stays on the CPU under `auto`: its only ONNX export
  overflows to NaN in fp16 (checked on a Mac), and the NPU computes in fp16.
- On the NPU only the encoder moves; the mel spectrogram, decoder and joint stay on the CPU (tiny, once per token).
  The NPU needs fixed shapes, so audio goes through in 15 s windows that overlap by 2 s; the two windows' tokens
  are lined up across the overlap and spliced where they agree (`check test` covers drift and words on the cut).
- Anything that goes wrong on the NPU/GPU falls back to the same model on the CPU, then to Parakeet v2 on the CPU,
  and says why (tray tooltip, HUD, log). That includes a failure during a dictation after a good load (once; the
  dictation is logged and you say it again). If Ten4 *crashes* while loading on the NPU (a driver fault can't be
  caught), the next start skips that model on that device, or the NPU check itself, until you pick a device in the
  tray menu again. Quitting or shutting Windows down mid-load doesn't count as a crash.
- The first NPU compile takes a minute or two (the HUD says so); the result is cached in
  `%LOCALAPPDATA%\Ten4\models\openvino-cache`.
- Downloads are checked against pinned SHA-256 values and staged before installation. Repaired
  installations preserve the incomplete folder with an `.incomplete-` suffix for manual recovery.
- Needs Intel's NPU driver (Device Manager → Neural processors → Intel(R) AI Boost). "GPU" means Intel graphics;
  OpenVINO can't use an NVIDIA card.

Check where it runs, from PowerShell in the Ten4 folder:

```powershell
.\Ten4.exe --selftest --speech-device npu | Out-Null; type $env:APPDATA\Ten4\selftest.txt
```

`RAN ON: NPU (Intel(R) AI Boost), OpenVINO …` and `fallback: none` (exit code 0) means the encoder ran on the NPU.
`fallback: …` (exit code 3) gives the reason it's on the CPU. Other flags: `--speech-model parakeet-ultra`, a WAV
path (16 kHz mono 16-bit; default is sherpa-onnx's 7 s test clip, fetched once if needed) and an output path.

## Known limits

- OpenVINO's CPU plugin crashes (access violation) compiling models under x64 emulation on Windows on ARM (e.g. in
  a VM on an Apple Silicon Mac), so the OpenVINO path can only be exercised on a real Intel/AMD PC; the sherpa-onnx CPU path is fine there.

- Windows doesn't let a normal app see keys while an **elevated** (Run as administrator) window has focus,
  so Right Ctrl does nothing there.
- Endpoint security software can flag any app with a global keyboard hook (that's how Right Ctrl is detected);
  if Ten4 gets blocked, that's why.
- Selected-text rewrite from the Mac app isn't here yet: reading a selection on Windows means sending
  Ctrl+C, which interrupts a terminal.

## Build

Needs the .NET 10 SDK; builds on Windows, macOS or Linux (the output is always win-x64).

```sh
sh scripts/package-windows.sh                                  # from the repo root: windows/dist/Ten4-windows-x64.zip
cd windows/App && dotnet publish -c Release -o ../dist/Ten4    # or just the self-contained folder
cd windows/Check && dotnet run -- test                         # core checks (run on macOS too)
dotnet run -- numbers "number four"                            # spoken-number rules on one phrase
dotnet run -- pipeline "so, um, the plan"                      # what a dictation pastes (or the Claude request)
dotnet run -- batch ../models/<model dir> wavs.txt             # transcribe 16 kHz WAVs (sherpa-onnx)
dotnet run -- stt --models ../models --speech-model parakeet-ultra --speech-device cpu a.wav @list.txt
dotnet run -- stt --dir ../models/parakeet-tdt-0.6b-v2-ov --static a.wav   # OpenVINO on this CPU, NPU-style windows
```

`Ten4.exe --selftest [--speech-model M] [--speech-device D] [WAV] [output]` loads the model and transcribes one
file with no tray or hotkey (the old `--selftest <model dir> <WAV> <output>` form still works). `check stt --dir`
runs the OpenVINO path on the Mac's CPU (OpenVINO.runtime.macos-arm64); add `--f32` there for x86-like precision,
since an ARM Mac computes in fp16 by default.

## License

MIT (see `LICENSE` in the repository root). The tray icons (`App/Icons/*.ico`) are modified versions of Font
Awesome Free's "walkie-talkie" icon (Copyright 2024 Fonticons, Inc., CC BY 4.0,
https://creativecommons.org/licenses/by/4.0/): rasterized and recolored for the tray states. The zip bundles
third-party runtimes under their own licenses, including Intel's OpenVINO runtime under the Intel OpenVINO
Distribution License; see `THIRD-PARTY-NOTICES.md` and the `licenses` folder.
