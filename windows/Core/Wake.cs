using System.Text.RegularExpressions;

namespace Ten4;

/// <summary>"Hey Claude, …" at the start of a dictation turns it into a Claude request (same rules as the Mac app).</summary>
public static class Wake
{
    // Plus how Parakeet tends to hear it: "hate Claude", "hey cloud", "okay Claude"; Ultra on the Mac: "hey Clark".
    static readonly Regex WakeRegex = new(
        @"^\s*(?:(?:hi|okay|ok|yo)[\s,.!]+claude|(?:hey|hay|hate|heh)[\s,.!]+(?:claude|cloud|clawed|claud|clod|clyde|clock|cloak|cload|claw|claws|clark|claro))\b(?<boundary>)[\s,.!?:;-]*(.*)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Singleline);

    static readonly Regex CancelRegex = new(
        @"^(?:stop|cancel|never ?mind|forget it|abort)\b[\s.!?,:;-]*(?:that|it|this)?[\s.!?,:;-]*$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// The request after the wake phrase, or null if the dictation doesn't start with it.
    public static string? Request(string text)
    {
        var m = WakeRegex.Match(text);
        if (!m.Success || SupplementaryWord(text, m.Groups["boundary"].Index)) return null;
        return m.Groups[1].Value.Trim();
    }

    internal static bool SupplementaryWord(string text, int index) =>
        index >= 0 && index < text.Length && char.IsHighSurrogate(text[index])
        && System.Text.Rune.TryGetRuneAt(text, index, out var rune)
        && (System.Text.Rune.IsLetterOrDigit(rune) || System.Text.Rune.GetUnicodeCategory(rune)
            is System.Globalization.UnicodeCategory.NonSpacingMark or System.Globalization.UnicodeCategory.SpacingCombiningMark);

    public static bool IsCancel(string request) => CancelRegex.IsMatch(request);
}
