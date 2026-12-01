using ICSharpCode.SharpZipLib.BZip2;
using System.Formats.Tar;
using System.Security.Cryptography;

namespace Ten4;

/// <summary>
/// Fetches a model build into the models dir on first use: a sherpa-onnx release archive (unpacked), or
/// individual files (HuggingFace, pinned commits) stored flat in the build's folder. Every download is
/// checked against its pinned SHA-256 before it's kept, so a proxy's error page or a cut-off transfer is
/// thrown away instead of poisoning the folder.
/// </summary>
static class ModelDownload
{
    public static async Task Ensure(ModelFiles files, string modelsDir, string title, Action<string> progress,
        CancellationToken cancel = default)
    {
        if (files.Present(modelsDir)) return;
        var dir = files.PathIn(modelsDir);
        Directory.CreateDirectory(dir);
        var label = $"Downloading {title} (≈{files.ApproxMB} MB, once)…";
        progress(label);
        using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(30) };
        long done = 0, lastShown = 0, total = files.ApproxMB * 1_000_000L;
        if (files.Archive != null)
        {
            var archive = Path.Combine(modelsDir, files.Dir + ".tar.bz2");
            try
            {
                await Fetch(http, files.Archive, archive, files.ExpectedSha256(files.Archive), n => Report(done += n), cancel);
                progress($"Unpacking {title}…");
                await Task.Run(() =>
                {
                    // The archive holds one folder named like files.Dir.
                    using var file = File.OpenRead(archive);
                    using var bz = new BZip2InputStream(file);
                    TarFile.ExtractToDirectory(bz, modelsDir, overwriteFiles: true);
                }, cancel);
            }
            finally { TryDelete(archive); }
        }
        else
        {
            foreach (var f in files.Files)
            {
                var target = Path.Combine(dir, Path.GetFileName(f));
                if (File.Exists(target)) continue;
                await Fetch(http, files.Url(f), target, files.ExpectedSha256(f), n => Report(done += n), cancel);
            }
        }
        if (!files.Present(modelsDir)) throw new Ten4Exception($"Model downloaded, but files are missing in {dir}");

        void Report(long d)
        {
            if (d - lastShown < 10_000_000) return;
            lastShown = d;
            progress($"{label} {Math.Min(99, 100 * d / Math.Max(1, total))}%");
        }
    }

    /// Streams to a .part file (this process's own, so a self-test and the tray app can't collide), hashing
    /// as it goes, and renames it only when the SHA-256 matches.
    static async Task Fetch(HttpClient http, string url, string target, string sha256, Action<int> got, CancellationToken cancel)
    {
        var part = $"{target}.{Environment.ProcessId}.part";
        try
        {
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            using (var response = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancel))
            {
                response.EnsureSuccessStatusCode();
                await using var src = await response.Content.ReadAsStreamAsync(cancel);
                await using var dst = File.Create(part);
                var buffer = new byte[1 << 16];
                int n;
                while ((n = await src.ReadAsync(buffer, cancel)) > 0)
                {
                    await dst.WriteAsync(buffer.AsMemory(0, n), cancel);
                    hash.AppendData(buffer, 0, n);
                    got(n);
                }
            }
            var actual = Convert.ToHexStringLower(hash.GetHashAndReset());
            if (actual != sha256)
                throw new Ten4Exception($"{Path.GetFileName(target)} failed its checksum (a proxy page or a broken download?); try again later");
            File.Move(part, target, overwrite: true);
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
