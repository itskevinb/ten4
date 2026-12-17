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

    static func capture<Control>(_ control: Control?, read: (Control) -> Selection?) -> Selection? {
        guard let control else { return nil }
        return read(control)
    }

    static func snapshot(_ control: ElementID?) -> Highlight {
        guard let control else { return .unsupported }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(control.element, kAXSelectedTextAttribute as CFString, &value)
        guard status == .success || status == .noValue || status == .attributeUnsupported else { return .empty }
        var range: NSRange?
        if let value = control.attribute(kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0 {
                if r.length == 0 { return .empty }
                range = NSRange(location: r.location, length: r.length)
            }
        }
        guard let text = value as? String else { return .unsupported }
        return text.isEmpty ? .empty : .selected(Self(text: text, range: range))
    }

    func unchanged(_ current: Selection?) -> Bool {
        guard let range, let current, current.range == range else { return false }
        return text.utf8.elementsEqual(current.text.utf8)
    }

    private static func words(_ request: String) -> String {
        request.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"\b(?:this|that) (?:coming |past |next |last )?(?:morning|afternoon|evening|night|day|week|weekend|month|quarter|year|hour|minute|second|time|monday|tuesday|wednesday|thursday|friday|saturday|sunday|spring|summer|fall|winter)\b"#, with: "when", options: .regularExpression)
    }

    static func refers(_ request: String) -> Bool {
        let reference = #"\b(?:this|that|selection|selected|highlighted|highlight|what i (?:ve )?(?:selected|highlighted))\b"#
        return words(request).range(of: reference, options: .regularExpression) != nil || wantsEdit(request)
    }

    static func wantsEdit(_ request: String) -> Bool {
        let opening = #"^(?:(?:(?:can|could|would|will) you|please|just|kindly|i (?:want|need) you to|i d like you to|go ahead and) )*"#
        let verb = #"(?:rewrite|rephrase|reword|simplify|fix|edit|shorten|expand|translate|reformat|format|continue|correct|replace|polish|revise|improve|change|make|clean(?: up)?|turn|convert|proofread|tighten|trim|condense|clarify)"#
        let noun = #"(?:text|selection|paragraphs?|sentences?|spelling|grammar|punctuation|typos?|wording|draft|e mail|email|message|reply|letter|note|document|code|mistakes?|errors?)"#
        let subject = #"(?:this|it|that|these|those|(?:all (?:of )?)?(?:(?:my|the|any) )?(?:(?:selected|highlighted) )?"# + noun + #")"#
        let edit = opening + "(?:" + verb + " " + subject + #"|translate (?:to|into) \w+|(?:rewrite|rephrase|simplify|proofread|reword|shorten|polish)$)\b"#
        return words(request).range(of: edit, options: .regularExpression) != nil
    }
}
