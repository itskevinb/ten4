using ICSharpCode.SharpZipLib.BZip2;
using System.Formats.Tar;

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
        Directory.CreateDirectory(modelsDir);
        var stage = Path.Combine(modelsDir, ".stage-" + Guid.NewGuid());
        Directory.CreateDirectory(stage);
        try
        {
            await Download(files, stage, title, progress, cancel);
            cancel.ThrowIfCancellationRequested();
            files.Publish(stage, modelsDir);
        }
        finally { Directory.Delete(stage, true); }
    }

    static async Task Download(ModelFiles files, string modelsDir, string title, Action<string> progress, CancellationToken cancel)
    {
        var dir = files.PathIn(modelsDir);
        var label = $"Downloading {title} (≈{files.ApproxMB} MB, once)…";
        progress(label);
        using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(30) };
        long done = 0, lastShown = 0, total = files.ApproxMB * 1_000_000L;
        if (files.Archive != null)
        {
            var archive = Path.Combine(modelsDir, files.Dir + ".tar.bz2");
            try
            {
                await ModelTransfer.Fetch(http, files.Archive, archive, files.ExpectedSha256(files.Archive), n => Report(done += n), cancel);
                progress($"Unpacking {title}…");
                await Task.Run(() =>
                {
                    // The archive holds one folder named like files.Dir.
                    using var file = File.OpenRead(archive);
                    using var bz = new BZip2InputStream(file);
                    TarFile.ExtractToDirectory(bz, modelsDir, overwriteFiles: true);
                    files.RecordExtraction(modelsDir);
                }, cancel);
            }
            finally { TryDelete(archive); }
        }
        else
        {
            Directory.CreateDirectory(dir);
            foreach (var f in files.Files)
            {
                var target = Path.Combine(dir, Path.GetFileName(f));
                await ModelTransfer.Fetch(http, files.Url(f), target, files.ExpectedSha256(f), n => Report(done += n), cancel);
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

    static void TryDelete(string path)
    {
        try { File.Delete(path); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
