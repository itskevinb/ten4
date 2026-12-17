using System.Runtime.InteropServices;

namespace Ten4;

/// <summary>Types text into the focused app: clipboard + Ctrl+V, then puts the old clipboard back.</summary>
static class Paster
{
    static readonly ClipboardLease<IDataObject?> Lease = new();
    static int generation;
    public static void ClearResult() => LastResult = null;
    public static string? LastResult { get; private set; }

    public static Delivery Paste(string text, Focus target)
    {
        LastResult = text;
        var before = GetClipboardSequenceNumber();
        IDataObject? saved;
        try { saved = Lease.Original(before, Clipboard.GetDataObject); }
        catch (Exception) { return Delivery.Failed; }
        if (before == 0 || !TrySet(() => Clipboard.SetText(text), before)) return Delivery.Failed;
        var ours = GetClipboardSequenceNumber();
        int ticket = ++generation;
        Lease.Own(ours, saved);
        var result = PasteCheck.Send(target, Current, () => ours != 0 && ours == GetClipboardSequenceNumber(), SendCtrlV);
        if (result == Delivery.Attempted) _ = Later(ticket);
        else if (result == Delivery.Copied) Lease.Restore(ours, _ => { });
        else Restore();
        return result;
    }

    static async Task Later(int ticket)
    {
        await Task.Delay(400);
        if (ticket == generation) Restore();
    }

    public static void Restore()
    {
        ++generation;
        var now = GetClipboardSequenceNumber();
        Lease.Restore(now, saved => TrySet(() =>
        {
            if (saved == null) Clipboard.Clear();
            else Clipboard.SetDataObject(saved, true);
        }, now));
    }

    public static bool Copy(string text) => TrySet(() => Clipboard.SetText(text), GetClipboardSequenceNumber());

    public static Focus Current()
    {
        var window = GetForegroundWindow();
        if (window == 0) return default;
        var thread = GetWindowThreadProcessId(window, out var pid);
        var info = new GuiInfo { Size = Marshal.SizeOf<GuiInfo>() };
        return new(pid, window, GetGUIThreadInfo(thread, ref info) ? info.Focus : 0);
    }

    [StructLayout(LayoutKind.Sequential)] struct GuiInfo
    {
        public int Size, Flags;
        public nint Active, Focus, Capture, Menu, Move, Caret;
        public int Left, Top, Right, Bottom;
    }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref GuiInfo info);
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);

    // Another app can hold the clipboard open for a moment; retry briefly.
    static bool TrySet(Action set, uint expected)
    {
        for (int i = 0; i < 5; i++)
        {
            try { if (expected != GetClipboardSequenceNumber()) return false; set(); return true; }
            catch (Exception) { Thread.Sleep(30); }
        }
        return false;
    }

    static bool SendCtrlV()
    {
        const ushort VK_CONTROL = 0x11, VK_V = 0x56;
        const uint KEYUP = 0x2;
        var inputs = new[]
        {
            Key(VK_CONTROL, 0), Key(VK_V, 0), Key(VK_V, KEYUP), Key(VK_CONTROL, KEYUP),
        };
        return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>()) == inputs.Length;
    }

    static INPUT Key(ushort vk, uint flags) => new() { type = 1, u = new InputUnion { ki = new KEYBDINPUT { wVk = vk, dwFlags = flags } } };

    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public InputUnion u; }
    [StructLayout(LayoutKind.Explicit)] struct InputUnion { [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public MOUSEINPUT mi; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }

    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
}
