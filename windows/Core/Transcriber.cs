using System.Diagnostics;
using System.Runtime.InteropServices;
using SherpaOnnx;

namespace Ten4;

public interface ISpeechEngine : IDisposable
{
    string Transcribe(float[] samples16k);
}

/// <summary>
/// Parakeet TDT int8 ONNX through sherpa-onnx on the CPU: the original Windows path, unchanged.
/// </summary>
public sealed class SherpaParakeet : ISpeechEngine
{
    readonly OfflineRecognizer recognizer;

    public SherpaParakeet(string modelDir, int threads = 0)
    {
        var config = new OfflineRecognizerConfig();
        config.ModelConfig.Transducer.Encoder = Path.Combine(modelDir, "encoder.int8.onnx");
        config.ModelConfig.Transducer.Decoder = Path.Combine(modelDir, "decoder.int8.onnx");
        config.ModelConfig.Transducer.Joiner = Path.Combine(modelDir, "joiner.int8.onnx");
        config.ModelConfig.Tokens = Path.Combine(modelDir, "tokens.txt");
        config.ModelConfig.ModelType = "nemo_transducer";
        config.ModelConfig.NumThreads = threads > 0 ? threads : Math.Clamp(Environment.ProcessorCount / 2, 1, 8);
        config.ModelConfig.Provider = "cpu";
        config.DecodingMethod = "greedy_search";
        recognizer = new OfflineRecognizer(config);
    }

    public string Transcribe(float[] samples16k)
    {
        using var stream = recognizer.CreateStream();
        stream.AcceptWaveform(Transcriber.SampleRate, samples16k);
        recognizer.Decode(stream);
        return stream.Result.Text.Trim();
    }

    public void Dispose() => recognizer.Dispose();
}

/// <summary>
/// On-device speech-to-text: the chosen Parakeet model on the chosen device, with a fallback to the CPU
/// so Ten4 always ends up with a working transcriber. Wants 16 kHz mono float samples.
/// </summary>
public sealed class Transcriber : IDisposable
{
    public const int SampleRate = 16_000;
    readonly ISpeechEngine engine;
    readonly object gate = new();

    public SpeechModel Model { get; }
    /// "npu" / "gpu" / "cpu": where the encoder actually runs.
    public string Device { get; }
    /// e.g. "NPU (Intel(R) AI Boost), OpenVINO 2026.4.1" or "CPU, sherpa-onnx".
    public string DeviceDetail { get; }
    /// Why it isn't running what was asked for, or null.
    public string? Fallback { get; }
    public long LoadMs { get; }

    internal Transcriber(ISpeechEngine engine, SpeechModel model, string device, string detail, string? fallback, long loadMs)
    {
        this.engine = engine;
        Model = model;
        Device = device;
        DeviceDetail = detail;
        Fallback = fallback;
        LoadMs = loadMs;
    }

    /// The previous single-model constructor's behaviour: sherpa-onnx v2-style folder on the CPU.
    public static Transcriber FromSherpaDir(string modelDir, int threads = 0) =>
        Start(() => new SherpaParakeet(modelDir, threads), SpeechModels.V2, "cpu", "CPU, sherpa-onnx", null);

    /// One OpenVINO model folder on one device, no fallback (the Check console's --dir).
    public static Transcriber FromOpenVinoDir(string modelDir, string device, bool forceStatic = false, bool cpuF32 = false)
    {
        string detail = "";
        return Start(() =>
        {
            var e = new OpenVinoParakeet(modelDir, device, null, forceStatic, cpuF32);
            detail = $"{e.Device} ({e.DeviceName}), OpenVINO, {e.Layout}{(forceStatic ? ", 15 s windows" : "")}{(cpuF32 ? ", f32" : "")}";
            return e;
        }, SpeechModels.V2, device.ToLowerInvariant(), () => detail, null);  // model id unknown here; V2 is a placeholder
    }

