using System.Text;
using System.Text.RegularExpressions;

namespace Ten4;

/// <summary>
/// Port of the Mac app's SpokenNumbers.swift; keep the two in step.
/// "number four" → "number 4", "twenty-five" → "25", "two seventy seven" → "277",
/// "fifty percent" → "50%", "ten-four" → "10-4", "zero point four" → "0.4", "at four thirty" → "4:30",
/// "forty dollars" → "$40". A lone "one" stays a word ("the old one", "no one"); it only becomes a
/// digit inside a bigger number ("twenty-one", "one hundred") or at the start of a range ("one to eight").
/// </summary>
public static class SpokenNumbers
{
    static readonly string[] Ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"];
    static readonly string[] Tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"];
    static readonly HashSet<string> TimeWords = ["at", "by", "until", "till", "around", "before", "after", "from", "since"];
    static readonly Regex WordPattern = new("[A-Za-z]+");

    /// Units written the way people usually type them: "50%", "$40", "$12.50". "a 500 dollar budget" stays.
    static readonly (Regex, string)[] Suffixes =
    [
        (new(@"\b(\d+(?:,\d{3})*) dollars and (\d) cents?\b", RegexOptions.IgnoreCase), "$$$1.0$2"),
        (new(@"\b(\d+(?:,\d{3})*) dollars and (\d\d) cents\b", RegexOptions.IgnoreCase), "$$$1.$2"),
        (new(@"\b(\d+(?:,\d{3})*(?:\.\d+)?) dollars\b", RegexOptions.IgnoreCase), "$$$1"),
        (new(@"(\d) percent\b", RegexOptions.IgnoreCase), "$1%"),
    ];

    record struct Token(string Word, int Start, int End);

    static int OnesIndex(string? w) => w is null ? -1 : Array.IndexOf(Ones, w);
    static int TensIndex(string? w) => w is null ? -1 : Array.IndexOf(Tens, w);

    // A list needs three items, so "no one, 3 people came" stays a word.
    const string Item = @"(?:\d+|(?:zero|two|three|four|five|six|seven|eight|nine|ten)\b)";
    static readonly Regex ListNext = new(@"^,?\s*" + Item + @"\s*(?:,|and)?\s*" + Item, RegexOptions.IgnoreCase);
    static readonly Regex ListPrev = new(Item + @"\s*,?\s*" + Item + @"\s*,?\s*$", RegexOptions.IgnoreCase);

    /// "ten-four": Parakeet Ultra writes it as "104", v2 as "ten four" (→ "10 4"). Only a standalone
    /// number: IPs (.104), decimals, longer numbers, money and percentages are left alone.
    static readonly Regex TenFour = new(@"^\s*(?:104|10 4)(?=[.!?]*\s*$)");

    public static string Apply(string text) => TenFour.Replace(Convert(text), "10-4");

    internal static bool IsMeasurementWord(string word) =>
        OnesIndex(word) >= 0 || TensIndex(word) >= 0 || word is "hundred" or "thousand";

