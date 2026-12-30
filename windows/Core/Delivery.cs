namespace Ten4;

public readonly record struct Focus(uint Process, nint Window, nint Control,
    string? Field = null, bool Unavailable = false)
{
    public bool Matches(Focus current) =>
        !Unavailable && !current.Unavailable && Process != 0 && Window != 0 &&
        Process == current.Process && Window == current.Window &&
        Control == current.Control && Field == current.Field;
}

public enum Delivery { Attempted, Withheld, Failed }

public static class PasteCheck
{
    public static Delivery Send(Focus target, Func<Focus> current, Func<bool> owned, Func<bool> inject)
    {
        if (!target.Matches(current()) || !owned() || !target.Matches(current()))
            return Delivery.Withheld;
        return inject() ? Delivery.Attempted : Delivery.Failed;
    }
}
