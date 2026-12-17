namespace Ten4;

public readonly record struct Focus(uint Process, nint Window, nint Control)
{
    public Focus WhileRecording(Func<Focus> current) => Window == 0 ? current() : this;

    public bool Matches(Focus current) =>
        (Process == 0 || current.Process == 0 || Process == current.Process) &&
        Window != 0 && Window == current.Window &&
        (Control == 0 || current.Control == 0 || Control == current.Control);
}

public sealed class ClipboardLease<T>
{
    (uint Sequence, T Value)? saved;
    public T Original(uint sequence, Func<T> snapshot) => saved is { } s && s.Sequence == sequence ? s.Value : snapshot();
    public void Own(uint sequence, T original) => saved = (sequence, original);
    public void Restore(uint sequence, Action<T> restore)
    {
        var prior = saved;
        saved = null;
        if (prior is { } s && s.Sequence == sequence) restore(s.Value);
    }
}

public enum Delivery { Attempted, Copied, Failed }

public static class PasteCheck
{
    public static Delivery Send(Focus target, Func<Focus> current, Func<bool> owned, Func<bool> inject)
    {
        var front = current();
        if (front.Window == 0)
        {
            Thread.Sleep(20);
            front = current();
        }
        var same = target.Matches(front);
        if (!owned()) return Delivery.Failed;
        if (!same) return Delivery.Copied;
        return inject() ? Delivery.Attempted : Delivery.Failed;
    }
}
