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
    public static void Append(Record r)
    {
        try { Write(r, FilePath); }
        catch (Exception) { Failed?.Invoke(); }
    }

    internal static void Write(Record r, string path)
    {
        lock (Gate)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.AppendAllText(path, JsonSerializer.Serialize(r, Json) + "\n");
        }
    }
}
