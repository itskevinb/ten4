import Foundation

/// "So, um, the plan" → "So the plan". Drops filler sounds from local dictation.
///
/// Runs on the transcript after word fixes and before spoken numbers and punctuation, so "twenty, uh, five"
/// still becomes 25 and a spoken "comma" next to a filler survives as the comma the speaker asked for.
/// Only the pasted dictation goes through it: a "Hey Claude" request and a Claude polish see the words as heard.
///
/// Rules (Windows/Core/Fillers.cs is a port; keep the two in step, test-phrases/fillers.tsv checks both):
/// - Whole words, any case, stretched ("ummm", "uhhh") or stuttered ("u-um"). "r" doesn't stretch, so "to err" stays.
/// - Left alone: a word in capitals ("ER"), one right after a number ("5 mm", "20 Ah"), and anything touching
///   quotes, a hyphen, a slash or a dot inside a word ("uh-huh", "\"um\"", "file.um").
/// - A comma after a filler goes with it, as does a comma before one that ends a phrase ("so, um, the plan" →
///   "so the plan", "Okay, um let's go" → "Okay, let's go"). A full stop or question mark after it moves to the
///   word before, unless the filler opened a sentence. "Um, let's go" → "Let's go".
enum Fillers {
    static let defaults = ["um", "uh", "er", "erm", "ah", "hm", "hmm", "mm", "mhm"]

    private static let lettersOnly = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let blank = CharacterSet(charactersIn: " \t")

    /// One filler as a pattern: each ASCII letter in both cases and stretchable (but "r"), spaces as any run
    /// of spaces, anything else literal; preceded by optional stutters made of its leading letters ("u-", "e-r-").
    static func pattern(_ word: String) -> String? {
        let w = word.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return nil }
        var pieces: [String] = []
        for ch in w.unicodeScalars {
            if lettersOnly.contains(ch) {
                let lo = String(ch).lowercased(), up = String(ch).uppercased()
                pieces.append("[\(lo)\(up)]" + (lo == "r" ? "" : "+"))
            } else if ch == " " || ch == "\t" {
                pieces.append("[ \\t]+")
            } else {
                pieces.append(NSRegularExpression.escapedPattern(for: String(ch)))
            }
        }
        let leading = w.unicodeScalars.prefix { lettersOnly.contains($0) }.count
        let prefixes = (0..<min(leading, pieces.count - 1)).reversed().map { pieces[...$0].joined() }
        let stutter = prefixes.isEmpty ? "" : "(?:(?:" + prefixes.joined(separator: "|") + ")-)*"
        return stutter + pieces.joined()
    }

    private static var cache: (key: [String], regex: NSRegularExpression?) = ([], nil)
    private static let cacheLock = NSLock()

    private static func regex(_ words: [String]) -> NSRegularExpression? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if cache.key == words, cache.regex != nil { return cache.regex }
        // Longest first, so "erm" is tried before "er".
        let alts = words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
            .compactMap(pattern)
        guard !alts.isEmpty else { return nil }
        let before = #"(?<![\w'’‘"“`/\\@#-])(?<!\w\.)(?<!\d[ \t])"#
        let after = #"(?![\w'’"”`/\\@#-])(?!\.\w)"#
        let soft = #"((?:[ \t]*(?:,|…|\.{2,}|—|–|-(?=[ \t]|$)))*)"#
        let full = #"(,)?[ \t]*"# + before + "((?:" + alts.joined(separator: "|") + "))" + after + soft + #"([ \t]*[.!?]+)?[ \t]*"#
        let r = try? NSRegularExpression(pattern: full)
        cache = (words, r)
        return r
    }

    static func apply(_ text: String, words: [String] = defaults) -> String {
        guard let regex = regex(words) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = ""
        var capNext = false
        var last = 0
        var changed = false

        func add(_ segment: String) {
            guard !segment.isEmpty else { return }
            var s = segment
            if capNext {
                capNext = false
                // Capitalise "let's", not "iPhone".
                let word = s.prefix { !$0.isWhitespace }
                if let first = s.unicodeScalars.first, ("a"..."z").contains(first),
                   !word.unicodeScalars.contains(where: { ("A"..."Z").contains($0) }) {
                    s = String(first).uppercased() + String(s.unicodeScalars.dropFirst())
                }
            }
            out += s
        }

        for m in matches {
            add(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
            let filler = ns.substring(with: m.range(at: 2))
            let letters = filler.unicodeScalars.filter { lettersOnly.contains($0) }
            if letters.count >= 2, !letters.contains(where: { ("a"..."z").contains($0) }) {
                add(ns.substring(with: m.range))  // "ER": an acronym, not a filler
                continue
            }
            changed = true
            let hasPre = m.range(at: 1).location != NSNotFound
            let soft = m.range(at: 3).length > 0
            let hard = m.range(at: 4).location != NSNotFound
                ? ns.substring(with: m.range(at: 4)).trimmingCharacters(in: blank) : nil
            let restEmpty = ns.substring(from: last).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let left = out.trimmingCharacters(in: blank)
            let atStart = left.isEmpty || ".!?\n".contains(left.last!)

            var punct = ""
            if hasPre && !(soft || hard != nil || restEmpty) { punct = "," }
            if let hard, !atStart { punct = hard }
            if !punct.isEmpty {
                while let c = out.last, c == " " || c == "\t" { out.removeLast() }
                out += punct
            }
            if atStart, let f = filler.unicodeScalars.first, ("A"..."Z").contains(f) { capNext = true }
            if !restEmpty, let c = out.last, c != " ", c != "\t", c != "\n" { out += " " }
        }
        add(ns.substring(from: last))
        return changed ? out.trimmingCharacters(in: blank) : text
    }
}

enum Dictation {
    /// A word-fixed transcript → the text a dictation pastes. `fillers` nil keeps them.
    static func text(_ heard: String, fillers: [String]?) -> String {
        SpokenPunctuation.apply(SpokenNumbers.apply(fillers.map { Fillers.apply(heard, words: $0) } ?? heard))
    }
}
