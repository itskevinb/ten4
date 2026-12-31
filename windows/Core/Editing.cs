using System.Text.RegularExpressions;

namespace Ten4;

public sealed record Highlight(string Text, int Offset, long Input)
{
    // A mixed or unsupported TextPattern attribute is not evidence of write access.
    public static bool Editable(bool enabled, bool password, object? readOnly, bool valueReadOnly) =>
        enabled && !password && readOnly is false && !valueReadOnly;

    public static bool Stable(string text, int offset, string latestText, int latestOffset, object? readOnly) =>
        readOnly is false && text == latestText && offset == latestOffset;

    public bool Matches(Highlight? current) => this == current && Offset >= 0 && Text.Length is > 0 and <= 20000;
}

public static class Editing
{
    static string Normalize(string request) => request.Trim().TrimEnd('.', '?', '!').ToLowerInvariant();

    public static bool Rewrite(string request) => Regex.IsMatch(Normalize(request),
        @"^(?:please )?(?:rewrite|rephrase|shorten|proofread|polish|translate|simplify|fix) (?:this|the selection)(?: (?:in|as|to|more|less|for|with|into) .+)?$");

    public static string? Local(string request, string text)
    {
        switch (Normalize(request))
        {
            case "make this upper case":
            case "make this uppercase": return text.ToUpperInvariant();
            case "remove the extra spaces": return Regex.Replace(text, " {2,}", " ");
            case "turn this into bullet points": return Lines(text, true);
            case "number these lines": return Lines(text, false);
            default: return null;
        }
    }

    static string Lines(string text, bool bullets)
    {
        int number = 0;
        return Regex.Replace(text, @"[^\r\n]+", match =>
            string.IsNullOrWhiteSpace(match.Value) ? match.Value :
                (bullets ? "• " : $"{++number}. ") + match.Value);
    }
}
