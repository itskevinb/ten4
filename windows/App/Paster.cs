using System.Runtime.InteropServices;

namespace Ten4;

/// <summary>Types text into the focused app: clipboard + Ctrl+V, then puts the old clipboard back.</summary>
static class Paster
{
    public static async Task Paste(string text)
    {
        IDataObject? saved = null;
        try { saved = Clipboard.GetDataObject(); } catch (ExternalException) { }
        if (!TrySet(() => Clipboard.SetText(text))) return;
        SendCtrlV();
        // Give the target app time to read the clipboard before restoring it.
        await Task.Delay(400);
        if (saved != null) TrySet(() => Clipboard.SetDataObject(saved, true));
    }

    public static bool Copy(string text) => TrySet(() => Clipboard.SetText(text));

    // Another app can hold the clipboard open for a moment; retry briefly.
    static bool TrySet(Action set)
    {
        for (int i = 0; i < 5; i++)
        {
            try { set(); return true; }
            catch (ExternalException) { Thread.Sleep(30); }
        }
        return false;
    }

    static void SendCtrlV()
    {
        const ushort VK_CONTROL = 0x11, VK_V = 0x56;
        const uint KEYUP = 0x2;
        var inputs = new[]
        {
            Key(VK_CONTROL, 0), Key(VK_V, 0), Key(VK_V, KEYUP), Key(VK_CONTROL, KEYUP),
        };
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
    }

    static INPUT Key(ushort vk, uint flags) => new() { type = 1, u = new InputUnion { ki = new KEYBDINPUT { wVk = vk, dwFlags = flags } } };

    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public InputUnion u; }
    [StructLayout(LayoutKind.Explicit)] struct InputUnion { [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public MOUSEINPUT mi; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }

    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
}
