using System.Runtime.InteropServices;
using Ten4;

/// <summary>`check test`: fast checks that need no model files. Prints each case; exit code 1 if any failed.</summary>
static class Tests
{
    static int failures;

    public static int Run()
    {
        if (Environment.GetEnvironmentVariable("TEN4_SKIP_DEVICE_PROBE") != "1") RealOpenVino();
        Recovery();
        ReviewTests.Run(Expect);
        var gesture = new Gesture();
        var events = "";
        gesture.Pressed += command => events += command ? "edit " : "talk ";
        gesture.Released += () => events += "release ";
        gesture.Cancelled += () => events += "discard ";
        gesture.Key(0xa3, true, shift: true);
        gesture.Key(0xa3, false);
        Expect("unchanged default", "talk release ", events);
        events = "";
        gesture.Key(0xa3, true);
        gesture.Key(67, true);
        gesture.Key(0xa3, false);
        gesture.CommandKey = true;
        gesture.Key(0xa3, true, shift: true);
        gesture.Key(0xa3, true, shift: true);
        gesture.Resync(_ => false);
        gesture.Key(0xa3, false);
        gesture.Key(0xa3, true);
        gesture.Key(0xa3, false);
        Expect("shortcut, missed release, resume", "talk discard edit discard talk release ", events);
        const string sample = "a  b\nc";
        Expect("bullets", "• a  b\n• c", Editing.Local("Turn this into bullet points.", sample)!);
        Expect("number", "1. a  b\n2. c", Editing.Local("Number these lines", sample)!);
        Expect("spaces", "a b\nc", Editing.Local("Remove the extra spaces", sample)!);
        Expect("case", "A  B\nC", Editing.Local("Make this uppercase", sample)!);
        Expect("ordinary dictation", "make this uppercase", Dictation.Text("make this uppercase", null));
        Expect("unrelated", "False", Editing.Rewrite("rewrite my notes").ToString());
        Expect("restricted tools", "", ClaudeAgent.EditArguments[2]);
        var selection = new Highlight(sample, 3, 0);
        foreach (var changed in new Highlight?[] { null, new("other", 3, 0), new(sample, 4, 0), new(sample, 3, 1) })
            Expect("stale selection", "False", selection.Matches(changed).ToString());
        Expect("identical selection", "True", selection.Matches(new(sample, 3, 0)).ToString());
        var prefs = new Config();
        prefs.Profiles["editor.exe"] = "terminal";
        Expect("stable profile", "terminal", Config.Parse(prefs.ToJson()).Profile("EDITOR.exe")!);
        Expect("unknown app", "global", prefs.Profile(null) ?? "global");
        Expect("email", "Try getID.", Dictation.Format("Try getID", "email"));
        Expect("terminal", "foo_Bar", Dictation.Format("foo_Bar.", "terminal"));
        Expect("casual", "OK", Dictation.Format("OK.", "casual"));
        Expect("technical", "getID()", Dictation.Format("getID()", "technical"));
        // The load checks below are written for a machine with no NPU/GPU; a real one (Intel AI Boost) would change
        // every answer, so OpenVINO's device list is faked. NpuPresent swaps in one with an NPU.
        var real = Transcriber.FakeDevices;
        try
        {
            Transcriber.ForgetDevices();
            Transcriber.FakeDevices = () => new() { "CPU" };
            // Fail after one native allocation pair, before any model call. Cleanup must
            // ignore the remaining name slots and propagate the original error.
            using (var stub = new OpenVino.Model(IntPtr.Zero))
            {
                try
                {
                    stub.Reshape([("first", [1]), ("invalid", null!), ("unused", [1])]);
                    Expect("reshape cleanup", "rejected", "accepted");
                }
                catch (ArgumentException) { Expect("reshape cleanup", "rejected", "rejected"); }
            }
            var wav = Path.GetTempFileName();
            try
            {
                foreach (var header in new[] { "FFFFFFFF", "00000000" })
                {
                    File.WriteAllBytes(wav, Convert.FromHexString("52494646" + header + "57415645666D74201000000001000100803E0000007D00000200100064617461" + header + "0040"));
                    Expect("streaming PCM", "True", (Wav.Read16kMono(wav).Single() == 0.5f).ToString());
                }
                File.WriteAllBytes(wav, Convert.FromHexString("524946463E00000057415645666D742028000000FEFF0100803E0000007D00000200100016001000040000000100000000001000800000AA00389B7164617461020000000040"));
                Expect("extensible PCM", "True", (Wav.Read16kMono(wav).Single() == 0.5f).ToString());
                foreach (var hex in new[] { "524946460C000000574156454A554E4BF8FFFFFF", "524946460C00000057415645666D742000000000", "00" })
                {
                    File.WriteAllBytes(wav, Convert.FromHexString(hex));
                    try { Wav.Read16kMono(wav); Expect("bad WAV", "reject", "accepted"); }
                    catch (InvalidDataException) { Expect("bad WAV", "reject", "reject"); }
                }
            }
            finally { File.Delete(wav); }
            var target = new Focus(1, 2, 3);
            Expect("lost control", "False", target.Matches(new(1, 2, 0)).ToString());
            Expect("stable native window", "True", new Focus(1, 2, 0).Matches(new(1, 2, 0)).ToString());
            foreach (var changed in new Focus[] { default, new(0, 2, 3), new(4, 2, 3), new(1, 4, 3),
                        new(1, 2, 4), new(1, 2, 3, "other"), new(1, 2, 3, null, true) })
            {
                int reads = 0;
                Expect("moved during verification", "Withheld", PasteCheck.Send(target,
                    () => ++reads == 1 ? target : changed, () => true, () => throw new Exception()).ToString());
            }
            Expect("verified", "Attempted", PasteCheck.Send(target, () => target, () => true, () => true).ToString());
            Expect("typing", "Withheld", PasteCheck.Send(target, () => target, () => false, () => throw new Exception()).ToString());
            Expect("injection failed", "Failed", PasteCheck.Send(target, () => target, () => true, () => false).ToString());
            var fake = new FakeRecorder();
            var recording = new Capture(fake);
            var pending = recording.Finish();
            Expect("await final packet", "False", pending.IsCompleted.ToString());
            fake.Data([0, 1], 2);
            fake.Done(null);
            Expect("tail collected", "1", pending.Result.Length.ToString());
            var next = new FakeRecorder();
            var second = new Capture(next);
            fake.Data([0, 1], 2);
            next.Done(null);
            Expect("late callback ignored", "0", second.Finish().Result.Length.ToString());
            foreach (var failure in new[] { "start", "stop" })
            {
                var broken = new FakeRecorder { Failure = failure };
                try { new Capture(broken).Finish().GetAwaiter().GetResult(); }
                catch (IOException) { }
                Expect($"dispose after {failure}", "True", broken.Disposed.ToString());
            }
            var engine = new FakeEngine();
            var model = new Transcriber(engine, SpeechModels.V2, "cpu", "", null, 0);
            using (model.Lease())
            {
                model.Dispose();
                Expect("queued inference", "heard", model.Transcribe([]));
            }
            Expect("retire after lease", "True", engine.Disposed.ToString());
            if (!OperatingSystem.IsWindows())
            {
                var fakeChild = new System.Diagnostics.ProcessStartInfo("/bin/sleep", "5")
                {
                    RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
                    UseShellExecute = false
                };
                fakeChild.Environment.Clear();
                try
                {
                    ClaudeAgent.Execute(fakeChild, new string('x', 2_000_000), null, TimeSpan.FromMilliseconds(200)).GetAwaiter().GetResult();
                    Expect("blocked stdin", "timeout", "finished");
                }
                catch (Ten4Exception e) { Expect("blocked stdin", "Claude timed out", e.Message); }
            }
            var historyFile = Path.GetTempFileName();
            bool reported = false;
            Log.Failed = () => reported = true;
            Log.Append(new Record { Text = "", Mode = "model" }, Path.Combine(historyFile, "log"));
            Log.Failed = null;
            Expect("log storage failure reported", "True", reported.ToString());
            try
            {
                Log.Write(new Record { Date = DateTime.UnixEpoch, Text = "old", Mode = "dictate" }, historyFile);
                Log.Maintain(historyFile, 0, false);
                Expect("history retained", "1", File.ReadAllLines(historyFile).Length.ToString());
                Log.Maintain(historyFile, 1, false);
                Expect("history expired", "0", File.ReadAllLines(historyFile).Length.ToString());
                Log.Maintain(historyFile, 0, true);
                Expect("history deleted", "False", File.Exists(historyFile).ToString());
            }
            finally { File.Delete(historyFile); }
            Downloads();
            Stitching();
            ConfigParsing();
            Expect("null integer", "0", Config.Parse("""{"speechThreads":null}""").SpeechThreads.ToString());
            var settings = Path.GetTempFileName();
            try
            {
                File.WriteAllText(settings, "{");
                Expect("invalid config not writable", "False", Config.Load(settings).Save().ToString());
                Expect("invalid config retained", "{", File.ReadAllText(settings));
                File.WriteAllText(settings, "{}");
                var loaded = Config.Load(settings);
                Expect("atomic save", "True", loaded.Save().ToString());
                File.WriteAllText(settings, "broken");
                Expect("external change protected", "False", loaded.Save().ToString());
            }
            finally { File.Delete(settings); }
            Markers();
            FreshModelsDir();
            ProbeCrash();
            NpuPresent();
            Timeouts();
            Phrases();
            foreach (var row in File.ReadLines(Path.Combine(AppContext.BaseDirectory, "test-phrases", "wake.tsv")))
            {
                var parts = row.Split('\t');
                var request = Wake.Request(parts[0]) ?? "-";
                Expect(parts[0], parts[1], Wake.IsCancel(request) ? "CANCEL" : request);
            }
        }
        finally
        {
            Transcriber.FakeDevices = real;
            Transcriber.ForgetDevices();
        }
        Console.WriteLine(failures == 0 ? "all passed" : $"{failures} FAILED");
        return failures == 0 ? 0 : 1;
    }

