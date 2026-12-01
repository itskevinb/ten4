# Third-party notices

Ten4 itself is MIT-licensed (see `LICENSE`). It uses, bundles or downloads the following third-party
work, each under its own license. Full license texts are in `licenses/` (and, for the Windows zip,
in its `licenses` folder).

## Icons

**Font Awesome Free 6.6.0, "walkie-talkie" icon**: Copyright 2024 Fonticons, Inc. (https://fontawesome.com).
Licensed under CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/); see https://fontawesome.com/license/free.

- `Resources/walkie-talkie.svg` is the unmodified SVG (menu-bar icon on macOS).
- `windows/App/Icons/idle.ico`, `listening.ico` and `working.ico` are **modified**: the same icon rasterized
  to Windows .ico sizes and recolored for the tray's idle, listening and working states.

## macOS app

| Component | Use | License |
|---|---|---|
| [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.17.7, FluidInference | Swift package, compiled into the app (speech-to-text on the Neural Engine) | Apache-2.0 (`licenses/FluidAudio-LICENSE.txt`) |

## Windows app

The Windows zip is a self-contained .NET app and bundles these binaries:

| Component | Use | License |
|---|---|---|
| [.NET runtime and Windows Desktop runtime](https://github.com/dotnet/runtime) 10, .NET Foundation and Contributors | self-contained runtime | MIT, with the runtime's own third-party notices (copied into the zip from the runtime packs) |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 2.0.1 (`org.k2fsa.sherpa.onnx`), Next-gen Kaldi team | speech-to-text on the CPU (`sherpa-onnx-c-api.dll`, managed wrapper) | Apache-2.0 (`licenses/sherpa-onnx-LICENSE.txt`) |
| ONNX Runtime 1.28 (`onnxruntime.dll`, shipped inside the sherpa-onnx package), Microsoft Corporation | inference engine used by sherpa-onnx | MIT (`licenses/onnxruntime-LICENSE.txt`, notices in `licenses/onnxruntime-ThirdPartyNotices.txt`) |
| [NAudio](https://github.com/naudio/NAudio) 3.3.0 (`NAudio.Core`, `NAudio.WinMM`), Mark Heath | microphone capture | MIT (`licenses/NAudio-LICENSE.txt`) |
| [SharpZipLib](https://github.com/icsharpcode/SharpZipLib) 1.4.2, SharpZipLib Contributors | unpacking downloaded model archives | MIT (`licenses/SharpZipLib-LICENSE.txt`) |
| Intel® Distribution of OpenVINO™ toolkit 2026.4.1 runtime (`openvino*.dll`, `tbb*.dll`), Intel Corporation | encoder on the Intel NPU / GPU | The runtime binaries are Redistributables under the **Intel OpenVINO Distribution License** (Intel's EULA, not Apache-2.0); oneTBB is Apache-2.0. The EULA, `redist.txt` and Intel's third-party program notices are in the zip's `licenses/openvino` folder. |
| [OpenVINO.runtime.win](https://github.com/guojin-yan/OpenVINO-CSharp-API) 2026.4.1, Guojin Yan | NuGet repackaging of Intel's runtime archive (no code of its own is used; Ten4 binds OpenVINO's C API itself) | packaging under Apache-2.0 |

The OpenVINO source code on GitHub (openvinotoolkit/openvino) is Apache-2.0, but the prebuilt archive these
DLLs come from states that its runtime binaries are under Intel's distribution license; the zip passes those
terms on unchanged for those files.

## Speech models (downloaded on first use, not in this repository or the zip)

Each model is fetched from its publisher at a pinned revision (Windows checks a pinned SHA-256) into the user's
own model folder. All are licensed CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).

| Model | Original | Builds Ten4 downloads |
|---|---|---|
| Parakeet TDT 0.6B v2 | NVIDIA, [nvidia/parakeet-tdt-0.6b-v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) | Core ML: FluidInference/parakeet-tdt-0.6b-v2-coreml · OpenVINO IR: FluidInference/parakeet-tdt-0.6b-v2-ov · sherpa-onnx int8: csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8 |
| Parakeet TDT 0.6B v3 | NVIDIA, [nvidia/parakeet-tdt-0.6b-v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) | FluidInference/parakeet-tdt-0.6b-v3-coreml · FluidInference/parakeet-tdt-0.6b-v3-ov · csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8 |
| Parakeet Ultra | moondream, [moondream/parakeet-ultra](https://huggingface.co/moondream/parakeet-ultra) (post-trained from NVIDIA's v3) | FluidInference/parakeet-ultra-coreml · leogaudin/sherpa-onnx-nemo-parakeet-ultra-int8 · Olicorne/parakeet-tdt-0.6b-v3-ultra-onnx |
| Phonon-2 (macOS) | Fermion Research, [FermionResearch/Phonon-2](https://huggingface.co/FermionResearch/Phonon-2) (re-trained from NVIDIA's v3) | FluidInference/phonon-2-coreml |
| Parakeet TDT-CTC 110M (macOS) | NVIDIA, [nvidia/parakeet-tdt_ctc-110m](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m) | FluidInference/parakeet-tdt-ctc-110m-coreml |

The Windows self-test also fetches sherpa-onnx's 7-second English test clip (from the sherpa-onnx v2 model
repository above) if no WAV file is given.
