import Foundation

/// "Tell Atlas …": hands a message to an Orca bot named in the config's `bots`, after a preview and Send.
struct BotMessage: VoiceCommand {
    static let kind = "bot message"
    /// Orca tells the bot to answer by mail, which can't reach Ten4, so every message ends with this.
    static let lastLine = "Sent by voice from Ten4. Answer in this chat; a mail reply cannot be delivered."

    /// The bot's name in Orca. nil when nothing may be sent, and `problem` says why.
    let bot: String?
    let message: String
    var problem: String?
    var exact: Bool { bot != nil }

    // MARK: Who it is for

    private struct Name {
        let words: [String]
        let spoken: String
        let bot: String
    }

    static func match(_ spoken: SpokenWords, config: Config) -> BotMessage? {
        guard let verb = spoken.words.first, ["tell", "ask", "message"].contains(verb) else { return nil }
        let names = config.bots
            .map { Name(words: SpokenWords.key($0.key), spoken: $0.key, bot: $0.value.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.words.allSatisfy(reserved.contains) }
            .sorted { $0.spoken < $1.spoken }
        guard !names.isEmpty else { return nil }
        // "Tell bot Atlas …" works too. "Bot" alone names nobody: "ask bot owners to reply" is for Claude.
        return find(spoken, from: 1, names) ?? (spoken.words.dropFirst().first == "bot" ? find(spoken, from: 2, names) : nil)
    }

    private static func find(_ spoken: SpokenWords, from start: Int, _ names: [Name]) -> BotMessage? {
        func stop(_ problem: String) -> BotMessage { BotMessage(bot: nil, message: "", problem: problem + " Nothing sent.") }
        func ask(_ meant: [Name]) -> BotMessage {
            var choices = [String]()
            for name in meant.map({ say($0, names) }) where !choices.contains(name) { choices.append(name) }
            return stop("Did you mean \(choices.prefix(3).joined(separator: " or "))?")
        }
        // What the first word, the first two words and so on amount to. A number can take several: "twenty two".
        let heard = spoken.words.dropFirst(start)
        let longest = min(heard.count, (names.map(\.words.count).max() ?? 0) + 4)
        let readings = (0...longest).map { spoken.key(start..<start + $0) }

        // The longest name wins: "Atlas Two" before "Atlas".
        guard let (found, count) = names.compactMap({ name in readings.lastIndex(of: name.words).map { (name, $0) } }).max(by: { $0.1 < $1.1 }) else {
            if let name = near(readings, names) { return ask([name]) }
            // "Atlas three", with only an Atlas One and an Atlas Two.
            let numbered = names.filter { name in
                guard name.words.count > 1, isNumber(name.words.last!), !name.words.dropLast().allSatisfy(reserved.contains) else { return false }
                return readings.contains { $0.count == name.words.count && $0.dropLast() == name.words.dropLast() && isNumber($0.last!) }
            }
            return numbered.isEmpty ? nil : ask(numbered)
        }
        let message = spoken.after(start + count)
        if ["' ", "’ "].contains(where: message.hasPrefix) { return nil } // "tell Atlas' owner"
        // "Tell Atlas-related people". Anything else after a hyphen is a message: the preview still asks.
        if spoken.hyphen(after: start + count), compounds.contains(spoken.words[start + count]) { return nil }
        let longer = names.filter { $0.words.count > found.words.count && $0.words.starts(with: found.words) }
        // "Atlas Prim" is a slip for "Atlas Prime", not a message to Atlas.
        if let name = near(readings, longer) { return ask([name]) }
        // "Atlas 230 people" could be Atlas Two and thirty people.
        if let next = heard.dropFirst(count).first.flatMap({ Int($0) }), next >= 100 {
            let unclear = longer.filter { $0.words == found.words + [String(next / 100)] }
            if !unclear.isEmpty { return ask([found] + unclear) }
        }
        if names.contains(where: { $0.words == found.words && $0.bot.lowercased() != found.bot.lowercased() }) {
            return stop("“\(found.spoken)” is the name of more than one bot in Ten4's config.")
        }
        guard !found.bot.isEmpty, found.bot.count <= 64, !found.bot.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains) else {
            return stop("Ten4's config has no usable Orca name for “\(found.spoken)”.")
        }
        guard message.contains(where: { $0.isLetter || $0.isNumber }) else { return stop("Say what to tell \(found.bot).") }
        return BotMessage(bot: found.bot, message: message)
    }

    private static func isNumber(_ word: String) -> Bool { word.allSatisfy(\.isNumber) }

    /// What to call a bot: its Orca name if that can be spoken, otherwise the configured name.
    private static func say(_ name: Name, _ names: [Name]) -> String {
        names.contains { $0.bot == name.bot && $0.spoken.lowercased() == name.bot.lowercased() } ? name.bot : name.spoken
    }

    // MARK: Near misses

    /// The configured name that was probably meant, when what was heard is only a letter or two away.
    private static func near(_ readings: [[String]], _ names: [Name]) -> Name? {
        names.compactMap { name in readings.compactMap { slips($0, name.words) }.min().map { (name, $0) } }
            .min { ($0.1, $1.0.words.count) < ($1.1, $0.0.words.count) }?.0 // then the longer name
    }

