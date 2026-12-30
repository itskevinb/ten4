namespace Ten4;

/// <summary>
/// Line-for-line port of the Mac app's Fillers.swift; keep the two in step (test-phrases/fillers.tsv checks both).
/// "So, um, the plan" → "So the plan". Drops filler sounds from local dictation.
///
/// Runs on the transcript after word fixes and before spoken numbers and punctuation, so "twenty, uh, five"
/// still becomes 25 and a spoken "comma" next to a filler survives as the comma the speaker asked for.
/// Only the pasted dictation goes through it: a "Hey Claude" request sees the words as heard.
///
/// Rules:
/// - Whole words, any case, stretched ("ummm", "uhhh") or stuttered ("u-um"). "r" doesn't stretch, so "to err" stays.
/// - Left alone: a word in capitals ("ER"), one right after a number ("5 mm"), and anything touching quotes,
///   a hyphen, a slash or a dot inside a word ("uh-huh", "mm-mm", "\"um\"", "file.um").
/// - Fillers next to each other ("um, uh") are one stretch. A comma after it goes with it, as does a comma before
///   one that ends a phrase ("so, um, the plan" → "so the plan", "Okay, um let's go" → "Okay, let's go"). A full
///   stop or question mark after it moves to the word before, unless the stretch opened a sentence.
///   "Um, let's go" → "Let's go". Brackets left empty go too: "said (um) nothing" → "said nothing".
///
/// No regular expressions: a scan over UTF-16 code units, the same on both platforms and linear in the text,
/// whatever words the user adds.
/// </summary>
public static class Fillers
{
    public static readonly IReadOnlyList<string> Defaults = new[] { "um", "uh", "er", "erm", "hm", "hmm", "mm", "mhm" };

    // MARK: Compiled words

    enum Kind { Letter, Blanks, Literal }

    /// Letter: a run of one ASCII letter (lowercase), at least Count long; "r" must be exactly Count long.
    readonly record struct Elem(Kind Kind, char Unit, int Count);

    /// Stutters: lengths of the letter-only prefixes a stutter may repeat ("u" in "u-um"), longest first.
    sealed record Word(Elem[] Elems, int[] Stutters);

    static Word? Compile(string word)
    {
        int a = 0, b = word.Length;
        while (a < b && IsBlank(word[a])) a++;
        while (b > a && IsBlank(word[b - 1])) b--;
        if (a >= b) return null;
        var elems = new List<Elem>();
        for (var i = a; i < b; i++)
        {
            var u = word[i];
            if (IsLetter(u))
            {
                var lo = Lower(u);
                if (elems.Count > 0 && elems[^1].Kind == Kind.Letter && elems[^1].Unit == lo)
                    elems[^1] = elems[^1] with { Count = elems[^1].Count + 1 };
                else elems.Add(new Elem(Kind.Letter, lo, 1));
            }
            else if (IsBlank(u))
            {
                if (elems.Count == 0 || elems[^1].Kind != Kind.Blanks) elems.Add(new Elem(Kind.Blanks, ' ', 0));
            }
            else elems.Add(new Elem(Kind.Literal, u, 0));
        }
        var leading = elems.TakeWhile(e => e.Kind == Kind.Letter).Count();
        var longest = Math.Min(leading, elems.Count - 1);
        return new Word(elems.ToArray(), longest > 0 ? Enumerable.Range(1, longest).Reverse().ToArray() : Array.Empty<int>());
    }

    static (string Key, Word[] Words) cache = ("\u0000", Array.Empty<Word>());
    static readonly object CacheLock = new();

    static Word[] Compiled(IReadOnlyList<string?> list)
    {
        var key = string.Join("\n", list);
        lock (CacheLock)
        {
            if (cache.Key == key) return cache.Words;
            // Longest first, so "erm" is tried before "er".
            var words = list.Where(w => w != null).Select(w => w!.Trim(' ', '\t')).Where(w => w.Length > 0)
                .OrderByDescending(w => w.Length).ThenBy(w => w, StringComparer.Ordinal)
                .Select(Compile).OfType<Word>().ToArray();
            cache = (key, words);
            return words;
        }
    }

    // MARK: Characters (UTF-16 code units, so Swift and C# see the same text)

    static bool IsLetter(char u) => u is >= 'A' and <= 'Z' or >= 'a' and <= 'z';
    static bool IsLower(char u) => u is >= 'a' and <= 'z';
    static bool IsUpper(char u) => u is >= 'A' and <= 'Z';
    static bool IsDigit(char u) => u is >= '0' and <= '9';
    static char Lower(char u) => IsUpper(u) ? (char)(u + 32) : u;
    static bool IsBlank(char u) => u is ' ' or '\t';
    static bool IsSpace(char u) => IsBlank(u) || u is >= '\n' and <= '\r';
    /// Non-ASCII punctuation; any other non-ASCII unit counts as part of a word ("é", "ü").
    static readonly HashSet<char> UnicodePunct = new() { '‘', '’', '“', '”', '–', '—', '…', ' ' };
    static bool IsWord(char u) => IsLetter(u) || IsDigit(u) || u == '_' || (u >= 0x80 && !UnicodePunct.Contains(u));
    static readonly HashSet<char> NotBefore = new("'’‘\"“`/\\@#-");
    static readonly HashSet<char> NotAfter = new("'’\"”`/\\@#-");
    static readonly HashSet<char> HardMarks = new(".!?");
    static readonly HashSet<char> SentenceEnds = new(".!?…\n\r");
    /// Text that hangs on the word before it: no space in front.
    static readonly HashSet<char> Attaching = new(")]}\"”’':;,.!?…");
    static readonly HashSet<char> Closers = new("\"”’')]");
    static readonly HashSet<char> Openers = new("([{“‘");

