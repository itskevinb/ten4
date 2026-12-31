using System.Runtime.InteropServices;
using System.Windows.Automation;
using System.Windows.Automation.Text;

namespace Ten4;

/// Automatic delivery never takes ownership of the clipboard. Send all UTF-16
/// packets in one input batch, with no synthetic Ctrl+C/V or Enter shortcut.
static class Paster
{
    public static readonly LastResult Result = new();

    public static Task<Delivery> Paste(string text, Focus target, Func<bool> unchanged,
        Highlight? original = null, Func<bool>? held = null, TimeSpan? limit = null)
    {
        if (!PasteCheck.CanType(text)) return Task.FromResult(Delivery.CopyOnly);
        var inputs = text.SelectMany(c => new[] { Key(c, 4), Key(c, 6) }).ToArray();
        bool SameWindow() => (target with { Field = null }).Matches(Native());
        return PasteCheck.Send(text, target, Current, () => unchanged() && SameWindow(),
            async () => original == null || original.Matches(await Selection(target, original.Input)),
            () => SameWindow() &&
                GetAsyncKeyState(0x10) >= 0 && GetAsyncKeyState(0x11) >= 0 && GetAsyncKeyState(0x12) >= 0 &&
                GetAsyncKeyState(0x5B) >= 0 && GetAsyncKeyState(0x5C) >= 0 &&
                SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>()) == inputs.Length, held, limit);
    }

    public static bool Copy(string text)
    {
        try { Clipboard.SetText(text); return true; }
        catch (Exception) { return false; }
    }

    static readonly AutomationReader Reader = new(2, TimeSpan.FromMilliseconds(400));

    public static Task<Highlight?> Selection(Focus target, long input) =>
        Reader.Read(() => ReadSelection(target, input));

    public static Task<(Focus Target, Highlight? Selection)> Snapshot(Focus front, bool ask, long input) =>
        Reader.Read(() =>
        {
            var current = ReadFocus();
            if (!front.Matches(current with { Field = null })) return default;
            return (current, ask ? ReadSelection(current, input) : null);
        });

    static Highlight? ReadSelection(Focus target, long input)
    {
        try
        {
            if (string.IsNullOrEmpty(target.Field) || !target.Matches(ReadFocus())) return null;
            var field = AutomationElement.FocusedElement;
            if (field == null || !field.Current.HasKeyboardFocus || field.Current.IsPassword ||
                field.Current.ProcessId != target.Process || string.Join(".", field.GetRuntimeId()) != target.Field ||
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
            int Offset(TextPatternRange selection)
            {
                var prefix = document.DocumentRange;
                prefix.MoveEndpointByRange(TextPatternRangeEndpoint.End, selection, TextPatternRangeEndpoint.Start);
                return prefix.GetText(100001).Length;
            }
            var offset = Offset(range);
            if (offset > 100000 || !target.Matches(ReadFocus())) return null;
            // Ranges may follow live edits, so compare numeric offsets too.
            var latest = document.GetSelection();
            if (latest.Length != 1 || !range.Compare(latest[0]) ||
                !Highlight.Stable(text, offset, latest[0].GetText(20001), Offset(latest[0]),
                    latest[0].GetAttributeValue(TextPattern.IsReadOnlyAttribute))) return null;
            return new(text, offset, input);
        }
        catch (Exception) { return null; }
    }

    static Task<Focus> Current() => Reader.Read(ReadFocus);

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
