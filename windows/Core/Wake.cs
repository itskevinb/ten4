using System.Text.RegularExpressions;

namespace Ten4;

/// <summary>"Hey Claude, …" at the start of a dictation turns it into a Claude request (same rules as the Mac app).</summary>
public static class Wake
{
    // Plus how Parakeet tends to hear it: "hate Claude", "hey cloud", "okay Claude"; Ultra on the Mac: "hey Clark".
    static readonly Regex WakeRegex = new(
        @"^\s*(?:hey|hi|hay|hate|heh|okay|ok|yo)[\s,.!]+(?:claude|cloud|clawed|claud|clod|clyde|clock|cloak|cload|claw|claws|clark|claro)\b[\s,.!?:;-]*(.*)$",
        RegexOptions.IgnoreCase | RegexOptions.Singleline);

    static readonly Regex CancelRegex = new(
        @"^(?:stop|cancel|never ?mind|forget it|abort)\b[\s.!]*(?:that|it|this)?[\s.!]*$", RegexOptions.IgnoreCase);

    /// The request after the wake phrase, or null if the dictation doesn't start with it.
    public static string? Request(string text)
    {
        var m = WakeRegex.Match(text);
        return m.Success ? m.Groups[1].Value.Trim() : null;
    }

    public static bool IsCancel(string request) => CancelRegex.IsMatch(request);
}
