using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Ten4;

/// <summary>Settings in %APPDATA%\Ten4\config.json. Missing keys keep their defaults.</summary>
public sealed class Config
{
    public static string SupportDir { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Ten4");
    static string FilePath => Path.Combine(SupportDir, "config.json");

    /// Where the speech models live, one folder per model build (downloaded on first use).
    public string ModelsDir { get; set; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ten4", "models");
    /// parakeet-v2 / parakeet-v3 / parakeet-ultra (same ids as the Mac's speechModel).
    public string SpeechModel { get; set; } = SpeechModels.V2.Id;
    /// auto (NPU if there is one, else CPU) / npu / gpu (Intel GPU) / cpu.
    public string SpeechDevice { get; set; } = "auto";
    /// Empty = find claude.exe (native installer) or claude.cmd (npm) on its own.
    public string ClaudePath { get; set; } = "";
    /// Null = the CLI's default model.
    public string? AgentModel { get; set; }
    public string AgentPermissionMode { get; set; } = "auto";
    /// Whole-word fixes for words Parakeet keeps mishearing, e.g. "cloud code" → "Claude Code".
    public Dictionary<string, string> Replacements { get; set; } = new();
    /// Take filler sounds ("um", "uh") out of what a dictation pastes. "Hey Claude" requests keep them.
    [JsonConverter(typeof(NullIsTrue))]
    public bool RemoveFillers { get; set; } = true;
    /// Whole words, any case; stretched spellings ("ummm") match too.
    public List<string> FillerWords { get; set; } = Fillers.Defaults.ToList();
    public bool DisableWake { get; set; }
    public int SpeechThreads { get; set; }
    /// 0.2's single-model setting (the sherpa-onnx v2 folder itself); read once and turned into ModelsDir.
    [JsonPropertyName("modelDir"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? LegacyModelDir { get; set; }

    static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.Never,
    };

    public static Config Load()
    {
        try
        {
            if (File.Exists(FilePath)) return Parse(File.ReadAllText(FilePath));
        }
        catch (JsonException) { }
        var fresh = new Config();
        fresh.Save();
        return fresh;
    }

    /// Reads config.json text. A key set to null, or missing, gets its default (JSON null would otherwise land
    /// in non-nullable settings and crash the tray menu); a 0.2 "modelDir" becomes "modelsDir".
    public static Config Parse(string json)
    {
        var c = JsonSerializer.Deserialize<Config>(json, Json) ?? new();
        var defaults = new Config();
        if (string.IsNullOrWhiteSpace(c.ModelsDir)) c.ModelsDir = defaults.ModelsDir;
        // Only the standard folder name (the README said to copy that folder): its parent is then the models dir.
        // A renamed folder can't be found under any models dir, so it's left alone and v2 downloads again.
        var legacy = c.LegacyModelDir?.TrimEnd('\\', '/');
        if (!string.IsNullOrWhiteSpace(legacy) && c.ModelsDir == defaults.ModelsDir
            && Path.GetFileName(legacy) == SpeechModels.V2.Sherpa.Dir && LegacyParent(legacy) is { Length: > 0 } parent)
            c.ModelsDir = parent;
        c.LegacyModelDir = null;
        if (string.IsNullOrWhiteSpace(c.SpeechModel)) c.SpeechModel = defaults.SpeechModel;
        if (string.IsNullOrWhiteSpace(c.SpeechDevice)) c.SpeechDevice = defaults.SpeechDevice;
        c.ClaudePath ??= defaults.ClaudePath;
        if (string.IsNullOrWhiteSpace(c.AgentPermissionMode)) c.AgentPermissionMode = defaults.AgentPermissionMode;
        c.Replacements ??= new();
        // null = the defaults; a null entry in the list is skipped.
        c.FillerWords = c.FillerWords == null ? Fillers.Defaults.ToList() : c.FillerWords.Where(w => w != null).ToList();
        return c;
    }

    /// The folder above a 0.2 modelDir, cut from the text as written: Path.GetDirectoryName would turn '/' into '\'
    /// on Windows. "/data/ten4/x" → "/data/ten4", "C:\x" → "C:\", "/x" → "/", "x" → "" (none). A root keeps only
    /// its first separator ("D:\\x" → "D:\", "//x" → "/").
    static string LegacyParent(string path)
    {
        var withSeparator = path[..^Path.GetFileName(path).Length];
        var parent = withSeparator.TrimEnd('\\', '/');
        if (parent.Length > 0 && !parent.EndsWith(':')) return parent;
        return withSeparator.Length > parent.Length ? withSeparator[..(parent.Length + 1)] : withSeparator;
    }

    public void Save()
    {
        Directory.CreateDirectory(SupportDir);
        File.WriteAllText(FilePath, ToJson());
    }

    public string ToJson() => JsonSerializer.Serialize(this, Json);

    public static string ConfigFile => FilePath;

    /// Longest first, whole words, case-insensitive.
    public string ApplyReplacements(string text)
    {
        var fixes = Replacements.Where(r => r.Key.Length > 0)
            .OrderByDescending(r => r.Key.Length).ThenBy(r => r.Key, StringComparer.Ordinal).ToList();
        if (fixes.Count == 0) return text;
        var pattern = string.Join("|", fixes.Select(f => @"\b" + Regex.Escape(f.Key) + @"\b"));
        return Regex.Replace(text, pattern,
            m => fixes.FirstOrDefault(f => string.Equals(f.Key, m.Value, StringComparison.OrdinalIgnoreCase)).Value ?? m.Value,
            RegexOptions.IgnoreCase);
    }
}

/// <summary>A bool whose JSON null means true (its default), so "removeFillers": null doesn't reset config.json.</summary>
sealed class NullIsTrue : JsonConverter<bool>
{
    public override bool HandleNull => true;
    public override bool Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        reader.TokenType == JsonTokenType.Null || reader.GetBoolean();
    public override void Write(Utf8JsonWriter writer, bool value, JsonSerializerOptions options) => writer.WriteBooleanValue(value);
}
