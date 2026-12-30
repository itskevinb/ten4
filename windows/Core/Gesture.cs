namespace Ten4;

/// One physical hold owns a recording, including cancellation and missed releases.
public sealed class Gesture
{
    const int RightControl = 0xA3;
    public event Action<bool>? Pressed;
    public event Action? Released, Cancelled;
    public bool CommandKey;
    public long Input { get; private set; }
    public bool Held => held != 0;
    public long HoldNumber { get; private set; }
    public bool Active(long number) => number == HoldNumber && Held && !spoiled;
    int held;
    bool spoiled;

    // Complete this recording once. Ignore repeats until physical release.
    public void Cutoff()
    {
        if (held == 0 || spoiled) return;
        spoiled = true;
        Released?.Invoke();
    }

    public void Resync(Func<int, bool> down)
    {
        if (held == 0 || down(held)) return;
        held = 0;
        if (!spoiled) Cancelled?.Invoke();
    }

    public void Key(int key, bool down, bool shift = false)
    {
        if (down && key != RightControl) Input++;
        if (held == 0 && down && key == RightControl)
        {
            HoldNumber++;
            held = key;
            spoiled = false;
            Pressed?.Invoke(CommandKey && shift);
        }
        else if (held != 0 && key == held && !down)
        {
            held = 0;
            if (!spoiled) Released?.Invoke();
        }
        else if (held != 0 && held != key && down && !spoiled)
        {
            spoiled = true;
            Cancelled?.Invoke();
        }
    }
}
