/// "Tell Atlas …", for a name in the config's `bots`. Not set up yet.
struct BotMessage: VoiceCommand {
    static let kind = "bot message"
    /// The bot's name from the config. nil when "tell bot …" names none of them.
    let bot: String?
    let message: String

    /// Everyday words that follow "tell" or "ask", so they can't name a bot.
    static let reserved: Set<String> = ["me", "us", "you", "him", "her", "them", "it", "everyone", "everybody", "someone", "claude"]

    static func match(_ spoken: SpokenWords, config: Config) -> BotMessage? {
        guard let verb = spoken.words.first, ["tell", "ask", "message"].contains(verb) else { return nil }
        let explicit = spoken.words.dropFirst().first == "bot"
        let start = explicit ? 2 : 1
        let names = config.bots.map { (words: SpokenWords.name($0.key, config: config), bot: $0.value) }
            .filter { !$0.words.isEmpty && !($0.words.count == 1 && reserved.contains($0.words[0])) }
            .sorted { $0.words.count > $1.words.count } // "Atlas Two" before "Atlas"
        if let found = names.first(where: { spoken.words.dropFirst(start).starts(with: $0.words) }) {
            return BotMessage(bot: found.bot, message: spoken.after(start + found.words.count))
        }
        return explicit ? BotMessage(bot: nil, message: spoken.after(2)) : nil
    }

    func run(_ context: CommandContext) async -> CommandReply {
        await .notSetUp("Bot messages are", context)
    }
}