    /// How many letters differ. nil = none, too many, or the words are everyday ones.
    private static func slips(_ heard: [String], _ name: [String]) -> Int? {
        func odd(_ word: String) -> Bool { !everyday.contains(word) && !word.contains("'") }
        if heard.count == name.count {
            var total = 0
            for (a, b) in zip(heard, name) where a != b {
                let letters = a == "too" && b == "2" ? 1 : distance(a, b)
                guard letters <= allowed(a, b) && odd(a) || a == "too" && b == "2" else { return nil }
                total += letters
            }
            return (1...2).contains(total) ? total : nil
        }
        // One word heard as two, or two as one: "moon light", "backroom".
        guard abs(heard.count - name.count) == 1, heard.allSatisfy(odd) else { return nil }
        let joined = heard.joined(), whole = name.joined(), total = distance(joined, whole)
        return total == 0 || (total == 1 && min(joined.count, whole.count) >= 7) ? total + 1 : nil
    }

    /// Short words are one letter away from too many others ("Sam", "Pam"), so those have to be exact.
    private static func allowed(_ a: String, _ b: String) -> Int {
        switch min(a.count, b.count) {
        case ..<4: return 0
        case ..<7: return 1
        default: return 2
        }
    }

    /// Letters added, dropped, changed or swapped with their neighbour.
    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var rows = [Array(0...b.count)]
        for i in 0..<a.count {
            var row = [i + 1]
            for j in 0..<b.count {
                var best = min(rows[i][j] + (a[i] == b[j] ? 0 : 1), rows[i][j + 1] + 1, row[j] + 1)
                if i > 0, j > 0, a[i] == b[j - 1], a[i - 1] == b[j] { best = min(best, rows[i - 1][j - 1] + 1) }
                row.append(best)
            }
            rows.append(row)
        }
        return rows[a.count][b.count]
    }

    private static func list(_ words: String) -> Set<String> { Set(words.split(whereSeparator: \.isWhitespace).map(String.init)) }

    /// Words that can't name a bot, because "tell me …" and "ask about …" are for Claude.
    static let reserved = list("""
        i me us you him her them it myself yourself everyone everybody someone somebody anyone anybody nobody claude
        a an the this that these those my your his our their its who what when where which why how if whether
        about for to from with of on in and or but not
        """)

    /// Words that often follow "tell", "ask" or "message", so they are never taken for a misheard name.
    /// A bot can still have one of them as its name.
    private static let everyday = reserved.union(list("""
        people person folks guys team teams staff boss manager doctor nurse teacher coach landlord tenant neighbor neighbour
        customer customers client clients driver lawyer accountant dentist plumber electrician contractor mechanic babysitter
        reception security management headquarters support sales office school family friend friends partner roommate
        mom mum mommy mama mother dad daddy papa father parents sister brother aunt uncle cousin grandma grandpa son daughter
        wife husband baby kid kids child children boy boys girl girls men man women woman
        all both each every any some one two other others another more again first last next now then there here
        just please also maybe only even always never instead away around out over back home late later after before
        story stories tale tales joke jokes lie lies truth time times question questions permission help advice directions
        history board boards box format queue thread threads body text texts group chat bot received siri alexa google cortana
        """))

    /// What makes "Atlas-related" one word.
    private static let compounds = list("""
        related based style styled like type typed specific only wide level owned run made powered led driven managed hosted
        free friendly compatible enabled side facing user users owner owners team teams fan fans loving heavy inspired
        """)

    // MARK: Sending

    func run(_ context: CommandContext) async -> CommandReply {
        guard let bot else {
            await context.hold(context.request)
            return CommandReply(message: (problem ?? "Nothing sent.") + " Your words are in Copy last result.", failed: true)
        }
        func kept(_ reason: String) async -> CommandReply {
            await context.hold(message)
            return CommandReply(message: reason + " Your message is in Copy last result.", failed: true)
        }
        guard let orca = Orca.find(context.config.orcaPath) else { return await kept("Cannot find the Orca command. Nothing sent.") }
        let text = message + "\n\n" + Self.lastLine
        let choice = await context.confirm(context.job, text, Review(title: "To: \(bot)", action: "Send", label: "Message to \(bot)"))
        let cancelled = "Cancelled. Nothing sent."
        guard !context.job.cancelled, choice != .cancel else { return await kept(cancelled) }
        if choice == .copy {
            let copied = await context.copy(message)
            return CommandReply(message: copied ? "Copied. Nothing sent." : Delivery.failed.rawValue, failed: !copied)
        }
        // From here "stop" is too late. Once only: a message that may have arrived is never sent again by Ten4.
        guard context.job.commit() else { return await kept(cancelled) }
        let answer = await Orca.launch(orca, Orca.arguments(bot: bot, subject: Self.subject(message)), text)
        switch Orca.outcome(answer) {
        case .sent: return CommandReply(message: "Sent to \(bot). Its answer will be in \(bot)'s chat in Orca.")
        case .unsure: return await kept("Could not confirm. Check \(bot)'s chat in Orca before sending again.")
        case .noSuchBot: return await kept("Orca has no bot called \(bot). Nothing sent.")
        case .paused: return await kept("\(bot) is paused in Orca. Nothing sent.")
        case .botsOff: return await kept("Bots are turned off in Orca. Nothing sent.")
        case .notRunning: return await kept("Orca isn't running. Nothing sent.")
        case .unreachable: return await kept("Could not reach Orca. Nothing sent.")
        case .notStarted: return await kept("Could not start the Orca command. Nothing sent.")
        }
    }

    /// The first words of the message, on one line. Never starts with a dash, which Orca would read as an option.
    static func subject(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isWhitespace).joined(separator: " ").drop { $0 == "-" || $0 == " " }
        guard line.count > 60 else { return String(line) }
        let start = line.prefix(61)
        return (start.lastIndex(of: " ").map { start[..<$0] } ?? start.prefix(60)) + "…"
    }
}
