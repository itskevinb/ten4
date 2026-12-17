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
            .replacingOccurrences(of: #"\b(?:this|that) (?:or )?(?:coming |past |next |last )?(?:morning|afternoon|evening|night|day|week|weekend|month|quarter|year|hour|minute|second|time|monday|tuesday|wednesday|thursday|friday|saturday|sunday|spring|summer|fall|winter|january|february|march|april|may|june|july|august|september|october|november|december)\b"#, with: "when", options: .regularExpression)
    }

    enum Scope: String { case none, optional, required, edit }

    static func scope(_ request: String) -> Scope {
        let text = words(request)
        func has(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        if has(#"\bchange (?:this|that) to (?:\d+|\w+ percent|on|off)\b"#) { return .none }
        if edit(text) { return .edit }
        if has(#"\b(?:(?:my|the|this|that|current|your) selection|^selection$|(?:selected|highlighted) \w+|i (?:(?:have|ve) )?(?:selected|highlighted))\b"#) {
            return .required
        }
        // A demonstrative alone says nothing about whether the user means text.
        let reference = #"(?:this|that|these|those)"#
        if has(#"\b(?:explain|read|summari[sz]e|analy[sz]e|review|interpret|describe|check|proofread) "# + reference + #"(?: please)?$"#)
            || has(#"\b(?:summari[sz]e it|check (?:the )?spelling|(?:what|how) (?:do|does) "# + reference + #" (?:mean|work|do)\b)"#)
            || has(#"\b"# + reference + #" (?:\w+ ){0,2}"# + textNoun + #"\b"#)
            || has(#"\bwhat (?:does|do) "# + reference + #" \w+ do in the code\b"#) {
            return .optional
        }
        return .none
    }

    private static let textNoun = #"(?:text|selection|paragraphs?|sentences?|spelling|grammar|punctuation|typos?|wording|draft|e mail|email|message|reply|letter|notes?|document|code|mistakes?|errors?|parts?|lines?|description)"#

    static func wantsEdit(_ request: String) -> Bool { scope(request) == .edit }

    private static func edit(_ text: String) -> Bool {
        let opening = #"^(?:(?:(?:can|could|would|will) you|please|um|uh|just|kindly|i (?:want|need) you to|i d like you to|go ahead and) )*"#
        let verb = #"(?:rewrite|rephrase|reword|simplify|fix|edit|shorten|expand|translate|reformat|format|continue|correct|replace|polish|revise|improve|change|clean(?: up)?|convert|proofread|tighten|trim|condense|clarify)"#
        let subject = #"(?:this|that|these|those)(?=$| (?:please|up|into|in|to|for|with|as|so)\b)|(?:this|that|these|those) (?:\w+ ){0,2}"# + textNoun +
            #"|(?:all (?:of )?)?(?:(?:my|the|any) )?(?:(?:selected|highlighted) )?"# + textNoun + #"(?! (?:called|named)\b)"#
        let edit = opening + "(?:" + verb + " (?:" + subject + #")|remove (?:the )?typos?|(?:turn|make) (?:this|that|the selection|these notes|those notes) into \w+|make (?:this|that|the text) (?:(?:more|less) (?:formal|professional|concise|polite|friendly|readable)|shorter|longer|clearer|simpler|formal|professional|concise|polite|friendly|readable|better|sound|a list|bullet points)\b|translate (?:to|into) \w+|(?:rewrite|rephrase|simplify|proofread|reword|shorten|polish)$)\b"#
        return text.range(of: edit, options: .regularExpression) != nil
    }
}
