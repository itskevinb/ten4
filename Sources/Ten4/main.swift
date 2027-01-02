import AppKit
import AVFoundation
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    var preview: @MainActor (Claude.Job, String) async -> Decision = { job, text in
        await EditPreview().ask(job, text: text)
    }
    var confirm: @MainActor (Claude.Job, String, Review) async -> Decision = { job, text, review in
        await EditPreview().ask(job, text: text, review: review)
    }
    private var config = Config()
    lazy var settings = ConfigFile(Config.fileURL)

    func loadSettings(applyLogin: () -> Void) throws {
        config = try settings.read(strict: false)
        applyLogin()
        if config.badSnippets == true { hud.show("Snippets are off because config.json has one that can't be used. Your other settings work. Fix the file, then choose Reload config.", seconds: 10) }
    }
    @discardableResult private func save(_ next: Config) -> Bool {
        do {
            try settings.save(next)
            if config.historyDays != next.historyDays { Log.maintain(days: next.historyDays) }
            config = next
            return true
        } catch {
            hud.show("Could not save settings. Check config.json and reload.", seconds: 8)
            return false
        }
    }
    let hotkeys = Hotkeys()
    private let recorder = Recorder()
    private let transcriber = Transcriber()
    lazy var hud: Feedback = HUD()
    var append: (Record) -> Void = Log.append
    var transport: Claude.Transport?
    var polish = Claude.polish
    var performQuick = QuickCommands.run
    lazy var recognize = transcriber.recognize
    lazy var paster = Paster()
    lazy var sendPaste = paster.paste
    var focusReader = FocusReader(windowNumber: FocusReader.uniqueWindow)
    lazy var currentFocus = { [unowned self] in self.focusReader.current().1 }
    var snapshot = Selection.snapshot
    var webTerminal: (ElementID?) -> Bool = { $0?.maybeWebTerminal == true }
    var windowPicture = WindowPicture()
    /// The settings as they are now, not as they were when a recording started.
    lazy var liveConfig = { [unowned self] in self.config }

    private(set) lazy var homeAssistant = HomeAssistant(base: config.homeAssistantURL, tokenFile: config.homeAssistantTokenFile,
                                                     maxKelvin: config.maxColorTempKelvin)
    private var statusItem: NSStatusItem!
    private lazy var statusLine = NSMenuItem(title: "Loading speech model…", action: nil, keyEquivalent: "")
    private var activeMode: Mode?
    private var frontApp: String?
    private var target = Focus()
    private var highlight: Highlight = .empty
    /// Ask requests that aren't done or stopped yet, from the moment the key is released.
    private var jobs = [Claude.Job]() { didSet { if jobs.isEmpty != oldValue.isEmpty { refreshChrome() } } }
    private var agentBusy: Bool { jobs.contains { !$0.cancelled } }
    private var agentLate: Bool { agentBusy && !jobs.contains(where: \.stoppable) }
    /// For when it gets too late to cancel.
    lazy var refreshMenu: () -> Void = { [unowned self] in self.refreshChrome() }

    func beginAsk() -> Claude.Job {
        let job = Claude.begin()
        job.onCommit { DispatchQueue.main.async { self.refreshMenu() } } // no Cancel any more
        jobs.append(job)
        return job
    }

    private func endAsk(_ job: Claude.Job) {
        Claude.end(job)
        jobs.removeAll { $0 === job }
    }

    private func feedback(_ job: Claude.Job?) -> Feedback { JobFeedback(screen: hud, job: job) }
    /// What Claude is working on, for the busy message, menu and web page. nil when it isn't Claude, or not yet.
    private var agentRequest: String?
    private var isRecording = false
    /// Watches hands-free recordings for silence (and a 5-minute cap).
    private var silenceTimer: Timer?
    private let deliveries = DeliveryOrder()
    /// The delayed stop of the previous recording, if it hasn't run yet.
    private var pendingStop: DispatchWorkItem?
    private var modelReady = false
    private var activeModel: SpeechModel?
    private var loadState = "Starting"
    private var fallback = "None"
    private var loadTicket = 0

    @objc private func diagnostics() {
        let alert = NSAlert()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        alert.messageText = "Ten4 \(version) · Speech diagnostics"
        alert.informativeText = """
        Chosen model · \(config.speechModel.title)
        Active model · \(activeModel?.title ?? "None")
        Backend · FluidAudio / Core ML
        Requested device · Automatic
        Actual CPU, GPU or Neural Engine · Unknown
        Cache / download / load · \(loadState)
        Compilation and cache reuse · Unknown
        Fallback · \(fallback)
        """
        alert.runModal()
    }

    private var webServer: WebServer?

    func applicationDidFinishLaunching(_ note: Notification) {
        // A `claude` child that exits before reading stdin must not kill us with SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        do { try loadSettings(applyLogin: applyLaunchAtLogin) }
        catch { hud.show("Cannot load config.json. Using Local defaults. Fix the file and reload.", seconds: 10) }
        Log.failed = { [weak self] in
            DispatchQueue.main.async { self?.hud.show("Could not update history", seconds: 5) }
        }
        Log.maintain(days: config.historyDays)
        VoiceCommands.launched(config)
        Timer.scheduledTimer(withTimeInterval: 86400, repeats: true) { [weak self] _ in
            if let self { Log.maintain(days: self.config.historyDays) }
        }
        setIcon(recording: false)
        rebuildMenu()

        let ha = homeAssistant
        let server = WebServer { [weak self] req in
            guard let self else { return .error(500, "gone") }
            if req.path.hasPrefix("/api/ha/") {
                let client = await MainActor.run { self.homeAssistant }
                return await client.proxy(req)
            }
            if req.method == "GET", req.path == "/api/history" {
                let cursor = req.query["before"].flatMap(UInt64.init)
                return await Task.detached {
                    WebServer.Response.json((try? Log.page(Log.url, before: cursor, limit: 2000,
                                                        since: req.query["since"].flatMap(UInt64.init), fileID: req.query["file"])) ?? Log.Page())
                }.value
            }
            return self.handleWeb(req)
        }
        do { try server.start(); webServer = server } catch { NSLog("Ten4 web UI failed to start: \(error)") }

        let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if !trusted { hud.show("Ten4 needs Accessibility: System Settings → Privacy & Security → Accessibility", seconds: 8) }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }

        hotkeys.onStart = { [weak self] in self?.start($0) }
        hotkeys.onStop = { [weak self] in self?.stop($0) }
        hotkeys.onCancel = { [weak self] in self?.cancel($0) }
        hotkeys.start()
        Task.detached {
            do { try await ha.refresh() } catch { NSLog("Ten4 Home Assistant unavailable: \(error)") }
        }

        loadSpeechModel()
    }

    /// Loads config.speechModel in the background. While switching, dictation keeps using the
    /// model that's already loaded. If the new one fails, the setting goes back to the loaded one.
    private func loadSpeechModel() {
        let model = config.speechModel
        loadTicket += 1
        let ticket = loadTicket
        fallback = "None"
        loadState = "Starting"
        statusLine.title = modelReady ? "Switching to \(model.title)… (first use downloads it)" : "Loading \(model.title)…"
        let transcriber = transcriber
        Task {
            do {
                let t0 = Date()
                guard try await transcriber.load(model, progress: { state in
                    DispatchQueue.main.async(execute: DispatchWorkItem {
                        if self.loadTicket == ticket { self.loadState = state }
                    })
                }) else { return } // a newer switch took over
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                await MainActor.run {
                    guard self.loadTicket == ticket else { return }
                    self.activeModel = model
                    self.loadState = "Loaded · cache available at load time"
                    self.modelReady = true
                    self.statusLine.title = "Ready · \(model.title) loaded in \(ms) ms"
                    self.rebuildMenu()
                }
            } catch {
                let loaded = await transcriber.loaded
                await MainActor.run {
                    guard self.loadTicket == ticket else { return }
                    self.activeModel = loaded
                    self.loadState = "Failed"
                    self.fallback = loaded == nil ? "No model loaded" : "\(model.title) failed · kept previous model"
                    guard self.config.speechModel == model else { return } // a newer switch is in charge
                    NSLog("Ten4 speech model \(model.rawValue) failed: \(error)")
                    if let loaded {
                        self.config.speechModel = loaded
                        self.save(self.config)
                        self.statusLine.title = "Ready · \(loaded.title) (\(model.title) failed to load)"
                        self.hud.show("Ten4: \(model.title) failed to load, still on \(loaded.title)", seconds: 6)
                    } else {
                        self.statusLine.title = "Speech model failed: \(error.localizedDescription)"
                        self.hud.show("Ten4: speech model failed to load", seconds: 6)
                    }
                    self.rebuildMenu()
                }
            }
        }
    }

    /// Keeps the audio of the last dictation that produced no text (last-failed.wav) so it can be
    /// replayed offline with `--transcribe` against each speech model. Overwritten each time.
    nonisolated private static func saveFailedAudio(_ samples: [Float], rate: Double) {
        let url = Config.supportDir.appendingPathComponent("last-failed.wav")
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try? FileManager.default.removeItem(at: url)
        guard let file = try? AVAudioFile(forWriting: url, settings: fmt.settings) else { return }
        guard chmod(url.path, 0o600) == 0 else { try? FileManager.default.removeItem(at: url); return }
        try? file.write(from: buf)
    }

    private func setSpeechModel(_ model: SpeechModel) {
        guard model != config.speechModel else { return }
        var next = config
        next.speechModel = model
        guard save(next) else { return }
        loadSpeechModel()
        rebuildMenu()
    }

    // MARK: Recording

    func beginCapture(record: () throws -> Void) rethrows -> (String?, Focus) {
        let before = focusReader.frontmost()
        let input = hotkeys.lastInput
        try record()
        var captured = focusReader.current(before: before)
        if before == nil { captured.1.controlUnavailable = true }
        captured.1.inputAtStart = input
        return captured
    }

    private func start(_ mode: Mode) {
        // A quick re-press right after a release: finish the previous recording now instead of dropping this one.
        if let p = pendingStop { pendingStop = nil; p.perform(); p.cancel() }
        if mode == .agent && agentBusy && activeMode == nil {
            hotkeys.reset(mode)
            showBusy()
            return
        }
        guard activeMode == nil else { hotkeys.reset(mode); return }
        do {
            (frontApp, target) = try beginCapture { try recorder.start(preferredMic: config.preferredMic) }
        } catch {
            hotkeys.reset(mode)
            hud.show("Mic error: \(error.localizedDescription)", seconds: 4)
            return
        }
        let recordingProfile = mode == .dictate ? target.recordingProfile(config) : nil
        target.profile = recordingProfile
        highlight = target.identified && (mode == .agent || (recordingProfile == nil && !config.disableWake))
            ? snapshot(target.control) : .unsupported
        activeMode = mode
        setIcon(recording: true)
        watchForSilence(mode)
        if config.sounds { NSSound(named: "Tink")?.play() }
        hud.show(mode == .dictate ? "● Listening" : "● Ask Claude")
    }

    private func cancel(_ mode: Mode) {
        guard activeMode == mode else { return }
        silenceTimer?.invalidate()
        highlight = .empty
        _ = recorder.stop()
        activeMode = nil
        setIcon(recording: false)
        hud.hide()
    }

    private func stop(_ mode: Mode) {
        guard activeMode == mode else { return }
        let released = Date()
        silenceTimer?.invalidate()
        // This recording is over as far as the hotkeys are concerned; only the mic tail is still running.
        activeMode = nil
        // From here "stop" has something to cancel.
        let job = mode == .agent ? beginAsk() : nil
        let cfg = config, app = frontApp, target = target, highlight = highlight
        self.highlight = .empty
        // Keep the mic open a beat so the last syllable isn't clipped.
        let work = DispatchWorkItem { [self] in
            pendingStop = nil
            let stopping = Date()
            let samples = recorder.stop()
            let stages = "tail \(ms(since: released) - ms(since: stopping)) stop \(ms(since: stopping))"
            let rate = recorder.sampleRate
            let mic = recorder.deviceName
            setIcon(recording: false)
            if cfg.sounds { NSSound(named: "Pop")?.play() }
            recorded(mode, samples: samples, rate: rate, mic: mic, interrupted: recorder.interrupted, released: released, stages: stages,
                     app: app, target: target, highlight: highlight, cfg: cfg, job: job)
        }
        pendingStop = work
        // Up to 150 ms, but stop early once a buffer recorded after the release shows the mic already
        // quiet: people often let go mid-word, never early then.
        let framesAtRelease = recorder.capturedFrames
        func poll() {
            guard pendingStop === work else { return }
            let quiet = recorder.capturedFrames > framesAtRelease && (recorder.silenceAfterSpeech ?? 0) >= 0.2
            if quiet || Date().timeIntervalSince(released) >= 0.15 { work.perform() } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { poll() }
            }
        }
        poll()
    }

    /// What happens to a finished recording. Returns the work it started, if there was something to recognize.
    @discardableResult
    func recorded(_ mode: Mode, samples: [Float], rate: Double, mic: String, interrupted: Bool, released: Date, stages: String,
                  app: String?, target: Focus, highlight: Highlight, cfg: Config, job: Claude.Job?) -> Task<Void, Never>? {
        let hud = feedback(job)
        let seconds = Double(samples.count) / rate
        if interrupted {
            if cfg.keepFailedAudio && !samples.isEmpty { Self.saveFailedAudio(samples, rate: rate) }
            if let job { endAsk(job) }
            hud.show("Microphone changed or stopped. Recording interrupted. Please repeat.", seconds: 6)
            return nil
        }
        guard seconds >= 0.3 else {
            var r = Record(mode: mode, outputMode: cfg.outputMode.rawValue, app: app, mic: mic,
                           audioSeconds: seconds, sttMs: 0, localText: "")
            r.sttError = samples.isEmpty ? "no audio from mic" : "too short"
            append(r)
            // An empty capture is the mic failing (not a quick tap, which still records a few buffers): say so.
            if samples.isEmpty {
                hud.show("No audio from \(mic). Try again.", seconds: 3)
            } else {
                hud.hide()
            }
            if let job { endAsk(job) }
            return nil
        }
        hud.show("Transcribing…")
        let slot = deliveries.reserve()
        return Task { await self.process(mode, slot: slot, samples: samples, rate: rate, seconds: seconds, mic: mic,
                                         released: released, stages: stages, app: app, target: target, highlight: highlight, cfg: cfg, job: job) }
    }

    private func watchForSilence(_ mode: Mode) {
        silenceTimer?.invalidate()
        let started = Date()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] timer in
            guard let self, self.activeMode == mode else { timer.invalidate(); return }
            if self.recorder.interrupted {
                self.hotkeys.reset(mode)
                self.stop(mode)
                return
            }
            guard self.hotkeys.isHandsFree(mode) else { return }
            let limit = self.config.silenceStopSeconds
            let quiet = limit > 0 && (self.recorder.silenceAfterSpeech ?? 0) >= limit
            if quiet || Date().timeIntervalSince(started) > 300 {
                timer.invalidate()
                self.hotkeys.endHandsFree(mode)
                self.stop(mode)
            }
        }
    }

    func process(_ mode: Mode, slot: DeliveryOrder.Slot, samples: [Float], rate: Double, seconds: Double, mic: String,
                         released: Date, stages: String, app: String?, target: Focus, highlight: Highlight, cfg: Config,
                         job: Claude.Job? = nil) async {
        defer { slot.finish() }
        var job = job
        if mode == .agent, job == nil { job = await MainActor.run { beginAsk() } }
        job?.hold(slot)
        await handle(mode, slot: slot, samples: samples, rate: rate, seconds: seconds, mic: mic, released: released, stages: stages,
                     app: app, target: target, highlight: highlight, cfg: cfg, job: job)
        if let job { await MainActor.run { endAsk(job) } }
    }

    /// `job` is set for the Ask gesture. The caller ends it, however this returns.
    private func handle(_ mode: Mode, slot: DeliveryOrder.Slot, samples: [Float], rate: Double, seconds: Double, mic: String,
                        released: Date, stages: String, app: String?, target: Focus, highlight: Highlight, cfg: Config, job: Claude.Job?) async {
        let hud = feedback(job)
        let raw: String, heard: String, model: String
        let asrStart = Date()
        do {
            let result = try await recognize(samples, rate)
            model = result.model
            raw = result.text
            heard = target.profile == .terminal ? result.text : cfg.applyReplacements(result.text)
        } catch {
            var r = Record(mode: mode, outputMode: cfg.outputMode.rawValue, app: app, mic: mic,
                           audioSeconds: seconds, sttMs: ms(since: released), localText: "")
            r.sttError = "\(error)"
            append(r)
            if cfg.keepFailedAudio { Self.saveFailedAudio(samples, rate: rate) }
            await MainActor.run { hud.show(error.localizedDescription, seconds: 3) }
            return
        }
        // Requests and the Claude polish get the words as heard; only what's pasted loses its filler words.
        let text = target.profile == .terminal ? heard : Dictation.text(heard, fillers: nil)
        let sttMs = ms(since: released)
        // Where release → text went; read with `log show --last 1h --predicate 'process == "Ten4"'`.
        let asrMs = ms(since: asrStart)
        NSLog("Ten4 timing: \(stages) asr-start \(sttMs - asrMs) asr \(asrMs) total \(sttMs) (ms after release)")
        guard !text.isEmpty else {
            var r = Record(mode: mode, outputMode: cfg.outputMode.rawValue, app: app, mic: mic,
                           audioSeconds: seconds, sttMs: sttMs, localText: "", speechModel: model)
            r.sttError = "empty transcript"
            append(r)
            if cfg.keepFailedAudio { Self.saveFailedAudio(samples, rate: rate) }
            await MainActor.run { hud.hide() }
            return
        }

        // "Hey Claude, play some jazz" in a normal dictation is a request, not text to paste.
        // A word fix can't hide it from "stop" and the commands below. Anything else needs it in the corrected text.
        let listening = mode == .dictate && target.profile == nil && !cfg.disableWake
        let rawWake = listening ? Wake.wakeRequest(raw) : nil
        // A screen question is routed and sent without its hesitations. History keeps them.
        let clean = { (request: String) in cfg.screenQuestions ? ScreenQuestion.withoutHesitations(request) : request }
        let heardWake = listening ? Wake.wakeRequest(text) : nil
        let wake = heardWake.map(clean)
        // Stopping a local job needs no destination or provider access.
        if [rawWake, wake].contains(where: { $0.map { Wake.isCancel(SpokenWords.withoutFillers($0)) } == true }) {
            slot.finish()
            await MainActor.run { cancelAgent() }
            return
        }
        // These need the Ask gesture. Claude must not get them either: it has tools and would improvise.
        if VoiceCommands.match(rawWake, corrected: wake, config: cfg) != nil {
            slot.finish()
            await keep(wake ?? text, slot, "For this command, hold left ⌃⌥ without the wake phrase. Your words are in Copy last result.")
            return
        }
        let current = await MainActor.run { self.currentFocus() }
        let verified = target.matches(current)
        let command = mode == .agent ? text : wake
        let independent = target.appIdentified && current.appIdentified &&
            command.map(QuickCommands.independent) == true
        let commandApp = verified ? app : nil
        var destination = target
        if !verified { destination.controlUnavailable = true }
        if verified || independent, let request = wake {
            slot.finish()
            if LocalEdit.parse(request) != nil {
                await MainActor.run { hud.show("For offline edits, select text and hold left ⌃⌥ without the wake phrase.", seconds: 6) }
                return
            }
            if QuickCommands.match(request, highlight: highlight) != nil {
                await runQuick(request, app: commandApp, mic: mic, seconds: seconds, sttMs: sttMs, model: model)
                return
            }
            if Selection.scope(request) == .none, await runHomeAssistant(request, app: commandApp, mic: mic, seconds: seconds, sttMs: sttMs, model: model) { return }
            if cfg.screenQuestions, ScreenQuestion.needsPicture(request, highlight) {
                await keep(request, slot, "To ask about the screen, hold left ⌃⌥ without the wake phrase. Your words are in Copy last result.")
                return
            }
            let started = await MainActor.run { () -> Claude.Job? in
                if agentBusy { showBusy(); return nil }
                if request.isEmpty { hud.show("Say “Hey Claude” and the request in one go", seconds: 3); return nil }
                return beginAsk()
            }
            guard let job = started else { return }
            let rec = Record(mode: .agent, outputMode: "wake phrase", app: commandApp, mic: mic,
                             audioSeconds: seconds, sttMs: sttMs, localText: heardWake ?? request, speechModel: model)
            await runAgent(request, app: commandApp, target: target, highlight: verified ? highlight : .empty, cfg: cfg, rec: rec, slot: slot, job: job)
            await MainActor.run { endAsk(job) }
            return
        }

        let cleaned = mode == .dictate && cfg.removeFillers && target.profile != .terminal
            ? Dictation.text(heard, fillers: cfg.fillerWords) : text
        let local = target.profile?.format(cleaned) ?? cleaned
        let localOnly = !verified || target.profile != nil || LocalEdit.requested(text) != nil
        let output: OutputMode = localOnly ? .local : cfg.outputMode
        var rec = Record(mode: mode, outputMode: output.rawValue, app: mode == .dictate ? app : commandApp, mic: mic,
                         audioSeconds: seconds, sttMs: sttMs, localText: local, speechModel: model)
        if local != text { rec.beforeFillers = text }
        // "Um." on its own: nothing to paste or polish, and nothing went wrong.
        guard !local.isEmpty else {
            rec.sttError = "only filler words"
            append(rec)
            await MainActor.run { hud.hide() }
            return
        }

        if let job {
            guard !job.cancelled else {
                rec.claudeError = "cancelled"
                append(rec)
                return
            }
            let request = clean(text)
            if let command = VoiceCommands.match(heard: [raw, Wake.wakeRequest(SpokenWords.withoutFillers(raw))],
                                                 corrected: [request, Wake.wakeRequest(SpokenWords.withoutFillers(request))], config: cfg) {
                await runCommand(command, request: request, rec: rec, released: released, slot: slot, target: destination, cfg: cfg, job: job)
                return
            }
            slot.finish()
            if let edit = LocalEdit.requested(request) {
                if verified, case .selected(let item) = highlight, !item.tooLong {
                    _ = await replaceSelection(with: edit.apply(item.text), target: target, selection: item, slot: slot, job: job)
                } else {
                    await keep(request, slot, "Select up to 20,000 characters in the original editor. Request in Copy last result.", job: job)
                }
            } else if !verified && !independent {
                await keep(request, slot, "Cannot verify the original target. Nothing sent. Use Copy last result.", job: job)
            } else if QuickCommands.match(request, highlight: highlight) != nil {
                await runQuick(request, app: commandApp, mic: mic, seconds: seconds, sttMs: sttMs, model: model, job: job)
            } else if Selection.scope(request) == .none, await runHomeAssistant(request, app: commandApp, mic: mic, seconds: seconds, sttMs: sttMs, model: model, job: job) {
                return
            } else if cfg.screenQuestions, ScreenQuestion.needsPicture(request, highlight) {
                await runScreenQuestion(request, app: commandApp, target: target, highlight: highlight, cfg: cfg, rec: rec, slot: slot, job: job)
            } else {
                await runAgent(request, app: commandApp, target: target, highlight: verified ? highlight : .empty, cfg: cfg, rec: rec, slot: slot, job: job)
            }
            return
        }

        switch output {
        case .local:
            rec = await paste(local, rec: rec, released: released, slot: slot, target: destination, source: "local")
            append(rec)
        case .claude:
            await MainActor.run { hud.show("Polishing with Claude…") }
            let t0 = Date()
            do {
                let polished = try await polish(text, app, cfg)
                rec.claudeText = polished
                rec.claudeMs = ms(since: t0)
                rec = await paste(polished, rec: rec, released: released, slot: slot, target: destination, source: "claude")
            } catch {
                rec.claudeError = error.localizedDescription
                rec.claudeMs = ms(since: t0)
                rec = await paste(local, rec: rec, released: released, slot: slot, target: destination, source: "local (Claude failed)")
            }
            append(rec)
        case .compare:
            rec = await paste(local, rec: rec, released: released, slot: slot, target: destination, source: "local")
            guard await MainActor.run(body: { target.matches(self.currentFocus()) }) else { append(rec); return }
            let t0 = Date()
            do {
                rec.claudeText = try await polish(text, app, cfg)
            } catch {
                rec.claudeError = error.localizedDescription
            }
            rec.claudeMs = ms(since: t0)
            append(rec)
        }
    }

    /// Puts text in Copy last result and says so, in one step. Earlier dictations go first, or a slow one
    /// would replace the text after the message. A stopped request keeps nothing: newer text may be there by now.
    private func keep(_ text: String, _ slot: DeliveryOrder.Slot, _ message: String, seconds: Double = 6, job: Claude.Job? = nil) async {
        await slot.wait()
        await MainActor.run {
            guard job?.cancelled != true else { return }
            paster.lastResult = text
            hud.show(message, seconds: seconds)
        }
    }

    /// The last dictation pasted, to space the next one after it.
    private var lastPaste: (target: Focus, at: Date, text: String)?

    /// Back-to-back dictations into the same app get a space between them ("…3. This is…"), but only
    /// when nothing was typed or clicked since the last paste (so a fresh prompt or moved cursor
    /// doesn't start with a stray space). Ten4's own ⌘V lands just after the paste, hence the grace.
    private func joinedToPreviousPaste(_ text: String, target: Focus) -> String {
        guard let last = lastPaste, last.target.matches(target),
              Date().timeIntervalSince(last.at) < 120,
              hotkeys.lastInput < last.at.addingTimeInterval(0.3),
              let end = last.text.last, !end.isWhitespace,
              let first = text.first, !first.isWhitespace, !",.;:!?)]}'\"".contains(first)
        else { return text }
        return " " + text
    }

    /// Pastes only if the app that was in front when recording started is still in front;
    /// otherwise keeps the text in memory so nothing lands in the wrong window.
    private func paste(_ text: String, rec: Record, released: Date, slot: DeliveryOrder.Slot, target: Focus, source: String) async -> Record {
        let (result, msToPaste) = await deliver(text, released: released, slot: slot, target: target)
        var rec = rec
        rec.pasted = result == .attempted ? "attempted \(source)" : result.rawValue
        if result == .attempted { rec.releaseToPasteMs = msToPaste }
        return rec
    }

    /// Pastes unless the request was stopped. Then the clipboard and Copy last result stay as they were.
    @MainActor private func send(_ text: String, _ target: Focus, _ job: Claude.Job?, validate: () -> Bool) -> Delivery {
        guard job?.cancelled != true else { return .cancelled }
        let last = paster.lastResult
        // `validate` can take a while, so a stop is looked for after it.
        let delivery = sendPaste(text, target.destinationPID, { validate() && job?.cancelled != true }, { job?.commit() ?? true })
        guard job?.cancelled == true else { return delivery }
        paster.lastResult = last
        return .cancelled
    }

    /// `exact` leaves out the space that separates back-to-back dictations. It also holds text that a terminal in the
    /// field could run, which is looked up here because the wait can be long.
    private func deliver(_ text: String, released: Date, slot: DeliveryOrder.Slot, target: Focus, exact: Bool = false,
                         job: Claude.Job? = nil) async -> (Delivery, Int) {
        await slot.wait()
        defer { slot.finish() }
        // Two polishes can finish in reverse order. Give the first posted key a chance
        // to consume its clipboard before a queued second result replaces it.
        let remaining = await MainActor.run { 0.10 - Date().timeIntervalSince(lastPaste?.at ?? .distantPast) }
        if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        return await MainActor.run {
            let out = exact ? text : joinedToPreviousPaste(text, target: target)
            let hud = feedback(job), canRun = exact && Snippet.canRun(text)
            let delivery = send(out, target, job) {
                target.matches(self.currentFocus()) &&
                    (target.inputAtStart.map { $0 == self.hotkeys.lastInput } ?? true) &&
                    !(canRun && self.webTerminal(target.control))
            }
            guard delivery == .attempted else {
                hud.show(delivery.rawValue, seconds: 5)
                return (delivery, ms(since: released))
            }
            hud.hide()
            if target.pid != nil { lastPaste = (target, Date(), out) }
            return (delivery, ms(since: released))
        }
    }

    /// Runs a command Ten4 handles itself and records it. Nothing here falls back to Claude.
    private func runCommand(_ command: any VoiceCommand, request: String, rec: Record, released: Date, slot: DeliveryOrder.Slot,
                            target: Focus, cfg: Config, job: Claude.Job) async {
        var rec = rec
        rec.outputMode = type(of: command).kind
        // A command that doesn't paste must not hold up the dictations after it, even while it waits for an answer.
        if !type(of: command).pastes { slot.finish() }
        // Nor may a kept note hold up the next request. Until it ends, a stop still answers that it is too late.
        let frees = type(of: command).freesAsk
        job.onCommit { [weak job] in
            DispatchQueue.main.async {
                if frees { self.jobs.removeAll { $0 === job } }
                self.refreshMenu() // as in beginAsk, which this replaces
            }
        }
        final class Held { var text: String? }
        let held = Held(), hud = feedback(job)
        // A stopped request leaves Copy last result alone: newer text may be there by now.
        let keepHeld = { @MainActor in if !job.cancelled, let text = held.text { self.paster.lastResult = text } }
        let context = CommandContext(
            request: request, said: released, config: cfg, target: target, job: job,
            hold: { text in
                await slot.wait()
                await MainActor.run { held.text = text; keepHeld() }
            },
            copy: { self.paster.lastResult = $0; return self.paster.copyLast() },
            confirm: { hud.hide(); return await self.confirm($0, $1, $2) },
            paste: { text in
                let delivery = await self.deliver(text, released: released, slot: slot, target: target, exact: true, job: job).0
                if delivery != .attempted { await MainActor.run { held.text = text } }
                return delivery
            },
            webTerminal: { self.webTerminal(target.control) })
        let reply = await command.run(context)
        if reply.failed { rec.claudeError = reply.message } else { rec.claudeText = reply.message }
        rec.pasted = reply.delivery.map { $0 == .attempted ? "attempted \(rec.outputMode)" : $0.rawValue }
        // Nothing was kept, whatever the reply says.
        if job.cancelled { (rec.claudeError, rec.claudeText, rec.pasted) = ("cancelled", nil, nil) }
        append(rec)
        await MainActor.run {
            guard let message = reply.message else { return }
            // Together with the message, in case a later dictation finished in between.
            keepHeld()
            hud.show(message, seconds: 6)
        }
    }

    /// Spotify transport controls without a round trip to Claude.
    private func runQuick(_ request: String, app: String?, mic: String, seconds: Double, sttMs: Int, model: String, job: Claude.Job? = nil) async {
        guard let command = QuickCommands.match(request) else { return }
        let hud = feedback(job)
        var rec = Record(mode: .agent, outputMode: "quick command", app: app, mic: mic,
                         audioSeconds: seconds, sttMs: sttMs, localText: request, speechModel: model)
        let t0 = Date()
        do {
            guard job?.commit() != false else { throw Ten4Error.claude("Cancelled") }
            let msg = try await performQuick(command)
            rec.claudeText = msg
            await MainActor.run { hud.show(msg, seconds: 3) }
        } catch {
            rec.claudeError = error.localizedDescription
            await MainActor.run { hud.show(error.localizedDescription, seconds: 5) }
        }
        rec.claudeMs = ms(since: t0)
        append(rec)
    }

    /// Light commands straight to Home Assistant. Returns false if the request isn't one.
    private func runHomeAssistant(_ request: String, app: String?, mic: String, seconds: Double, sttMs: Int, model: String, job: Claude.Job? = nil) async -> Bool {
        let ha = await MainActor.run { homeAssistant }, hud = feedback(job)
        await ha.refreshIfStale()
        guard await MainActor.run(body: { homeAssistant === ha }), let command = ha.match(request) else { return false }
        var rec = Record(mode: .agent, outputMode: "home assistant", app: app, mic: mic,
                         audioSeconds: seconds, sttMs: sttMs, localText: request, speechModel: model)
        let t0 = Date()
        do {
            guard job?.commit() != false else { throw Ten4Error.claude("Cancelled") }
            // Confirm as soon as the command is sent; the call waits on the slowest light (cloud bulbs, up to ~3 s).
            await MainActor.run { hud.show(command.label, seconds: 3) }
            rec.claudeText = try await ha.run(command)
        } catch {
            rec.claudeError = error.localizedDescription
            await MainActor.run { hud.show(error.localizedDescription, seconds: 6) }
        }
        rec.claudeMs = ms(since: t0)
        append(rec)
        return true
    }

    private func runAgent(_ request: String, app: String?, target: Focus, highlight captured: Highlight, cfg: Config, rec: Record,
                          slot: DeliveryOrder.Slot, job: Claude.Job) async {
        var rec = rec
        let hud = feedback(job)
        let highlight: Selection?
        let scope = Selection.scope(request)
        func unavailable(_ reason: String) async {
            await keep(request, slot, reason + " Nothing sent. Request in Copy last result.", seconds: 7, job: job)
        }
        if scope != .none {
            switch captured {
            case .selected(let selected): highlight = selected
            case .empty: highlight = nil
            case .unsupported:
                await unavailable("Could not read selected text. Try a supported editor.")
                return
            }
            if highlight == nil && scope.needsText {
                await unavailable("Could not read selected text. Select it and try again.")
                return
            }
            if highlight?.tooLong == true {
                await unavailable("Selection exceeds 20,000 characters. Select less text and try again.")
                return
            }
        } else { highlight = nil }
        if let highlight {
            let verified = await MainActor.run { self.verifiedSelection(highlight, target: target, readOnly: !scope.canReplace) }
            guard verified else {
                await unavailable("Could not verify the original selection.")
                return
            }
        }
        var agentConfig = cfg
        if await MainActor.run(body: { webServer?.ready != true }) { agentConfig.homeAssistantURL = "" }
        let selection = highlight?.text
        let banner = selection == nil ? "Claude" : "Claude · Sending selected text"
        rec.selectionChars = selection?.count
        await MainActor.run {
            if !job.cancelled { agentRequest = request }
            refreshChrome()
            hud.show("\(banner): “\(request)”\nWorking…")
        }
        let t0 = Date()
        do {
            let show: @Sendable (String) -> Void = { label in
                DispatchQueue.main.async { hud.show("\(banner): “\(request)”\n\(label)…") }
            }
            var reply = try await Claude.agent(job, request, selection: selection, app: app, config: agentConfig, deep: false, transport: transport, progress: show)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            rec.agentTier = "quick"
            if reply.uppercased().hasPrefix(Claude.escalate) {
                rec.quickMs = ms(since: t0)
                guard selection == nil else { throw Ten4Error.claude("Tools are disabled for selected text") }
                show("Thinking harder")
                reply = try await Claude.agent(job, request, selection: selection, app: app, config: agentConfig, deep: true, transport: transport, progress: show)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                rec.agentTier = "deep"
            }
            try job.check()
            let final = reply.replacingOccurrences(of: Claude.replaceMarker, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            rec.claudeText = final
            if reply.uppercased().hasPrefix(Claude.replaceMarker) {
                guard !final.isEmpty else { throw Ten4Error.claude("empty edit") }
                if let highlight, scope.canReplace {
                    rec.pasted = await replaceSelection(with: final, target: target, selection: highlight, slot: slot, job: job)
                } else {
                    let message = "No verified edit request. Use Copy last result for the suggestion."
                    await keep(final, slot, message, job: job)
                    rec.pasted = message
                }
            } else {
                let words = final.split(separator: " ").count
                await MainActor.run { hud.show(final.isEmpty ? "Done." : final, seconds: max(6, Double(words) / 3)) }
            }
        } catch {
            rec.claudeError = error.localizedDescription
            await MainActor.run { hud.show("Claude failed: \(error.localizedDescription)", seconds: 8) }
        }
        rec.claudeMs = ms(since: t0)
        append(rec)
        await MainActor.run { if !job.cancelled { agentRequest = nil } } // after a stop it may name the next request
    }

    /// One picture of the window in front, one answer. Claude gets no tools, and nothing is tried twice.
    private func runScreenQuestion(_ request: String, app: String?, target: Focus, highlight: Highlight, cfg: Config, rec: Record,
                                   slot: DeliveryOrder.Slot, job: Claude.Job) async {
        var rec = rec
        rec.outputMode = "screen question"
        let hud = feedback(job), name = app ?? "", t0 = Date()
        let remark: String
        switch highlight {
        case .selected: remark = "The highlighted text is not used. "
        case .unsupported where Selection.scope(request) != .none: remark = "Could not read selected text. "
        default: remark = ""
        }
        let notice = remark + "Taking a picture of \(name)’s front window…"
        await MainActor.run {
            if !job.cancelled { agentRequest = request }
            refreshChrome()
        }
        let now = { @MainActor () throws -> (focus: Focus, blocked: [String]) in
            let live = self.liveConfig()
            guard live.screenQuestions else { throw ScreenQuestion.Problem.off }
            // Another tab of the same window looks the same to Accessibility, but takes a click or a key.
            guard target.inputAtStart.map({ $0 == self.hotkeys.lastInput }) ?? true else { throw ScreenQuestion.Problem.moved }
            return (self.currentFocus(), live.screenBlockedApps)
        }
        do {
            let picture = try await windowPicture.take(job, target: target, name: name, now: now, announce: { hud.show(notice) })
            await MainActor.run { hud.show("Claude · Sending a picture of \(name): “\(request)”\nWorking…") }
            let answer = try await Claude.look(job, request, picture: picture, config: cfg, transport: transport)
            rec.claudeText = answer
            rec.agentTier = "quick"
            let words = answer.split(separator: " ").count
            await MainActor.run { hud.show(answer, seconds: max(6, Double(words) / 3)) }
        } catch {
            let message = error.localizedDescription
            rec.claudeError = message
            if (error as? ScreenQuestion.Problem)?.late == true {
                // Like any failed request: Copy last result may hold newer words by now.
                await MainActor.run { hud.show(message, seconds: 10) }
            } else { await keep(request, slot, message, seconds: 10, job: job) }
        }
        if job.cancelled { (rec.claudeError, rec.claudeText) = ("cancelled", nil) }
        rec.claudeMs = ms(since: t0)
        append(rec)
        await MainActor.run { if !job.cancelled { agentRequest = nil } }
    }

    @MainActor private func verifiedSelection(_ selection: Selection, target: Focus, readOnly: Bool = false) -> Bool {
        let now = currentFocus()
        guard target.confirmedWindow(now), let control = now.control,
              case .selected(let current) = snapshot(control),
              target.inputAtStart.map({ $0 == hotkeys.lastInput }) ?? true else { return false }
        if readOnly, selection.range == nil, current.range == nil {
            return !selection.text.isEmpty && selection.text.utf8.elementsEqual(current.text.utf8)
        }
        return selection.unchanged(current)
    }

    private func replaceSelection(with text: String, target: Focus, selection: Selection, slot: DeliveryOrder.Slot, job: Claude.Job) async -> String {
        let hud = feedback(job)
        await MainActor.run { hud.hide() }
        let choice = await preview(job, text)
        guard !job.cancelled, choice != .cancel else { return "Cancelled" }
        if choice == .copy {
            return await MainActor.run {
                paster.lastResult = text
                let message = paster.copyLast() ? "Copied" : Delivery.failed.rawValue
                hud.show(message, seconds: 4)
                return message
            }
        }
        let result = await MainActor.run {
            send(text, target, job) { self.verifiedSelection(selection, target: target) }
        }
        if result == .attempted { await MainActor.run { hud.show("Sent paste", seconds: 5) } } else { await keep(text, slot, result.rawValue, seconds: 5, job: job) }
        return result.rawValue
    }

    private func ms(since d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }

    // MARK: Web UI (http://127.0.0.1:47823)

    private struct WebState: Encodable {
        let ready: Bool
        let status: String
        let recording: String?
        let agentBusy: Bool
        let agentRequest: String?
        /// Too late to cancel.
        let agentLate: Bool
        let config: Config
        let mics: [String]
        let activeMic: String?
        let launchAtLogin: Bool
        let revisions: [String: String]
    }

    private struct WebSaved: Encodable {
        let config: Config
        let revisions: [String: String]
    }

    /// Settings the page may change. claudePath is deliberately not here.
    private struct WebSettings: Decodable {
        var outputMode: OutputMode?
        var speechModel: SpeechModel?
        var polishModel: String?
        /// "" = back to Claude Code's default model.
        var agentModel: String?
        var quickModel: String?
        var agentPermissionMode: String?
        var preferredMic: String?
        var keepFailedAudio: Bool?
        var historyDays: Int?
        var disableWake: Bool?
        var sounds: Bool?
        var replacements: [String: String]?
        var vocabulary: [String]?
        var removeFillers: Bool?
        var fillerWords: [String]?
        var snippets: [String: String]?
        /// The revision of each list the page had loaded. A save replaces the whole list, so an outdated one is refused.
        var basedOn: [String: String]?
    }

    private static let models = ["haiku", "sonnet", "opus"]
    // bypassPermissions is intentionally not offered for voice commands.
    private static let permissionModes = ["auto", "dontAsk", "acceptEdits", "plan"]

    private static let indexHTML: Data = {
        if let url = Bundle.main.url(forResource: "index", withExtension: "html"), let d = try? Data(contentsOf: url) { return d }
        // `swift run` from the repo: fall back to the source file.
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../web/index.html")
        return (try? Data(contentsOf: src)) ?? Data("index.html missing".utf8)
    }()

    private static func cleanField(_ s: String) -> Bool {
        s.count < 100 && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Usually runs on main: the server closure is formed in applicationDidFinishLaunching, so it inherits
    /// main-actor isolation. A bare DispatchQueue.main.sync here traps ("queue already owned by current thread").
    private static func onMain<T>(_ work: () -> T) -> T {
        Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
    }

    func handleWeb(_ req: WebServer.Request) -> WebServer.Response {

        switch (req.method, req.path) {
        case ("GET", "/"):
            return .init(status: 200, contentType: "text/html; charset=utf-8", body: Self.indexHTML)
        case ("GET", "/api/state"):
            let mics = Recorder.inputDeviceNames()
            return Self.onMain {
                .json(WebState(ready: modelReady, status: statusLine.title, recording: activeMode?.rawValue,
                               agentBusy: agentBusy, agentRequest: agentRequest, agentLate: agentLate, config: config.forWeb, mics: mics,
                               activeMic: Recorder.inputDevice(matching: config.preferredMic)?.1,
                               launchAtLogin: SMAppService.mainApp.status == .enabled, revisions: config.revisions))
            }
        case ("POST", "/api/agent/cancel"):
            let result = Self.onMain { stopAsk() }
            return .json(["cancelled": result == .cancelled, "late": result == .tooLate])
        case ("PUT", "/api/config"):
            guard let s = try? JSONDecoder().decode(WebSettings.self, from: req.body) else { return .error(400, "bad JSON") }
            if let m = s.polishModel, !Self.models.contains(m) { return .error(400, "unknown polish model") }
            if let m = s.agentModel, !m.isEmpty, !Self.models.contains(m) { return .error(400, "unknown agent model") }
            if let m = s.quickModel, !Self.models.contains(m) { return .error(400, "unknown quick model") }
            if let r = s.replacements, r.count > 200 || r.contains(where: { !Self.cleanField($0.key) || !Self.cleanField($0.value) }) {
                return .error(400, "word fixes: max 200, each under 100 characters, one line")
            }
            if let v = s.vocabulary, v.count > 200 || v.contains(where: { !Self.cleanField($0) }) {
                return .error(400, "vocabulary: max 200 words, each under 100 characters, one line")
            }
            if let v = s.fillerWords, v.count > 50 || v.contains(where: { !Self.cleanField($0) }) {
                return .error(400, "filler words: max 50, each under 100 characters, one line")
            }
            if s.snippets != nil, Snippet.repeatsName(req.body) { return .error(400, "two snippets have the same name") }
            if let m = s.preferredMic, !Self.cleanField(m) { return .error(400, "bad mic name") }
            if let p = s.agentPermissionMode, !Self.permissionModes.contains(p) { return .error(400, "permission mode not allowed") }
            return Self.onMain {
                var next = config
                let before = config.speechModel
                let changed = [s.replacements == nil ? nil : "replacements", s.snippets == nil ? nil : "snippets"].compactMap { $0 }
                guard changed.allSatisfy({ s.basedOn?[$0] == config.revisions[$0] }) else {
                    return .error(409, "this list was changed somewhere else. Copy your changes, then reload this page")
                }
                if let v = s.speechModel { next.speechModel = v }
                if let v = s.outputMode { next.outputMode = v }
                if let v = s.polishModel { next.polishModel = v }
                if let v = s.agentModel { next.agentModel = v.isEmpty ? nil : v }
                if let v = s.quickModel { next.quickModel = v }
                if let v = s.agentPermissionMode { next.agentPermissionMode = v }
                if let v = s.preferredMic { next.preferredMic = v }
                if let v = s.keepFailedAudio { next.keepFailedAudio = v }
                if let v = s.historyDays {
                    guard (0...36500).contains(v) else { return .error(400, "invalid history days") }
                    next.historyDays = v
                }
                if let v = s.disableWake { next.disableWake = v }
                if let v = s.sounds { next.sounds = v }
                if let v = s.replacements { next.replacements = v.filter { !$0.key.trimmingCharacters(in: .whitespaces).isEmpty } }
                if let v = s.vocabulary { next.vocabulary = v.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
                if let v = s.removeFillers { next.removeFillers = v }
                if let v = s.fillerWords { next.fillerWords = v.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                if let v = s.snippets {
                    next.snippets = v
                    if let problem = Snippet.problem(in: next) { return .error(400, problem) }
                }
                guard save(next) else { return .error(500, "check config.json and reload") }
                if before != next.speechModel { loadSpeechModel() }
                rebuildMenu()
                return .json(WebSaved(config: config.forWeb, revisions: config.revisions))
            }
        default:
            return .error(404, "not found")
        }
    }

    // MARK: Menu

    private func setIcon(recording: Bool) {
        isRecording = recording
        refreshChrome()
    }

    /// Menu-bar icon + menu: recording, Claude working, or idle.
    private func refreshChrome() {
        guard statusItem != nil else { return }
        statusItem.button?.image = isRecording ? Self.radioIcon(tint: .systemRed)
            : agentBusy ? Self.radioIcon(tint: .systemOrange) : Self.radioIcon(tint: nil)
        rebuildMenu()
    }

    /// Font Awesome Free "walkie-talkie" (CC BY 4.0), 18 pt tall. Untinted = template, so it
    /// follows the menu bar's light/dark appearance; tinted for recording / Claude working.
    private static let radioSVG: NSImage? = {
        let url = Bundle.main.url(forResource: "walkie-talkie", withExtension: "svg")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/walkie-talkie.svg")
        return NSImage(contentsOf: url)
    }()

    private static func radioIcon(tint: NSColor?) -> NSImage? {
        guard let svg = radioSVG else { return NSImage(systemSymbolName: "radio", accessibilityDescription: "Ten4") }
        let size = NSSize(width: 13.5, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            svg.draw(in: rect)
            if let tint {
                tint.set()
                rect.fill(using: .sourceAtop)
            }
            return true
        }
        img.isTemplate = tint == nil
        img.accessibilityDescription = "Ten4"
        return img
    }

    func showBusy() {
        let what = agentRequest.map { "Claude is still working on “\($0)”." } ?? "Ten4 is still working on your last request."
        // Where Ten4 doesn't listen for "Hey Claude", fn would type the words.
        let cfg = liveConfig(), listens = !cfg.disableWake && currentFocus().recordingProfile(cfg) == nil
        let how = listens ? "Hold fn and say “Hey Claude, stop” to cancel." : "To cancel, choose Cancel request in the Ten4 menu."
        hud.show(what + (agentLate ? "" : "\n" + how), seconds: 4)
    }

    @objc private func cancelAgent() { stopAsk() }

    /// Ask is free again at once. What was stopped may still wind down, without a word.
    @discardableResult private func stopAsk() -> Claude.Cancel {
        let result = Claude.cancel()
        if jobs.contains(where: \.cancelled) {
            agentRequest = nil
            jobs.removeAll { $0.cancelled }
        }
        switch result {
        case .cancelled: hud.show("Cancelled the request", seconds: 3)
        case .tooLate: hud.show("Too late to cancel. It may already have been sent or pasted.", seconds: 5)
        case .nothing: hud.show("Claude isn't working on anything", seconds: 3)
        }
        return result
    }

    private func rebuildMenu() {
        guard statusItem != nil else { return }
        let menu = NSMenu()
        statusLine.menu?.removeItem(statusLine) // an item can only live in one menu
        menu.addItem(statusLine)
        add(menu, "Speech diagnostics…", #selector(diagnostics))
        menu.addItem(.separator())
        let hint = NSMenuItem(title: "Hold fn: dictate · fn+⇧: lock · Hold ⌃⌥: ask Claude", action: nil, keyEquivalent: "")
        menu.addItem(hint)
        if agentBusy {
            let req = agentRequest.map { "Claude is working on “\(String($0.prefix(40)))”" } ?? "Ten4 is working on your request…"
            menu.addItem(NSMenuItem(title: req, action: nil, keyEquivalent: ""))
            if !agentLate { add(menu, "Cancel request", #selector(cancelAgent), key: ".") }
        }
        menu.addItem(.separator())
        for m in OutputMode.allCases {
            let item = NSMenuItem(title: m.title, action: #selector(setOutputMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m.rawValue
            item.state = config.outputMode == m ? .on : .off
            menu.addItem(item)
        }
        let speech = NSMenuItem(title: "Speech model", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for m in SpeechModel.allCases {
            let item = NSMenuItem(title: m.title, action: #selector(pickSpeechModel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m.rawValue
            item.toolTip = m.note
            item.state = config.speechModel == m ? .on : .off
            sub.addItem(item)
        }
        speech.submenu = sub
        menu.addItem(speech)
        menu.addItem(.separator())
        if target.appIdentified, let id = target.bundleID, !id.isEmpty {
            let item = NSMenuItem(title: "Dictation profile · " + id, action: nil, keyEquivalent: "")
            let choices = NSMenu()
            for name in ["Global"] + Profile.allCases.map({ $0.rawValue }) {
                let option = add(choices, name == "Global" ? "Use global settings" : name.capitalized + " (local)",
                                 #selector(setProfile(_:)))
                option.representedObject = [id, name]
                option.state = (config.profile(id)?.rawValue ?? "Global") == name ? .on : .off
            }
            item.submenu = choices
            menu.addItem(item)
        }
        let screen = add(menu, "Screen questions (send a window picture)", #selector(toggleScreenQuestions))
        screen.state = config.screenQuestions ? .on : .off
        add(menu, "Copy last result", #selector(copyLast))
        add(menu, "Open Ten4…", #selector(openWeb), key: ",")
        add(menu, "Delete history…", #selector(deleteHistory))
        add(menu, "Open comparison report", #selector(openReport))
        add(menu, "Open config…", #selector(openConfig))
        add(menu, "Reload config", #selector(reloadConfig))
        let login = add(menu, "Launch at login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        add(menu, "Quit Ten4", #selector(quit), key: "q")
        statusItem.menu = menu
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func setProfile(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String] else { return }
        var next = config
        next.profiles[pair[0]] = Profile(rawValue: pair[1])?.rawValue
        if save(next) { rebuildMenu() }
    }

    @objc private func setOutputMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = OutputMode(rawValue: raw) else { return }
        var next = config
        next.outputMode = m
        guard save(next) else { return }
        rebuildMenu()
    }

    @objc private func pickSpeechModel(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = SpeechModel(rawValue: raw) else { return }
        setSpeechModel(m)
    }

    /// Turning it on is the only time Ten4 asks macOS for Screen Recording.
    @objc func toggleScreenQuestions() {
        var next = config
        next.screenQuestions.toggle()
        guard save(next) else {
            // Off has to work, whatever is wrong with the file.
            guard !next.screenQuestions else { return }
            config = next
            rebuildMenu()
            hud.show("Screen questions are off, but only until Ten4 restarts or you reload the config: config.json could not be saved. "
                + "To keep them off, set screenQuestions to false there.", seconds: 10)
            return
        }
        rebuildMenu()
        guard next.screenQuestions else { return }
        hud.show(windowPicture.request()
            ? "Screen questions are on. Hold left ⌃⌥ and ask “what’s this error?” to send Claude a picture of the front window. "
                + "Only the questions listed in the README send one."
            : "Screen questions are on, but need “Screen & System Audio Recording” for Ten4 in System Settings → Privacy & Security. "
                + "Reopen Ten4 after allowing it. Only the questions listed in the README send a picture.",
                 seconds: 10)
    }

    @objc private func copyLast() {
        hud.show(paster.copyLast() ? "Copied" : "Nothing copied", seconds: 3)
    }
    @objc private func openWeb() {
        guard webServer?.ready == true else { hud.show("Settings server unavailable", seconds: 5); return }
        NSWorkspace.shared.open(URL(string: "\(WebServer.origin)/#\(WebAccess.issue())")!)
    }
    @objc private func deleteHistory() {
        let alert = NSAlert()
        alert.messageText = "Delete history, comparison report and failed audio?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete")
        if alert.runModal() == .alertSecondButtonReturn {
            paster.lastResult = nil
            Log.maintain(days: 0, delete: true)
        }
    }
    @objc private func openReport() {
        do { NSWorkspace.shared.open(try Report.write()) }
        catch { hud.show("Cannot save report", seconds: 5) }
    }
    @objc private func openConfig() { NSWorkspace.shared.open(Config.fileURL) }
    func reloadSettings() throws {
        config = try settings.read()
        homeAssistant = HomeAssistant(config)
    }

    @objc private func reloadConfig() {
        let before = config.speechModel
        do { try reloadSettings() }
        catch ConfigFile.Problem.snippets {
            hud.show("Cannot reload config.json: a snippet can't be used. Keeping previous settings.", seconds: 8)
            return
        } catch { hud.show("Cannot reload config.json. Keeping previous settings.", seconds: 8); return }
        Log.maintain(days: config.historyDays)
        if config.speechModel != before { loadSpeechModel() }
        rebuildMenu()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    /// Every way out (menu, a quit signal, logout) comes through here: don't leave a `claude` run behind.
    func applicationWillTerminate(_ note: Notification) { paster.restore(); Claude.stopAll() }

    @objc private func toggleLogin() {
        var next = config
        next.launchAtLogin = SMAppService.mainApp.status != .enabled
        guard save(next) else { return }
        applyLaunchAtLogin()
    }

    /// Makes the login item match config.launchAtLogin (on by default).
    private func applyLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if config.launchAtLogin, service.status != .enabled { try service.register() }
            if !config.launchAtLogin, service.status == .enabled { try service.unregister() }
        } catch {
            hud.show("Launch at login: \(error.localizedDescription)", seconds: 4)
        }
        if config.launchAtLogin, service.status == .requiresApproval {
            hud.show("Allow Ten4 under Login Items in System Settings", seconds: 6)
            SMAppService.openSystemSettingsLoginItems()
        }
        rebuildMenu()
    }
}

// Test hook: `Ten4 --transcribe file.wav [--polish]` runs the pipeline without the mic or UI.
// Test hook: `Ten4.app --args --stop-test out.txt` records 1 s from the preferred mic (input only)
// five times and writes how long each part of stopping takes. Run through the app for its mic grant.
if let i = CommandLine.arguments.firstIndex(of: "--stop-test"), i + 1 < CommandLine.arguments.count {
    var lines: [String] = []
    let cfg = Config.load()
    for _ in 1...5 {
        let r = Recorder()
        do { try r.start(preferredMic: cfg.preferredMic) } catch { lines.append("start failed: \(error)"); break }
        Thread.sleep(forTimeInterval: 1)
        let t0 = Date()
        let samples = r.stop()
        lines.append("\(r.deviceName): stop \(Int(Date().timeIntervalSince(t0) * 1000)) ms, \(samples.count) frames @ \(Int(r.sampleRate))")
    }
    try? lines.joined(separator: "\n").write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
    exit(0)
}

// Test hook: `Ten4 --numbers "number four" ...` prints each phrase after the spoken-number pass.
if let i = CommandLine.arguments.firstIndex(of: "--numbers") {
    for phrase in CommandLine.arguments[(i + 1)...] { print("\(phrase) → \(SpokenNumbers.apply(phrase))") }
    exit(0)
}

// Test hook: `Ten4 --fillers "so, um, the plan" ...` prints each phrase after the filler pass alone
// (default words), like `check fillers` on Windows.
if let i = CommandLine.arguments.firstIndex(of: "--fillers") {
    for phrase in CommandLine.arguments[(i + 1)...] { print("\(phrase) → \(Fillers.apply(phrase))") }
    exit(0)
}

// Test hook: `Ten4 --dictation "so, um, the plan" ...` prints what a local dictation of each phrase pastes
// (default filler words, no word fixes), like `check pipeline` on Windows.
if let i = CommandLine.arguments.firstIndex(of: "--dictation") {
    for phrase in CommandLine.arguments[(i + 1)...] { print("\(phrase) → \(Dictation.text(phrase, fillers: Fillers.defaults))") }
    exit(0)
}

// Test hook: `Ten4 --check-phrases test-phrases/fillers.tsv` runs each "heard<TAB>pasted[<TAB>word|word]" line
// through the local dictation pipeline (default filler words unless a third column lists them; "-" = none),
// times a hostile word list, and exits 1 on any failure. Windows' `check test` runs the same file.
if let i = CommandLine.arguments.firstIndex(of: "--check-phrases") {
    exit(i + 1 < CommandLine.arguments.count && checkPhrases(CommandLine.arguments[i + 1]) ? 0 : 1)
}

/// Test hooks: `--speech-model parakeet-v3` picks the model (default: the one in config.json).
func testSpeechModel() -> SpeechModel {
    guard let i = CommandLine.arguments.firstIndex(of: "--speech-model"), i + 1 < CommandLine.arguments.count else {
        return Config.load().speechModel
    }
    guard let m = SpeechModel(rawValue: CommandLine.arguments[i + 1]) else {
        print("unknown speech model; one of: " + SpeechModel.allCases.map(\.rawValue).joined(separator: ", "))
        exit(2)
    }
    return m
}

// Test hook: `Ten4 --batch list.txt [--trim-ms N]` transcribes every WAV listed (one path per line)
// and prints "path<TAB>text". --trim-ms drops the last N ms first, to test a shorter mic tail.
if let i = CommandLine.arguments.firstIndex(of: "--batch"), i + 1 < CommandLine.arguments.count {
    let paths = ((try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8)) ?? "")
        .split(separator: "\n").map(String.init)
    let trimMs = CommandLine.arguments.firstIndex(of: "--trim-ms").flatMap { Int(CommandLine.arguments[$0 + 1]) } ?? 0
    let done = DispatchSemaphore(value: 0)
    Task {
        do {
            let t = Transcriber()
            try await t.load(testSpeechModel())
            for path in paths {
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
                let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
                try file.read(into: buf)
                let rate = file.processingFormat.sampleRate
                let keep = max(0, Int(buf.frameLength) - Int(rate * Double(trimMs) / 1000))
                let samples = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: keep))
                print("\(path)\t\(try await t.transcribe(samples: samples, sampleRate: rate))")
            }
        } catch {
            print("error: \(error)")
        }
        done.signal()
    }
    done.wait()
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), i + 1 < CommandLine.arguments.count {
    let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    let polish = CommandLine.arguments.contains("--polish")
    let done = DispatchSemaphore(value: 0)
    Task {
        do {
            let t = Transcriber()
            var t0 = Date()
            try await t.load(testSpeechModel())
            print("model load: \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            let file = try AVAudioFile(forReading: url)
            let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buf)
            let samples = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
            print(String(format: "audio: %.1f s", Double(samples.count) / file.processingFormat.sampleRate))
            for run in 1...3 {
                t0 = Date()
                let text = try await t.transcribe(samples: samples, sampleRate: file.processingFormat.sampleRate)
                print("run \(run): \(Int(Date().timeIntervalSince(t0) * 1000)) ms → \(text)")
            }
            if polish {
                let text = try await t.transcribe(samples: samples, sampleRate: file.processingFormat.sampleRate)
                t0 = Date()
                let p = try await Claude.polish(text, app: "Terminal", config: Config.load())
                print("claude polish: \(Int(Date().timeIntervalSince(t0) * 1000)) ms → \(p)")
            }
        } catch {
            print("error: \(error)")
        }
        done.signal()
    }
    done.wait()
    exit(0)
}

// Test hook: `Ten4 --ha-match "turn off the office lights" ...` prints what the instant
// Home Assistant path would do with each phrase, without calling any service.
if let i = CommandLine.arguments.firstIndex(of: "--ha-match") {
    let cfg = Config.load()
    let ha = HomeAssistant(base: cfg.homeAssistantURL, tokenFile: cfg.homeAssistantTokenFile, maxKelvin: cfg.maxColorTempKelvin)
    let done = DispatchSemaphore(value: 0)
    Task {
        guard ha.isEnabled else { print("Home Assistant is off: set homeAssistantURL in \(Config.fileURL.path)"); exit(1) }
        do { try await ha.refresh() } catch { print("error: \(error)") }
        print("\(ha.lightCount) lights")
        for phrase in CommandLine.arguments[(i + 1)...] {
            if let c = ha.match(phrase) {
                let calls = ha.bodies(c).map { b in
                    let ids = (b["entity_id"] as? [String])?.joined(separator: ", ") ?? ""
                    return "[\(c.service)\(b["transition"] != nil ? " transition 0" : "") \(ids)]"
                }
                print("\(phrase) → \(c.label) \(calls.joined(separator: " "))")
            } else {
                print("\(phrase) → Claude")
            }
        }
        done.signal()
    }
    done.wait()
    exit(0)
}

// Test hook: `Ten4 --quit-watch-test <file>` installs the quit-signal recorder with <file> in place of
// exits.jsonl, prints its pid and waits; send it SIGTERM/SIGHUP/SIGINT and read <file>. No app, hotkeys or mic.
if let i = CommandLine.arguments.firstIndex(of: "--quit-watch-test"), i + 1 < CommandLine.arguments.count {
    QuitWatch.url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    QuitWatch.install()
    print("quit watch test: pid \(getpid()), writing \(QuitWatch.url.path)")
    fflush(stdout)
    dispatchMain()
}

// One Ten4 at a time, whichever copy of the app or binary is launched: hold an exclusive
// flock on a file in the support dir for the life of the process. The kernel drops it
// when the process exits or crashes, so there is never a stale lock to clean up.
// Placed after the test hooks so they still run alongside a live instance.
try? FileManager.default.createDirectory(at: Config.supportDir, withIntermediateDirectories: true)
let instanceLock = open(Config.supportDir.appendingPathComponent("instance.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
// Only "someone else holds it" stops the launch; any other failure starts without the guard (fail open).
if instanceLock < 0 {
    NSLog("Ten4 instance lock unavailable (open errno \(errno)); starting without the single-instance guard.")
} else if flock(instanceLock, LOCK_EX | LOCK_NB) != 0 {
    let err = errno
    if err == EWOULDBLOCK {
        NSLog("Ten4 is already running; this copy (pid \(getpid())) exits.")
        exit(0)
    }
    NSLog("Ten4 instance lock failed (flock errno \(err)); starting without the single-instance guard.")
}

QuitWatch.install()
// With no windows open, AppKit counts Ten4 as idle and lets the system quit it whenever it likes
// (automatic termination). Ten4 sits in the menu bar waiting for a hotkey, so opt out of that and of
// sudden termination; Info.plist says the same.
ProcessInfo.processInfo.disableAutomaticTermination("Ten4 waits in the menu bar for the dictation hotkey")
ProcessInfo.processInfo.disableSuddenTermination()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