    sealed class StalledBody : MemoryStream
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken token = default)
        {
            await Task.Delay(Timeout.Infinite, token);
            return 0;
        }
    }

    sealed class SlowBody : MemoryStream
    {
        int remaining = 6;
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken token = default)
        {
            if (remaining-- <= 0) return 0;
            await Task.Delay(50, token);
            buffer.Span[0] = 1;
            return 1;
        }
    }

    sealed class FakeHttp(bool slow = false) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token) =>
            Task.FromResult(new HttpResponseMessage { Content = new StreamContent(slow ? new SlowBody() : new StalledBody()) });
    }

    static void Downloads()
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var files = SpeechModels.V2.Sherpa;
            string stage = Path.Combine(root.FullName, "stage");
            Directory.CreateDirectory(files.PathIn(stage));
            foreach (var name in files.Files) File.WriteAllText(Path.Combine(files.PathIn(stage), name), "");
            try { files.Publish(stage, root.FullName); Expect("incomplete", "reject", "accepted"); }
            catch (InvalidDataException) { }
            Expect("no partial install", "False", Directory.Exists(files.PathIn(root.FullName)).ToString());
            foreach (var name in files.Files) File.WriteAllText(Path.Combine(files.PathIn(stage), name), "ok");
            files.Publish(stage, root.FullName);
            Expect("complete install", "True", files.Present(root.FullName).ToString());
            files.CheckAfterLoadFailure(root.FullName);
            Expect("legacy load failure preserves model", "True", files.Present(root.FullName).ToString());
            files.RecordExtraction(root.FullName);
            files.CheckAfterLoadFailure(root.FullName);
            Expect("verified files survive load failure", "True", files.Present(root.FullName).ToString());
            for (int pass = 0; pass < 2; ++pass)
            {
                File.WriteAllText(Path.Combine(files.PathIn(root.FullName), files.Files[0]), "changed");
                files.CheckAfterLoadFailure(root.FullName);
                Expect("digest mismatch needs repair", "False", files.Present(root.FullName).ToString());
                Directory.CreateDirectory(files.PathIn(stage));
                foreach (var name in files.Files) File.WriteAllText(Path.Combine(files.PathIn(stage), name), "ok");
                files.RecordExtraction(stage);
                files.Publish(stage, root.FullName);
            }
            Expect("one backup", "1", Directory.GetDirectories(root.FullName, "*.incomplete*").Length.ToString());
            // Simulate a previous installer exiting between rename and marker creation.
            string live = files.PathIn(root.FullName);
            string backup = live + ".incomplete";
            File.Delete(Path.Combine(backup, ".ten4-backup"));
            Directory.Move(live, files.PathIn(stage));
            files.Publish(stage, root.FullName);
            Expect("resume interrupted swap", "True", files.Present(root.FullName).ToString());
            Expect("preserve unmarked backup", "True", Directory.Exists(backup).ToString());
            using var http = new HttpClient(new FakeHttp());
            string stale, saved;
            var digest = Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(new byte[] { 1,1,1,1,1,1 }));
            using (var work = new ModelWorkspace(root.FullName, files))
            {
                stale = work.Stage;
                saved = Path.Combine(work.Downloads, "saved");
                using var slow = new HttpClient(new FakeHttp(true));
                ModelTransfer.Fetch(slow, "urn:ten4:test", saved, digest, _ => { }, default, TimeSpan.FromMilliseconds(200)).GetAwaiter().GetResult();
                Expect("steady progress exceeds idle timeout", "6", File.ReadAllBytes(saved).Length.ToString());
            }
            Directory.CreateDirectory(stale);
            File.WriteAllText(Path.Combine(stale, "unfinished"), "partial");
            using (var retry = new ModelWorkspace(root.FullName, files))
            {
                Expect("stale stage cleaned", "0", Directory.GetFiles(retry.Stage).Length.ToString());
                ModelTransfer.Fetch(http, "urn:ten4:test", saved, digest, _ => throw new Exception(), default, TimeSpan.FromMilliseconds(100)).GetAwaiter().GetResult();
                Expect("reuse verified file", "True", File.Exists(saved).ToString());
                retry.Complete();
            }
            try
            {
                ModelTransfer.Fetch(http, "urn:ten4:test", Path.Combine(root.FullName, "test"),
                    "", _ => { }, default, TimeSpan.FromMilliseconds(100)).GetAwaiter().GetResult();
                Expect("stalled body", "timeout", "completed");
            }
            catch (TimeoutException) { Expect("stalled body", "timeout", "timeout"); }
        }
        finally { root.Delete(true); }
    }

    sealed class Stub(Func<float[], string> run) : ISpeechEngine
    {
        public bool Closed;
        public string Transcribe(float[] samples) => run(samples);
        public void Dispose() => Closed = true;
    }

    static void Recovery()
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var model = SpeechModels.V2;
            var files = model.Accelerated;
            Directory.CreateDirectory(files.PathIn(root.FullName));
            foreach (var name in files.Files)
                File.WriteAllText(Path.Combine(files.PathIn(root.FullName), Path.GetFileName(name)), "fixture");
            using var engine = new Transcriber(new Stub(_ => throw new IOException()), model, "npu", "", null, 0);
            float[] audio = new float[16000];
            int routed = 0;
            try
            {
                var cpu = new Stub(input => ReferenceEquals(input, audio) ? "recovered" : "warmup");
                var result = engine.Recognize(audio, () => engine.LocalCpu(root.FullName, true,
                    _ => throw new Exception("no sherpa files"), path =>
                    {
                        Expect("same model directory", files.PathIn(root.FullName), path);
                        return cpu;
                    }), default);
                Expect("active CPU backend", "CPU, OpenVINO", result.Replacement!.DeviceDetail);
                using var replacement = result.Replacement;
                if (result.Text == "recovered" && replacement?.Model == model) routed++;
            }
            catch (Ten4Exception) { }
            Expect("accelerator-only install recovers on CPU", "1", routed.ToString());
            try
            {
                engine.LocalCpu(root.FullName, false, _ => throw new Exception(), _ => throw new Exception());
                Expect("emulated CPU", "refused", "opened");
            }
            catch (Ten4Exception) { Expect("emulated CPU", "refused", "refused"); }
        }
        finally { root.Delete(true); }

        foreach (var failure in new[] { "resume", "missing", "cancel", "load", "retry", "superseded" })
        {
            using var stop = new CancellationTokenSource();
            float[] audio = new float[16000];
            int loads = 0, retries = 0;
            var cpu = new Stub(input =>
            {
                retries++;
                if (!ReferenceEquals(input, audio) || failure == "retry") throw new IOException();
                return "sample";
            });
            using var initial = new Transcriber(new Stub(_ => failure == "cancel"
                ? throw new OperationCanceledException() : throw new IOException()), SpeechModels.V2, "gpu", "", null, 0);
            try
            {
                var result = initial.Recognize(audio, () =>
                {
                    loads++;
                    if (failure == "missing") throw new FileNotFoundException();
                    if (failure == "load") throw new IOException();
                    if (failure == "superseded") stop.Cancel();
                    return new Transcriber(cpu, SpeechModels.V2, "cpu", "", null, 0);
                }, stop.Token);
                result.Replacement?.Dispose();
                Expect("resume", "resume sample", failure + " " + result.Text);
            }
            catch (Exception e) when (e is IOException or OperationCanceledException)
            {
                Expect("expected failure", "False", (failure == "resume").ToString());
            }
            Expect("one CPU load", failure == "cancel" ? "0" : "1", loads.ToString());
            Expect("same audio once", failure is "resume" or "retry" ? "1" : "0", retries.ToString());
            Expect("CPU released", (failure is "resume" or "retry" or "superseded").ToString(), cpu.Closed.ToString());
        }
    }

    sealed class FakeEngine : ISpeechEngine
    {
        public bool Disposed;
        public string Transcribe(float[] samples) => Disposed ? throw new ObjectDisposedException("engine") : "heard";
        public void Dispose() => Disposed = true;
    }

    sealed class FakeRecorder : ICaptureDevice
    {
        public string? Failure;
        public bool Disposed;
        public Action<byte[], int> Data = null!;
        public Action<Exception?> Done = null!;
        public void Start(Action<byte[], int> data, Action<Exception?> done)
        {
            if (Failure == "start") throw new IOException();
            Data = data;
            Done = done;
        }
        public void Stop() { if (Failure == "stop") throw new IOException(); }
        public void Dispose() => Disposed = true;
    }

    static void Expect(string name, string expected, string actual)
    {
        var ok = expected == actual;
        if (!ok) failures++;
        Console.WriteLine(ok ? $"ok    {name}" : $"FAIL  {name}\n      expected: {expected}\n      actual:   {actual}");
    }

    // MARK: TokenStitch

    const long Frame = 1280;                     // samples per encoder frame
    const long OverlapStart = 13 * 16000;        // window 2 starts at 13 s (frame 162.5)
    const long OverlapEnd = 15 * 16000;          // window 1 ends at 15 s (frame 187.5); middle = frame 175

    static readonly List<string> Pieces = new();

    static int Id(string piece)
    {
        var i = Pieces.IndexOf(piece);
        if (i >= 0) return i;
        Pieces.Add(piece);
        return Pieces.Count - 1;
    }

    static List<(int Id, long At)> Tokens(IEnumerable<(string Piece, double Frame)> spec) =>
        spec.Select(t => (Id(t.Piece), (long)(t.Frame * Frame))).ToList();

    static string Text(IEnumerable<(int Id, long At)> tokens) =>
        string.Concat(tokens.Select(t => Pieces[t.Id])).Replace('▁', ' ').Trim();

    /// The speech, as (piece, frame); window 1 hears frames < 187.5, window 2 frames ≥ 162.5.
    static readonly (string, double)[] Sentence =
    {
        ("▁so", 100), ("▁the", 160), ("▁quick", 164), ("▁bro", 168), ("wn", 170), ("▁fox", 172),
        ("▁jump", 174), ("s", 176),  // straddles the middle (frame 175)
        ("▁over", 180), ("▁the", 184), ("▁la", 189), ("zy", 191), ("▁dog", 195), ("▁today", 200),
    };

    static void Stitching()
    {
        var full = Text(Tokens(Sentence));
        foreach (var drift in new[] { 0, 1, -1, 2, -2 })
        {
            var a = Tokens(Sentence.Where(t => t.Item2 < 187.5));
            var b = Tokens(Sentence.Where(t => t.Item2 >= 162.5).Select(t => (t.Item1, t.Item2 + drift)));
            TokenStitch.Join(a, b, OverlapStart, OverlapEnd, IsWordStart, Frame);
            Expect($"stitch, {drift:+0;-0;0}-frame drift, word straddling the cut", full, Text(a));
        }

        // Gemini's case: "in" one frame before the middle, "the" on it, identical timestamps in both windows.
        (string, double)[] inThe = { ("▁sat", 150), ("▁in", 174), ("▁the", 175), ("▁sun", 179), ("▁all", 190), ("▁day", 194) };
        {
            var a = Tokens(inThe.Where(t => t.Item2 < 187.5));
            var b = Tokens(inThe.Where(t => t.Item2 >= 162.5));
            TokenStitch.Join(a, b, OverlapStart, OverlapEnd, IsWordStart, Frame);
            Expect("stitch, 'in the' at the middle, no drift", "sat in the sun all day", Text(a));
        }

        // Window 1 garbles its last word at the edge (cut-off audio); window 2 has it right.
        {
            var a = Tokens(Sentence.Where(t => t.Item2 < 185).Append(("▁lay", 186.5)));
            var b = Tokens(Sentence.Where(t => t.Item2 >= 162.5));
            TokenStitch.Join(a, b, OverlapStart, OverlapEnd, IsWordStart, Frame);
            Expect("stitch, first window garbles its edge", full, Text(a));
        }

        // Silence across the overlap: nothing in common, the two halves just join.
        {
            var a = Tokens(new[] { ("▁hello", 120.0), ("▁there", 140.0) });
            var b = Tokens(new[] { ("▁general", 196.0), ("▁ken", 200.0), ("obi", 202.0) });
            TokenStitch.Join(a, b, OverlapStart, OverlapEnd, IsWordStart, Frame);
            Expect("stitch, silence in the overlap", "hello there general kenobi", Text(a));
        }

        // No common tokens but speech in the overlap (the windows disagree): cut both at the middle on a word.
        {
            var a = Tokens(new[] { ("▁alpha", 150.0), ("▁beta", 170.0), ("▁gam", 178.0), ("ma", 180.0) });
            var b = Tokens(new[] { ("▁bet", 169.0), ("▁gamma", 177.0), ("▁delta", 192.0) });
            TokenStitch.Join(a, b, OverlapStart, OverlapEnd, IsWordStart, Frame);
            Expect("stitch, windows disagree in the overlap", "alpha beta gamma delta", Text(a));
        }
    }

    static bool IsWordStart(int id) => Pieces[id].StartsWith('▁');

    // MARK: Config

    static void ConfigParsing()
    {
        var c = Config.Parse("""{ "speechDevice": null, "speechModel": null, "modelsDir": null, "replacements": null, "claudePath": null }""");
        var d = new Config();
        Expect("config, nulls get defaults",
            $"{d.SpeechDevice}|{d.SpeechModel}|{d.ModelsDir}|0|", $"{c.SpeechDevice}|{c.SpeechModel}|{c.ModelsDir}|{c.Replacements.Count}|{c.ClaudePath}");

        Expect("config, missing filler keys get defaults", "True|" + string.Join(",", Fillers.Defaults),
            $"{c.RemoveFillers}|{string.Join(",", c.FillerWords)}");
        var noFillers = Config.Parse("""{ "removeFillers": false, "fillerWords": null }""");
        Expect("config, removeFillers off kept, null fillerWords → defaults", "False|" + string.Join(",", Fillers.Defaults),
            $"{noFillers.RemoveFillers}|{string.Join(",", noFillers.FillerWords)}");
        var own = Config.Parse("""{ "fillerWords": ["like"] }""");
        Expect("config, own filler list used", "it's fine", Dictation.Text("it's like fine", own.FillerWords));
        Expect("config, empty filler list removes nothing", "um, fine", Dictation.Text("um, fine", new List<string>()));
        string parsed;
        try
        {
            var nulls = Config.Parse("""{ "removeFillers": null, "fillerWords": ["um", null, "uh"], "speechDevice": "cpu" }""");
            parsed = $"{nulls.RemoveFillers}|{string.Join(",", nulls.FillerWords)}|{nulls.SpeechDevice}|{Fillers.Apply("Um, uh, hello", nulls.FillerWords)}";
        }
        catch (Exception e) { parsed = e.GetType().Name; }
        Expect("config, null removeFillers = on, null filler entries skipped, rest kept", "True|um,uh|cpu|Hello", parsed);

        var legacy = Config.Parse("""{ "modelDir": "/data/ten4/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8" }""");
        Expect("config, 0.2 modelDir → modelsDir", "/data/ten4", legacy.ModelsDir);
        Expect("config, modelDir isn't written back", "False", legacy.ToJson().Contains("\"modelDir\"").ToString());

        var renamed = Config.Parse("""{ "modelDir": "/data/my-parakeet" }""");
        Expect("config, renamed 0.2 folder left alone", d.ModelsDir, renamed.ModelsDir);

        var both = Config.Parse("""{ "modelDir": "/old/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8", "modelsDir": "/new" }""");
        Expect("config, modelsDir wins over modelDir", "/new", both.ModelsDir);

        var atRoot = Config.Parse("""{ "modelDir": "/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/" }""");
        Expect("config, 0.2 modelDir at the root → /", "/", atRoot.ModelsDir);
        var doubled = Config.Parse("""{ "modelDir": "//sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8" }""");
        // On Windows "//x" is a UNC server root, not a folder named x, so it's left alone like a renamed folder.
        if (OperatingSystem.IsWindows())
            Expect("config, 0.2 modelDir as a UNC server root left alone", d.ModelsDir, doubled.ModelsDir);
        else
            Expect("config, 0.2 modelDir under // → /", "/", doubled.ModelsDir);
        var inner = Config.Parse("""{ "modelDir": "/data//ten4/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8" }""");
        Expect("config, 0.2 modelDir keeps the rest as written", "/data//ten4", inner.ModelsDir);
        if (OperatingSystem.IsWindows())
        {
            var windows = Config.Parse("""{ "modelDir": "D:\\data\\ten4\\sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8" }""");
            Expect(@"config, 0.2 Windows modelDir → modelsDir", @"D:\data\ten4", windows.ModelsDir);
            var drive = Config.Parse("""{ "modelDir": "D:\\sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8" }""");
            Expect(@"config, 0.2 modelDir at a drive root → D:\", @"D:\", drive.ModelsDir);
            var driveDoubled = Config.Parse("""{ "modelDir": "D:\\\\sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8" }""");
            Expect(@"config, 0.2 modelDir under D:\\ → D:\", @"D:\", driveDoubled.ModelsDir);
            var mixed = Config.Parse("""{ "modelDir": "D:/\\sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8" }""");
            Expect(@"config, 0.2 modelDir under D:/\ → D:/", "D:/", mixed.ModelsDir);
        }
    }

    // MARK: OpenVINO

    /// The rest fakes the device list; this calls the real binding once so a broken P/Invoke (renamed entry point,
    /// wrong struct layout, error status) still shows up. It only asserts that the calls return. Skipped only when
    /// the native library itself can't load (no OpenVINO package for this OS/arch).
    static void RealOpenVino()
    {
        if (!NativeLibrary.TryLoad("openvino_c", typeof(OpenVino).Assembly, null, out var lib))
        {
            Console.WriteLine("skip  openvino, real runtime: native library not loadable here");
            return;
        }
        NativeLibrary.Free(lib);
        var outcome = "returned";
        try
        {
            var version = OpenVino.RuntimeVersion() ?? throw new Exception("RuntimeVersion() returned null with the library loaded");
            using var core = new OpenVino.Core();
            var devices = core.Devices();
            Console.WriteLine($"      OpenVINO {version.Split('-')[0]}: {string.Join(", ", devices)}");
        }
        catch (Exception e) { outcome = $"{e.GetType().Name}: {e.Message}"; }
        Expect("openvino, real RuntimeVersion + Core.Devices", "returned", outcome);
    }

    // MARK: Crash markers

    static void Markers()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ten4-check-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            var v2npu = CrashMarkers.Key(SpeechModels.V2, "npu");
            File.WriteAllLines(Path.Combine(dir, $"openvino-loading-{v2npu}.txt"), new[] { "999999 1", "Parakeet v2 on the NPU" });
            Expect("marker, left by a dead process = crashed", "Parakeet v2 on the NPU", CrashMarkers.Crashed(dir, v2npu) ?? "null");
            Expect("marker, only blocks its own model+device", "null", CrashMarkers.Crashed(dir, CrashMarkers.Key(SpeechModels.V2, "gpu")) ?? "null");

            var v3npu = CrashMarkers.Key(SpeechModels.V3, "npu");
            using (CrashMarkers.Hold(dir, v3npu, "Parakeet v3 on the NPU"))
                Expect("marker, held by this process isn't a crash", "null", CrashMarkers.Crashed(dir, v3npu) ?? "null");
            Expect("marker, removed when the load ends", "False", File.Exists(Path.Combine(dir, $"openvino-loading-{v3npu}.txt")).ToString());

            CrashMarkers.Hold(dir, v3npu, "Parakeet v3 on the NPU");  // a load still running at Quit
            CrashMarkers.ReleaseAll();
            Expect("marker, removed on Quit/shutdown", "False", File.Exists(Path.Combine(dir, $"openvino-loading-{v3npu}.txt")).ToString());

            // Load skips the crashed attempt and says why; picking the device again (retryAfterCrash) clears it.
            var tried = new List<string>();
            var reason = "";
            try
            {
                Transcriber.Load("parakeet-v2", "npu", dir, 0, (m, f) => { tried.Add(f.Dir); throw new Ten4Exception("not downloaded"); });
            }
            catch (Ten4Exception e) { reason = e.Message; }
            Expect("load, crashed NPU attempt skipped", "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8", string.Join(",", tried));
            Expect("load, says it crashed last time", "True", reason.Contains("crashed while loading Parakeet v2 on the NPU").ToString());
            tried.Clear();
            try { Transcriber.Load("parakeet-v2", "npu", dir, 0, (m, f) => { tried.Add(f.Dir); throw new Ten4Exception("not downloaded"); }, retryAfterCrash: true); }
            catch (Ten4Exception e) { reason = e.Message; }
            // This machine has no NPU: the retried attempt runs and fails on that, before fetching the NPU build.
            Expect("load, retry after crash tries the NPU again", "True", (reason.Contains("Parakeet v2 on the NPU failed: OpenVINO found no NPU")
                                                                         && !reason.Contains("crashed")).ToString());
            Expect("load, no NPU = NPU build not downloaded", "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8", string.Join(",", tried));
        }
        finally { Directory.Delete(dir, true); }
    }

    /// The device enumeration itself crashed last time: neither auto nor a named npu/gpu may run it again
    /// (or fetch the NPU build) until the device is picked again.
    static void ProbeCrash()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ten4-check-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var marker = Path.Combine(dir, "openvino-loading-npu-check.txt");
        try
        {
            foreach (var device in new[] { "npu", "gpu", "auto" })
            {
                Transcriber.ForgetDevices();
                File.WriteAllLines(marker, new[] { "999999 1", "the NPU check" });
                var tried = new List<string>();
                var reason = "";
                try { Transcriber.Load("parakeet-v2", device, dir, 0, (m, f) => { tried.Add(f.Dir); throw new Ten4Exception("not downloaded"); }); }
                catch (Ten4Exception e) { reason = e.Message; }
                Expect($"probe crash, {device}: says so", "True", reason.Contains("crashed during the NPU check").ToString());
                Expect($"probe crash, {device}: no NPU build fetched", "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8", string.Join(",", tried));
                Expect($"probe crash, {device}: enumeration not rerun (marker untouched)", "999999 1", File.ReadLines(marker).First());
            }
            Transcriber.ForgetDevices();
            File.WriteAllLines(marker, new[] { "999999 1", "the NPU check" });
            Expect("probe crash, PlannedDevice npu → cpu", "cpu", Transcriber.PlannedDevice(SpeechModels.V2, "npu", dir));
            var retried = "";
            try { Transcriber.Load("parakeet-v2", "npu", dir, 0, (m, f) => throw new Ten4Exception("not downloaded"), retryAfterCrash: true); }
            catch (Ten4Exception e) { retried = e.Message; }
            Expect("probe crash, retry asks OpenVINO again", "True", (!retried.Contains("crashed") && retried.Contains("OpenVINO found no NPU")).ToString());
            Expect("probe crash, retry leaves no marker", "False", File.Exists(marker).ToString());
            Expect("PlannedDevice, named npu with no NPU here → cpu", "cpu", Transcriber.PlannedDevice(SpeechModels.V2, "npu", dir));
        }
        finally
        {
            Transcriber.ForgetDevices();
            Directory.Delete(dir, true);
        }
    }

    /// The same choices on a machine whose OpenVINO lists an NPU: a named npu goes to the NPU build first.
    static void NpuPresent()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ten4-check-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var noNpu = Transcriber.FakeDevices;
        try
        {
            Transcriber.FakeDevices = () => new() { "CPU", "GPU.0", "NPU" };
            Transcriber.ForgetDevices();
            Expect("PlannedDevice, named npu with an NPU here → npu", "npu", Transcriber.PlannedDevice(SpeechModels.V2, "npu", dir));
            var tried = new List<string>();
            try { Transcriber.Load("parakeet-v2", "npu", dir, 0, (m, f) => { tried.Add(f.Dir); throw new Ten4Exception("not downloaded"); }); }
            catch (Ten4Exception) { }
            Expect("load, NPU here = NPU build fetched first", "parakeet-tdt-0.6b-v2-ov,sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8", string.Join(",", tried));
        }
        finally
        {
            Transcriber.FakeDevices = noNpu;
            Transcriber.ForgetDevices();
            Directory.Delete(dir, true);
        }
    }

    /// HttpClient's timeout is a TaskCanceledException with nothing cancelled: a failure that falls back, not a
    /// user cancel. A real cancel still stops the load.
    static void Timeouts()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ten4-check-" + Guid.NewGuid().ToString("N"));
        try
        {
            var tried = new List<string>();
            var reason = "";
            try
            {
                Transcriber.Load("parakeet-ultra", "cpu", dir, 0, (m, f) =>
                {
                    tried.Add(f.Dir);
                    if (m == SpeechModels.Ultra) throw new TaskCanceledException("The request was canceled due to the configured HttpClient.Timeout of 1800 seconds elapsing.");
                    throw new Ten4Exception("not downloaded");
                });
            }
            catch (Ten4Exception e) { reason = e.Message; }
            Expect("timeout, falls back to v2 on the CPU", "sherpa-onnx-nemo-parakeet-ultra-int8,sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8", string.Join(",", tried));
            Expect("timeout, reported", "True", reason.Contains("Parakeet Ultra on the CPU failed: The request was canceled due to the configured HttpClient.Timeout").ToString());

            using var cts = new CancellationTokenSource();
            var outcome = "";
            try { Transcriber.Load("parakeet-ultra", "cpu", dir, 0, (m, f) => { cts.Cancel(); cts.Token.ThrowIfCancellationRequested(); }, cancel: cts.Token); }
            catch (OperationCanceledException) { outcome = "cancelled"; }
            catch (Exception e) { outcome = e.GetType().Name; }
            Expect("cancel, stops the load (no fallback)", "cancelled", outcome);
        }
        finally { if (Directory.Exists(dir)) Directory.Delete(dir, true); }
    }

    /// Finding 1: a models dir that doesn't exist yet (fresh machine) must not blow up before the download.
    static void FreshModelsDir()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ten4-check-" + Guid.NewGuid().ToString("N"), "models");
        var error = "";
        try { Transcriber.Load("parakeet-v2", "npu", dir, 0, (m, f) => throw new Ten4Exception("not downloaded"), retryAfterCrash: true); }
        catch (Exception e) { error = e.GetType().Name; }
        Expect("load, fresh machine with no models dir reaches the download", "Ten4Exception", error);
        Directory.Delete(Path.GetDirectoryName(dir)!, true);
    }

    // MARK: Dictation phrases

    /// test-phrases/fillers.tsv, shared with the Mac (`Ten4 --check-phrases`): both must paste exactly this.
    /// "heard<TAB>pasted[<TAB>word|word]": default filler words unless the third column lists them ("-" = none).
    static void Phrases()
    {
        var path = Path.Combine(AppContext.BaseDirectory, "test-phrases", "fillers.tsv");
        var lines = File.ReadAllLines(path).Where(l => l.Length > 0 && !l.StartsWith('#')).ToList();
        Expect("phrases, file read", "True", (lines.Count > 0).ToString());
        // The file writes a line break as \n and a carriage return as \r.
        static string Unescape(string s) => s.Replace("\\r", "\r").Replace("\\n", "\n");
        foreach (var line in lines)
        {
            var cols = line.Split('\t');
            if (cols.Length is not (2 or 3)) { Expect("phrases, line format", "heard<TAB>pasted[<TAB>words]", line); continue; }
            IReadOnlyList<string> words = cols.Length == 3 ? (cols[2] == "-" ? Array.Empty<string>() : cols[2].Split('|')) : Fillers.Defaults;
            Expect("phrase: " + cols[0], Unescape(cols[1]), Dictation.Text(Unescape(cols[0]), words));
        }

        // Repeated letters once made the Mac's regex backtrack for seconds; the scanner must stay linear.
        var hostile = new[] { "aaaaaaaaaa", "a-a-a-a", "ab ab ab ab", "mmmmmmmmmmmmmmmmmmmm" };
        var text = string.Concat(Enumerable.Repeat("aaaaaaaaaaaaaaaaaaaaaaaaab a-a-a-a-a-ab ab ab ab abx ", 400));
        var clock = System.Diagnostics.Stopwatch.StartNew();
        Fillers.Apply(text, hostile);
        Expect($"phrases, hostile word list under 1 s ({text.Length} characters)", "True", (clock.ElapsedMilliseconds < 1000).ToString());
    }
}
