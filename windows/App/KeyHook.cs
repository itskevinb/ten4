using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Ten4;

/// <summary>
/// Hold Right Ctrl to dictate. A low-level keyboard hook watches the key without swallowing it, so
/// Right Ctrl still works normally: if any other key goes down while it's held (Ctrl+C, Ctrl+V…),
/// that's a shortcut, and the recording is cancelled instead of transcribed.
/// </summary>
sealed class KeyHook : IDisposable
{
    const int WH_KEYBOARD_LL = 13, WM_KEYDOWN = 0x100, WM_KEYUP = 0x101, WM_SYSKEYDOWN = 0x104, WM_SYSKEYUP = 0x105;
    const int VK_RCONTROL = 0xA3;
    const int LLKHF_INJECTED = 0x10;

    public event Action<bool>? Pressed;
    public event Action? Released, Cancelled;
    public bool CommandKey;
    public long Input { get; private set; }
    readonly System.Windows.Forms.Timer watchdog = new() { Interval = 250 };
    int held;
    const int F8 = 0x77;

    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);

    readonly LowLevelKeyboardProc proc;
    readonly IntPtr hook;
    bool spoiled;

    public KeyHook()
    {
        watchdog.Tick += (_, _) =>
        {
            if (held == 0 || GetAsyncKeyState(held) < 0) return;
            held = 0;
            if (!spoiled) Cancelled?.Invoke();
        };
        watchdog.Start();
        proc = Callback;  // kept in a field so the GC can't collect the delegate under the hook
        using var module = Process.GetCurrentProcess().MainModule!;
        hook = SetWindowsHookEx(WH_KEYBOARD_LL, proc, GetModuleHandle(module.ModuleName), 0);
        if (hook == IntPtr.Zero) throw new InvalidOperationException($"keyboard hook failed ({Marshal.GetLastWin32Error()})");
    }

    // Runs on the UI thread's message loop; Windows drops hooks that take too long, so only raise events here.
    IntPtr Callback(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0)
        {
            var info = Marshal.PtrToStructure<KBDLLHOOKSTRUCT>(lParam);
            var msg = (int)wParam;
            bool isDown = msg is WM_KEYDOWN or WM_SYSKEYDOWN, isUp = msg is WM_KEYUP or WM_SYSKEYUP;
            if ((info.flags & LLKHF_INJECTED) == 0)
            {
                bool command = info.vkCode == F8 && (CommandKey || held == F8);
                if (isDown && info.vkCode != VK_RCONTROL && !command) Input++;
                if (held == 0 && isDown && (info.vkCode == VK_RCONTROL || command))
                {
                    held = info.vkCode;
                    spoiled = false;
                    Pressed?.Invoke(command);
                }
                else if (held != 0 && info.vkCode == held && isUp)
                {
                    held = 0;
                    if (!spoiled) Released?.Invoke();
                }
                else if (held != 0 && held != info.vkCode && isDown && !spoiled)
                {
                    spoiled = true;
                    Cancelled?.Invoke();
                }
                if (command) return 1;
            }
        }
        return CallNextHookEx(hook, code, wParam, lParam);
    }

    public void Dispose() { watchdog.Dispose(); UnhookWindowsHookEx(hook); }

    delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    struct KBDLLHOOKSTRUCT { public int vkCode, scanCode, flags, time; public IntPtr dwExtraInfo; }

    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hhk);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string lpModuleName);
}