    /// <summary>
    /// Loads <paramref name="modelId"/> on <paramref name="device"/> (auto / npu / gpu / cpu). auto = the NPU when
    /// OpenVINO sees one (and the model's NPU build is trusted, see <see cref="SpeechModel.AutoAccelerated"/>), else
    /// the CPU. A failed NPU/GPU load falls back to the same model on the CPU, then to Parakeet v2 on the CPU.
    /// <paramref name="ensure"/> fetches a build's files if they're missing (may throw; cancellation propagates).
    /// An NPU/GPU attempt that crashed Ten4 last time is skipped (see <see cref="CrashMarkers"/>) unless
    /// <paramref name="retryAfterCrash"/>. <paramref name="note"/> starts the list of reasons (e.g. a runtime failure).
    /// </summary>
    public static Transcriber Load(string? modelId, string? device, string modelsDir, int threads,
        Action<SpeechModel, ModelFiles> ensure, Action<string>? status = null, bool retryAfterCrash = false,
        bool forceStatic = false, string? note = null, CancellationToken cancel = default)
    {
        Directory.CreateDirectory(modelsDir);
        var problems = new List<string>();
        if (note != null) problems.Add(note);
        var model = string.IsNullOrEmpty(modelId) ? SpeechModels.V2 : SpeechModels.Find(modelId);
        if (model == null)
        {
            problems.Add($"unknown speechModel \"{modelId}\"");
            model = SpeechModels.V2;
        }
        if (!SpeechModels.Devices.Contains((device ?? "auto").ToLowerInvariant())) problems.Add($"unknown speechDevice \"{device}\"");
        if (retryAfterCrash)
        {
            CrashMarkers.Clear(modelsDir, ProbeKey);
            if (probeCrashed != null) ForgetDevices();  // ask OpenVINO again
        }
        var (want, probeNote) = ResolveDevice(model, device, modelsDir);
        if (probeNote != null) problems.Add(probeNote);
        if (retryAfterCrash && want != "cpu") CrashMarkers.Clear(modelsDir, CrashMarkers.Key(model, want));

        var attempts = new List<(SpeechModel Model, string Device)>();
        if (want != "cpu") attempts.Add((model, want));
        attempts.Add((model, "cpu"));
        if (model != SpeechModels.V2) attempts.Add((SpeechModels.V2, "cpu"));

        foreach (var (m, dev) in attempts)
        {
            cancel.ThrowIfCancellationRequested();
            var files = dev == "cpu" ? m.Sherpa : m.Accelerated;
            var key = CrashMarkers.Key(m, dev);
            var where = $"{m.Title} on the {dev.ToUpperInvariant()}";
            if (dev != "cpu" && CrashMarkers.Crashed(modelsDir, key) is { } what)
            {
                problems.Add($"Ten4 crashed while loading {what} last time, so it's on the CPU; pick the device again in the tray menu to retry");
                continue;
            }
            try
            {
                // No point fetching the 1.2 GB NPU build for a device that isn't there.
                if (dev != "cpu" && !HasDevice(modelsDir, dev.ToUpperInvariant()))
                    throw new Ten4Exception(probeCrashed ?? $"OpenVINO found no {dev.ToUpperInvariant()} (it sees: {string.Join(", ", Devices(modelsDir).DefaultIfEmpty("nothing"))})");
                ensure(m, files);
                // After the download, so the compile note isn't buried under "Downloading… 99%".
                status?.Invoke($"Loading {where}…" + (dev != "cpu" ? " The first time on the NPU/GPU can take a minute or two (it compiles the model once)." : ""));
                var dir = files.PathIn(modelsDir);
                var reason = problems.Count > 0 ? string.Join("; ", problems) : null;
                if (dev == "cpu")
                {
                    try { return Start(() => new SherpaParakeet(dir, threads), m, dev, "CPU, sherpa-onnx", reason); }
                    catch (Exception error) when (error is not OutOfMemoryException)
                    {
                        files.CheckAfterLoadFailure(modelsDir);
                        throw;
                    }
                }
                var cache = Path.Combine(modelsDir, "openvino-cache");
                string detail = "";
                using (CrashMarkers.Hold(modelsDir, key, where))
                    return Start(() =>
                    {
                        var e = new OpenVinoParakeet(dir, dev, cache, forceStatic);
                        detail = $"{e.Device} ({e.DeviceName}), OpenVINO {OpenVino.RuntimeVersion()?.Split('-')[0]}, {e.Layout}";
                        return e;
                    }, m, dev, () => detail, reason);
            }
            // A cancelled load (a newer pick) stops here; HttpClient's own timeout is also an OperationCanceledException,
            // but with nothing cancelled it's a failure like any other and falls back.
            catch (Exception e) when (e is not OperationCanceledException || !cancel.IsCancellationRequested)
            {
                problems.Add($"{where} failed: {e.Message}");
            }
        }
        throw new Ten4Exception("No speech model could load: " + string.Join("; ", problems));
    }

