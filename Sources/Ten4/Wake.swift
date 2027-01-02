import Foundation

enum Wake {
    /// "Hey Claude, …" (plus how Parakeet tends to hear it: "hate Claude", "hey cloud", "okay Claude"; Ultra: "hey Clark")
    /// → the request after the wake phrase. nil if the dictation doesn't start with it.
    private static let wakeRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:hi|okay|ok|yo)[\s,.!]+claude|(?:hey|hay|hate|heh)[\s,.!]+(?:claude|cloud|clawed|claud|clod|clyde|clock|cloak|cload|claw|claws|clark|claro))\b[\s,.!?:;-]*(.*)$"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])

    static func wakeRequest(_ text: String) -> String? {
        let ns = text as NSString
        guard let m = wakeRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let cancelRegex = try! NSRegularExpression(
        pattern: #"^(?:stop|cancel|never ?mind|forget it|abort)\b[\s.!?,:;-]*(?:that|it|this)?[\s.!?,:;-]*(?:please)?[\s.!?,:;-]*$"#, options: .caseInsensitive)

    static func isCancel(_ request: String) -> Bool {
        cancelRegex.firstMatch(in: request, range: NSRange(location: 0, length: (request as NSString).length)) != nil
    }

}
