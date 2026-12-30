import AVFoundation
import FluidAudio

/// On-device speech-to-text: a Parakeet TDT model (see SpeechModel) on the Neural Engine via FluidAudio.
/// Models download once (~HuggingFace) into FluidAudio's cache, then run offline.
actor Transcriber {
    static let revisions = [
        "FluidInference/parakeet-tdt-0.6b-v2-coreml": "ee09c569f73759e6d44c9bd16766f477b2b36d39",
        "FluidInference/parakeet-tdt-0.6b-v3-coreml": "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe",
        "FluidInference/parakeet-ultra-coreml": "95eaa59a39d4394f047a4dc5cce480388a60d1b6",
        "FluidInference/phonon-2-coreml": "1702fc22e76f203d5ca464cd5d3ef130a45ce2c0",
        "FluidInference/parakeet-tdt-ctc-110m-coreml": "9bc92ead6e8f17eca92a869fd578ae76842b82ba",
    ]
    private static let configureRegistry: Void = { ModelRegistry.revisionOverrides = revisions }()

    // Only reclaim stages we own. The OS releases the marker lock on exit,
    // even if the app quits while another model is still downloading.
    private static let prefix = ".ten4-download-"
    private static func cleanStages(in parent: URL) {
        let files = FileManager.default
        for stage in (try? files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
            where stage.lastPathComponent.hasPrefix(prefix) {
            let fd = open(stage.appendingPathComponent(".owner").path, O_RDWR | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            try? files.removeItem(at: stage)
        }
    }

    // Only a missing or incomplete cache goes through the network downloader.
    static func cached<T>(at cache: URL, local: (URL) throws -> T, download: (URL) async throws -> Void) async throws -> T {
        let files = FileManager.default
        let parent = cache.deletingLastPathComponent()
        cleanStages(in: parent)
        if files.fileExists(atPath: cache.path), let loaded = try? local(cache) { return loaded }
        let staging = parent.appendingPathComponent(prefix + UUID().uuidString)
        let candidate = staging.appendingPathComponent(cache.lastPathComponent)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        let fd = open(staging.appendingPathComponent(".owner").path, O_RDWR | O_CREAT | O_EXCL | O_EXLOCK, 0o600)
        guard fd >= 0 else {
            try? files.removeItem(at: staging)
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? files.removeItem(at: staging); close(fd) }
        try await download(candidate)
        _ = try local(candidate)
        if files.fileExists(atPath: cache.path) {
            _ = try files.replaceItemAt(cache, withItemAt: candidate)
        } else {
            try files.moveItem(at: candidate, to: cache)
        }
        return try local(cache)
    }

    private var manager: AsrManager?
    /// The model dictations are using right now.
    private(set) var loaded: SpeechModel?
    /// The most recent load request; an older load that finishes later is thrown away.
    private var wanted: SpeechModel?

    var isReady: Bool { manager != nil }

    /// Loads `model` (downloading it the first time) and swaps it in. The previous model keeps
    /// transcribing until the new one is loaded and warmed up. Returns false if a newer request
    /// superseded this one while it loaded.
    @discardableResult
    func load(_ model: SpeechModel = .parakeetV2, progress: (String) -> Void = { _ in }) async throws -> Bool {
        try await load(model, fetch: { model in
            progress("Checking cache")
            return try await Self.cached(at: AsrModels.defaultCacheDirectory(for: model.version)) {
                try AsrModels.loadLocal(from: $0, version: model.version)
            } download: {
                progress("Downloading to staging")
                _ = try await AsrModels.download(to: $0, version: model.version)
            }
        }, prepared: { progress("Cache loaded · preparing recognizer") })
    }

    @discardableResult
    func load(_ model: SpeechModel = .parakeetV2, fetch: (SpeechModel) async throws -> AsrModels,
              prepared: () -> Void = {}) async throws -> Bool {
        _ = Self.configureRegistry
        wanted = model
        if model == loaded, manager != nil { return true }
        let models = try await fetch(model)
        prepared()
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
        try await recognize(samples: samples, sampleRate: sampleRate).text
    }

    func recognize(samples: [Float], sampleRate: Double) async throws -> (text: String, model: String) {
        var s16 = try Self.convert(samples, sampleRate: sampleRate)
        // Parakeet wants at least a second of audio; pad short clips with silence.
        if s16.count < 16_000 { s16 += [Float](repeating: 0, count: 16_000 - s16.count) }
        guard let manager, let loaded else { throw Ten4Error.notReady }
        return (try await Self.transcribe16k(s16, with: manager), loaded.rawValue)
    }

    static func convert(_ samples: [Float], sampleRate: Double) throws -> [Float] {
        if samples.isEmpty || sampleRate == 16_000 { return samples }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { throw Ten4Error.audio("could not build buffer") }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        return try AudioConverter().resampleBuffer(buffer)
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
