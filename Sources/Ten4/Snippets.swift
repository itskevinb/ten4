import Foundation

/// "Insert the office address": pastes saved text. The whole sentence must be the verb and a saved name.
struct Snippet: VoiceCommand {
    static let kind = "snippet"
    static let pastes = true

    let name: String
    let text: String?
    /// Why nothing can be inserted. Never a guess between names.
    var problem: String?
    var exact = true

    // MARK: Which one

    static func match(_ spoken: SpokenWords, config: Config) -> Snippet? {
        guard let at = spoken.past(verb: ["insert", "paste"]), !spoken.cut else { return nil }
        var end = spoken.words.count
        var found = saved(spoken, at, end, config)
        // "please" is politeness, unless a name ends with it.
        if found.isEmpty, end > at, spoken.words.last == "please" {
            end -= 1
            found = saved(spoken, at, end, config)
        }
        let missing = found.isEmpty ? unknown(spoken, at, end) : nil
        if config.badSnippets == true, let name = found.first?.key ?? missing?.name {
            return Snippet(name: name, text: nil, problem: "Snippets are off because config.json has one that can't be used. Fix it there, then choose Reload config in the menu.")
        }
        guard let first = found.first else { return missing }
        if found.count > 1 { return Snippet(name: first.key, text: nil, problem: "More than one snippet is called “\(first.key)”. Rename one in Ten4's settings.") }
        if let problem = textProblem(first.value) { return Snippet(name: first.key, text: nil, problem: "The snippet “\(first.key)” \(problem).") }
        return Snippet(name: first.key, text: first.value)
    }

    /// Where the name starts, after an optional "the" or "my".
    private static func start(_ words: [String], _ index: Int) -> Int {
        index < words.count && ["the", "my"].contains(words[index]) ? index + 1 : index
    }

    /// Snippets whose name is exactly what was said, with or without the word "snippet" in front.
    private static func saved(_ spoken: SpokenWords, _ at: Int, _ end: Int, _ config: Config) -> [(key: String, value: String)] {
        let first = start(spoken.words, at)
        var said = [first]
        if first < end, spoken.words[first] == "snippet" { said.append(start(spoken.words, first + 1)) }
        let names = said.filter { $0 < end }.map { spoken.key($0..<end) }
        guard !names.isEmpty else { return [] }
        return config.snippets.filter { names.contains(key($0.key)) }.sorted { $0.key < $1.key }
    }

    /// "Insert snippet X" says that there is no X. "Paste the snippet into a document" is an ordinary request.
    private static func unknown(_ spoken: SpokenWords, _ at: Int, _ end: Int) -> Snippet? {
        let first = start(spoken.words, at)
        guard first < end, spoken.words[first] == "snippet" else { return nil }
        let name = spoken.words[min(start(spoken.words, first + 1), end)..<end]
        guard !name.isEmpty else { return Snippet(name: "", text: nil, problem: "Say which snippet to insert.", exact: false) }
        guard name.count <= 4, everyday.isDisjoint(with: name) else { return nil }
        let said = name.joined(separator: " ")
        return Snippet(name: said, text: nil, problem: "There is no snippet called “\(said)”.", exact: false)
    }

    private static let everyday: Set<String> = [
        "into", "in", "to", "on", "onto", "at", "from", "of", "for", "with", "without", "as", "by", "about", "above", "below", "under",
        "after", "before", "between", "inside", "here", "there", "this", "that", "these", "those", "and", "or", "then", "again", "twice", "now",
    ]

    private static func key(_ name: String) -> [String] {
        let words = SpokenWords.key(name)
        return Array(words[start(words, 0)...])
    }

    // MARK: Pasting

