// Runs Ten4's Windows core on any OS, for testing against the Mac app:
//   check numbers <phrase>...         spoken-number pass (same output format as `Ten4 --numbers`)
//   check fillers <phrase>...         filler-word pass alone, default words (same output format as `Ten4 --fillers`)
//   check pipeline <phrase>...        wake detection, else what a dictation pastes (fillers + numbers + punctuation)
//   check batch <model dir> <list>    transcribe 16-bit WAVs listed in a file: "path<TAB>text", then timing
//   check stt [--speech-model M] [--speech-device D] [--models DIR] [--static] [--dir OV_MODEL_DIR [--f32]] <wav or @list>...
//                                     the app's model/device choice with CPU fallback; --static = NPU-style 15 s windows
//   check test                        stitching, config, crash-marker, filler-phrase checks (no model files needed)
//   check claude <request>            one "Hey Claude" request through the local claude CLI
using System.Diagnostics;
using Ten4;

var cmd = args.FirstOrDefault();
var rest = args.Skip(1).ToArray();
switch (cmd)
{
    case "numbers":
        foreach (var p in rest) Console.WriteLine($"{p} → {SpokenNumbers.Apply(p)}");
        break;
    case "fillers":
        foreach (var p in rest) Console.WriteLine($"{p} → {Fillers.Apply(p)}");
        break;
    case "pipeline":
        foreach (var p in rest)
        {
            var text = Dictation.Text(p, null);
            Console.WriteLine(Wake.Request(text) is { } req ? $"{p} → CLAUDE: {req}{(Wake.IsCancel(req) ? " (cancel)" : "")}"
                                                            : $"{p} → {Dictation.Text(p, Fillers.Defaults)}");
        }
        break;
    case "batch":
    {
        var sw = Stopwatch.StartNew();
        using var t = Transcriber.FromSherpaDir(rest[0]);
        Console.Error.WriteLine($"model load + warm-up: {sw.ElapsedMilliseconds} ms");
        var times = new List<(double Audio, long Ms)>();
        foreach (var path in File.ReadAllLines(rest[1]).Where(l => l.Length > 0))
        {
            var samples = Wav.Read16kMono(path);
            sw.Restart();
            var text = t.Transcribe(samples);
            times.Add((samples.Length / 16000.0, sw.ElapsedMilliseconds));
            Console.WriteLine($"{path}\t{text}");
        }
        var ms = times.Select(x => x.Ms).Order().ToList();
        Console.Error.WriteLine($"{ms.Count} files: median {ms[ms.Count / 2]} ms, p90 {ms[ms.Count * 9 / 10]} ms, " +
                                $"max {ms[^1]} ms; audio median {times.Select(x => x.Audio).Order().ElementAt(ms.Count / 2):F1} s");
        break;
    }
    case "stt":
    {
        string? model = null, device = null, dir = null, models = Path.Combine(AppContext.BaseDirectory, "../../../../models");
        bool forceStatic = false, f32 = false;
        var wavs = new List<string>();
        for (int i = 0; i < rest.Length; i++)
        {
            switch (rest[i])
            {
                case "--speech-model": model = rest[++i]; break;
                case "--speech-device": device = rest[++i]; break;
                case "--models": models = rest[++i]; break;
                case "--static": forceStatic = true; break;
                case "--f32": f32 = true; break;
                case "--dir": dir = rest[++i]; break;
                default:
                    if (rest[i].StartsWith('@')) wavs.AddRange(File.ReadAllLines(rest[i][1..]).Where(l => l.Length > 0).Select(l => l.Split('\t')[0]));
                    else wavs.Add(rest[i]);
                    break;
            }
        }
        Console.Error.WriteLine(Transcriber.DescribeDevices());
        using var t = dir != null ? Transcriber.FromOpenVinoDir(dir, device ?? "CPU", forceStatic, f32) : Transcriber.Load(model, device, Path.GetFullPath(models), 0,
            (_, files) => { if (!files.Present(Path.GetFullPath(models))) throw new Ten4Exception($"{files.Dir} not downloaded"); },
            s => Console.Error.WriteLine("  … " + s), forceStatic: forceStatic);
        Console.Error.WriteLine($"model {t.Model.Id} on {t.DeviceDetail}; load + warm-up {t.LoadMs} ms" +
                                (t.Fallback != null ? $"\nFALLBACK: {t.Fallback}" : ""));
        foreach (var path in wavs)
        {
            var samples = Wav.Read16kMono(path);
            var sw = Stopwatch.StartNew();
            var text = t.Transcribe(samples);
            Console.Error.WriteLine($"  {sw.ElapsedMilliseconds} ms for {samples.Length / 16000.0:F1} s");
            Console.WriteLine($"{path}\t{text}");
        }
        break;
    }
    case "test":
        return Tests.Run();
    case "claude":
    {
        var sw = Stopwatch.StartNew();
        var reply = await ClaudeAgent.Ask(string.Join(" ", rest), "Terminal", new Config { AgentPermissionMode = "default" },
            label => Console.Error.WriteLine($"  … {label}"));
        Console.WriteLine($"{sw.ElapsedMilliseconds} ms → {reply}");
        break;
    }
    default:
        Console.Error.WriteLine("usage: check numbers|pipeline|batch|stt|test|claude ...");
        return 2;
}
return 0;
