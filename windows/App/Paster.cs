using System.Runtime.InteropServices;
using System.Windows.Automation;
using System.Windows.Automation.Text;

namespace Ten4;

/// Automatic delivery never takes ownership of the clipboard. Send all UTF-16
/// packets in one input batch, with no synthetic Ctrl+C/V or Enter shortcut.
static class Paster
{
    public static void ClearResult() => LastResult = null;
    public static string? LastResult { get; set; }

    public static Delivery Paste(string text, Focus target, Func<bool>? verify = null)
    {
        LastResult = text;
        if (!PasteCheck.CanType(text)) return Delivery.CopyOnly;
        if (!target.Matches(Current())) return Delivery.Withheld;
        return PasteCheck.Type(text, () =>
        {
            var inputs = text.SelectMany(c => new[] { Key(c, 4), Key(c, 6) }).ToArray();
            return PasteCheck.Send(target, Current, verify ?? (() => true), () =>
                (target with { Field = null }).Matches(Native()) &&
                GetAsyncKeyState(0x11) >= 0 && GetAsyncKeyState(0x12) >= 0 &&
                SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>()) == inputs.Length) == Delivery.Attempted;
        });
    }

    public static bool Copy(string text)
    {
        try { Clipboard.SetText(text); return true; }
        catch (Exception) { return false; }
    }

    // UI Automation providers may stall. Only read on the worker, never inject
    // from there, so a timed-out read cannot later deliver text.
    static T Read<T>(Func<T> query)
    {
        try { return Task.Run(query).WaitAsync(TimeSpan.FromMilliseconds(400)).GetAwaiter().GetResult(); }
        catch (Exception) { return default!; }
    }

    public static Highlight? Selection(Focus target, long input) => Read(() => ReadSelection(target, input));

    static Highlight? ReadSelection(Focus target, long input)
    {
        try
        {
            if (target.Field == null || !target.Matches(ReadFocus())) return null;
            var field = AutomationElement.FocusedElement;
            if (field == null || field.Current.IsPassword || string.Join(".", field.GetRuntimeId()) != target.Field ||
                !field.TryGetCurrentPattern(TextPattern.Pattern, out var pattern)) return null;
            var document = (TextPattern)pattern;
            var ranges = document.GetSelection();
            if (ranges.Length != 1) return null;
            var range = ranges[0];
            if (!Highlight.Editable(field.Current.IsEnabled, field.Current.IsPassword,
                range.GetAttributeValue(TextPattern.IsReadOnlyAttribute),
                field.TryGetCurrentPattern(ValuePattern.Pattern, out var value) && ((ValuePattern)value).Current.IsReadOnly))
                return null;
            var text = range.GetText(20001);
            if (text.Length is 0 or > 20000) return null;
            var prefix = document.DocumentRange;
            prefix.MoveEndpointByRange(TextPatternRangeEndpoint.End, range, TextPatternRangeEndpoint.Start);
            var offset = prefix.GetText(100001).Length;
            if (offset > 100000 || !target.Matches(ReadFocus())) return null;
            return new(text, offset, input);
        }
        catch (Exception) { return null; }
    }

    public static Focus Current() => Read(ReadFocus);

    public static Focus Native()
    {
        var window = GetForegroundWindow();
        if (window == 0) return default;
        var thread = GetWindowThreadProcessId(window, out var pid);
        var info = new GuiInfo { Size = Marshal.SizeOf<GuiInfo>() };
        if (thread == 0 || !GetGUIThreadInfo(thread, ref info) || info.Active != window) return default;
        return new(pid, window, info.Focus);
    }

    static Focus ReadFocus()
    {
        var native = Native();
        if (native.Window == 0 || native.Process == Environment.ProcessId) return default;
        try
        {
            var field = AutomationElement.FocusedElement;
            if (field == null) return native.Control == 0 ? default : native;
            if (field.Current.ProcessId != native.Process || field.Current.IsPassword || !native.Matches(Native())) return default;
            return native with { Field = string.Join(".", field.GetRuntimeId()) };
        }
        catch (Exception) { return default; }
    }

    [StructLayout(LayoutKind.Sequential)] struct GuiInfo
    {
        public int Size, Flags;
        public nint Active, Focus, Capture, Menu, Move, Caret;
        public int Left, Top, Right, Bottom;
    }
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref GuiInfo info);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);

    static INPUT Key(ushort vk, uint flags) => new() { type = 1, u = new InputUnion { ki = new KEYBDINPUT { wScan = vk, dwFlags = flags } } };

    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public InputUnion u; }
    [StructLayout(LayoutKind.Explicit)] struct InputUnion { [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public MOUSEINPUT mi; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }

    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
}
