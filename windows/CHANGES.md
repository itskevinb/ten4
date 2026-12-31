# Windows 0.5.0 test build

Changes since windows-v0.4, including earlier fixes on main. SOURCE.txt identifies the build commit.

- Capture now isolates each press, waits for driver completion and discards cancelled recordings. The five-minute limit transcribes once. A missed release resets the hook.
- Delivery checks the original app, window and field. Unicode input leaves the clipboard alone. Line breaks and control characters require explicit Copy. Recover withheld text with Copy last result.
- Speech engines remain alive during queued inference. Downloads use verified staging, interrupted transfers recover and repair keeps a backup. Runtime accelerator failures retry the same recording once on the CPU using cached sherpa-onnx files or the existing OpenVINO model on native x64.
- Tray diagnostics distinguish the app version, chosen model, active backend, load state and fallback.
- Optional local app profiles and Shift + Right Ctrl selection editing include four offline transformations and a separate Claude rewrite opt-in. Every edit requires preview approval and a writable range. New holds cancel pending previews.
- Spoken numbers, radio shorthand, ages, punctuation, wake matching and cancellation have updated checks.
- Settings writes are atomic, invalid files are preserved, history can expire, Claude calls have deadlines and WAV validation covers streaming and extensible PCM.
