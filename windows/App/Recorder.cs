using NAudio.Wave;

namespace Ten4;

sealed class Recorder : ICaptureDevice
{
    readonly WaveIn wave = new();

    public void Start(Action<byte[], int> data, Action<Exception?> stopped)
    {
        wave.WaveFormat = new WaveFormat(Transcriber.SampleRate, 16, 1);
        wave.BufferMilliseconds = 50;
        wave.DataAvailable += (_, e) => data(e.Buffer, e.BytesRecorded);
        wave.RecordingStopped += (_, e) => stopped(e.Exception);
        wave.StartRecording();
    }

    public void Stop() => wave.StopRecording();
    public void Dispose() => wave.Dispose();
}
