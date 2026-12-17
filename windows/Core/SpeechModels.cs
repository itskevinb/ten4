namespace Ten4;

/// <summary>
/// Files for one model build, all in one folder under the models dir. Either a sherpa-onnx release
/// archive (one .tar.bz2 that unpacks to <see cref="Dir"/>) or individual files stored flat in <see cref="Dir"/>:
/// paths in <see cref="Repo"/> at a pinned <see cref="Revision"/>, or full https URLs. <see cref="Sha256"/> pins
/// every download (stored file name, or the archive's name), checked before a file is kept.
/// </summary>
public sealed record ModelFiles(string Dir, IReadOnlyList<string> Files, int ApproxMB, IReadOnlyDictionary<string, string> Sha256,
    string? Archive = null, string? Repo = null, string? Revision = null)
{
    public string ExpectedSha256(string url) =>
        Sha256.TryGetValue(Path.GetFileName(url), out var h) ? h : throw new Ten4Exception($"No pinned SHA-256 for {Path.GetFileName(url)}");

    public string PathIn(string modelsDir) => Path.Combine(modelsDir, Dir);
    public bool Present(string modelsDir) =>
        !File.Exists(Path.Combine(PathIn(modelsDir), ".repair")) && Files.All(f =>
        {
            var info = new FileInfo(Path.Combine(PathIn(modelsDir), Path.GetFileName(f)));
            return info.Exists && info.Length > 0;
        });

    const string Manifest = ".verified-sha256";

    static string Digest(string path)
    {
        using var file = File.OpenRead(path);
        return Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(file));
    }

    // Only record hashes after extraction from a verified publisher archive.
    public void RecordExtraction(string stage)
    {
        string dir = PathIn(stage);
        var hashes = Files.ToDictionary(f => Path.GetFileName(f), f => Digest(Path.Combine(dir, Path.GetFileName(f))));
        File.WriteAllText(Path.Combine(dir, Manifest), System.Text.Json.JsonSerializer.Serialize(hashes));
    }

    internal void CheckAfterLoadFailure(string root)
    {
        try
        {
            string dir = PathIn(root);
            var expected = Archive == null ? Sha256 :
                System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(Path.Combine(dir, Manifest)));
            if (expected == null) return;
            foreach (var f in Files)
            {
                string name = Path.GetFileName(f);
                if (expected.TryGetValue(name, out var hash) && hash.Length == 64 && hash.All(Uri.IsHexDigit)
                    && !Digest(Path.Combine(dir, name)).Equals(hash, StringComparison.OrdinalIgnoreCase))
                {
                    File.WriteAllText(Path.Combine(dir, ".repair"), "");
                    return;
                }
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            // An unreadable file or a legacy install without hashes is not proof of corruption.
        }
    }

    public void Publish(string stage, string modelsDir)
    {
        if (!Present(stage)) throw new InvalidDataException("Incomplete model extraction");
        if (Present(modelsDir)) return;
        var live = PathIn(modelsDir);
        var quarantine = live + ".incomplete";
        bool replacing = Directory.Exists(live);
        if (replacing)
        {
            // Mark before the rename so even an interrupted swap leaves an identifiable backup.
            File.WriteAllText(Path.Combine(live, ".ten4-backup"), "");
            if (Directory.Exists(quarantine))
            {
                if (!File.Exists(Path.Combine(quarantine, ".ten4-backup")))
                    throw new IOException("Move the existing incomplete model folder aside before repairing.");
                Directory.Delete(quarantine, true);
            }
            Directory.Move(live, quarantine);
        }
        try
        {
            Directory.Move(PathIn(stage), live);
        }
        catch
        {
            if (replacing && Directory.Exists(quarantine) && !Directory.Exists(live)) Directory.Move(quarantine, live);
            throw;
        }
    }
    public string Url(string file) => Archive ?? (file.StartsWith("https://", StringComparison.Ordinal) ? file
        : $"https://huggingface.co/{Repo}/resolve/{Revision}/{file}");
}

/// <summary>
/// A speech model choice, same ids as the Mac's <c>speechModel</c>: a sherpa-onnx int8 build for the CPU
/// (the original Windows path) and an OpenVINO-readable build for the NPU/GPU. <paramref name="AutoAccelerated"/>
/// false = speechDevice auto stays on the CPU; the NPU/GPU build is only tried when asked for by name.
/// </summary>
public sealed record SpeechModel(string Id, string Title, string Note, ModelFiles Sherpa, ModelFiles Accelerated, bool AutoAccelerated = true);

