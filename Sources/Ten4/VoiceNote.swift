/// "Note to self, …". Not set up yet.
struct VoiceNote: VoiceCommand {
    static let kind = "note"
    /// The note, as spoken. Empty when only "note to self" was said.
    let text: String

    static func match(_ spoken: SpokenWords) -> VoiceNote? {
        spoken.words.starts(with: ["note", "to", "self"]) ? VoiceNote(text: spoken.after(3)) : nil
    }

    /// For notes still waiting from an earlier run.
    static func launched(_ config: Config) {}

    func run(_ context: CommandContext) async -> CommandReply {
        await .notSetUp("Voice notes are", context)
    }
}
