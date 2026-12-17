import AVFoundation
import CoreAudio

/// Mic capture with AVAudioEngine. Keeps mono samples at the device's native rate;
/// the transcriber resamples to 16 kHz once at the end.
final class Recorder {
    private var generation = 0
    private(set) var interrupted = false
    private var segments: [([Float], Double)] = []

    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var samples: [Float] = []
    private(set) var sampleRate: Double = 48_000
    private var vad = VoiceActivity()
    private(set) var deviceName = "default"

    var isRecording: Bool { engine != nil }

    func start(preferredMic: String) throws {
        interrupted = false
        let engine = AVAudioEngine()
        let input = engine.inputNode
        deviceName = Self.defaultInputName() ?? "system default"
        // Switching the input unit's device makes AVAudioEngine reconfigure asynchronously; if that lands
        // after start(), the engine stops itself and the whole recording comes back empty (seen on a USB
        // audio interface, ~50 ms after start). So only switch when the wanted mic isn't already the default.
        if let (id, name) = Self.inputDevice(matching: preferredMic), id != Self.defaultInputID(), let au = input.audioUnit {
            var dev = id
            let status = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
            if status == noErr { deviceName = name }
        }
        lock.lock(); segments.removeAll(); samples.removeAll(keepingCapacity: true); vad = VoiceActivity(); restarts = 0; lock.unlock()
        try installAndStart(engine)
        self.engine = engine
        // Belt and braces: if the engine still stops itself mid-recording (device reconfigured), restart it
        // and keep what was already captured.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self, weak engine] _ in
            guard let self, let engine, self.engine === engine, !engine.isRunning else { return }
            engine.inputNode.removeTap(onBus: 0)
            self.restart { try self.installAndStart(engine) }
        }
    }

    func restart(_ start: () throws -> Void) {
        do {
            try start()
            restarts += 1
        } catch {
            interrupted = true
            engine = nil
            NSLog("Ten4 mic: restart after configuration change failed: \(error)")
        }
    }

    /// Times this recording's engine had to be restarted after stopping itself.
    private(set) var restarts = 0
    private var configObserver: NSObjectProtocol?

    private func installAndStart(_ engine: AVAudioEngine) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // No mic, permission denied, or a device mid-switch gives a 0 Hz / 0-channel format,
        // and installTap would raise an uncatchable exception on it.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Ten4Error.audio("no usable microphone") }
        lock.lock()
        generation += 1
        let ticket = generation
        if sampleRate != format.sampleRate && !samples.isEmpty {
            segments.append((samples, sampleRate))
            samples = []
        }
        sampleRate = format.sampleRate
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let ch = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            let chunk = UnsafeBufferPointer(start: ch[0], count: n)
            var sum: Float = 0
            for x in chunk { sum += x * x }
            let rms = n > 0 ? (sum / Float(n)).squareRoot() : 0
            self.lock.lock()
            guard self.generation == ticket else { self.lock.unlock(); return }
            self.samples.append(contentsOf: chunk)
            self.vad.feed(rms: rms, seconds: Double(n) / format.sampleRate)
            self.lock.unlock()
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    /// Seconds of quiet since the last speech, or nil if nobody has spoken yet.
    var silenceAfterSpeech: Double? {
        lock.lock(); defer { lock.unlock() }
        return vad.heardSpeech ? vad.silence : nil
    }

    /// Frames captured so far; grows each time the tap delivers a buffer.
    var capturedFrames: Int {
        lock.lock(); defer { lock.unlock() }
        return segments.reduce(samples.count) { $0 + $1.0.count }
    }

    /// Stops and returns everything captured.
    /// Removing the tap ends capture; the engine itself (~55 ms to stop) winds down in the background
    /// so transcription doesn't wait on it.
    func stop() -> [Float] {
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            DispatchQueue.global(qos: .userInitiated).async { engine.stop() }
        }
        engine = nil
        lock.lock(); defer { lock.unlock() }
        generation += 1
        defer { samples = []; segments = [] }
        guard !segments.isEmpty else { return samples }
        do {
            let joined = try Self.join(segments + [(samples, sampleRate)])
            sampleRate = 16_000
            return joined
        } catch {
            interrupted = true
            return []
        }
    }

    static func join(_ segments: [([Float], Double)]) throws -> [Float] {
        try segments.flatMap { try Transcriber.convert($0.0, sampleRate: $0.1) }
    }

    // MARK: CoreAudio device lookup

    static func defaultInputID() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    static func defaultInputName() -> String? { defaultInputID().flatMap(name(of:)) }

    static func inputDeviceNames() -> [String] {
        allDevices().filter(hasInput).compactMap(name(of:))
    }

    static func inputDevice(matching needle: String) -> (AudioDeviceID, String)? {
        guard !needle.isEmpty else { return nil }
        for id in allDevices() where hasInput(id) {
            if let name = name(of: id), name.localizedCaseInsensitiveContains(needle) { return (id, name) }
        }
        return nil
    }

    private static func allDevices() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                              mScope: kAudioDevicePropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func name(of id: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }
}

/// Speech vs quiet from buffer loudness. The noise floor is the quietest buffer so far;
/// speech is anything well above it. Tuned on 397 real dictation recordings (16 kHz, 21 ms
/// buffers): every one registered speech, and only 3 had a mid-sentence pause of 2.5 s or more.
struct VoiceActivity {
    private(set) var heardSpeech = false
    private(set) var silence: Double = 0
    private var floor: Float = .greatestFiniteMagnitude

    mutating func feed(rms: Float, seconds: Double) {
        floor = min(floor, rms)
        if rms > max(floor * 4, 0.004) {
            heardSpeech = true
            silence = 0
        } else {
            silence += seconds
        }
    }
}
