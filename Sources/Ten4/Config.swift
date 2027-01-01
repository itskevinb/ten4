import CryptoKit
import Foundation
import FluidAudio

/// What a dictation pastes.
/// - local:   on-device Parakeet text, pasted straight away
/// - claude:  Parakeet text cleaned up by `claude -p`, pasted when Claude answers
/// - compare: pastes the local text, runs Claude in the background, logs both for the report
enum OutputMode: String, Codable, CaseIterable {
    case local, claude, compare

    var title: String {
        switch self {
        case .local: return "Local only (Parakeet)"
        case .claude: return "Claude polish (waits for Claude)"
        case .compare: return "Compare (paste local, log Claude)"
        }
    }
}

/// On-device speech-to-text model. All are Parakeet TDT variants that FluidAudio runs on the
/// Neural Engine through the same AsrManager path; each downloads once from HuggingFace on first use.
enum SpeechModel: String, Codable, CaseIterable {
    case parakeetV2 = "parakeet-v2"
    case parakeetV3 = "parakeet-v3"
    case parakeetUltra = "parakeet-ultra"
    case phonon2 = "phonon-2"
    case parakeet110m = "parakeet-110m"

    var title: String {
        switch self {
        case .parakeetV2: return "Parakeet v2"
        case .parakeetV3: return "Parakeet v3"
        case .parakeetUltra: return "Parakeet Ultra"
        case .phonon2: return "Phonon-2"
        case .parakeet110m: return "Parakeet 110M"
        }
    }

    var note: String {
        switch self {
        case .parakeetV2: return "English, 0.6B. The original and tested default."
        case .parakeetV3: return "25 European languages, 0.6B."
        case .parakeetUltra: return "v3 with extra full-precision training (moondream), 0.6B."
        case .phonon2: return "English-only re-training of v3 (Fermion Research), 0.6B."
        case .parakeet110m: return "English, 110M. Smallest and fastest, least accurate."
        }
    }

    var version: AsrModelVersion {
        switch self {
        case .parakeetV2: return .v2
        case .parakeetV3: return .v3
        case .parakeetUltra: return .ultra
        case .phonon2: return .phonon2
        case .parakeet110m: return .tdtCtc110m
        }
    }
}

enum Profile: String, CaseIterable {
    case terminal, technical, email, casual

    func format(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return result }
        switch self {
        case .terminal, .casual:
            if result.hasSuffix("."), !result.hasSuffix(".."), result.count > 1 { result.removeLast() }
        case .email:
            if result.last?.isLetter == true || result.last?.isNumber == true { result += "." }
        case .technical: break
        }
        return result
    }
}

struct Config: Codable {
    var profiles: [String: String] = [:]

    func profile(_ id: String?) -> Profile? {
        guard let id, !id.isEmpty, let value = profiles[id] else { return nil }
        return Profile(rawValue: value)
    }

