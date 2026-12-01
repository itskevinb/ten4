using System.Text.Json;

namespace Ten4;

/// <summary>
/// Parakeet TDT through OpenVINO, so the encoder can run on the Intel NPU (or GPU). Reads two layouts:
/// FluidInference's OpenVINO IR (mel + encoder + decoder + joint) and onnx-asr ONNX exports
/// (encoder + combined decoder_joint, e.g. Parakeet Ultra, with FluidInference's mel IR). The mel preprocessor, decoder and
/// joint always run on the CPU (tiny, called once per token); only the encoder goes to the chosen device.
/// The NPU only compiles fixed shapes, so the encoder is pinned to 15 s windows and longer audio is cut
/// into windows overlapping by 2 s, joined where their tokens agree (<see cref="TokenStitch"/>).
/// Greedy TDT decoding is the same loop as sherpa-onnx's, so output matches the CPU path closely.
/// </summary>
public sealed class OpenVinoParakeet : ISpeechEngine
{
    const int Hop = 160;                       // mel frame = 10 ms
    const int SamplesPerEncoderFrame = Hop * 8; // 80 ms after 8× subsampling
    const int StaticFrames = 1501;             // 15 s, FluidInference's fixed encoder shape
    const int OverlapSamples = 2 * Transcriber.SampleRate;
    const int NumDurations = 5;                // TDT durations 0..4 frames
    const int MaxTokensPerFrame = 5;

    readonly OpenVino.Core core;
    readonly List<IDisposable> owned = new();
    readonly OpenVino.InferRequest pre, enc;
    readonly OpenVino.PortInfo[] preIn, encIn;
    readonly int encMelIn, encLenIn, encOut, encLenOut;
    readonly int encoderFrames;               // fixed frame count, 0 = any length (CPU)
    readonly int preSamples;                  // mel preprocessor's fixed sample count, 0 = any
    readonly IPredictor predictor;
    readonly string[] vocab;

    /// "NPU" / "GPU" / "CPU", and the device's own name ("Intel(R) AI Boost").
    public string Device { get; }
    public string DeviceName { get; }
    public string Layout { get; }