    func run(_ context: CommandContext) async -> CommandReply {
        guard let text else { return CommandReply(message: problem, failed: true) }
        let held = { (reason: String) in
            CommandReply(message: "“\(name)” has line breaks or control characters, and \(reason). Use Copy last result.", failed: true)
        }
        if let reason = Self.risk(text, context) {
            await context.hold(text)
            return held(reason)
        }
        let delivery = await context.paste(text)
        if delivery != .attempted, Self.canRun(text), await context.webTerminal() { return held("this field may be a terminal that runs them as commands") }
        return CommandReply(message: delivery == .attempted ? nil : delivery.rawValue, failed: delivery != .attempted, delivery: delivery)
    }

    /// Line breaks and control characters act as key presses in a shell.
    static func canRun(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: CharacterSet.newlines.union(.controlCharacters).contains)
    }

    /// Why such text can't be pasted here. Whether the field is a web terminal is only asked when it is about to be pasted.
    private static func risk(_ text: String, _ context: CommandContext) -> String? {
        guard canRun(text) else { return nil }
        let apps = [context.target.bundleID, context.target.helperBundleID].compactMap { $0?.lowercased() }
        let profiles = context.config.profiles.filter { apps.contains($0.key.lowercased()) }.compactMap { Profile(rawValue: $0.value) }
        let shell = apps.contains { app in terminals.contains { app == $0 || app.hasPrefix($0 + ".") } }
        if shell || profiles.contains(where: { [.terminal, .technical].contains($0) }) { return "this app can run them as commands" }
        return context.target.control == nil ? "Ten4 can't tell which field has the cursor" : nil
    }

    /// Terminals, and editors with a terminal inside that looks the same from outside. Each entry also covers the
    /// identifiers under it ("dev.warp" covers "dev.warp.Warp-Stable"). Lowercase.
    private static let terminals = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty",
        "com.github.wez.wezterm", "dev.warp", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio", "dev.commandline.waveterm",
        "com.termius-dmg.mac", "com.termius.mac", "com.cmuxterm.app", "com.lemonmojo.royaltsx.app", "com.vandyke.securecrt",
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.visualstudio.code.oss", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf", "com.trae", "dev.kiro", "co.posit.positron", "com.rstudio", "com.google.antigravity", "com.voideditor.void",
        "com.jetbrains", "com.google.android.studio", "dev.zed", "io.lapce", "com.panic.nova", "org.gnu.emacs", "org.vim.macvim",
        "com.stablyai.orca",
    ]

    // MARK: Saving

    /// Names and texts together, in UTF-8. Escaping can double that in a request, and the web server takes 1 MiB.
    static let maxBytes = 400_000

    private static func textProblem(_ text: String) -> String? {
        if text.isEmpty { return "is empty" }
        if text.count > 10_000 { return "is longer than 10,000 characters" }
        let bad = text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && !"\n\t".unicodeScalars.contains($0) }
        return bad ? "has characters that can't be pasted safely" : nil
    }

    /// What's wrong with these snippets. nil = fine.
    static func problem(in config: Config) -> String? {
        guard config.snippets.count <= 100 else { return "snippets: max 100" }
        guard config.snippets.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= maxBytes else { return "snippets: max 400 KB together" }
        var names = Set<[String]>()
        for (name, text) in config.snippets.sorted(by: { $0.key < $1.key }) {
            let words = key(name)
            guard name.count < 100, !name.contains(where: \.isNewline), !words.isEmpty else {
                return "snippet names need a word you can say, on one line, under 100 characters"
            }
            guard words[0] != "snippet" else { return "a snippet name can't start with “snippet”" }
            guard names.insert(words).inserted else { return "“\(name)” sounds the same as another snippet" }
            if let problem = textProblem(text) { return "“\(name)” \(problem)" }
        }
        return nil
    }

    /// Two names that differ only in how an accent is stored become one when Swift reads them, and a text would be lost.
    static func repeatsName(_ json: Data) -> Bool {
        guard let file = (try? JSONSerialization.jsonObject(with: json)) as? NSDictionary,
              let names = (file["snippets"] as? NSDictionary)?.allKeys as? [String] else { return false }
        return Set(names).count < names.count
    }
}