    var outputMode: OutputMode = .local
    var speechModel: SpeechModel = .parakeetV2
    var claudePath: String = NSHomeDirectory() + "/.local/bin/claude"
    var polishModel: String = "sonnet"
    /// nil = whatever Claude Code's default model is.
    var agentModel: String? = nil
    /// First, fast attempt at agent requests; hands off to agentModel with full context when needed.
    var quickModel: String = "haiku"
    var agentPermissionMode: String = "auto"
    /// Substring match against input device names; empty = the system default input.
    var preferredMic: String = ""
    /// Start/stop sounds. Off by default.
    var keepFailedAudio = false
    var historyDays = 0
    var disableWake = false
    var sounds: Bool = false
    var launchAtLogin: Bool = true
    /// Light commands go straight to Home Assistant (no Claude). Empty = Home Assistant features off.
    /// The long-lived access token lives in homeAssistantTokenFile (chmod 600), never in this file.
    var homeAssistantURL: String = ""
    var homeAssistantTokenFile: String = "~/.config/ten4/ha-token"
    /// Colour temperatures Ten4 sends to Home Assistant are capped at this many kelvin (warm light). 0 = no cap.
    var maxColorTempKelvin: Int = 3500
    /// Hands-free (double-tap) recordings stop after this much quiet once you've spoken. 0 = off.
    var silenceStopSeconds: Double = 2.5
    /// Case-insensitive find → replace applied to local text.
    var replacements: [String: String] = [
        "claude code": "Claude Code", "home assistant": "Home Assistant",
    ]
    /// Spellings the Claude polish should prefer.
    var vocabulary: [String] = ["Claude", "Claude Code", "Home Assistant"]
    /// Take filler sounds ("um", "uh") out of what a local dictation pastes. Requests to Claude keep them.
    var removeFillers: Bool = true
    /// Whole words, any case; stretched spellings ("ummm") match too.
    var fillerWords: [String] = Fillers.defaults
    /// "Insert the office address" → saved text, pasted as is.
    var snippets: [String: String] = [:]
    /// Folder of an Obsidian vault for "note to self". Empty = off.
    var notesVault: String = ""
    /// Spoken name → Orca bot name. Empty = off.
    var bots: [String: String] = [:]
    /// The Orca CLI. Empty = look in the usual places.
    var orcaPath: String = ""
    /// Answer "what's this error?" with a picture of the front window.
    var screenQuestions = false
    /// Apps never pictured, by bundle identifier.
    var screenBlockedApps: [String] = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.hicknhacksoftware.MacPass", "com.lastpass.LastPass",
        "com.lastpass.lastpassmacdesktop", "me.proton.pass.electron", "com.nordsec.nordpass", "in.sinew.Enpass-Desktop",
        "com.keepersecurity.passwordmanager",
    ]
    /// Fix grammar in local dictation with Apple's on-device model.
    var onDeviceCleanup = false

    init() {}

    // Every key optional so an older config.json still loads after new settings are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        profiles = try c.decodeIfPresent([String: String].self, forKey: .profiles) ?? [:]
        outputMode = try c.decodeIfPresent(OutputMode.self, forKey: .outputMode) ?? .compare // legacy files omitted this key
        // An unknown name (hand-edited, or from a newer build) falls back to the default instead of failing the whole file.
        speechModel = SpeechModel(rawValue: try c.decodeIfPresent(String.self, forKey: .speechModel) ?? "") ?? d.speechModel
        claudePath = try c.decodeIfPresent(String.self, forKey: .claudePath) ?? d.claudePath
        polishModel = try c.decodeIfPresent(String.self, forKey: .polishModel) ?? d.polishModel
        agentModel = try c.decodeIfPresent(String.self, forKey: .agentModel) ?? d.agentModel
        quickModel = try c.decodeIfPresent(String.self, forKey: .quickModel) ?? d.quickModel
        agentPermissionMode = try c.decodeIfPresent(String.self, forKey: .agentPermissionMode) ?? d.agentPermissionMode
        preferredMic = try c.decodeIfPresent(String.self, forKey: .preferredMic) ?? d.preferredMic
        keepFailedAudio = try c.decodeIfPresent(Bool.self, forKey: .keepFailedAudio) ?? false
        historyDays = try c.decodeIfPresent(Int.self, forKey: .historyDays) ?? 0
        disableWake = try c.decodeIfPresent(Bool.self, forKey: .disableWake) ?? false
        sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? d.sounds
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        homeAssistantURL = try c.decodeIfPresent(String.self, forKey: .homeAssistantURL) ?? d.homeAssistantURL
        homeAssistantTokenFile = try c.decodeIfPresent(String.self, forKey: .homeAssistantTokenFile) ?? d.homeAssistantTokenFile
        maxColorTempKelvin = try c.decodeIfPresent(Int.self, forKey: .maxColorTempKelvin) ?? d.maxColorTempKelvin
        silenceStopSeconds = try c.decodeIfPresent(Double.self, forKey: .silenceStopSeconds) ?? d.silenceStopSeconds
        replacements = try c.decodeIfPresent([String: String].self, forKey: .replacements) ?? d.replacements
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? d.vocabulary
        removeFillers = try c.decodeIfPresent(Bool.self, forKey: .removeFillers) ?? d.removeFillers
        // A null entry is skipped rather than failing the whole file.
        fillerWords = try c.decodeIfPresent([String?].self, forKey: .fillerWords).map { $0.compactMap { $0 } } ?? d.fillerWords
        snippets = try c.decodeIfPresent([String: String].self, forKey: .snippets) ?? d.snippets
        notesVault = try c.decodeIfPresent(String.self, forKey: .notesVault) ?? d.notesVault
        bots = try c.decodeIfPresent([String: String].self, forKey: .bots) ?? d.bots
        orcaPath = try c.decodeIfPresent(String.self, forKey: .orcaPath) ?? d.orcaPath
        screenQuestions = try c.decodeIfPresent(Bool.self, forKey: .screenQuestions) ?? d.screenQuestions
        screenBlockedApps = try c.decodeIfPresent([String].self, forKey: .screenBlockedApps) ?? d.screenBlockedApps
        onDeviceCleanup = try c.decodeIfPresent(Bool.self, forKey: .onDeviceCleanup) ?? d.onDeviceCleanup
    }

    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Ten4", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }()

    static var fileURL: URL { supportDir.appendingPathComponent("config.json") }

    static func load() -> Config { (try? ConfigFile(fileURL).read(strict: false)) ?? Config() }

    func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(self)
    }

    /// Whole words only, longest phrase first, so "claude code" wins over "claude"
    /// and "claude" never touches "Claudette". Each fix sees the original wording, not earlier fixes.
    func applyReplacements(_ text: String) -> String {
        let fixes = replacements.filter { !$0.key.isEmpty }
            .sorted { $0.key.count != $1.key.count ? $0.key.count > $1.key.count : $0.key < $1.key }
        guard !fixes.isEmpty else { return text }
        let pattern = fixes.map { "\\b" + NSRegularExpression.escapedPattern(for: $0.key) + "\\b" }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let found = ns.substring(with: m.range)
            out += fixes.first { $0.key.compare(found, options: .caseInsensitive) == .orderedSame }?.value ?? found
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
}