    /// <param name="device">OpenVINO device for the encoder: NPU, GPU or CPU.</param>
    /// <param name="cacheDir">Compiled-model cache (the NPU's first compile is slow; later loads read the blob).</param>
    /// <param name="forceStatic">Use the NPU's fixed 15 s windows even on the CPU (tests the chunking on a Mac).</param>
    /// <param name="cpuF32">Compute in f32 on the CPU (an ARM Mac defaults to f16; x86 to f32).</param>
    public OpenVinoParakeet(string modelDir, string device, string? cacheDir = null, bool forceStatic = false, bool cpuF32 = false)
    {
        Device = device.ToUpperInvariant();
        core = new OpenVino.Core();
        try
        {
            var devices = core.Devices();
            if (!devices.Any(d => d == Device || d.StartsWith(Device + ".", StringComparison.Ordinal)))
                throw new Ten4Exception($"OpenVINO found no {Device} (it sees: {string.Join(", ", devices)})");
            DeviceName = core.FullName(Device)?.Trim() ?? Device;
            if (cacheDir != null && Device != "CPU")
            {
                Directory.CreateDirectory(cacheDir);
                core.SetProperties(null, ("CACHE_DIR", cacheDir));
            }

            if (cpuF32) core.SetProperties("CPU", ("INFERENCE_PRECISION_HINT", "f32"));
            var fluid = File.Exists(Path.Combine(modelDir, "parakeet_encoder.xml"));
            Layout = fluid ? "OpenVINO IR" : "ONNX";
            var staticShapes = Device != "CPU" || forceStatic;

            // Mel spectrogram, CPU.
            // OpenVINO can't convert onnx-asr's nemo128.onnx (dynamic STFT), so ONNX models use FluidInference's
            // mel IR too: the same NeMo 128-bin front end.
            var preModel = Compile(Path.Combine(modelDir, "parakeet_melspectogram.xml"), "CPU", "mel");
            preIn = preModel.Inputs.ToArray();
            preSamples = preIn[0].Dims is [_, > 0 and var fixedSamples] ? (int)fixedSamples : 0;
            pre = Own(preModel.CreateRequest());

            // Encoder, chosen device.
            var encPath = fluid ? Path.Combine(modelDir, "parakeet_encoder.xml") : OnnxEncoder(modelDir, Device);
            using (var model = core.ReadModel(encPath))
            {
                var inputs = model.Inputs();
                var melInput = inputs.First(i => i.Dims.Length == 3);
                encoderFrames = melInput.Dims[2] > 0 ? (int)melInput.Dims[2] : 0;
                if (encoderFrames == 0 && staticShapes)
                {
                    model.Reshape(inputs.Select(i => (i.Name, i.Dims.Length == 3 ? new long[] { 1, 128, StaticFrames } : new long[] { 1 })).ToList());
                    encoderFrames = StaticFrames;
                }
                var compiled = Own(core.Compile(model, Device, "encoder"));
                encIn = compiled.Inputs.ToArray();
                encMelIn = Array.FindIndex(encIn, p => p.Dims.Length == 3);
                encLenIn = 1 - encMelIn;
                encOut = compiled.Outputs.ToList().FindIndex(p => p.Dims.Length == 3);
                encLenOut = 1 - encOut;
                enc = Own(compiled.CreateRequest());
            }

            if (fluid)
            {
                predictor = new FluidPredictor(Compile(Path.Combine(modelDir, "parakeet_decoder.xml"), "CPU", "decoder"),
                                               Compile(Path.Combine(modelDir, "parakeet_joint.xml"), "CPU", "joint"), Own);
                vocab = LoadJsonVocab(Path.Combine(modelDir, "parakeet_vocab.json"));
            }
            else
            {
                var dj = new[] { "decoder_joint-model.int8.onnx", "decoder_joint-model.onnx" }.Select(f => Path.Combine(modelDir, f)).First(File.Exists);
                predictor = new OnnxAsrPredictor(Compile(dj, "CPU", "decoder_joint"), Own);
                vocab = LoadTextVocab(Path.Combine(modelDir, "vocab.txt"));
            }
            if (vocab.Length < predictor.VocabSize - 1)
                throw new Ten4Exception($"Vocabulary has {vocab.Length} tokens, the model emits {predictor.VocabSize}");
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    T Own<T>(T d) where T : IDisposable { owned.Add(d); return d; }

    OpenVino.CompiledModel Compile(string path, string device, string what)
    {
        using var model = core.ReadModel(path);
        return Own(core.Compile(model, device, what));
    }

    /// onnx-asr folders can hold several encoder precisions; fp16 suits the NPU/GPU, int8 the CPU.
    static string OnnxEncoder(string dir, string device)
    {
        var order = device == "CPU"
            ? new[] { "encoder-model.int8.onnx", "encoder-model.fp16.onnx", "encoder-model.onnx" }
            : new[] { "encoder-model.fp16.onnx", "encoder-model.onnx", "encoder-model.int8.onnx" };
        return order.Select(f => Path.Combine(dir, f)).FirstOrDefault(File.Exists)
               ?? throw new Ten4Exception($"No encoder-model*.onnx in {dir}");
    }

    public string Transcribe(float[] samples)
    {
        var tokens = new List<(int Id, long At)>();
        var window = encoderFrames > 0 ? (encoderFrames - 1) * Hop : samples.Length;
        if (preSamples > 0) window = Math.Min(window, preSamples);
        long start = 0;
        while (true)
        {
            var length = (int)Math.Min(window, samples.Length - start);
            var chunk = DecodeChunk(samples.AsSpan((int)start, length)).Select(t => (t.Id, start + t.Frame * SamplesPerEncoderFrame)).ToList();
            if (start == 0) tokens.AddRange(chunk);
            else TokenStitch.Join(tokens, chunk, start, start + OverlapSamples, IsWordStart, SamplesPerEncoderFrame);
            if (start + length >= samples.Length) break;
            start += window - OverlapSamples;
        }
        return Detokenize(tokens.Select(t => t.Id));
    }

    bool IsWordStart(int id) => id < vocab.Length && vocab[id].StartsWith('▁');

    List<(int Id, int Frame)> DecodeChunk(ReadOnlySpan<float> audio)
    {
        // Mel. Padded to a multiple of 1000 samples: FluidInference's v3 preprocessor fails on some odd lengths.
        // v3's is also fixed at 15 s of samples: zero-pad to that and pass the real length.
        var n = (audio.Length + 999) / 1000 * 1000;
        var padded = new float[Math.Max(n, preSamples)];
        audio.CopyTo(padded);
        pre.SetInput<float>(0, OpenVino.ElementType.F32, padded, 1, padded.Length);
        pre.SetIntInput(1, preIn[1].Type, n, 1);
        pre.Infer();
        var (mel, melDims) = pre.OutputFloats(0);
        var melFrames = (int)Math.Min(pre.OutputInt(1), melDims[2]);
        var melStride = (int)melDims[2];
        const int bins = 128;

        // Encoder. Fixed shape: copy into a zero-padded window and pass the real length.
        if (encoderFrames > 0)
        {
            var frames = Math.Min(melFrames, encoderFrames);
            var input = new float[bins * encoderFrames];
            for (int b = 0; b < bins; b++) Array.Copy(mel, b * melStride, input, b * encoderFrames, frames);
            enc.SetInput<float>(encMelIn, OpenVino.ElementType.F32, input, 1, bins, encoderFrames);
            enc.SetIntInput(encLenIn, encIn[encLenIn].Type, frames, 1);
        }
        else
        {
            enc.SetInput<float>(encMelIn, OpenVino.ElementType.F32, mel, 1, bins, melStride);
            enc.SetIntInput(encLenIn, encIn[encLenIn].Type, melFrames, 1);
        }
        enc.Infer();
        var (h, hDims) = enc.OutputFloats(encOut);
        var hidden = predictor.EncoderSize;
        var channelMajor = hDims[1] == hidden;  // [1, D, T] vs [1, T, D]
        var steps = (int)(channelMajor ? hDims[2] : hDims[1]);
        var valid = (int)Math.Min(enc.OutputInt(encLenOut), steps);
        // fp16 overflow shows up as NaN/Inf, not an exception: the onnx-asr exports do this when OpenVINO runs them
        // in fp16 (seen on the Mac's CPU; the NPU is fp16 too). Fail loudly so the loader/self-test reports it.
        if (!FiniteFrames(h, hidden, steps, valid, channelMajor))
            throw new Ten4Exception($"the encoder overflowed (NaN/Inf) on the {Device}, fp16; this model can't run there");

        // Greedy TDT, as sherpa-onnx's DecodeOneTDT.
        var result = new List<(int, int)>();
        var frame = new float[hidden];
        var blank = predictor.VocabSize - 1;
        predictor.Reset(blank);
        int perFrame = 0;
        for (int t = 0, skip; t < valid; t += skip)
        {
            for (int d = 0; d < hidden; d++) frame[d] = channelMajor ? h[d * steps + t] : h[t * hidden + d];
            var logits = predictor.Logits(frame);
            var y = ArgMax(logits, 0, predictor.VocabSize);
            skip = ArgMax(logits, predictor.VocabSize, NumDurations);
            if (y != blank)
            {
                result.Add((y, t));
                predictor.Emit(y);
                perFrame++;
            }
            if (skip > 0) perFrame = 0;
            if (perFrame >= MaxTokensPerFrame) { perFrame = 0; skip = 1; }
            if (y == blank && skip == 0) { perFrame = 0; skip = 1; }
        }
        return result;
    }

    /// Only the frames the decoder reads: the padding past the real length isn't masked at the encoder output.
    static bool FiniteFrames(float[] h, int hidden, int steps, int valid, bool channelMajor)
    {
        for (int d = 0; d < hidden; d++)
        for (int t = 0; t < valid; t++)
            if (!float.IsFinite(channelMajor ? h[d * steps + t] : h[t * hidden + d])) return false;
        return true;
    }

    static int ArgMax(float[] v, int from, int count)
    {
        int best = 0;
        for (int i = 1; i < count; i++) if (v[from + i] > v[from + best]) best = i;
        return best;
    }

    string Detokenize(IEnumerable<int> ids) =>
        string.Concat(ids.Where(i => i < vocab.Length).Select(i => vocab[i])).Replace('▁', ' ').Trim();

    static string[] LoadJsonVocab(string path)
    {
        var map = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path))!;
        var vocab = new string[map.Keys.Max(int.Parse) + 1];
        foreach (var (k, v) in map) vocab[int.Parse(k)] = v;
        return vocab;
    }

