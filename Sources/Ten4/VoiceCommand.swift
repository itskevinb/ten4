import Foundation

/// A command for the Ask gesture that Ten4 handles itself. Once one matches, the request never goes to
/// Claude: not when the feature isn't set up, and not when the command fails or is cancelled.
protocol VoiceCommand {
    /// How history names it.
    static var kind: String { get }
    /// True when it pastes, so it waits its turn behind earlier dictations.
    static var pastes: Bool { get }
    /// True when the next request needn't wait for it once it can't be cancelled any more, although it still finishes up.
    static var freesAsk: Bool { get }
    /// False when only an error can come of it, such as an unknown name. An exact match in the corrected text then wins.
    var exact: Bool { get }
    func run(_ context: CommandContext) async -> CommandReply
}

extension VoiceCommand {
    static var pastes: Bool { false }
    static var freesAsk: Bool { false }
    var exact: Bool { true }
}

/// What a command may touch. Everything here can be faked in tests.
struct CommandContext {
    /// The request, with word fixes and number formatting.
    let request: String
    /// When the key was released. Recognition can finish on the next day.
    let said: Date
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
    /// The focused field is a terminal inside a web page or an Electron app, or Accessibility can't say.
    let webTerminal: @MainActor () -> Bool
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
    /// Looks at the words as recognized, then at the same words after word fixes and number formatting.
    static func match(_ heard: String, config: Config) -> (any VoiceCommand)? {
        match(heard, corrected: Dictation.text(config.applyReplacements(heard), fillers: nil), config: config)
    }

    static func match(_ heard: String?, corrected: String?, config: Config) -> (any VoiceCommand)? {
        match(heard: [heard], corrected: [corrected], config: config)
    }

    /// The recognized words decide, so a word fix can't turn one command into another or hide it.
    /// Each can be given in several forms, such as with and without the wake phrase.
    /// If nothing matches, hesitations in the opening are left out: "tell, um, Atlas …", "mm, hey Claude, note to self …".
    static func match(heard: [String?], corrected: [String?], config: Config) -> (any VoiceCommand)? {
        let readings = heard.compactMap { $0 }.map { (text: $0, config: Optional(config)) }
            + corrected.compactMap { $0 }.filter { !heard.contains($0) }.map { (text: $0, config: nil) }
        return choose(readings.compactMap { first(SpokenWords($0.text, config: $0.config), config) })
            ?? choose(readings.compactMap { reading in
                Fillers.openings(reading.text).lazy.flatMap { [$0, Wake.wakeRequest(SpokenWords.withoutFillers($0))] }
                    .compactMap { $0.flatMap { first(SpokenWords($0, config: reading.config), config) } }.first
            })
    }

    /// When the first is in doubt, another reading can settle it, but only as the same kind of command.
    private static func choose(_ found: [any VoiceCommand]) -> (any VoiceCommand)? {
        found.first { $0.exact && type(of: $0) == type(of: found[0]) } ?? found.first
    }

    /// Each command's wording lives in its own file.
    private static func first(_ words: SpokenWords, _ config: Config) -> (any VoiceCommand)? {
        ScratchThat.match(words) ?? VoiceNote.match(words, config: config)
            ?? BotMessage.match(words, config: config) ?? Snippet.match(words, config: config)
    }

    /// Runs once at startup, after the config loads.
    static func launched(_ config: Config) {
        VoiceNote.launched(config)
    }
}

/// A request split into comparable words: no case, accents or punctuation. Fillers and "please" in front don't count.
struct SpokenWords {
    let text: String
    /// Number words up to ninety are digits, so "Atlas Two" and "Atlas 2" are the same.
    let words: [String]
    private let heard: [String]
    private let ends: [String.Index]
    /// What is written before each word, apart from what may split a number: "/" in "1/2", nothing in "10-4" or "1,250".
    private let marks: [String]
    /// Set for words as recognized: what follows a command still needs word fixes and number formatting.
    private let config: Config?

    init(_ text: String, config: Config? = nil) {
        self.init(words: Self.withoutFillers(text), config: config)
    }

