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

// One in-memory recovery slot. A successful later dictation must not
// displace a result that still needs explicit Copy.
public sealed class LastResult
{
    public string? Text { get; private set; }
    bool pending;

    long cleared;
    public void Clear() { cleared++; Text = null; pending = false; }

    // Ordinary dictation only. Once recognition is complete a desktop change
    // invalidates injection, but the finished text remains for manual Copy.
    public async Task<Delivery> Deliver(string text, Func<bool> sameDesktop, Func<Task<Delivery>> send)
    {
        long before = cleared;
        var outcome = await send();
        if (!sameDesktop()) outcome = Delivery.Withheld;
        if (before == cleared) Remember(text, outcome);
        return outcome;
    }

    public void Remember(string text, Delivery delivery)
    {
        if (pending && delivery == Delivery.Attempted) return;
        Text = text;
        pending = delivery != Delivery.Attempted;
    }

    public bool Copy(Func<string, bool> copy)
    {
        if (Text == null || !copy(Text)) return false;
        pending = false;
        return true;
    }
}

public static class PasteCheck
{
    // VK_PACKET can become an Enter, Tab or shortcut in the receiver.
    // Never split, flatten or partially inject a result containing controls.
    public static bool CanType(string text) => text.Length > 0 &&
        !text.Any(c => char.IsControl(c) || c is '\u2028' or '\u2029');

    // Re-check input on the caller's UI context after every asynchronous boundary.
    public static async Task<Delivery> Send(string text, Focus target, Func<Task<Focus>> current,
        Func<bool> unchanged, Func<Task<bool>> verify, Func<bool> inject,
        Func<bool>? held = null, TimeSpan? limit = null)
    {
        if (!CanType(text)) return Delivery.CopyOnly;
        var elapsed = System.Diagnostics.Stopwatch.StartNew();
        var budget = limit ?? TimeSpan.FromSeconds(305);
        // A new recording may start inside either UIA read. Keep the ordered
        // slot and restart verification after key-up. Never repeat injection.
        while (unchanged())
        {
            if (held?.Invoke() == true)
            {
                if (elapsed.Elapsed >= budget) break;
                await Task.Delay(25);
                continue;
            }
            if (!target.Matches(await current()) || !unchanged()) break;
            if (held?.Invoke() == true) continue;
            if (!target.Matches(await current()) || !unchanged() || !await verify() || !unchanged()) break;
            if (held?.Invoke() == true) continue;
            return inject() ? Delivery.Attempted : Delivery.Failed;
        }
        return Delivery.Withheld;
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
