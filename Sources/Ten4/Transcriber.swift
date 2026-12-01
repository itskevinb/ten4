import AVFoundation
import FluidAudio

/// On-device speech-to-text: a Parakeet TDT model (see SpeechModel) on the Neural Engine via FluidAudio.
/// Models download once (~HuggingFace) into FluidAudio's cache, then run offline.
actor Transcriber {
    private var manager: AsrManager?
    private let converter = AudioConverter()
    /// The model dictations are using right now.
    private(set) var loaded: SpeechModel?
    /// The most recent load request; an older load that finishes later is thrown away.
    private var wanted: SpeechModel?

    var isReady: Bool { manager != nil }

    /// Loads `model` (downloading it the first time) and swaps it in. The previous model keeps
    /// transcribing until the new one is loaded and warmed up. Returns false if a newer request
    /// superseded this one while it loaded.
    @discardableResult
    func load(_ model: SpeechModel = .parakeetV2) async throws -> Bool {
        wanted = model
        if model == loaded, manager != nil { return true }
        let models = try await AsrModels.downloadAndLoad(version: model.version)
        let m = AsrManager(config: .default)
        try await m.loadModels(models)
        // Warm-up so the first real dictation doesn't pay CoreML's first-run cost.
        _ = try? await Self.transcribe16k([Float](repeating: 0, count: 16_000), with: m)
        guard wanted == model else { return false }
        // No cleanup() on the old manager: a dictation may still be mid-transcribe on it.
        // Dropping the reference frees it once that finishes.
        manager = m
        loaded = model
        return true
    }

    func transcribe(samples: [Float], sampleRate: Double) async throws -> String {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { throw Ten4Error.audio("could not build buffer") }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        var s16 = try converter.resampleBuffer(buffer)
        // Parakeet wants at least a second of audio; pad short clips with silence.
        if s16.count < 16_000 { s16 += [Float](repeating: 0, count: 16_000 - s16.count) }
        return try await transcribe16k(s16)
    }

    private func transcribe16k(_ s16: [Float]) async throws -> String {
        guard let manager else { throw Ten4Error.notReady }
        return try await Self.transcribe16k(s16, with: manager)
    }

    private static func transcribe16k(_ s16: [Float], with manager: AsrManager) async throws -> String {
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(s16, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum Ten4Error: LocalizedError {
    case notReady
    case audio(String)
    case claude(String)

    var errorDescription: String? {
        switch self {
        case .notReady: return "Speech model still loading"
        case .audio(let s): return "Audio: \(s)"
        case .claude(let s): return "Claude: \(s)"
        }
    }
}
