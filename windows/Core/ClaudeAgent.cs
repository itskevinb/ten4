using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Ten4;

/// <summary>
/// "Hey Claude" requests: the Claude Code CLI headless (`claude -p`) in the user's profile folder, on
/// whatever account the CLI is signed into. API-key and provider variables are stripped from the child
/// environment so a key exported in the shell can't silently switch it to API billing; `--bare` is never used.
/// </summary>
public static class ClaudeAgent
{
    static readonly object Gate = new();
    static Process? running;
    static bool cancelled;

    const string SystemPrompt =
        "The user is talking to you by voice through Ten4, a push-to-talk tray app on their Windows PC. " +
        "Their request was transcribed by speech-to-text, so allow for mis-heard words. " +
        "Do what they ask using your tools, then reply in one to three short plain-text sentences (no markdown); " +
        "it is shown in a small floating panel. Be quick: the user is waiting. " +
        "Never run a command that waits for input or could hang.";

    public static bool Busy { get { lock (Gate) return running is { HasExited: false }; } }

    /// Stops the running request and everything it started. False if nothing was running.
    public static bool Cancel()
    {
        lock (Gate)
        {
            if (running is not { HasExited: false } p) return false;
            cancelled = true;
            try { p.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
            return true;
        }
    }

    /// Runs one request; `progress` gets short labels ("Searching the web") as Claude uses tools.
    public static async Task<string> Ask(string request, string? app, Config config, Action<string>? progress = null)
    {
        var (exe, prefix) = ResolveClaude(config.ClaudePath);
        var psi = new ProcessStartInfo(exe)
        {
            WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        foreach (var a in prefix) psi.ArgumentList.Add(a);
        foreach (var a in new[] { "-p", "--permission-mode", config.AgentPermissionMode, "--output-format", "stream-json",
                     "--verbose", "--append-system-prompt", SystemPrompt + $" Foreground app when they spoke: {app ?? "unknown"}." })
            psi.ArgumentList.Add(a);
        if (!string.IsNullOrEmpty(config.AgentModel)) { psi.ArgumentList.Add("--model"); psi.ArgumentList.Add(config.AgentModel); }
        foreach (var key in psi.Environment.Keys.ToList())
            if (key.StartsWith("ANTHROPIC_", StringComparison.OrdinalIgnoreCase) ||
                key.StartsWith("CLAUDE_CODE_USE_", StringComparison.OrdinalIgnoreCase) ||
                key.StartsWith("AWS_BEARER_TOKEN", StringComparison.OrdinalIgnoreCase))
                psi.Environment.Remove(key);

        using var proc = new Process { StartInfo = psi };
        try { proc.Start(); }
        catch (Exception e) { throw new Ten4Exception($"Could not start Claude Code ({exe}): {e.Message}"); }
        lock (Gate) { running = proc; cancelled = false; }
        try
        {
            await proc.StandardInput.WriteAsync(request);
            proc.StandardInput.Close();
            var errTask = proc.StandardError.ReadToEndAsync();
            string? result = null;
            bool isError = false;
            using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(5));
            try
            {
                while (await proc.StandardOutput.ReadLineAsync(timeout.Token) is { } line)
                {
                    if (!TryParse(line, out var obj)) continue;
                    var type = obj.TryGetProperty("type", out var t) ? t.GetString() : null;
                    if (type == "result")
                    {
                        result = obj.TryGetProperty("result", out var r) ? r.GetString() : "";
                        isError = obj.TryGetProperty("is_error", out var e) && e.ValueKind == JsonValueKind.True;
                    }
                    else if (type == "assistant" && ProgressLabel(obj) is { } label) progress?.Invoke(label);
                }
            }
            catch (OperationCanceledException)
            {
                Cancel();
                throw new Ten4Exception("Claude timed out after 5 minutes");
            }
            await proc.WaitForExitAsync();
            lock (Gate) if (cancelled) throw new Ten4Exception("Cancelled");
            if (result is null)
            {
                var err = (await errTask).Trim();
                throw new Ten4Exception(err.Length > 0 ? Truncate(err, 300) : $"Claude exited with {proc.ExitCode}");
            }
            if (isError) throw new Ten4Exception(result.Length > 0 ? Truncate(result, 300) : "Request failed");
            return result.Trim();
        }
        finally
        {
            lock (Gate) if (running == proc) running = null;
        }
    }

    static string Truncate(string s, int n) => s.Length <= n ? s : s[..n];

    static bool TryParse(string line, out JsonElement obj)
    {
        obj = default;
        try { obj = JsonDocument.Parse(line).RootElement; return obj.ValueKind == JsonValueKind.Object; }
        catch (JsonException) { return false; }
    }

    /// "Searching the web", or a Bash/PowerShell command's own description.
    static string? ProgressLabel(JsonElement obj)
    {
        if (!obj.TryGetProperty("message", out var msg) || !msg.TryGetProperty("content", out var content)
            || content.ValueKind != JsonValueKind.Array) return null;
        var use = content.EnumerateArray().LastOrDefault(c => c.TryGetProperty("type", out var t) && t.GetString() == "tool_use");
        if (use.ValueKind != JsonValueKind.Object || !use.TryGetProperty("name", out var n)) return null;
        var name = n.GetString() ?? "";
        string? Description() => use.TryGetProperty("input", out var i) && i.TryGetProperty("description", out var d)
            && d.GetString() is { Length: > 0 } s ? s : null;
        return name switch
        {
            "Bash" or "PowerShell" => Description() ?? "Running a command",
            "WebSearch" => "Searching the web",
            "WebFetch" => "Reading a web page",
            "Read" => "Reading a file",
            "Grep" or "Glob" => "Searching files",
            "Edit" or "Write" => "Editing a file",
            "ToolSearch" => "Getting ready",
            _ when name.Contains("Gmail") || name.Contains("Outlook") => "Checking email",
            _ when name.Contains("Calendar") => "Checking the calendar",
            _ => "Working",
        };
    }

    /// claude.exe from the native installer, else the npm install (claude.cmd → node cli.js, since a
    /// .cmd can't take the system prompt's quoting safely), else whatever is on PATH.
    public static (string Exe, string[] Prefix) ResolveClaude(string configured)
    {
        if (configured.Length > 0) return FromPath(configured);
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var exe = OperatingSystem.IsWindows() ? "claude.exe" : "claude";
        var native = Path.Combine(home, ".local", "bin", exe);
        if (File.Exists(native)) return (native, []);
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
            foreach (var name in new[] { exe, "claude.cmd" })
            {
                var p = Path.Combine(dir.Trim(), name);
                if (File.Exists(p)) return FromPath(p);
            }
        throw new Ten4Exception("Claude Code isn't installed (no claude.exe). Install it, sign in once in a terminal, then try again.");
    }

    static (string, string[]) FromPath(string p)
    {
        if (!p.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase)) return (p, []);
        var cli = Path.Combine(Path.GetDirectoryName(p)!, "node_modules", "@anthropic-ai", "claude-code", "cli.js");
        if (!File.Exists(cli)) throw new Ten4Exception($"Found {p} but not its cli.js; install Claude Code with the native installer instead.");
        return ("node", [cli]);
    }
}

public sealed class Ten4Exception(string message) : Exception(message);