    // MARK: Matching

    static int? MatchElems(string s, Elem[] elems, int take, int start)
    {
        var p = start;
        for (var x = 0; x < take; x++)
        {
            var e = elems[x];
            switch (e.Kind)
            {
                case Kind.Letter:
                {
                    var c = 0;
                    while (p + c < s.Length && IsLetter(s[p + c]) && Lower(s[p + c]) == e.Unit) c++;
                    if (e.Unit == 'r' ? c != e.Count : c < e.Count) return null;
                    p += c;
                    break;
                }
                case Kind.Blanks:
                {
                    var c = 0;
                    while (p + c < s.Length && IsBlank(s[p + c])) c++;
                    if (c == 0) return null;
                    p += c;
                    break;
                }
                default:
                    if (p >= s.Length || s[p] != e.Unit) return null;
                    p++;
                    break;
            }
        }
        return p;
    }

    static bool BoundaryBefore(string s, int i)
    {
        if (i == 0) return true;
        var p = s[i - 1];
        if (IsWord(p) || NotBefore.Contains(p)) return false;
        if (p == '.' && i > 1 && IsWord(s[i - 2])) return false;            // "file.um"
        if (IsBlank(p) && i > 1 && IsDigit(s[i - 2])) return false;         // "5 mm"
        if (IsBlank(p) && s.AsSpan(i).StartsWith("mm"))
        {
            int j = i - 1;
            while (j > 0 && IsLetter(s[j - 1])) j--;
            var word = s[j..(i - 1)].ToLowerInvariant();
            if (SpokenNumbers.IsMeasurementWord(word)) return false;
        }
        return true;
    }

    static bool BoundaryAfter(string s, int e)
    {
        if (e >= s.Length) return true;
        var c = s[e];
        if (IsWord(c) || NotAfter.Contains(c)) return false;
        if (c == '.' && e + 1 < s.Length && IsWord(s[e + 1])) return false;  // "um.txt"
        return true;
    }

    /// The end of the filler word starting at i, or null.
    static int? Filler(string s, int i, Word[] words)
    {
        if (i >= s.Length || !BoundaryBefore(s, i)) return null;
        foreach (var w in words)
        {
            // Stutters ("u-", "u-u-") first, then the word itself from the last stutter back to the start.
            var starts = new List<int> { i };
            var p = i;
            var more = true;
            while (more)
            {
                more = false;
                foreach (var n in w.Stutters)
                {
                    if (MatchElems(s, w.Elems, n, p) is int r && r < s.Length && s[r] == '-')
                    {
                        p = r + 1;
                        starts.Add(p);
                        more = true;
                        break;
                    }
                }
            }
            for (var x = starts.Count - 1; x >= 0; x--)
                if (MatchElems(s, w.Elems, w.Elems.Length, starts[x]) is int e && BoundaryAfter(s, e)) return e;
        }
        return null;
    }

    /// "ER": a word in capitals is an acronym, not a filler.
    static bool IsAcronym(string s, int a, int b)
    {
        int letters = 0;
        for (var x = a; x < b; x++)
        {
            if (!IsLetter(s[x])) continue;
            if (IsLower(s[x])) return false;
            letters++;
        }
        return letters >= 2;
    }

    /// Commas, ellipses and dashes after a filler: (end, saw any).
    static (int End, bool Saw) Soft(string s, int start)
    {
        int p = start;
        var saw = false;
        while (true)
        {
            var q = p;
            while (q < s.Length && IsBlank(s[q])) q++;
            if (q >= s.Length) return (p, saw);
            var c = s[q];
            if (c is ',' or '…' or '—' or '–') p = q + 1;
            else if (c == '.' && q + 1 < s.Length && s[q + 1] == '.')
            {
                p = q;
                while (p < s.Length && s[p] == '.') p++;
            }
            else if (c == '-' && q > p && (q + 1 == s.Length || IsBlank(s[q + 1]))) p = q + 1;
            else return (p, saw);
            saw = true;
        }
    }

    // MARK: Output helpers

    static void TrimBlanks(List<char> o)
    {
        while (o.Count > 0 && IsBlank(o[^1])) o.RemoveAt(o.Count - 1);
    }

