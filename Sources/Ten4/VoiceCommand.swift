import Foundation

/// A command for the Ask gesture that Ten4 handles itself. Once one matches, the request never goes to
/// Claude: not when the feature isn't set up, and not when the command fails or is cancelled.
protocol VoiceCommand {
    /// How history names it.
    static var kind: String { get }
    /// True when it pastes, so it waits its turn behind earlier dictations.
    static var pastes: Bool { get }
    func run(_ context: CommandContext) async -> CommandReply
}

extension VoiceCommand {
    static var pastes: Bool { false }
}

/// What a command may touch. Everything here can be faked in tests.
struct CommandContext {
    /// The request as recognized.
    let request: String
    let config: Config
    let target: Focus
    /// Cancelled by "Hey Claude, stop", the menu and the settings page. Call `commit()` right before something
    /// that can't be taken back, and stop if it returns false.
    let job: Claude.Job
    /// Keeps text for Copy last result. Waits for earlier dictations, which would otherwise replace it.
    let hold: (String) async -> Void
    /// Puts text on the clipboard, only after an explicit Copy.
    let copy: @MainActor (String) -> Bool
    let confirm: @MainActor (Claude.Job, String, Review) async -> Decision
    /// Pastes exactly this text where the recording started, or holds it for Copy last result.
    let paste: (String) async -> Delivery
}

struct CommandReply {
    /// Shown on the HUD and kept in history. nil = nothing to say.
    var message: String?
    var failed = false
    var delivery: Delivery?

    static func notSetUp(_ feature: String, _ context: CommandContext) async -> CommandReply {
        await context.hold(context.request)
        return CommandReply(message: "\(feature) not set up yet. Your words are in Copy last result.", failed: true)
    }
}

enum VoiceCommands {
    /// First match wins. Each command's wording lives in its own file.
    static func match(_ request: String, config: Config) -> (any VoiceCommand)? {
        let words = SpokenWords(request)
        return ScratchThat.match(words) ?? VoiceNote.match(words)
            ?? BotMessage.match(words, config: config) ?? Snippet.match(words, config: config)
    }

    /// Runs once at startup, after the config loads.
    static func launched(_ config: Config) {
        VoiceNote.launched(config)
    }
}

/// A request split into comparable words: no case, accents or punctuation. Keeps the original text
/// after each word, so "Note to self, call Zoë" still yields "call Zoë".
struct SpokenWords {
    let text: String
    let words: [String]
    private let ends: [String.Index]

    init(_ text: String) {
        self.text = text
        var words = [String](), ends = [String.Index]()
        var rest = text.startIndex..<text.endIndex
        while let found = text.range(of: #"[\p{L}\p{N}\p{M}]+(?:['’][\p{L}\p{N}\p{M}]+)*"#, options: .regularExpression, range: rest) {
            words.append(text[found].replacingOccurrences(of: "’", with: "'")
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
            ends.append(found.upperBound)
            rest = found.upperBound..<text.endIndex
        }
        self.words = words
        self.ends = ends
    }

    /// A configured name as it would be heard: word fixes and spoken numbers change requests too.
    static func name(_ name: String, config: Config) -> [String] {
        SpokenWords(Dictation.text(config.applyReplacements(name), fillers: nil)).words
    }

    /// The original text after the first `count` words, without the punctuation that joined them.
    func after(_ count: Int) -> String {
        guard count > 0, count <= ends.count else { return text }
        return String(text[ends[count - 1]...].drop { $0.isWhitespace || ",.:;!?-–—".contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
