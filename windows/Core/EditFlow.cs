namespace Ten4;

public enum Decision { Cancel, Apply, Copy }

// The UI owns one of these per command hold. No provider or preview work
// runs inside the ordered transcription queue.
public sealed class EditFlow
{
    readonly CancellationTokenSource cancelled = new();
    public CancellationToken Cancellation => cancelled.Token;
    public bool Cancelled => cancelled.IsCancellationRequested;
    public void Cancel() => cancelled.Cancel();

    // An early recognition exit ends the request unless a preview or rewrite
    // has taken over its lifetime outside the ordered delivery queue.
    public bool Reviewing { get; private set; }
    public void BeginReview() => Reviewing = true;

    public static Decision[] Choices(string text) => PasteCheck.CanType(text)
        ? [Decision.Apply, Decision.Copy, Decision.Cancel] : [Decision.Copy, Decision.Cancel];

    public async Task<string?> Run(string request, Highlight original, Func<bool> fresh,
        Func<Task<Highlight?>> read, Func<Task<string>>? rewrite,
        Func<string, Task<Decision>> preview, Func<string, bool> copy,
        Func<string, Task<Delivery>> apply, Action<string> retain, TimeSpan? timeout = null)
    {
        var token = cancelled.Token;
        if (Cancelled || !fresh()) return null;
        var result = Editing.Local(request, original.Text);
        if (result == null && (rewrite == null || !Editing.Rewrite(request)))
            return "Unknown local edit or Claude rewrites disabled";
        try
        {
            if (!original.Matches(await read()) || !fresh() || Cancelled)
                return "Cannot verify the original writable selection.";
            result ??= await rewrite!().WaitAsync(token);
            if (Cancelled || !fresh()) return null;
            if (string.IsNullOrWhiteSpace(result)) return "No edit returned";
            var decision = await preview(result).WaitAsync(timeout ?? TimeSpan.FromMinutes(1), token);
            // A live preview can copy after typing. Only insertion requires the
            // original keyboard history, focus and selection.
            if (Cancelled || !Choices(result).Contains(decision) || decision == Decision.Cancel) return null;
            if (decision == Decision.Copy)
            {
                retain(result);
                return copy(result) ? "Copied" : "Use Copy last result";
            }
            if (!fresh() || await apply(result) != Delivery.Attempted)
            {
                if (Cancelled) return null;
                retain(result);
                return "Could not verify or apply edit. Use Copy last result.";
            }
            return null;
        }
        catch (TimeoutException) { return "Edit timed out"; }
        catch (OperationCanceledException) { return null; }
        catch (Exception) { return "Rewrite failed or cancelled"; }
    }
}
