using System.Text.Json;
using System.Text.Json.Nodes;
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
    public Dictionary<string, string> Profiles { get; set; } = new();

    // Preserve the install root, package name, architecture, publisher and
    // relative executable. Only normalize recognized version directories.
    internal static string ProfileKey(string path)
    {
        var key = Regex.Replace(path.Replace('/', '\\'),
            @"(?i)(\\WindowsApps\\[^\\_]+)_\d+\.\d+\.\d+\.\d+(_[^\\_]+_[^\\_]*_[a-z0-9]+\\)", "$1_*$2");
        return Regex.Replace(key, @"(?i)(\\[^\\]+\\)app-\d+\.\d+\.\d+(?:\.\d+)?\\(?=[^\\]+\.exe$)", @"$1app-*\");
    }

    public string? Profile(string? executable)
    {
        if (string.IsNullOrWhiteSpace(executable)) return null;
        var id = ProfileKey(executable);
        var matches = Profiles.Where(p => string.Equals(ProfileKey(p.Key), id, StringComparison.OrdinalIgnoreCase))
            .Select(p => p.Value).Distinct().ToArray();
        if (matches.Length == 0) return null;
        return matches.Length == 1 && matches[0] is "terminal" or "technical" or "email" or "casual"
            ? matches[0] : "terminal"; // conflicting legacy entries stay local until reset
    }

    public void SetProfile(string executable, string? name)
    {
        var id = ProfileKey(executable);
        foreach (var key in Profiles.Keys.Where(k => string.Equals(ProfileKey(k), id, StringComparison.OrdinalIgnoreCase)).ToArray())
            Profiles.Remove(key);
        if (name != null) Profiles[id] = name;
    }

    public string? DictationProfile(string? executable) =>
        string.IsNullOrWhiteSpace(executable) || LoadError != null ? "terminal" : Profile(executable);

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
    public bool RemoveFillers { get; set; } = true;
    /// Whole words, any case; stretched spellings ("ummm") match too.
    public List<string> FillerWords { get; set; } = Fillers.Defaults.ToList();
    public int HistoryDays { get; set; }
    public bool CommandKey { get; set; }
    public bool ClaudeRewrites { get; set; }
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

    string? original;
    string? source;
    [JsonIgnore] public string? LoadError { get; private init; }
    [JsonIgnore] public string? SaveError { get; private set; }

    public static Config Load(string? path = null)
    {
        path ??= FilePath;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            string data;
            try { data = File.ReadAllText(path); }
            catch (FileNotFoundException)
            {
                data = new Config().ToJson();
                AtomicWrite(path, data, false);
            }
            var config = Parse(data);
            config.source = path;
            config.original = data;
            return config;
        }
        catch (Exception e) { return new Config { source = path, LoadError = e.Message }; }
    }

    /// Reads config.json text. A key set to null, or missing, gets its default (JSON null would otherwise land
    /// in non-nullable settings and crash the tray menu); a 0.2 "modelDir" becomes "modelsDir".
    public static Config Parse(string json)
    {
        if (JsonNode.Parse(json) is not JsonObject obj) throw new JsonException("Expected settings object");
        foreach (var key in obj.Where(p => p.Value == null).Select(p => p.Key).ToList()) obj.Remove(key);
        var c = obj.Deserialize<Config>(Json)!;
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

    static void AtomicWrite(string path, string data, bool overwrite)
    {
        var temp = path + "." + Guid.NewGuid();
        try { File.WriteAllText(temp, data); File.Move(temp, path, overwrite); }
        finally { File.Delete(temp); }
    }

    public bool Save()
    {
        try
        {
            if (original == null || source == null || File.ReadAllText(source) != original)
                throw new IOException("Check config.json and restart Ten4.");
            var data = ToJson();
            AtomicWrite(source, data, true);
            original = data;
            SaveError = null;
            return true;
        }
        catch (Exception e) { SaveError = e.Message; return false; }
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