    static string Convert(string text)
    {
        var tokens = WordPattern.Matches(text).Select(m => new Token(m.Value.ToLowerInvariant(), m.Index, m.Index + m.Length)).ToList();
        if (!tokens.Any(t => IsMeasurementWord(t.Word))) return Units(text);
        // What sits between token k and k + 1: numbers only join across one space or a hyphen.
        var gaps = Enumerable.Range(0, Math.Max(0, tokens.Count - 1))
            .Select(k => text[tokens[k].End..tokens[k + 1].Start]).ToList();
        bool Joins(int k, bool spaceOnly = false) =>
            k >= 0 && k + 1 < tokens.Count && (gaps[k] == " " || (!spaceOnly && gaps[k] == "-"));
        string? Word(int k) => k >= 0 && k < tokens.Count ? tokens[k].Word : null;

        // 0–99 starting at k: "seven", "seventeen", "seventy", "seventy-seven".
        (int Value, int Next)? Below100(int k)
        {
            var w = Word(k);
            if (w is null) return null;
            var t = TensIndex(w);
            if (t >= 0)
            {
                var o = Joins(k) ? OnesIndex(Word(k + 1)) : -1;
                return o is >= 1 and <= 9 ? ((t + 2) * 10 + o, k + 2) : ((t + 2) * 10, k + 1);
            }
            var i = OnesIndex(w);
            return i >= 0 ? (i, k + 1) : null;
        }

        // 0–999: "a hundred", "three hundred and five", or the spoken "two seventy seven" = 277.
        (int Value, int Next)? Below1000(int k)
        {
            int start, @base;
            if (Word(k) == "a" && Joins(k) && Word(k + 1) == "hundred") (@base, start) = (100, k + 2);
            else if (Word(k) == "hundred") (@base, start) = (100, k + 1);  // "the hundred and ten pages"
            else if (Below100(k) is var (v, n) && v is >= 1 and <= 9 && n == k + 1 && Joins(k) && Word(n) == "hundred")
                (@base, start) = (v * 100, n + 1);
            else if (Below100(k) is var (v2, n2))
            {
                // Shorthand hundreds: a 1–19 word, a space, then a tens word ("nineteen eighty four").
                if (v2 is >= 1 and <= 19 && n2 == k + 1 && Joins(k, spaceOnly: true) && TensIndex(Word(n2)) >= 0
                    && Below100(n2) is var (rest, m))
                    return (v2 * 100 + rest, m);
                return (v2, n2);
            }
            else return null;
            int end = start, at = start - 1;
            if (Joins(at) && Word(start) == "and" && Joins(start)) { at = start; end = start + 1; }
            if (Joins(at) && Below100(end) is var (r, next)) return (@base + r, next);
            return (@base, start);
        }

        // Up to 999,999: "two thousand", "a thousand and twelve".
        (int Value, int Next)? Number(int k)
        {
            var head = Word(k) == "a" && Joins(k) && Word(k + 1) == "thousand" ? (1, k + 1) : Below1000(k);
            if (head is not var (v, n)) return null;
            if (!(Joins(n - 1) && Word(n) == "thousand")) return (v, n);
            var end = n + 1;
            if (Joins(n) && Word(end) == "and" && Joins(end)) end += 1;
            if (Joins(end - 1) && Below1000(end) is var (rest, m)) return (v * 1000 + rest, m);
            return (v * 1000, n + 1);
        }

        // "at four thirty" / "four thirty pm" → "4:30" (not the shorthand 430); "nine oh five" → "9:05".
        (string Text, int Next)? Time(int k)
        {
            var h = OnesIndex(Word(k));
            if (h is < 1 or > 12 || !Joins(k, spaceOnly: true)) return null;
            (int, int)? minutes = null;
            var o = OnesIndex(Word(k + 2));
            if (Word(k + 1) == "oh" && Joins(k + 1, spaceOnly: true) && o is >= 1 and <= 9) minutes = (o, k + 3);
            else if (Below100(k + 1) is var (mm, nn) && mm is >= 10 and <= 59) minutes = (mm, nn);
            if (minutes is not var (m, n)) return null;
            var before = k > 0 ? tokens[k - 1].Word : "";
            if (!TimeWords.Contains(before) && Word(n) is not ("am" or "pm")) return null;
            return ($"{h}:{m:00}", n);
        }

        var outText = new StringBuilder();
        int copied = 0, i = 0;
        while (i < tokens.Count)
        {
            var found = Time(i);
            // “Five six-year-olds” is a count. “Five six years old” can be a range.
            if (Joins(i, spaceOnly: true) && Joins(i+1) && Joins(i+2) &&
                OnesIndex(Word(i)) is var count && count > 0 && OnesIndex(Word(i+1)) >= 0 &&
                Word(i+2) == "year" && Word(i+3) is "old" or "olds")
            {
                found = ($"{count} {Word(i+1)}-year-{Word(i+3)}", i + 4);
            }
            else if (Word(i) == "ten" && Joins(i, spaceOnly: true) && Word(i + 1) == "four")
            {
                var clock = (i > 0 && TimeWords.Contains(tokens[i-1].Word) && Joins(i-1))
                    || (Joins(i+1) && Word(i+2) is "am" or "pm");
                var past = i > 0 && Joins(i-1) && Word(i-1) == "past";
                if (Joins(i+1) && Word(i+2) == "years" && Joins(i+2) && Word(i+3) == "old") found = ("10 4", i + 2);
                else if (!past) found = (clock ? "10:04" : "10-4", i + 2);
            }
            if (found is null && Number(i) is var (value, next))
            {
                string s = value.ToString();
                int end = next;
                // "zero point four" → "0.4"
                if (Word(end) == "point" && Joins(end - 1) && Joins(end))
                {
                    int j = end + 1;
                    var digits = "";
                    while (OnesIndex(Word(j)) is >= 0 and <= 9)
                    {
                        digits += OnesIndex(Word(j));
                        j += 1;
                        if (!Joins(j - 1)) break;
                    }
                    if (digits.Length > 0) (s, end) = (s + "." + digits, j);
                }
                // A lone "one" stays a word unless it starts a range: "one to eight", "one or two".
                var range = Word(i + 1) is "to" or "or" or "and" or "through" && Joins(i) && Joins(i + 1) && Number(i + 2) is not null;
                // …or sits in a counted list: "testing one, two, three", "one, 2, 3", "three, two, one".
                var list = ListNext.IsMatch(text[tokens[i].End..]) || ListPrev.IsMatch(text[..tokens[i].Start]);
                var bareOne = end == i + 1 && tokens[i].Word == "one" && !range && !list;
                found = bareOne ? null : (s, end);
            }
            if (found is not var (replacement, after)) { i += 1; continue; }
            outText.Append(text, copied, tokens[i].Start - copied).Append(replacement);
            copied = tokens[after - 1].End;
            i = after;
        }
        outText.Append(text, copied, text.Length - copied);
        return Units(outText.ToString());
    }

    static string Units(string result)
    {
        foreach (var (regex, template) in Suffixes) result = regex.Replace(result, template);
        return result;
    }
}
