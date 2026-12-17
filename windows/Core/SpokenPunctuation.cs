using System.Text.RegularExpressions;

namespace Ten4;

/// <summary>
/// Port of the Mac app's SpokenPunctuation.swift; keep the two in step.
/// "bring a jacket comma it's cold" → "bring a jacket, it's cold".
/// Parakeet already punctuates on its own, so each rule also swallows the punctuation it put
/// around the spoken word. No "new line": a pasted line break runs the command in a shell.
/// </summary>
public static class SpokenPunctuation
{
    // Marks we insert carry this prefix until clean-up, so spacing and capitals are fixed
    // only around them, never inside "$1,250", "192.0.2.10" or "iCloud".
    const string Tag = "\u0001";

    static readonly (Regex, string)[] Rules = new (string Word, string Mark)[]
    {
        ("question mark", "?"),
        ("exclamation (?:mark|point)", "!"),
        ("full stop", "."),
        ("comma", ","),
        // Only at the end of a sentence, so "a trial period of 30 days" survives.
        (@"period(?=[.!?,]?\s*(?:$|(?-i:[A-Z])))", "."),
    }.Select(r =>
    {
        // Not after "a"/"the": "use a comma here" is talking about the word.
        const string notNamed = @"(?<!\ba)(?<!\bthe)(?<!\ba )(?<!\bthe )";
        return (new Regex(notNamed + @"[\s,.]*\b" + "(" + r.Word + @")\b[,.!?]?", RegexOptions.IgnoreCase), r.Mark);
    }).ToArray();

    static readonly Regex SpaceAfter = new(@"\u0001([,.!?])(?=[A-Za-z0-9])");
    static readonly Regex SentenceStart = new(@"\u0001([.!?]\s+)([a-z])");

    public static string Apply(string text)
    {
        var output = text;
        foreach (var (regex, mark) in Rules) output = regex.Replace(output, m =>
        {
            var word = m.Groups[1];
            return Wake.SupplementaryWord(output, word.Index - 2) || Wake.SupplementaryWord(output, word.Index + word.Length)
                ? m.Value : Tag + mark;
        });
        if (!output.Contains(Tag)) return text;
        output = SpaceAfter.Replace(output, Tag + "$1 ");
        // Capitalize the first letter after a sentence-ending mark.
        output = SentenceStart.Replace(output, m => Tag + m.Groups[1].Value + m.Groups[2].Value.ToUpperInvariant());
        return output.Replace(Tag, "").Trim();
    }
}
