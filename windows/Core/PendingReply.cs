namespace Ten4;

// Owned by one ordinary Claude request on the UI thread. A desktop change
// makes a queued reply manual-only, including when it finished during lock.
public sealed class PendingReply(int desktop)
{
    string? text;
    public bool Running { get; private set; } = true;

    public void Complete(string reply)
    {
        if (!Running) return;
        Running = false;
        text = reply.Length == 0 ? "Done." : reply;
    }

    public void Cancel()
    {
        Running = false;
        text = null;
    }

    public string? Take(int currentDesktop, bool locked, bool busy, bool explicitRequest = false)
    {
        if (locked || busy || (currentDesktop != desktop && !explicitRequest)) return null;
        var result = text;
        text = null;
        return result;
    }
}
