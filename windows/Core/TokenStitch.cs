namespace Ten4;

/// <summary>
/// Joins the tokens of two overlapping encoder windows. Both windows hear the overlap, but with different
/// context, so they can place the same word a frame or two apart and can disagree at their edges. The join
/// lines the two token sequences up instead of trusting timestamps: the longest run of identical tokens
/// whose times agree (within <see cref="ToleranceFrames"/>) is taken as the same speech, and the windows are
/// spliced inside that run at the token nearest the middle of the overlap. Before it the first window wins
/// (more left context), after it the second. With no common run (silence, or the windows disagree
/// throughout), it cuts at the middle on word starts.
/// </summary>
public static class TokenStitch
{
    public const int ToleranceFrames = 4;  // 320 ms

    /// <param name="tokens">Running result; ends with the first window's tokens. Changed in place.</param>
    /// <param name="next">The next window's tokens, times in the same (global) units.</param>
    /// <param name="overlapStart">Where the next window starts.</param>
    /// <param name="overlapEnd">Where the previous window ends.</param>
    /// <param name="frame">One encoder frame in time units.</param>
    public static void Join(List<(int Id, long At)> tokens, IReadOnlyList<(int Id, long At)> next,
        long overlapStart, long overlapEnd, Func<int, bool> isWordStart, long frame)
    {
        var slack = ToleranceFrames * frame;
        var middle = (overlapStart + overlapEnd) / 2;
        var aFrom = tokens.FindIndex(t => t.At >= overlapStart - slack);
        if (aFrom < 0) aFrom = tokens.Count;
        var bTo = 0;
        while (bTo < next.Count && next[bTo].At < overlapEnd + slack) bTo++;

        // Longest common run (same ids, times within the tolerance) between tokens[aFrom..] and next[..bTo].
        int bestLen = 0, bestA = 0, bestB = 0;
        long bestDistance = long.MaxValue;
        var aLen = tokens.Count - aFrom;
        var run = new int[aLen + 1, bTo + 1];
        for (int i = 1; i <= aLen; i++)
        for (int j = 1; j <= bTo; j++)
        {
            var a = tokens[aFrom + i - 1];
            var b = next[j - 1];
            if (a.Id != b.Id || Math.Abs(a.At - b.At) > slack) continue;
            var len = run[i, j] = run[i - 1, j - 1] + 1;
            var startA = aFrom + i - len;
            var distance = Enumerable.Range(0, len).Min(k => Math.Abs(tokens[startA + k].At - middle));
            if (len > bestLen || (len == bestLen && distance < bestDistance))
                (bestLen, bestA, bestB, bestDistance) = (len, startA, j - len, distance);
        }

        if (bestLen > 0)
        {
            var k = Enumerable.Range(0, bestLen).MinBy(k => Math.Abs(tokens[bestA + k].At - middle));
            tokens.RemoveRange(bestA + k, tokens.Count - bestA - k);
            tokens.AddRange(next.Skip(bestB + k));
            return;
        }

        // Nothing in common: cut both at the first word that starts at or after the middle.
        var cut = tokens.FindIndex(t => t.At >= middle && isWordStart(t.Id));
        if (cut >= 0) tokens.RemoveRange(cut, tokens.Count - cut);
        var from = -1;
        for (int j = 0; j < next.Count && from < 0; j++) if (next[j].At >= middle && isWordStart(next[j].Id)) from = j;
        if (from >= 0) tokens.AddRange(next.Skip(from));
    }
}
