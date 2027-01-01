import Foundation

/// "Insert the office address": pastes saved text. The whole sentence must be the verb and a saved name.
struct Snippet: VoiceCommand {
    static let kind = "snippet"
    static let pastes = true

    let name: String
    let text: String?
    /// Why nothing can be inserted. Never a guess between names.
    var problem: String?

    static func match(_ spoken: SpokenWords, config: Config) -> Snippet? {
        guard let verb = spoken.words.first, ["insert", "paste"].contains(verb) else { return nil }
        var wanted = plain(Array(spoken.words.dropFirst()))
        var found = saved(wanted, config)
        let explicit = wanted.first == "snippet"
        if found.isEmpty && explicit {
            wanted = plain(Array(wanted.dropFirst()))
            found = saved(wanted, config)
        }
        guard let first = found.first else {
            guard explicit else { return nil }
            let name = wanted.joined(separator: " ")
            return Snippet(name: name, text: nil, problem: name.isEmpty ? "Say which snippet to insert." : "There is no snippet called “\(name)”.")
        }
        if found.count > 1 { return Snippet(name: first.key, text: nil, problem: "More than one snippet is called “\(first.key)”. Rename one in Ten4's settings.") }
        if first.value.isEmpty { return Snippet(name: first.key, text: nil, problem: "The snippet “\(first.key)” is empty.") }
        return Snippet(name: first.key, text: first.value)
    }

    private static func plain(_ words: [String]) -> [String] {
        ["the", "my"].contains(words.first) ? Array(words.dropFirst()) : words
    }

    private static func saved(_ wanted: [String], _ config: Config) -> [(key: String, value: String)] {
        guard !wanted.isEmpty else { return [] }
        return config.snippets.filter { plain(SpokenWords.name($0.key, config: config)) == wanted }.sorted { $0.key < $1.key }
    }

    func run(_ context: CommandContext) async -> CommandReply {
        guard let text else { return CommandReply(message: problem, failed: true) }
        if Self.couldRun(text, in: context.target.bundleID, config: context.config) {
            await context.hold(text)
            return CommandReply(message: "“\(name)” has line breaks or control characters, which could run a command in a terminal. Use Copy last result.", failed: true)
        }
        let delivery = await context.paste(text)
        let stopped = delivery == .withheld && context.job.cancelled
        return CommandReply(message: delivery == .attempted ? nil : stopped ? "Cancelled. Use Copy last result for the snippet." : delivery.rawValue,
                            failed: delivery != .attempted, delivery: delivery)
    }

    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "dev.warp.Warp-Stable", "co.zeit.hyper",
    ]

    /// A line break or control character pasted into a terminal can act as a key press.
    static func couldRun(_ text: String, in app: String?, config: Config) -> Bool {
        guard let app, terminals.contains(app) || config.profile(app) == .terminal else { return false }
        return text.unicodeScalars.contains { CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0) }
    }

    /// What's wrong with the snippets a settings save would store. nil = fine.
    static func problem(in config: Config) -> String? {
        guard config.snippets.count <= 100 else { return "snippets: max 100" }
        var names = Set<[String]>()
        for (name, text) in config.snippets.sorted(by: { $0.key < $1.key }) {
            let words = plain(SpokenWords.name(name, config: config))
            guard name.count < 100, !name.contains(where: \.isNewline), !words.isEmpty else {
                return "snippet names need a word you can say, on one line, under 100 characters"
            }
            guard names.insert(words).inserted else { return "two snippets are called “\(name)”" }
            guard !text.isEmpty, text.count <= 10_000 else { return "“\(name)” needs text, up to 10,000 characters" }
            guard !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !"\n\t".unicodeScalars.contains($0) }) else {
                return "“\(name)” has characters that can't be pasted safely"
            }
        }
        return nil
    }
}