    private init(words text: String, config: Config? = nil) {
        self.text = text
        self.config = config
        var heard = [String](), ends = [String.Index](), marks = [String]()
        var rest = text.startIndex..<text.endIndex
        while let found = text.range(of: #"[\p{L}\p{N}\p{M}]+(?:['’][\p{L}\p{N}\p{M}]+)*"#, options: .regularExpression, range: rest) {
            heard.append(text[found].replacingOccurrences(of: "’", with: "'")
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
            marks.append(text[(ends.last ?? text.startIndex)..<found.lowerBound].filter { !$0.isWhitespace && !"-‐‑–—,:".contains($0) })
            ends.append(found.upperBound)
            rest = found.upperBound..<text.endIndex
        }
        self.heard = heard
        self.ends = ends
        self.marks = marks
        words = heard.map { SpokenNumbers.digits($0) ?? $0 }
    }

    /// "Um, please scratch that" → "scratch that".
    static func withoutFillers(_ text: String) -> String {
        text.replacingOccurrences(of: #"^(?:\W*\b(?:u+m+|u+h+|e+r+m*|h+m+|please)\b(?![-'’])[\s,.…-]*)+"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
    }

    /// A configured name, to compare with `words`.
    static func name(_ name: String, config _: Config) -> [String] { SpokenWords(words: name).words }

    /// A whole name with its numbers written one way: "room one" and "Room 1", "104" and "ten-four".
    static func key(_ name: String) -> [String] {
        let words = SpokenWords(words: name)
        return words.key(0..<words.heard.count)
    }

    func key(_ range: Range<Int>) -> [String] {
        let digits = { (word: String) in word.allSatisfy { $0.isASCII && $0.isNumber } }
        let joined = range.map { ($0 == range.lowerBound ? "" : marks[$0].isEmpty ? " " : marks[$0]) + heard[$0] }.joined()
        let spoken = SpokenWords(words: SpokenNumbers.apply(joined)), all = spoken.words
        var out = [String](), afterNumber = false
        for (i, word) in all.enumerated() {
            // "one oh four"
            let zero = afterNumber && ["oh", "o"].contains(word) && i + 1 < all.count && digits(all[i + 1])
            let number = zero || digits(word)
            // "1.2" and "1/2" keep their sign, so neither is "12".
            if number && afterNumber { out[out.count - 1] += spoken.marks[i] + (zero ? "0" : word) } else { out.append(word) }
            afterNumber = number
        }
        return out
    }

    /// The text after the first `count` words, without the punctuation that joined them, formatted as a dictation.
    /// A sign that belongs to the next word stays: "-12 degrees", "-$10", ".5 inches", ".env is missing".
    func after(_ count: Int) -> String {
        var rest = text[...]
        if count > 0, count <= ends.count {
            rest = text[ends[count - 1]...]
            let joint = #"^(?:[\s,.:;!?–—-]*?(?<=\s)(?=-?\.?\p{N}|-\p{Sc}|\.\p{L})|[\s,.:;!?–—-]*)"#
            if let found = rest.range(of: joint, options: .regularExpression) { rest = rest[found.upperBound...] }
        }
        let said = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return config.map { Dictation.text($0.applyReplacements(said), fillers: nil) } ?? said
    }

    /// Where a name that starts at word `start` can end, as word counts. Nothing after a comma, full stop or the like
    /// belongs to it, and it can't take part of a number ("2:30", "twenty-two") or leave a sign behind ("-2").
    func nameEnds(from start: Int) -> [Int] {
        var found = [Int]()
        for i in words.indices.dropFirst(start) {
            let gap = text[ends[i]...].prefix { !$0.isLetter && !$0.isNumber }, last = i + 1 == words.count
            let spaced = gap.contains(where: \.isWhitespace)
            if !last, !gap.isEmpty, !spaced, words[i].last?.isNumber == true, words[i + 1].first?.isNumber == true { continue }
            found.append(i + 1)
            if gap.contains(where: ",:;.!?…".contains) || (spaced && gap.last?.isWhitespace == false) { break }
        }
        return found
    }

    /// What is written directly behind the first `count` words, such as a space or a comma.
    func mark(after count: Int) -> Character? {
        guard count > 0, count <= ends.count, ends[count - 1] < text.endIndex else { return nil }
        return text[ends[count - 1]]
    }

    /// The word after the first `count` is joined on with a hyphen, as in "note to self-service users".
    func hyphen(after count: Int) -> Bool {
        guard count > 0, count < ends.count else { return false }
        let rest = text[ends[count - 1]...]
        return rest.first.map("-\u{2010}\u{2011}".contains) == true && rest.dropFirst().first.map { $0.isLetter || $0.isNumber } == true
    }
}