    /// "piece id" per line (onnx-asr vocab.txt, same as sherpa's tokens.txt).
    static string[] LoadTextVocab(string path)
    {
        var pairs = File.ReadAllLines(path).Where(l => l.Length > 0).Select(l =>
        {
            var space = l.LastIndexOf(' ');
            return (Piece: l[..space], Id: int.Parse(l[(space + 1)..]));
        }).ToList();
        var vocab = new string[pairs.Max(p => p.Id) + 1];
        foreach (var (piece, id) in pairs) vocab[id] = piece;
        return vocab;
    }

    public void Dispose()
    {
        for (int i = owned.Count - 1; i >= 0; i--) owned[i].Dispose();
        owned.Clear();
        core.Dispose();
    }

    /// The prediction network + joint: logits for one encoder frame given the tokens emitted so far.
    interface IPredictor
    {
        int VocabSize { get; }    // tokens incl. blank (last)
        int EncoderSize { get; }
        void Reset(int blank);
        float[] Logits(float[] encoderFrame);  // tokens then durations
        void Emit(int token);
    }

    /// FluidInference IR: decoder(targets, h, c) → (out, h, c); joint(encoder frame, decoder out) → logits.
    sealed class FluidPredictor : IPredictor
    {
        readonly OpenVino.InferRequest dec, joint;
        readonly OpenVino.PortInfo targets;
        readonly int tIn, hIn, cIn, outIdx, hOut, cOut, jEnc, jDec;
        readonly long[] stateDims, jEncDims, jDecDims;
        float[] h = Array.Empty<float>(), c = Array.Empty<float>(), decoderOut = Array.Empty<float>();
        public int VocabSize { get; }
        public int EncoderSize { get; }

