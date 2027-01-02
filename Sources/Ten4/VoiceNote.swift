import Foundation

/// "Note to self, order more cable" adds "- 14:05 order more cable" to the end of today's Obsidian note.
struct VoiceNote: VoiceCommand {
    static let kind = "note"
    static let freesAsk = true // kept already, and a retry adds it if this try can't
    /// The note, as spoken. Empty when only "note to self" was said, nil when it may have been heard wrong.
    let text: String?
    var exact: Bool { text != nil }

    /// Too wide puts a request in the owner's own notes, where it shows. Too narrow sends a private note to Claude.
    static func match(_ spoken: SpokenWords, config: Config) -> VoiceNote? {
        let words = spoken.words
        // Without a vault, only the plain wording says that notes aren't set up. The rest stays with Claude.
        guard !config.notesVault.isEmpty else {
            return words.starts(with: ["note", "to", "self"]) ? VoiceNote(text: spoken.after(3)) : nil
        }
        var count = 0
        // Goes past one of these phrases, and past any "um" in it.
        func take(_ phrases: [String]) -> Bool {
            for phrase in phrases {
                var end = count
                let said = phrase.split(separator: " ").allSatisfy { word in
                    while end < words.count, SpokenWords.withoutFillers(words[end]).isEmpty { end += 1 }
                    defer { end += 1 }
                    return end < words.count && words[end] == word
                }
                if said { count = end; return true }
            }
            return false
        }
        var marked: Bool { spoken.mark(after: count).map(",:.".contains) == true }
        // "Note to self comma call back" leaves a comma in front.
        var note: VoiceNote { VoiceNote(text: String(spoken.after(count).drop { $0 == "," || $0.isWhitespace })) }
        if take(atStart) { return marked ? note : VoiceNote(text: nil) }
        while take(leadIns) {}
        let led = count > 0
        if take(plain) {
            let hyphen = spoken.hyphen(after: count)
            // "Add a note to my self-review".
            if led, hyphen, words[count - 2] == "my" { return nil }
            let joined = hyphen ? compounds : spoken.mark(after: count)?.isWhitespace == true ? neverStarts : []
            if count < words.count, joined.contains(words[count]) { return hyphen ? nil : VoiceNote(text: nil) }
            return note
        }
        return take(misheard + atStart) && marked ? note : nil
    }

    private static let leadIns = ["okay", "ok", "so", "and", "also", "oh", "well", "alright", "all right", "hey", "just", "a", "another", "new",
                                  "quick", "can you", "could you", "let me", "i want to", "i need to", "make", "take", "add", "leave", "write",
                                  "create", "save", "put", "actually", "right", "yeah", "yes", "then", "but", "1 more", "this is", "here's",
                                  "let's", "i'd like to", "i have to", "me", "mhm", "claude"]
    // Number words are digits here, so "two" is "2".
    private static let plain = phrases(["note", "notes"], ["to", "too", "2"], ["self", "myself", "my self"])
    /// These could also start an ordinary request, so they need a comma, colon or full stop behind them.
    private static let misheard = phrases(["no", "not", "node", "noted", "know", "now"], ["to", "too", "2"], ["self"])
        + phrases(["note", "notes"], ["for", "4"], ["self", "myself", "my self"]) + ["note self"]
    /// The same, but at the very start and without a mark, Ten4 asks what was meant.
    private static let atStart = ["note to sell", "note to cell", "note to itself", "note toself", "notes itself"]

    private static func phrases(_ notes: [String], _ to: [String], _ selves: [String]) -> [String] {
        notes.flatMap { note in to.flatMap { to in selves.map { "\(note) \(to) \($0)" } } }
    }

    /// "Note to self-service users" is about self-service. Any other hyphen may just be how a note was heard:
    /// "note to self-order more cable".
    private static let compounds = neverStarts.union(["service", "serve", "storage", "checkout", "care", "improvement"])
    /// Notes rarely start with these, so Ten4 asks about "note to self employed people".
    private static let neverStarts: Set<String> = ["employed", "employment", "esteem", "defense", "defence", "driving", "hosted",
                                                   "assessment", "taught"]

    /// For notes still waiting from an earlier run.
    static func launched(_ config: Config) {
        guard !config.notesVault.isEmpty else { return }
        Task.detached { await VoiceNotes.shared.retry(vault: config.notesVault) }
    }

    func run(_ context: CommandContext) async -> CommandReply {
        guard !context.config.notesVault.isEmpty else { return await .notSetUp("Voice notes are", context) }
        guard let text = text.map(VoiceNotes.clean) else {
            await context.hold(context.request)
            return CommandReply(message: "Did you mean “note to self”? Nothing was saved or sent. Your words are in Copy last result.", failed: true)
        }
        // "Make a note to self, please" has no note in it either.
        guard !SpokenWords.withoutFillers(text).isEmpty else {
            return CommandReply(message: "There was nothing to save. Say “note to self” and the note in one go.", failed: true)
        }
        // Saving it is a promise to add it, now or later, so this is the last moment to cancel.
        guard context.job.commit() else { return CommandReply() }
        let result = await VoiceNotes.shared.add(text, said: context.said, vault: context.config.notesVault)
        if !result.saved { await context.hold(context.request) }
        return CommandReply(message: Self.message(result), failed: !result.saved || result.problem != nil)
    }

    static func message(_ result: VoiceNotes.Result) -> String {
        func count(_ n: Int) -> String { n == 1 ? "1 earlier note" : "\(n) earlier notes" }
        guard result.saved else { return "Ten4 couldn't save the note, so nothing was added. Your words are in Copy last result." }
        if result.problem == .slow { return "Note kept and still being added. \(NoteProblem.slow.rawValue)" }
        if let problem = result.problem {
            return "Note kept, but not added yet. \(problem.rawValue) Ten4 tries again with your next note and when it starts."
        }
        var message = result.earlier > 0 ? "Noted, with \(count(result.earlier))." : "Noted."
        if result.waiting > 0 { message += " Still waiting: \(count(result.waiting)). \(result.waitingFor?.rawValue ?? "")" }
        return message
    }
}
