import Foundation

/// "Note to self, order more cable" adds "- 14:05 order more cable" to the end of today's Obsidian note.
struct VoiceNote: VoiceCommand {
    static let kind = "note"
    /// The note, as spoken. Empty when only "note to self" was said.
    let text: String

    static func match(_ spoken: SpokenWords) -> VoiceNote? {
        spoken.words.starts(with: ["note", "to", "self"]) ? VoiceNote(text: spoken.after(3)) : nil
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