public static class SpeechModels
{
    static readonly string[] SherpaFiles = { "encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt" };

    /// FluidInference's OpenVINO IR (the same people as the Mac's FluidAudio): fp16 weights, encoder fixed at
    /// 15 s of audio (1×128×1501 mel frames), which is what the NPU needs. Their Eddy library runs these on Intel NPUs.
    static readonly string[] FluidIrFiles =
    {
        "parakeet_encoder.xml", "parakeet_encoder.bin", "parakeet_decoder.xml", "parakeet_decoder.bin",
        "parakeet_joint.xml", "parakeet_joint.bin", "parakeet_melspectogram.xml", "parakeet_melspectogram.bin",
        "parakeet_vocab.json",
    };

    const string SherpaRelease = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/";
    const string V3Ir = "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-ov/resolve/b299728668074299b2d19208d30d28460ad81adb/";

    // SHA-256s: GitHub's asset digests for the sherpa-onnx archives, HuggingFace's LFS ids for large files, and
    // hashes of the pinned revisions' small files (fetched and checked 2026-12-01).
    public static readonly SpeechModel V2 = new("parakeet-v2", "Parakeet v2", "English, 0.6B. The original and tested default.",
        new("sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8", SherpaFiles, 460, new Dictionary<string, string>
        {
            ["sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2"] = "6fc4426b54aa549a0019b8a75b8dea59164e71790a37ac56a045ad57f915f714",
        }, Archive: SherpaRelease + "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2"),
        new("parakeet-tdt-0.6b-v2-ov", FluidIrFiles, 1210, new Dictionary<string, string>
        {
            ["parakeet_encoder.xml"] = "f190c6fa02be77e9056313649226499487f79946af81e92af63862c99b749f44",
            ["parakeet_encoder.bin"] = "c5a5af1b4e5ae02e94841a96f08b6dc3ecbf161ff7b772a4f408e14814e8493d",
            ["parakeet_decoder.xml"] = "debdf8b2f3136f0c6b59031a9c88a7e307b57ae622637d2438836fc8a28e365f",
            ["parakeet_decoder.bin"] = "a6d5df2a0c926db666503d6ded9188e32acd663770f7ccd78f0d12d29592787e",
            ["parakeet_joint.xml"] = "f61e2c90f6fd9ea85acd60a5b367fc6d8933d900b4970381d7d4328b19d4532e",
            ["parakeet_joint.bin"] = "3e73ee839409648653b2d59ba2c614d56ca8f69e90cb42fe82f3df077a861c0f",
            ["parakeet_melspectogram.xml"] = "65ee3e6a5b32eaedcd905edd9f86b07cb27ef7796a8a5ff33c800c8c8706ae28",
            ["parakeet_melspectogram.bin"] = "d49220d2836f811d426907267e64fbb935a0e3c6e4777a721b3fb375df1981e3",
            ["parakeet_vocab.json"] = "57019fe3c745772ca83a1b048a4bb951cd51329504ea33d4d83316b96e279a97",
        }, Repo: "FluidInference/parakeet-tdt-0.6b-v2-ov", Revision: "e115adf711921df9378e383d01190901f0057704"));

    public static readonly SpeechModel V3 = new("parakeet-v3", "Parakeet v3", "25 European languages, 0.6B.",
        new("sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8", SherpaFiles, 465, new Dictionary<string, string>
        {
            ["sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2"] = "1495e91b59d7fc53ddca91f3431758ec99f8fa253fdb0e1e851be0f72b14b0f9",
        }, Archive: SherpaRelease + "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2"),
        new("parakeet-tdt-0.6b-v3-ov", FluidIrFiles, 1230, new Dictionary<string, string>
        {
            ["parakeet_encoder.xml"] = "bc7369ef23f15e2f40049c808419f0cf33a996f546f678f3058eb29b1d54344b",
            ["parakeet_encoder.bin"] = "52999e4ed1595470a80b9e0666ddcf9948c0b36f437967cb319c5c332c13e88e",
            ["parakeet_decoder.xml"] = "56f7b82cd7b92f015f015f127c03244a13b157f3fef9dd931ae8e598fa892e56",
            ["parakeet_decoder.bin"] = "d32d703eed045f38564362b3f07a2405ff274b192001b9088d363b7b832edf8d",
            ["parakeet_joint.xml"] = "40eed670feca317031450f9700f3813b2e7d3d634780a6ca418ee5d09c8ab56c",
            ["parakeet_joint.bin"] = "e88f298ad8ca8d90ff50b0147281a3ca8cf677550619513c0013a3160b57f001",
            ["parakeet_melspectogram.xml"] = V3MelXml,
            ["parakeet_melspectogram.bin"] = V3MelBin,
            ["parakeet_vocab.json"] = "8a98bc7de07683588c8bd420a57b38c8842d8d860085d9e8f788f975dda36ca8",
        }, Repo: "FluidInference/parakeet-tdt-0.6b-v3-ov", Revision: "b299728668074299b2d19208d30d28460ad81adb"));

