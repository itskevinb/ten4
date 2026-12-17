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
        if (files.Present(modelsDir) && !Directory.Exists(Path.Combine(modelsDir, ".stage-" + files.Dir))
            && !Directory.Exists(Path.Combine(modelsDir, ".downloads-" + files.Dir))) return;
        Directory.CreateDirectory(modelsDir);
        using var work = new ModelWorkspace(modelsDir, files);
        if (files.Present(modelsDir)) { work.Complete(); return; }
        await Download(files, work, title, progress, cancel);
        cancel.ThrowIfCancellationRequested();
        files.Publish(work.Stage, modelsDir);
        work.Complete();
    }

    static async Task Download(ModelFiles files, ModelWorkspace work, string title, Action<string> progress, CancellationToken cancel)
    {
        var dir = files.PathIn(work.Stage);
        var label = $"Downloading {title} (≈{files.ApproxMB} MB, once)…";
        progress(label);
        using var http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        long done = 0, lastShown = 0, total = files.ApproxMB * 1_000_000L;
        if (files.Archive != null)
        {
            var archive = Path.Combine(work.Downloads, files.Dir + ".tar.bz2");
            await ModelTransfer.Fetch(http, files.Archive, archive, files.ExpectedSha256(files.Archive), n => Report(done += n), cancel);
            progress($"Unpacking {title}…");
            await Task.Run(() =>
            {
                using var file = File.OpenRead(archive);
                using var bz = new BZip2InputStream(file);
                TarFile.ExtractToDirectory(bz, work.Stage, overwriteFiles: false);
                files.RecordExtraction(work.Stage);
            }, cancel);
        }
        else
        {
            Directory.CreateDirectory(dir);
            foreach (var f in files.Files)
            {
                var target = Path.Combine(work.Downloads, Path.GetFileName(f));
                await ModelTransfer.Fetch(http, files.Url(f), target, files.ExpectedSha256(f), n => Report(done += n), cancel);
            }
            foreach (var f in files.Files)
            {
                cancel.ThrowIfCancellationRequested();
                var name = Path.GetFileName(f);
                File.Copy(Path.Combine(work.Downloads, name), Path.Combine(dir, name));
            }
        }
        if (!files.Present(work.Stage)) throw new Ten4Exception($"Model downloaded, but files are missing in {dir}");

        void Report(long d)
        {
            if (d - lastShown < 10_000_000) return;
            lastShown = d;
            progress($"{label} {Math.Min(99, 100 * d / Math.Max(1, total))}%");
        }
    }
}
