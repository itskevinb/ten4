using System.Diagnostics;

namespace Ten4;

/// <summary>
/// A native crash inside OpenVINO (driver, plugin) kills the process before any catch or finally runs.
/// So each risky step (the NPU check, each model+device load) writes a marker holding this process's id
/// and start time, and removes it when the step ends either way. A marker whose process is gone means that
/// step crashed Ten4, and it's skipped until the user picks the device again. Markers of this process are
/// also removed on a clean exit or Windows shutdown (<see cref="ReleaseAll"/>), which can end a slow first
/// NPU compile without a crash.
/// </summary>
public static class CrashMarkers
{
    static readonly object Gate = new();
    static readonly HashSet<string> Held = new();

    static CrashMarkers() => AppDomain.CurrentDomain.ProcessExit += (_, _) => ReleaseAll();

    static string PathFor(string modelsDir, string key) => Path.Combine(modelsDir, $"openvino-loading-{key}.txt");

    public static string Key(SpeechModel model, string device) => $"{model.Id}-{device}";

    /// What crashed ("Parakeet v2 on the NPU") if a dead process left this marker, else null.
    public static string? Crashed(string modelsDir, string key)
    {
        var path = PathFor(modelsDir, key);
        try
        {
            if (!File.Exists(path)) return null;
            var lines = File.ReadAllLines(path);
            lock (Gate) if (Held.Contains(path)) return null;  // this process, still at it
            if (lines.Length > 0 && Alive(lines[0])) return null;  // another Ten4 (a self-test) is loading now
            return lines.Length > 1 ? lines[1] : key;
        }
        catch (IOException) { return null; }
    }

    /// Writes the marker; disposing the result removes it.
    public static IDisposable Hold(string modelsDir, string key, string what)
    {
        var path = PathFor(modelsDir, key);
        Directory.CreateDirectory(modelsDir);
        using (var self = Process.GetCurrentProcess())
            File.WriteAllLines(path, new[] { $"{self.Id} {self.StartTime.ToUniversalTime().Ticks}", what });
        lock (Gate) Held.Add(path);
        return new Release(path);
    }

    public static void Clear(string modelsDir, string key) => Delete(PathFor(modelsDir, key));

    /// Removes this process's markers: Quit, Windows shutdown, process exit.
    public static void ReleaseAll()
    {
        string[] paths;
        lock (Gate) paths = Held.ToArray();
        foreach (var p in paths) Delete(p);
    }

    static void Delete(string path)
    {
        lock (Gate) Held.Remove(path);
        try { File.Delete(path); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    static bool Alive(string idLine)
    {
        var parts = idLine.Split(' ');
        if (parts.Length != 2 || !int.TryParse(parts[0], out var pid) || !long.TryParse(parts[1], out var started)) return false;
        try
        {
            using var p = Process.GetProcessById(pid);
            return p.StartTime.ToUniversalTime().Ticks == started;  // not a reused id
        }
        catch (Exception) { return false; }
    }

    sealed class Release(string path) : IDisposable
    {
        public void Dispose() => Delete(path);
    }
}