    const string ProbeKey = "npu-check";

    /// npu / gpu / cpu for a speechDevice setting: auto = the NPU when there is one and the model's NPU build is
    /// trusted there; anything unrecognised counts as auto. Note = why auto didn't look for an NPU, if it didn't.
    public static (string Device, string? Note) ResolveDevice(SpeechModel model, string? device, string modelsDir)
    {
        var d = (device ?? "auto").ToLowerInvariant();
        if (d is "npu" or "gpu" or "cpu") return (d, null);
        if (!model.AutoAccelerated) return ("cpu", null);
        var npu = HasNpu(modelsDir);
        return (npu ? "npu" : "cpu", npu ? null : probeCrashed);
    }

    /// Where <see cref="Load"/> will try first, without loading: the resolved device, or cpu when that device
    /// isn't there or that attempt is blocked by a crash marker.
    public static string PlannedDevice(SpeechModel model, string? device, string modelsDir)
    {
        var (d, _) = ResolveDevice(model, device, modelsDir);
        return d != "cpu" && HasDevice(modelsDir, d.ToUpperInvariant()) && CrashMarkers.Crashed(modelsDir, CrashMarkers.Key(model, d)) == null ? d : "cpu";
    }

    static Transcriber Start(Func<ISpeechEngine> create, SpeechModel model, string device, string detail, string? fallback) =>
        Start(create, model, device, () => detail, fallback);

    static Transcriber Start(Func<ISpeechEngine> create, SpeechModel model, string device, Func<string> detail, string? fallback)
    {
        var clock = Stopwatch.StartNew();
        var engine = create();
        try
        {
            // Warm-up so the first real dictation doesn't pay the runtime's first-run cost.
            engine.Transcribe(new float[SampleRate]);
        }
        catch
        {
            engine.Dispose();
            throw;
        }
        return new Transcriber(engine, model, device, detail(), fallback, clock.ElapsedMilliseconds);
    }

    static List<string>? devices;
    static string? probeCrashed;  // why the device list is empty when the enumeration crashed last time

    /// OpenVINO's device list ("CPU", "GPU.0", "NPU"), empty without the runtime. Asked once per process; the
    /// enumeration loads the NPU/GPU drivers, so it runs under a crash marker of its own, and if that crashed
    /// Ten4 last time it isn't asked at all (whether the device came from auto or was named).
    static List<string> Devices(string modelsDir)
    {
        if (devices != null) return devices;
        if (FakeDevices == null && OpenVino.RuntimeVersion() == null) return devices = new();
        if (CrashMarkers.Crashed(modelsDir, ProbeKey) is { } what)
        {
            probeCrashed = $"Ten4 crashed during {what} last time, so it's on the CPU; pick the device again in the tray menu to retry";
            return devices = new();
        }
        using (CrashMarkers.Hold(modelsDir, ProbeKey, "the NPU check"))
        {
            try
            {
                if (FakeDevices != null) devices = FakeDevices();
                else
                {
                    using var core = new OpenVino.Core();
                    devices = core.Devices();
                }
            }
            catch (Exception) { devices = new(); }
        }
        return devices;
    }

    /// The checks' stand-in for OpenVINO's device list, so they don't depend on this machine's NPU/GPU. It runs
    /// where the real enumeration would (under the "npu-check" crash marker, after <see cref="ForgetDevices"/>).
    internal static Func<List<string>>? FakeDevices;

    /// Drops the cached device list so the next question asks OpenVINO again (a retry, or a test).
    public static void ForgetDevices() => (devices, probeCrashed) = (null, null);

    static bool HasDevice(string modelsDir, string device) =>
        Devices(modelsDir).Any(d => d == device || d.StartsWith(device + ".", StringComparison.Ordinal));

    /// True when the OpenVINO runtime is present and lists an NPU (needs Intel's NPU driver).
    public static bool HasNpu(string modelsDir) => HasDevice(modelsDir, "NPU");

