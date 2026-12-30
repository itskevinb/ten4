namespace Ten4;

public readonly record struct Focus(uint Process, nint Window, nint Control,
    string? Field = null, bool Unavailable = false)
{
    public bool Matches(Focus current) =>
        !Unavailable && !current.Unavailable && Process != 0 && Window != 0 &&
        Process == current.Process && Window == current.Window &&
        Control == current.Control && Field == current.Field;
}

public enum Delivery { Attempted, Withheld, Failed, CopyOnly }

public static class PasteCheck
{
    // VK_PACKET can become an Enter, Tab or shortcut in the receiver.
    // Never split, flatten or partially inject a result containing controls.
    public static bool CanType(string text) => text.Length > 0 &&
        !text.Any(c => char.IsControl(c) || c is '\u2028' or '\u2029');

    public static Delivery Type(string text, Func<bool> inject) =>
        !CanType(text) ? Delivery.CopyOnly : inject() ? Delivery.Attempted : Delivery.Failed;

    // Re-check input on the caller's UI context after every asynchronous boundary.
    public static async Task<Delivery> Send(string text, Focus target, Func<Task<Focus>> current,
        Func<bool> unchanged, Func<Task<bool>> verify, Func<bool> inject)
    {
        if (!CanType(text)) return Delivery.CopyOnly;
        if (!unchanged() || !target.Matches(await current()) || !unchanged() ||
            !await verify() || !unchanged() || !target.Matches(await current()) || !unchanged())
            return Delivery.Withheld;
        return Type(text, inject);
    }
}

// Unresponsive UIA providers cannot be aborted. Keep their slots occupied until
// they actually return. Excess requests fail closed instead of queuing stale work.
public sealed class AutomationReader(int concurrency, TimeSpan timeout)
{
    readonly SemaphoreSlim slots = new(concurrency, concurrency);

    public async Task<T> Read<T>(Func<T> query)
    {
        if (!slots.Wait(0)) return default!;
        var work = Task.Run(() =>
        {
            try { return query(); }
            catch (Exception) { return default!; }
            finally { slots.Release(); }
        });
        try { return await work.WaitAsync(timeout); }
        catch (TimeoutException) { return default!; }
    }
}
