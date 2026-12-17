namespace Ten4;

public interface ICaptureDevice : IDisposable
{
    void Start(Action<byte[], int> data, Action<Exception?> stopped);
    void Stop();
}

/// A separate callback target and completion boundary for each key press.
public sealed class Capture
{
    readonly List<float> samples = new();
    readonly TaskCompletionSource stopped = new(TaskCreationOptions.RunContinuationsAsynchronously);
    readonly ICaptureDevice device;

    public Capture(ICaptureDevice device)
    {
        this.device = device;
        try { device.Start(Append, Complete); }
        catch { device.Dispose(); throw; }
    }

    void Append(byte[] data, int count)
    {
        lock (samples)
        {
            if (stopped.Task.IsCompleted) return;
            for (int i = 0; i + 1 < count; i += 2)
                samples.Add(BitConverter.ToInt16(data, i) / 32768f);
        }
    }

    void Complete(Exception? error)
    {
        lock (samples)
        {
            if (error == null) stopped.TrySetResult();
            else stopped.TrySetException(error);
        }
    }

    public async Task<float[]> Finish()
    {
        try
        {
            device.Stop();
            await stopped.Task.WaitAsync(TimeSpan.FromSeconds(5)).ConfigureAwait(false);
            lock (samples) return samples.ToArray();
        }
        finally { device.Dispose(); }
    }
}
