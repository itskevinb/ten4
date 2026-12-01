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

    public event Action? Pressed, Released, Cancelled;

    readonly LowLevelKeyboardProc proc;
    readonly IntPtr hook;
    bool down, spoiled;

    public KeyHook()
    {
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
            // Ignore our own Ctrl+V when pasting.
            if ((info.flags & LLKHF_INJECTED) == 0)
            {
                if (info.vkCode == VK_RCONTROL)
                {
                    if (isDown && !down) { down = true; spoiled = false; Pressed?.Invoke(); }
                    else if (isUp && down) { down = false; if (!spoiled) Released?.Invoke(); }
                }
                else if (isDown && down && !spoiled)
                {
                    spoiled = true;
                    Cancelled?.Invoke();
                }
            }
        }
        return CallNextHookEx(hook, code, wParam, lParam);
    }

    public void Dispose() => UnhookWindowsHookEx(hook);

    delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    struct KBDLLHOOKSTRUCT { public int vkCode, scanCode, flags, time; public IntPtr dwExtraInfo; }

    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hhk);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string lpModuleName);
}
