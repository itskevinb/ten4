namespace Ten4;

/// Only extraction and publication use the disposable stage. Finished downloads
/// survive cancellation, including an archive interrupted during extraction.
public sealed class ModelWorkspace : IDisposable
{
    readonly FileStream owner;
    public string Stage { get; }
    public string Downloads { get; }

    public ModelWorkspace(string root, ModelFiles files)
    {
        Stage = Path.Combine(root, ".stage-" + files.Dir);
        Downloads = Path.Combine(root, ".downloads-" + files.Dir);
        owner = File.Open(Stage + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        try
        {
            if (Directory.Exists(Stage)) Directory.Delete(Stage, true);
            Directory.CreateDirectory(Stage);
            Directory.CreateDirectory(Downloads);
            foreach (var part in Directory.EnumerateFiles(Downloads, "*.part")) File.Delete(part);
        }
        catch { owner.Dispose(); throw; }
    }

    public void Complete() => Directory.Delete(Downloads, true);

    public void Dispose()
    {
        try { if (Directory.Exists(Stage)) Directory.Delete(Stage, true); }
        finally { owner.Dispose(); }
    }
}