    static bool EndsOpen(List<char> o)
    {
        if (o.Count == 0) return false;
        var c = o[^1];
        if (Openers.Contains(c)) return true;
        // A straight quote after a space opens a quotation.
        return c is '"' or '\'' && (o.Count == 1 || IsSpace(o[^2]));
    }

    /// Nothing before, or the end of a sentence, a line or an opening bracket/quote.
    static bool AtSentenceStart(List<char> o)
    {
        if (o.Count == 0) return true;
        var c = o[^1];
        if (SentenceEnds.Contains(c) || EndsOpen(o)) return true;
        return Closers.Contains(c) && o.Count > 1 && (HardMarks.Contains(o[^2]) || o[^2] == '…');
    }

    static bool AllSpace(string s, int from)
    {
        for (var x = from; x < s.Length; x++) if (!IsSpace(s[x])) return false;
        return true;
    }

    // MARK: Apply

    public static string Apply(string text) => Apply(text, Defaults);

    public static string Apply(string text, IReadOnlyList<string?> list)
    {
        var words = Compiled(list);
        if (words.Length == 0) return text;
        var s = text;
        var n = s.Length;
        var o = new List<char>(n);
        bool capNext = false, changed = false;
        int last = 0, i = 0;

        void Add(int from, int to)
        {
            if (to <= from) return;
            var at = o.Count;
            for (var x = from; x < to; x++) o.Add(s[x]);
            if (!capNext) return;
            capNext = false;
            // Capitalise "let's", not "iPhone".
            var upper = false;
            for (var x = at; x < o.Count && !IsSpace(o[x]); x++) upper |= IsUpper(o[x]);
            if (IsLower(o[at]) && !upper) o[at] = (char)(o[at] - 32);
        }

        while (i < n)
        {
            if (Filler(s, i, words) is not int first) { i++; continue; }
            if (IsAcronym(s, i, first)) { i = first; continue; }

            // The stretch of fillers: "um", "um, uh", "um... uh".
            int j = first;
            var sawSoft = false;
            while (true)
            {
                var (k0, saw) = Soft(s, j);
                var next = k0;
                while (next < n && IsBlank(s[next])) next++;
                sawSoft = sawSoft || saw;
                if (next > j && Filler(s, next, words) is int e && !IsAcronym(s, next, e)) { j = e; continue; }
                j = k0;
                break;
            }
            string? hard = null;
            var k = j;
            while (k < n && IsBlank(s[k])) k++;
            if (k < n && HardMarks.Contains(s[k]))
            {
                var h = k;
                while (k < n && HardMarks.Contains(s[k])) k++;
                hard = s[h..k];
                j = k;
            }
            var beforeTrail = j;
            while (j < n && IsBlank(s[j])) j++;
            var spaceAfter = j > beforeTrail;

            Add(last, i);
            changed = true;
            TrimBlanks(o);
            var end = j;
            var restEmpty = AllSpace(s, end);
            var attach = !spaceAfter && end < n && Attaching.Contains(s[end]);
            if (o.Count > 0 && o[^1] == ',' && (sawSoft || hard != null || restEmpty || attach))
            {
                o.RemoveAt(o.Count - 1);
                TrimBlanks(o);
            }
            var start = AtSentenceStart(o);
            if (hard != null && !start) o.AddRange(hard);
            if (start && IsUpper(s[i])) capNext = true;
            // "(um)": drop the brackets it leaves empty.
            if (!spaceAfter && end < n && o.Count > 0 && ((o[^1] == '(' && s[end] == ')') || (o[^1] == '[' && s[end] == ']')))
            {
                o.RemoveAt(o.Count - 1);
                TrimBlanks(o);
                end++;
                restEmpty = AllSpace(s, end);
                attach = end < n && Attaching.Contains(s[end]);
            }
            if (!restEmpty && !attach && o.Count > 0 && !IsSpace(o[^1]) && !EndsOpen(o) && end < n && !IsSpace(s[end]))
                o.Add(' ');
            last = end;
            i = end;
        }
        Add(last, n);
        if (!changed) return text;
        int a = 0, b = o.Count;
        while (a < b && IsBlank(o[a])) a++;
        while (b > a && IsBlank(o[b - 1])) b--;
        return new string(o.GetRange(a, b - a).ToArray());
    }
}

public static class Dictation
{
    public static string Format(string text, string? profile)
    {
        if (profile is null) return text;
        text = text.Trim();
        if (text.Length == 0) return text;
        return profile switch
        {
            "terminal" or "casual" when text.Length > 1 && text.EndsWith('.') && !text.EndsWith("..") => text[..^1],
            "email" when char.IsLetterOrDigit(text[^1]) => text + ".",
            _ => text
        };
    }

    /// A word-fixed transcript → the text a dictation pastes. <paramref name="fillers"/> null keeps them.
    public static string Text(string heard, IReadOnlyList<string?>? fillers) =>
        SpokenPunctuation.Apply(SpokenNumbers.Apply(fillers == null ? heard : Fillers.Apply(heard, fillers)));
}
