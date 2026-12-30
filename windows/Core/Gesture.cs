namespace Ten4;

/// One physical hold owns a recording, including cancellation and missed releases.
public sealed class Gesture
{
    const int RightControl = 0xA3, F8 = 0x77;
    public event Action<bool>? Pressed;
    public event Action? Released, Cancelled;
    public bool CommandKey;
    public long Input { get; private set; }
    int held;
    bool spoiled;

    public void Resync(Func<int, bool> down)
    {
        if (held == 0 || down(held)) return;
        held = 0;
        if (!spoiled) Cancelled?.Invoke();
    }

    public bool Key(int key, bool down)
    {
        bool command = key == F8 && (CommandKey || held == F8);
        if (down && key != RightControl && !command) Input++;
        if (held == 0 && down && (key == RightControl || command))
        {
            held = key;
            spoiled = false;
            Pressed?.Invoke(command);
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
        return command;
    }
}
