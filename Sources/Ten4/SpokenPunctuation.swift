import Foundation

/// "bring a jacket comma it's cold" → "bring a jacket, it's cold".
/// Parakeet already punctuates on its own, so each rule also swallows the punctuation it put
/// around the spoken word. No "new line": a pasted line break runs the command in a shell.
enum SpokenPunctuation {
    private static let rules: [(NSRegularExpression, String)] = [
        (#"question mark"#, "?"),
        (#"exclamation (?:mark|point)"#, "!"),
        (#"full stop"#, "."),
        (#"comma"#, ","),
        // Only at the end of a sentence, so "a trial period of 30 days" survives.
        (#"period(?=[.!?,]?\s*(?:$|(?-i:[A-Z])))"#, "."),
    ].map { word, mark in
        // Not after "a"/"the": "use a comma here" is talking about the word.
        let notNamed = #"(?<!\ba)(?<!\bthe)(?<!\ba )(?<!\bthe )"#
        return (try! NSRegularExpression(pattern: notNamed + #"[\s,.]*\b"# + word + #"\b[,.!?]?"#, options: .caseInsensitive), mark)
    }

    /// Marks we insert carry this prefix until clean-up, so spacing and capitals are fixed
    /// only around them, never inside "$1,250", "192.0.2.10" or "iCloud".
    private static let tag = "\u{1}"
    private static let spaceAfter = try! NSRegularExpression(pattern: #"\x{1}([,.!?])(?=[A-Za-z0-9])"#)
    private static let sentenceStart = try! NSRegularExpression(pattern: #"\x{1}([.!?]\s+)([a-z])"#)

    static func apply(_ text: String) -> String {
        var out = text
        for (regex, mark) in rules {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length),
                                                 withTemplate: NSRegularExpression.escapedTemplate(for: tag + mark))
        }
        guard out.contains(tag) else { return text }
        out = spaceAfter.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length),
                                                  withTemplate: tag + "$1 ")
        // Capitalize the first letter after a sentence-ending mark.
        let ns = out as NSString
        var result = ""
        var last = 0
        for m in sentenceStart.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range(at: 2).location - last))
            result += ns.substring(with: m.range(at: 2)).uppercased()
            last = m.range(at: 2).location + m.range(at: 2).length
        }
        return (result + ns.substring(from: last)).replacingOccurrences(of: tag, with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}