    /// OpenVINO's devices with their names, for the self-test ("NPU = Intel(R) AI Boost"), or why it can't say.
    public static string DescribeDevices()
    {
        var version = OpenVino.RuntimeVersion();
        if (version == null) return "OpenVINO runtime not found next to Ten4";
        try
        {
            using var core = new OpenVino.Core();
            return $"OpenVINO {version}: " + string.Join(", ", core.Devices().Select(d => $"{d} = {core.FullName(d)?.Trim()}"));
        }
        catch (Exception e) { return $"OpenVINO {version}: {e.Message}"; }
    }

    // Runtime recovery is strictly local. The normal loader can download files
    // or substitute another model, so it is deliberately not used here.
    public Transcriber LocalCpu(string directory, int threads) =>
        LocalCpu(directory, RuntimeInformation.OSArchitecture == Architecture.X64,
            path => new SherpaParakeet(path, threads),
            path => new OpenVinoParakeet(path, "CPU", forceStatic: true, cpuF32: true));

    internal Transcriber LocalCpu(string directory, bool nativeX64,
        Func<string, ISpeechEngine> sherpa, Func<string, ISpeechEngine> openVino)
    {
        var reason = $"{Device.ToUpperInvariant()} failed during recognition";
        if (Model.Sherpa.Present(directory))
            return Start(() => sherpa(Model.Sherpa.PathIn(directory)), Model, "cpu", "CPU, sherpa-onnx", reason);

        // Default NPU installs already have an OpenVINO model and CPU plugin.
        // Avoid the known native compiler crash under Windows ARM emulation.
        if (nativeX64 && Model.Accelerated.Present(directory))
            return Start(() => openVino(Model.Accelerated.PathIn(directory)), Model, "cpu", "CPU, OpenVINO", reason);

        throw new Ten4Exception("No compatible CPU model cached");
    }

    public (string Text, Transcriber? Replacement) Recognize(float[] samples,
        Func<Transcriber> cpu, CancellationToken cancel)
    {
        cancel.ThrowIfCancellationRequested();
        try { return (Transcribe(samples), null); }
        catch (Exception e) when (Device is "npu" or "gpu" &&
            e is not (OperationCanceledException or ModelSwitchedException or ObjectDisposedException or OutOfMemoryException))
        {
            cancel.ThrowIfCancellationRequested();
            Transcriber? retry = null;
            try
            {
                retry = cpu();
                cancel.ThrowIfCancellationRequested();
                if (retry.Model != Model || retry.Device != "cpu") throw new InvalidOperationException();
                var text = retry.Transcribe(samples);
                cancel.ThrowIfCancellationRequested();
                return (text, retry);
            }
            catch
            {
                retry?.Dispose();
                throw;
            }
        }
    }

    bool disposed;
    readonly object lifetime = new();
    int leases;
    bool retired;

    public IDisposable Lease()
    {
        lock (lifetime)
        {
            if (retired) throw new ModelSwitchedException();
            leases++;
            return new Reservation(this);
        }
    }

    sealed class Reservation(Transcriber owner) : IDisposable
    {
        int released;
        public void Dispose()
        {
            if (Interlocked.Exchange(ref released, 1) != 0) return;
            lock (owner.lifetime)
                if (--owner.leases == 0 && owner.retired) owner.Close();
        }
    }

    public string Transcribe(float[] samples16k)
    {
        // Parakeet wants at least a second of audio; pad short clips with silence.
        if (samples16k.Length < SampleRate) Array.Resize(ref samples16k, SampleRate);
        lock (gate)
        {
            // A model switch can retire this one while a dictation that already picked it is queued.
            if (disposed) throw new ModelSwitchedException();
            return engine.Transcribe(samples16k);
        }
    }

    public void Dispose()
    {
        lock (lifetime)
        {
            retired = true;
            if (leases == 0) Close();
        }
    }

    void Close()
    {
        lock (gate)
        {
            if (disposed) return;
            disposed = true;
            engine.Dispose();
        }
    }
}

/// The transcriber was retired by a model switch while a dictation that had already picked it was queued.
public sealed class ModelSwitchedException() : Exception("the speech model was just switched; say it again");
