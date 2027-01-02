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
        guard let start = spoken.past(verb: ["tell", "ask", "message"]) else { return nil }
        let names = config.bots
            .map { Name(words: SpokenWords.key($0.key), spoken: $0.key, bot: $0.value.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.words.allSatisfy(reserved.contains) }
            .sorted { $0.spoken < $1.spoken }
        guard !names.isEmpty else { return nil }
        // "Tell bot Atlas …" works too. "Bot" alone names nobody: "ask bot owners to reply" is for Claude.
        return find(spoken, from: start, names) ?? (spoken.words.dropFirst(start).first == "bot" ? find(spoken, from: start + 1, names) : nil)
    }

    private static func find(_ spoken: SpokenWords, from start: Int, _ names: [Name]) -> BotMessage? {
        func stop(_ problem: String) -> BotMessage { BotMessage(bot: nil, message: "", problem: problem + " Nothing sent.") }
        func ask(_ meant: [Name]) -> BotMessage {
            var choices = [String]()
            for name in meant.map({ say($0, names) }) where !choices.contains(name) { choices.append(name) }
            return stop("Did you mean \(choices.prefix(3).joined(separator: " or "))?")
        }
        /// "Tell Atlas-related people", "ask Atlas-2-style bots" and "tell Atlas' owner" aren't addressed to Atlas.
        /// Anything else after a hyphen is a message: the preview still asks.
        func ordinary(_ end: Int) -> Bool {
            var next = end
            while spoken.hyphen(after: next) {
                if compounds.contains(spoken.words[next]) { return true }
                next += 1
            }
            return ["' ", "’ "].contains(where: spoken.rest(end).hasPrefix)
        }
        // What the first word, the first two words and so on amount to. A number can take several: "twenty two".
        let readings = spoken.nameEnds(from: start).prefix((names.map(\.words.count).max() ?? 0) + 4).map { (end: $0, words: spoken.key(start..<$0)) }
        let heard = readings.map(\.words)

        // The longest name wins: "Atlas Two" before "Atlas".
        let fits = names.compactMap { name in readings.last { $0.words == name.words }.map { (name: name, end: $0.end) } }
        guard let shortest = fits.map(\.end).min(), let longest = fits.map(\.end).max() else {
            if let name = near(heard, names) { return ask([name]) }
            // Only part of a name: "Atlas won" with an Atlas One and an Atlas Two. One everyday word isn't enough,
            // but all words except the last are: "Back Room three" with a Back Room 1 and a Back Room 2.
            let parts = readings.filter { !ordinary($0.end) }.map(\.words)
            let partial = names.filter { name in
                parts.contains { part in
                    guard part.count == 1 else { return part.count > 1 && part == Array(name.words.dropLast()) }
                    return part[0] == name.words[0] && !everyday.union(small).contains(part[0]) && !isNumber(part[0])
                }
            }
            return partial.isEmpty ? nil : ask(partial)
        }
        if ordinary(longest) { return nil }
        // "Atlas two-factor" is for Atlas, not Atlas Two: a longer name can't end inside a hyphenated word.
        let (found, end) = fits.filter { $0.end == shortest || !spoken.hyphen(after: $0.end) }.max { $0.end < $1.end }!
        let message = spoken.after(end)
        let longer = names.filter { $0.words.count > found.words.count && $0.words.starts(with: found.words) }
        // "Atlas Prim" is a slip for "Atlas Prime", not a message to Atlas.
        if let name = near(heard, longer) { return ask([name]) }
        // "Atlas 230 people" could be Atlas Two and thirty people.
        if readings.contains(where: { $0.end == end + 1 }), let next = Int(spoken.words[end]), next >= 100 {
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
        let said = heard.joined(), whole = name.joined()
        if said == whole + "s", !whole.hasSuffix("s") { return nil } // "ask readers", with a bot called Reader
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
        let total = distance(said, whole)
        return total == 0 || (total == 1 && min(said.count, whole.count) >= 7) ? total + 1 : nil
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
        related based style styled like type typed specific only wide level owned run made powered led driven managed hosted trained themed
        free friendly compatible enabled side facing user users owner owners team teams fan fans loving heavy inspired
        """)

    /// The first word of an entry such as "at last" says nothing on its own: "ask at the desk".
    private static let small = list("at by as so no yes up down off")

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
