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

    public static Delivery Send(Focus target, Func<Focus> current, Func<bool> owned, Func<bool> inject)
    {
        if (!target.Matches(current()) || !owned() || !target.Matches(current()))
            return Delivery.Withheld;
        return inject() ? Delivery.Attempted : Delivery.Failed;
    }
}