        public FluidPredictor(OpenVino.CompiledModel decoder, OpenVino.CompiledModel jointModel, Func<OpenVino.InferRequest, OpenVino.InferRequest> own)
        {
            tIn = decoder.InputIndex("targets"); hIn = decoder.InputIndex("h_in"); cIn = decoder.InputIndex("c_in");
            outIdx = decoder.OutputIndex("decoder_output"); hOut = decoder.OutputIndex("h_out"); cOut = decoder.OutputIndex("c_out");
            targets = decoder.Inputs[tIn];
            stateDims = Fixed(decoder.Inputs[hIn].Dims);
            jEnc = jointModel.InputIndex("encoder_outputs"); jDec = jointModel.InputIndex("decoder_outputs");
            jEncDims = Fixed(jointModel.Inputs[jEnc].Dims);
            jDecDims = Fixed(jointModel.Inputs[jDec].Dims);
            EncoderSize = (int)jEncDims.Max();
            VocabSize = (int)jointModel.Outputs[0].Dims[^1] - NumDurations;
            dec = own(decoder.CreateRequest());
            joint = own(jointModel.CreateRequest());
        }

        public void Reset(int blank)
        {
            var n = (int)stateDims.Aggregate(1L, (a, b) => a * b);
            h = new float[n];
            c = new float[n];
            Emit(blank);
        }

