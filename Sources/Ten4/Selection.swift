import AppKit

enum Highlight {
    case unsupported, empty, selected(Selection)
}

struct Selection {
    static let maxLength = 20_000
    let text: String
    let range: NSRange?
    var copied = false
    var tooLong: Bool { text.count > Self.maxLength }

    static func classify(status: AXError, text: String?, range: NSRange?) -> Highlight {
        if range?.length == 0 || text == "" { return .empty }
        if status == .attributeUnsupported { return .unsupported }
        guard status == .success, let text else { return .empty }
        return .selected(Self(text: text, range: range))
    }

    static func snapshot(_ control: ElementID?) -> Highlight {
        guard let control else { return .unsupported }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(control.element, kAXSelectedTextAttribute as CFString, &value)
        var range: NSRange?
        if let value = control.attribute(kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0 {
                range = NSRange(location: r.location, length: r.length)
            }
        }
        return classify(status: status, text: value as? String, range: range)
    }

    func unchanged(_ current: Selection?) -> Bool {
        guard let range, let current, current.range == range else { return false }
        return text.utf8.elementsEqual(current.text.utf8)
    }

    private static func words(_ request: String) -> String {
        request.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"\b(?:this|that) (?:coming |past |next |last )?(?:morning|afternoon|evening|night|day|week|weekend|month|quarter|year|hour|minute|second|time|monday|tuesday|wednesday|thursday|friday|saturday|sunday|spring|summer|fall|winter|january|february|march|april|may|june|july|august|september|october|november|december)\b"#, with: "when", options: .regularExpression)
    }

    static func refers(_ request: String) -> Bool {
        let text = words(request)
        let reference = #"\b(?:this|that|selection|selected text|highlighted text|what i (?:ve )?(?:selected|highlighted)|i (?:selected|highlighted))\b"#
        // In “remind me that I…” or “a song that sounds…”, that joins two clauses.
        let clauses = #"\bthat (?:i|we|they|you|he|she|it|there|the|a|an|sounds|starts|ends|has|can|will|was|would)\b"#
        let explicit = text.replacingOccurrences(of: clauses, with: "", options: .regularExpression)
        return explicit.range(of: reference, options: .regularExpression) != nil || wantsEdit(request)
    }

    static func wantsEdit(_ request: String) -> Bool {
        let opening = #"^(?:(?:(?:can|could|would|will) you|please|just|kindly|i (?:want|need) you to|i d like you to|go ahead and) )*"#
        let verb = #"(?:rewrite|rephrase|reword|simplify|fix|edit|shorten|expand|translate|reformat|format|continue|correct|replace|polish|revise|improve|change|clean(?: up)?|convert|proofread|tighten|trim|condense|clarify)"#
        let noun = #"(?:text|selection|paragraphs?|sentences?|spelling|grammar|punctuation|typos?|wording|draft|e mail|email|message|reply|letter|note|document|code|mistakes?|errors?)"#
        let subject = #"(?:this|it|that|these|those|(?:all (?:of )?)?(?:(?:my|the|any) )?(?:(?:selected|highlighted) )?"# + noun + #")"#
        let edit = opening + "(?:" + verb + " " + subject + #"|turn (?:this|that|it|the selection) into \w+|make (?:this|that|it|the text) (?:more|less|shorter|longer|clearer|simpler|formal|professional|concise|polite|friendly|readable|better|sound|a list|bullet points)\b|translate (?:to|into) \w+|(?:rewrite|rephrase|simplify|proofread|reword|shorten|polish)$)\b"#
        return words(request).range(of: edit, options: .regularExpression) != nil
    }
}
