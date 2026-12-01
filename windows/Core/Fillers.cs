using System.Text;
using System.Text.RegularExpressions;

namespace Ten4;

/// <summary>
/// Port of the Mac app's Fillers.swift; keep the two in step (test-phrases/fillers.tsv checks both).
/// "So, um, the plan" → "So the plan". Drops filler sounds from local dictation.
///
/// Runs on the transcript after word fixes and before spoken numbers and punctuation, so "twenty, uh, five"
/// still becomes 25 and a spoken "comma" next to a filler survives as the comma the speaker asked for.
/// Only the pasted dictation goes through it: a "Hey Claude" request sees the words as heard.
///
/// Rules:
/// - Whole words, any case, stretched ("ummm", "uhhh") or stuttered ("u-um"). "r" doesn't stretch, so "to err" stays.
/// - Left alone: a word in capitals ("ER"), one right after a number ("5 mm", "20 Ah"), and anything touching
///   quotes, a hyphen, a slash or a dot inside a word ("uh-huh", "\"um\"", "file.um").
/// - A comma after a filler goes with it, as does a comma before one that ends a phrase ("so, um, the plan" →
///   "so the plan", "Okay, um let's go" → "Okay, let's go"). A full stop or question mark after it moves to the
///   word before, unless the filler opened a sentence. "Um, let's go" → "Let's go".
/// </summary>
public static class Fillers
{
    public static readonly IReadOnlyList<string> Defaults = new[] { "um", "uh", "er", "erm", "ah", "hm", "hmm", "mm", "mhm" };

    static bool IsAsciiLetter(char c) => c is >= 'a' and <= 'z' or >= 'A' and <= 'Z';

    /// One filler as a pattern: each ASCII letter in both cases and stretchable (but "r"), spaces as any run
    /// of spaces, anything else literal; preceded by optional stutters made of its leading letters ("u-", "e-r-").
    public static string? Pattern(string word)
    {
        var w = word.Trim();
        if (w.Length == 0) return null;
        var pieces = new List<string>();
        foreach (var ch in w)
        {
            if (IsAsciiLetter(ch))
            {
                var lo = char.ToLowerInvariant(ch);
                pieces.Add($"[{lo}{char.ToUpperInvariant(ch)}]" + (lo == 'r' ? "" : "+"));
            }
            else if (ch is ' ' or '\t') pieces.Add(@"[ \t]+");
            else pieces.Add(Regex.Escape(ch.ToString()));
        }
        var leading = w.TakeWhile(IsAsciiLetter).Count();
        var prefixes = Enumerable.Range(0, Math.Min(leading, pieces.Count - 1)).Reverse()
            .Select(i => string.Concat(pieces.Take(i + 1))).ToList();
        var stutter = prefixes.Count == 0 ? "" : "(?:(?:" + string.Join("|", prefixes) + ")-)*";
        return stutter + string.Concat(pieces);
    }

    static (string Key, Regex? Regex) cache = ("", null);
    static readonly object CacheLock = new();

    static Regex? Build(IReadOnlyList<string> words)
    {
        var key = string.Join("\n", words);
        lock (CacheLock)
        {
            if (cache.Key == key && cache.Regex != null) return cache.Regex;
            // Longest first, so "erm" is tried before "er".
            var alts = words.Select(x => x.Trim()).Where(x => x.Length > 0)
                .OrderByDescending(x => x.Length).ThenBy(x => x, StringComparer.Ordinal)
                .Select(Pattern).OfType<string>().ToList();
            if (alts.Count == 0) return null;
            const string before = @"(?<![\w'’‘""“`/\\@#-])(?<!\w\.)(?<!\d[ \t])";
            const string after = @"(?![\w'’""”`/\\@#-])(?!\.\w)";
            const string soft = @"((?:[ \t]*(?:,|…|\.{2,}|—|–|-(?=[ \t]|$)))*)";
            var full = @"(,)?[ \t]*" + before + "((?:" + string.Join("|", alts) + "))" + after + soft + @"([ \t]*[.!?]+)?[ \t]*";
            var regex = new Regex(full);
            cache = (key, regex);
            return regex;
        }
    }

    public static string Apply(string text) => Apply(text, Defaults);

    public static string Apply(string text, IReadOnlyList<string> words)
    {
        var regex = Build(words);
        if (regex == null) return text;
        var matches = regex.Matches(text);
        if (matches.Count == 0) return text;
        var output = new StringBuilder();
        var capNext = false;
        var last = 0;
        var changed = false;

        void Add(string segment)
        {
            if (segment.Length == 0) return;
            if (capNext)
            {
                capNext = false;
                // Capitalise "let's", not "iPhone".
                var end = 0;
                while (end < segment.Length && !char.IsWhiteSpace(segment[end])) end++;
                if (segment[0] is >= 'a' and <= 'z' && !segment[..end].Any(c => c is >= 'A' and <= 'Z'))
                    segment = char.ToUpperInvariant(segment[0]) + segment[1..];
            }
            output.Append(segment);
        }

        foreach (Match m in matches)
        {
            Add(text[last..m.Index]);
            last = m.Index + m.Length;
            var filler = m.Groups[2].Value;
            var letters = filler.Where(IsAsciiLetter).ToList();
            if (letters.Count >= 2 && !letters.Any(c => c is >= 'a' and <= 'z'))
            {
                Add(m.Value);  // "ER": an acronym, not a filler
                continue;
            }
            changed = true;
            var hasPre = m.Groups[1].Success;
            var soft = m.Groups[3].Length > 0;
            var hard = m.Groups[4].Success ? m.Groups[4].Value.Trim(' ', '\t') : null;
            var restEmpty = string.IsNullOrWhiteSpace(text[last..]);
            var left = output.ToString().Trim(' ', '\t');
            var atStart = left.Length == 0 || ".!?\n".Contains(left[^1]);

            var punct = "";
            if (hasPre && !(soft || hard != null || restEmpty)) punct = ",";
            if (hard != null && !atStart) punct = hard;
            if (punct.Length > 0)
            {
                while (output.Length > 0 && output[^1] is ' ' or '\t') output.Length--;
                output.Append(punct);
            }
            if (atStart && filler.Length > 0 && filler[0] is >= 'A' and <= 'Z') capNext = true;
            if (!restEmpty && output.Length > 0 && output[^1] is not (' ' or '\t' or '\n')) output.Append(' ');
        }
        Add(text[last..]);
        return changed ? output.ToString().Trim(' ', '\t') : text;
    }
}

public static class Dictation
{
    /// A word-fixed transcript → the text a dictation pastes. <paramref name="fillers"/> null keeps them.
    public static string Text(string heard, IReadOnlyList<string>? fillers) =>
        SpokenPunctuation.Apply(SpokenNumbers.Apply(fillers == null ? heard : Fillers.Apply(heard, fillers)));
}