        public float[] Logits(float[] frame)
        {
            joint.SetInput<float>(jEnc, OpenVino.ElementType.F32, frame, jEncDims);
            joint.SetInput<float>(jDec, OpenVino.ElementType.F32, decoderOut, jDecDims);
            joint.Infer();
            return joint.OutputFloats(0).Data;
        }

        public void Emit(int token)
        {
            dec.SetIntInput(tIn, targets.Type, token, 1, 1);
            dec.SetInput<float>(hIn, OpenVino.ElementType.F32, h, stateDims);
            dec.SetInput<float>(cIn, OpenVino.ElementType.F32, c, stateDims);
            dec.Infer();
            decoderOut = dec.OutputFloats(outIdx).Data;
            h = dec.OutputFloats(hOut).Data;
            c = dec.OutputFloats(cOut).Data;
        }
    }

    /// onnx-asr: decoder_joint(encoder frame, last token, states) → (logits, new states). The new states
    /// only stick when a token is emitted (a blank leaves the prediction network where it was).
    sealed class OnnxAsrPredictor : IPredictor
    {
        readonly OpenVino.InferRequest dj;
        readonly OpenVino.PortInfo targets, targetLength;
        readonly int eIn, tIn, lIn, s1In, s2In, logitsOut, s1Out, s2Out;
        readonly long[] encDims, stateDims;
        float[] s1 = Array.Empty<float>(), s2 = Array.Empty<float>(), next1 = Array.Empty<float>(), next2 = Array.Empty<float>();
        int last;
        public int VocabSize { get; }
        public int EncoderSize { get; }

        public OnnxAsrPredictor(OpenVino.CompiledModel model, Func<OpenVino.InferRequest, OpenVino.InferRequest> own)
        {
            eIn = model.InputIndex("encoder_outputs"); tIn = model.InputIndex("targets"); lIn = model.InputIndex("target_length");
            s1In = model.InputIndex("input_states_1"); s2In = model.InputIndex("input_states_2");
            logitsOut = model.OutputIndex("outputs"); s1Out = model.OutputIndex("output_states_1"); s2Out = model.OutputIndex("output_states_2");
            targets = model.Inputs[tIn];
            targetLength = model.Inputs[lIn];
            encDims = Fixed(model.Inputs[eIn].Dims);
            stateDims = Fixed(model.Inputs[s1In].Dims);
            EncoderSize = (int)encDims.Max();
            VocabSize = (int)model.Outputs[logitsOut].Dims[^1] - NumDurations;
            dj = own(model.CreateRequest());
        }

        public void Reset(int blank)
        {
            var n = (int)stateDims.Aggregate(1L, (a, b) => a * b);
            s1 = new float[n];
            s2 = new float[n];
            last = blank;
        }

        public float[] Logits(float[] frame)
        {
            dj.SetInput<float>(eIn, OpenVino.ElementType.F32, frame, encDims);
            dj.SetIntInput(tIn, targets.Type, last, 1, 1);
            dj.SetIntInput(lIn, targetLength.Type, 1, 1);
            dj.SetInput<float>(s1In, OpenVino.ElementType.F32, s1, stateDims);
            dj.SetInput<float>(s2In, OpenVino.ElementType.F32, s2, stateDims);
            dj.Infer();
            next1 = dj.OutputFloats(s1Out).Data;
            next2 = dj.OutputFloats(s2Out).Data;
            return dj.OutputFloats(logitsOut).Data;
        }

        public void Emit(int token)
        {
            last = token;
            s1 = next1;
            s2 = next2;
        }
    }

    /// Batch and other dynamic dimensions → 1.
    static long[] Fixed(long[] dims) => dims.Select(d => d > 0 ? d : 1).ToArray();
}
