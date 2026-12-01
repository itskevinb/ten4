using NAudio.Wave;

namespace Ten4;

/// <summary>Captures the default mic as 16 kHz mono (Windows resamples), which is what Parakeet wants.</summary>
sealed class Recorder
{
    readonly object gate = new();
    readonly List<float> samples = new();
    WaveIn? wave;

    public bool IsRecording => wave != null;
    public string DeviceName { get; private set; } = "default";

    public void Start()
    {
        lock (gate) samples.Clear();
        var w = new WaveIn { WaveFormat = new WaveFormat(Transcriber.SampleRate, 16, 1), BufferMilliseconds = 50 };
        w.DataAvailable += (_, e) =>
        {
            lock (gate)
                for (int i = 0; i + 1 < e.BytesRecorded; i += 2)
                    samples.Add(BitConverter.ToInt16(e.Buffer, i) / 32768f);
        };
        try { DeviceName = WaveIn.DeviceCount > 0 ? WaveIn.GetCapabilities(0).ProductName : "none"; }
        catch (Exception) { DeviceName = "default"; }
        w.StartRecording();
        wave = w;
    }

    /// Ends capture and returns everything recorded. The device closes in the background.
    public float[] Stop()
    {
        var w = wave;
        wave = null;
        if (w != null)
        {
            w.StopRecording();
            Task.Run(w.Dispose);
        }
        lock (gate) return samples.ToArray();
    }
}
