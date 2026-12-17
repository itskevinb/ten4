using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Ten4;

/// <summary>One line per dictation or Claude request in %APPDATA%\Ten4\log.jsonl.</summary>
public sealed record Record
{
    public DateTime Date { get; init; } = DateTime.UtcNow;
    public required string Mode { get; init; }          // "dictate" | "agent" | "model" (a speech model load)
    public string? SpeechModel { get; init; }
    public string? SpeechDevice { get; init; }
    public string? App { get; init; }
    public double AudioSeconds { get; init; }
    public int SttMs { get; init; }
    public required string Text { get; init; }
    /// Dictation only: Text before filler words were taken out, when that changed it.
    public string? BeforeFillers { get; init; }
    public string? Delivery { get; init; }
    public string? Reply { get; set; }
    public string? Error { get; set; }
    public int? ClaudeMs { get; set; }
}

public static class Log
{
    static readonly object Gate = new();
    static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    public static string FilePath => Path.Combine(Config.SupportDir, "log.jsonl");

    public static Action? Failed;
    public static void Append(Record r) => Append(r, FilePath);

    internal static void Append(Record r, string path)
    {
        try { Write(r, path); }
        catch (Exception) { Failed?.Invoke(); }
    }

    static void Protect(string path)
    {
        if (OperatingSystem.IsWindows())
        {
            using var who = WindowsIdentity.GetCurrent();
            var acl = new FileSecurity();
            acl.SetAccessRuleProtection(true, false);
            acl.AddAccessRule(new FileSystemAccessRule(who.User!, FileSystemRights.FullControl, AccessControlType.Allow));
            new FileInfo(path).SetAccessControl(acl);
        }
        else File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite);
    }

    public static void Maintain(int days, bool delete = false)
    {
        try { Maintain(FilePath, days, delete); }
        catch (Exception) { Failed?.Invoke(); }
    }

    internal static void Maintain(string path, int days, bool delete)
    {
        lock (Gate)
        {
            if (delete) { File.Delete(path); return; }
            if (!File.Exists(path)) return;
            Protect(path);
            if (days <= 0) return;
            var cutoff = DateTime.UtcNow.AddDays(-Math.Min(days, 36500));
            var temp = path + "." + Guid.NewGuid();
            try
            {
                File.Create(temp).Dispose();
                Protect(temp);
                using (var output = new StreamWriter(temp))
                {
                    foreach (var line in File.ReadLines(path))
                    {
                        try
                        {
                            using var row = JsonDocument.Parse(line);
                            if (row.RootElement.ValueKind == JsonValueKind.Object &&
                                row.RootElement.TryGetProperty("date", out var date) && date.ValueKind == JsonValueKind.String &&
                                date.TryGetDateTimeOffset(out var stamp) && stamp.UtcDateTime < cutoff) continue;
                        }
                        catch (JsonException) { }
                        output.WriteLine(line);
                    }
                }
                File.Move(temp, path, true);
            }
            finally { File.Delete(temp); }
        }
    }

    internal static void Write(Record r, string path)
    {
        lock (Gate)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            if (!File.Exists(path))
            {
                using (File.Open(path, FileMode.CreateNew)) { }
            }
            Protect(path);
            File.AppendAllText(path, JsonSerializer.Serialize(r, Json) + "\n");
        }
    }
}
