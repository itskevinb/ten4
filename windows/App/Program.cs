using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Ten4;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        // Headless check, no tray or hotkey (see SelfTest).
        if (args.FirstOrDefault() == "--selftest") return SelfTest(args[1..]);
        using var single = new Mutex(true, @"Local\Ten4", out var first);
        if (!first) return 0;  // already running in the tray
        ApplicationConfiguration.Initialize();
        Application.Run(new TrayApp());
        return 0;
    }

    /// <summary>
    /// <c>Ten4.exe --selftest [--speech-model M] [--speech-device D] [wav] [output]</c>: loads the speech model the
    /// way the tray app does (config.json, overridden by the flags; downloads on first use), transcribes one
    /// 16 kHz mono WAV three times and reports where it actually ran. Prints to the terminal it was started from
    /// and writes the same lines to output (default %APPDATA%\Ten4\selftest.txt). wav defaults to sherpa-onnx's
    /// Parakeet v2 test clip. Exit code: 0 ran where asked, 3 fell back, 1 failed.
    /// The old form <c>--selftest &lt;sherpa model dir&gt; &lt;wav&gt; &lt;output&gt;</c> still works (CPU, sherpa-onnx).
    /// </summary>
    static int SelfTest(string[] args)
    {
        var config = Config.Load();
        string? model = null, device = null;
        var positional = new List<string>();
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--speech-model" && i + 1 < args.Length) model = args[++i];
            else if (args[i] == "--speech-device" && i + 1 < args.Length) device = args[++i];
            else positional.Add(args[i]);
        }
        string? sherpaDir = positional.Count == 3 ? positional[0] : null;
        if (sherpaDir != null) positional.RemoveAt(0);
        var wav = positional.ElementAtOrDefault(0);
        var output = positional.ElementAtOrDefault(1) ?? Path.Combine(Config.SupportDir, "selftest.txt");

        var console = AttachConsole(-1);  // the cmd/PowerShell window Ten4 was started from, if any
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(output))!);
        File.WriteAllText(output, "");
        // Line by line, so a native crash inside a driver still leaves the steps up to it.
        void Say(string line)
        {
            File.AppendAllText(output, line + Environment.NewLine);
            if (console) Console.WriteLine(line);
        }
        if (console) Console.WriteLine();
        var exit = 0;
        try
        {
            Say($"Ten4 {typeof(Program).Assembly.GetName().Version?.ToString(3)} self-test, {DateTime.Now:yyyy-MM-dd HH:mm}");
            Say($"{RuntimeInformation.OSDescription}, {RuntimeInformation.ProcessArchitecture} process, {Environment.ProcessorCount} cores");
            if (sherpaDir == null) Say(Transcriber.DescribeDevices());  // the old sherpa-only form never touches OpenVINO
            var asked = $"{model ?? config.SpeechModel} on {device ?? config.SpeechDevice}";
            Say("asked for: " + (sherpaDir != null ? $"sherpa-onnx folder {sherpaDir} on cpu" : asked));
            using var t = sherpaDir != null
                ? Transcriber.FromSherpaDir(sherpaDir)
                : Transcriber.Load(model ?? config.SpeechModel, device ?? config.SpeechDevice, config.ModelsDir, config.SpeechThreads,
                    (m, files) => ModelDownload.Ensure(files, config.ModelsDir, m.Title, Say).GetAwaiter().GetResult(), Say,
                    retryAfterCrash: true);
            Say($"RAN ON: {t.DeviceDetail}  (model {t.Model.Id})");
            Say("fallback: " + (t.Fallback ?? "none"));
            if (t.Fallback != null) exit = 3;
            Say($"load + warm-up: {t.LoadMs} ms" + (t.Device != "cpu" ? " (the first NPU/GPU compile is slow; later starts read the compiled-model cache)" : ""));
            var samples = Wav.Read16kMono(wav ?? DefaultTestClip(config.ModelsDir));
            for (int run = 1; run <= 3; run++)
            {
                var clock = Stopwatch.StartNew();
                var text = t.Transcribe(samples);
                Say($"run {run}: {clock.ElapsedMilliseconds} ms ({samples.Length / 16000.0:F1} s audio) → {Dictation.Text(text, config.RemoveFillers ? config.FillerWords : null)}");
            }
        }
        catch (Exception e)
        {
            Say("FAILED: " + e);
            exit = 1;
        }
        if (console) Console.WriteLine($"(also written to {output})");
        return exit;
    }

    /// sherpa-onnx's Parakeet v2 test clip (7.4 s of LibriSpeech): from the CPU model folder if it's there,
    /// otherwise fetched once on its own (238 KB) so an NPU-only install can self-test too.
    static string DefaultTestClip(string modelsDir)
    {
        var local = Path.Combine(SpeechModels.V2.Sherpa.PathIn(modelsDir), "test_wavs", "0.wav");
        if (File.Exists(local)) return local;
        var cached = Path.Combine(modelsDir, "selftest-0.wav");
        if (File.Exists(cached)) return cached;
        Directory.CreateDirectory(modelsDir);
        using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(2) };
        var bytes = http.GetByteArrayAsync("https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/resolve/" +
                                           "84b478d541cdbf0c296a7ab5f1e20a6f8f998114/test_wavs/0.wav").GetAwaiter().GetResult();
        // Checked before it's kept, like the models: a proxy's error page mustn't become the test clip.
        if (Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(bytes)) != "5fceacff0315d49cb59fcc505bcecf1ed5f2f35c2897b1e65a59f30e5d922150")
            throw new Ten4Exception("the self-test clip failed its checksum (a proxy page?); pass a WAV path instead");
        File.WriteAllBytes(cached, bytes);
        return cached;
    }

    [DllImport("kernel32.dll")] static extern bool AttachConsole(int processId);
}
