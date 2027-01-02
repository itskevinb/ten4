import Foundation

/// "Note to self, order more cable" adds "- 14:05 order more cable" to the end of today's Obsidian note.
struct VoiceNote: VoiceCommand {
    static let kind = "note"
    /// The note, as spoken. Empty when only "note to self" was said.
    let text: String

    static func match(_ spoken: SpokenWords) -> VoiceNote? {
        opening(spoken.words).map { VoiceNote(text: spoken.after($0)) }
    }

    /// How many words "note to self" takes up, also when it is heard a little wrong. Too wide puts a request
    /// in the owner's own notes, where it shows. Too narrow sends a private note to Claude.
    private static func opening(_ words: [String]) -> Int? {
        var rest = words[...]
        let article = rest.first == "a"
        if article { rest = rest.dropFirst() }
        let note = rest.first == "note"
        guard note || !article && ["notes", "noted", "node", "not", "no"].contains(rest.first) else { return nil }
        rest = rest.dropFirst()
        let to = ["to", "too", "two", "2"].contains(rest.first)
        if to { rest = rest.dropFirst() }
        // "Not to myself, to the team" and "note myself as absent" are ordinary requests.
        let selves = note && to ? [["self"], ["myself"], ["my", "self"]] : note || to ? [["self"]] : []
        return selves.first { rest.starts(with: $0) }.map { words.count - rest.count + $0.count }
    }

    /// For notes still waiting from an earlier run.
    static func launched(_ config: Config) {
        guard !config.notesVault.isEmpty else { return }
        Task.detached { await VoiceNotes.shared.retry(vault: config.notesVault) }
    }

    func run(_ context: CommandContext) async -> CommandReply {
        guard !context.config.notesVault.isEmpty else { return await .notSetUp("Voice notes are", context) }
        let text = VoiceNotes.clean(text)
        guard !text.isEmpty else {
            return CommandReply(message: "There was nothing to save. Say “note to self” and the note in one go.", failed: true)
        }
        let result = await VoiceNotes.shared.add(text, said: context.said, vault: context.config.notesVault)
        if !result.saved { await context.hold(context.request) }
        return CommandReply(message: Self.message(result), failed: !result.saved || result.problem != nil)
    }

    static func message(_ result: VoiceNotes.Result) -> String {
        func count(_ n: Int) -> String { n == 1 ? "1 earlier note" : "\(n) earlier notes" }
        guard result.saved else { return "Ten4 couldn't save the note, so nothing was added. Your words are in Copy last result." }
        if let problem = result.problem {
            return "Note kept, but not added yet. \(problem.rawValue) Ten4 tries again with your next note and when it starts."
        }
        var message = result.earlier > 0 ? "Noted, with \(count(result.earlier))." : "Noted."
        if result.waiting > 0 { message += " Still waiting: \(count(result.waiting)). \(result.waitingFor?.rawValue ?? "")" }
        return message
    }
}
