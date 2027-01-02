/// "Scratch that", alone. Not set up yet. Matched already because Claude has tools and would guess what to
/// remove, and could be sent a highlight along with it.
struct ScratchThat: VoiceCommand {
    static let kind = "scratch"

    static func match(_ spoken: SpokenWords) -> ScratchThat? {
        [["scratch", "that"], ["scratch", "that", "please"]].contains(spoken.words) ? ScratchThat() : nil
    }

    func run(_ context: CommandContext) async -> CommandReply {
        await .notSetUp("“Scratch that” is", context)
    }
}
