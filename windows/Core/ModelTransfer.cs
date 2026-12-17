using System.Security.Cryptography;

namespace Ten4;

public static class ModelTransfer
{
    /// Streams to a .part file (this process's own, so a self-test and the tray app can't collide), hashing
    /// as it goes, and renames it only when the SHA-256 matches.
    public static async Task Fetch(HttpClient http, string url, string target, string sha256, Action<int> got,
        CancellationToken caller, TimeSpan? timeout = null)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(caller);
        var idle = timeout ?? TimeSpan.FromMinutes(2);
        var cancel = deadline.Token;
        // Reuse only complete, verified files from an interrupted download.
        if (File.Exists(target))
        {
            await using var existing = File.OpenRead(target);
            var digest = await SHA256.HashDataAsync(existing, caller);
            if (Convert.ToHexStringLower(digest) == sha256) return;
        }
        deadline.CancelAfter(idle);
        var part = $"{target}.{Environment.ProcessId}.part";
        try
        {
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            using (var response = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancel))
            {
                response.EnsureSuccessStatusCode();
                deadline.CancelAfter(idle);
                await using var src = await response.Content.ReadAsStreamAsync(cancel);
                await using var dst = File.Create(part);
                var buffer = new byte[1 << 16];
                int n;
                while ((n = await src.ReadAsync(buffer, cancel)) > 0)
                {
                    deadline.CancelAfter(idle);
                    await dst.WriteAsync(buffer.AsMemory(0, n), cancel);
                    hash.AppendData(buffer, 0, n);
                    got(n);
                }
            }
            deadline.CancelAfter(Timeout.InfiniteTimeSpan);
            var actual = Convert.ToHexStringLower(hash.GetHashAndReset());
            if (actual != sha256)
                throw new Ten4Exception($"{Path.GetFileName(target)} failed its checksum (a proxy page or a broken download?); try again later");
            File.Move(part, target, overwrite: true);
        }
        catch (OperationCanceledException) when (!caller.IsCancellationRequested && deadline.IsCancellationRequested)
        {
            throw new TimeoutException("Model transfer timed out");
        }
        finally { TryDelete(part); }
    }

    static void TryDelete(string path)
    {
        try { File.Delete(path); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