/// Compare with the last successful read before writing, including after a failed reload.
final class ConfigFile {
    private let url: URL
    private var original: Data?
    /// The last read kept snippets that can't be used.
    private(set) var badSnippets = false
    enum Problem: Error { case snippets }
    init(_ url: URL) { self.url = url }

    /// Unusable snippets fail a strict read. Otherwise they stay in the config, where each is refused when it is asked for.
    func read(strict: Bool = true) throws -> Config {
        let bytes: Data
        do { bytes = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile {
            let fresh = Config()
            let data = try fresh.encoded()
            try data.write(to: url, options: .withoutOverwriting)
            original = data
            return fresh
        }
        let config = try JSONDecoder().decode(Config.self, from: bytes)
        let repeated = Snippet.repeatsName(bytes)
        let bad = repeated || Snippet.problem(in: config) != nil
        if strict && bad { throw Problem.snippets }
        badSnippets = bad
        // Only one of two repeated names was read, so saving would lose the other.
        original = repeated ? nil : bytes
        return config
    }

    func save(_ config: Config) throws {
        guard let original, try Data(contentsOf: url) == original else { throw CocoaError(.fileWriteUnknown) }
        let data = try config.encoded()
        try data.write(to: url, options: .atomic)
        self.original = data
    }
}

extension Config {
    /// Changes whenever the list does, wherever that happened.
    var revisions: [String: String] {
        ["replacements": replacements, "snippets": snippets].mapValues { list in
            let parts = list.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
            let data = (try? JSONEncoder().encode(parts)) ?? Data()
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    var forWeb: Config {
        var copy = self
        copy.profiles = [:]
        copy.homeAssistantURL = ""
        copy.homeAssistantTokenFile = ""
        copy.claudePath = ""
        copy.notesVault = ""
        copy.bots = [:]
        copy.orcaPath = ""
        copy.screenBlockedApps = []
        return copy
    }
}
