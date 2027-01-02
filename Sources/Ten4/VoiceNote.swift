import Foundation

/// "Note to self, order more cable" adds "- 14:05 order more cable" to the end of today's Obsidian note.
struct VoiceNote: VoiceCommand {
    static let kind = "note"
    /// The note, as spoken. Empty when only "note to self" was said.
    let text: String

    static func match(_ spoken: SpokenWords) -> VoiceNote? {
        guard let count = opening(spoken.words) else { return nil }
        if spoken.hyphen(after: count), compounds.contains(spoken.words[count]) { return nil }
        return VoiceNote(text: spoken.after(count))
    }

    /// "Note to self-service users" is about self-service. Any other hyphen may just be how a note was heard:
    /// "note to self-order more cable".
    private static let compounds: Set<String> = ["service", "serve", "employed", "employment", "storage", "checkout", "care",
                                                 "assessment", "improvement", "driving", "esteem", "defense", "defence", "hosted"]

    /// How many words "note to self" takes up, also as "make a note to self" or "note for myself", and when it
    /// is heard a little wrong. Too wide puts a request in the owner's own notes, where it shows. Too narrow
    /// sends a private note to Claude.
    private static func opening(_ words: [String]) -> Int? {
        var rest = words[...]
        func take(_ options: [String]) -> Bool {
            guard let word = rest.first, options.contains(word) else { return false }
            rest = rest.dropFirst()
            return true
        }
        let please = take(["please"]), verb = take(["make", "take", "add", "leave", "write"]), article = take(["a"])
        let plain = !(please || verb || article)
        let note = take(["note"]), notes = !note && plain && take(["notes"])
        guard note || notes || plain && take(["noted", "node", "not", "no"]) else { return nil }
        // Number words are digits here, so "two" is "2".
        let to = take(["to", "too", "2"]), other = !to && (note || notes) && take(["for", "4"])
        // "Not to myself, to the team" and "note myself as absent" are ordinary requests.
        guard to || other || note && plain else { return nil }
        if (note || notes) && (to || other) && take(["myself"]) { return words.count - rest.count }
        if note && plain && to { _ = take(["my"]) }
        return take(["self"]) ? words.count - rest.count : nil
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
        // Saving it is a promise to add it, now or later, so this is the last moment to cancel.
        guard context.job.commit() else { return CommandReply(message: "Cancelled. The note wasn't saved.", failed: true) }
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