    const string V3MelXml = "720a6f85ec6ed40571366af5335d55497ed06eeb4377528406849ca334176f8d";
    const string V3MelBin = "a20c3299f863b03ccb0b91465fd02f1d5eddd749bc44418e3674e7a6b88b1116";
    const string UltraTokens = "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d";

    /// moondream's Ultra (a v3 fine-tune). Community exports: sherpa-onnx int8 for the CPU
    /// (leogaudin, SHA256SUMS in the repo), onnx-asr fp16 for the NPU/GPU (Olicorne) with v3's mel IR, since
    /// OpenVINO can't convert onnx-asr's own nemo128.onnx. That fp16 encoder overflows to NaN when OpenVINO
    /// computes in fp16 (checked on the Mac's CPU; the NPU is fp16), so auto keeps Ultra on the CPU and the
    /// NPU is opt-in, to find out on real hardware.
    public static readonly SpeechModel Ultra = new("parakeet-ultra", "Parakeet Ultra", "v3 with extra full-precision training (moondream), 0.6B.",
        new("sherpa-onnx-nemo-parakeet-ultra-int8", SherpaFiles, 670, new Dictionary<string, string>  // = the repo's SHA256SUMS
        {
            ["encoder.int8.onnx"] = "8bd3b8dc07056def6dfd19910e9f90c9e1a4e7e20901f58bdfe2a570a8081a2a",
            ["decoder.int8.onnx"] = "94373c6405c8149d1c9d1e9862514e0e3e88dab1c7de18fac9d5df9c6ba5efdd",
            ["joiner.int8.onnx"] = "8a71aaccfdba3d451775507a889afd2257d2e754463fd81095a8c8f290f924c2",
            ["tokens.txt"] = UltraTokens,
        }, Repo: "leogaudin/sherpa-onnx-nemo-parakeet-ultra-int8", Revision: "f7bc472677ff70be95cdb0ef9df509fee6f5ec0b"),
        new("parakeet-ultra-onnx", new[]
        {
            "fp16/encoder-model.fp16.onnx", "int8/decoder_joint-model.int8.onnx", "vocab.txt",
            V3Ir + "parakeet_melspectogram.xml", V3Ir + "parakeet_melspectogram.bin",
        }, 1240, new Dictionary<string, string>
        {
            ["encoder-model.fp16.onnx"] = "f8353ed512daff07a3ca60e0845af2893c435325911fa8b4d21f9d63aa80250b",
            ["decoder_joint-model.int8.onnx"] = "667ffde2242a560923cba6bc7f69ef03d736f8a36ca9588f2e6f9fa818cf2fc1",
            ["vocab.txt"] = UltraTokens,
            ["parakeet_melspectogram.xml"] = V3MelXml,
            ["parakeet_melspectogram.bin"] = V3MelBin,
        }, Repo: "Olicorne/parakeet-tdt-0.6b-v3-ultra-onnx", Revision: "3552ddf1d5c5f00214004ef4ad6a273fad910c60"),
        AutoAccelerated: false);

    public static readonly IReadOnlyList<SpeechModel> All = new[] { V2, V3, Ultra };

    public static SpeechModel? Find(string? id) => All.FirstOrDefault(m => string.Equals(m.Id, id, StringComparison.OrdinalIgnoreCase));

    public static readonly IReadOnlyList<string> Devices = new[] { "auto", "npu", "gpu", "cpu" };
}
