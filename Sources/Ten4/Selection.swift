import AppKit

/// Never infer selection ownership from a clipboard change.
struct Selection {
    static let maxLength = 20_000
    let text: String
    let range: NSRange?
    var tooLong: Bool { text.count > Self.maxLength }

    static func capture<Control>(_ control: Control?, read: (Control) -> Selection?) -> Selection? {
        guard let control else { return nil }
        return read(control)
    }

    static func read(_ control: ElementID?) -> Self? {
        guard let control, let text = control.attribute(kAXSelectedTextAttribute) as? String,
              !text.isEmpty else { return nil }
        var range: NSRange?
        if let value = control.attribute(kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &r), r.location >= 0, r.length > 0 {
                range = NSRange(location: r.location, length: r.length)
            }
        }
        return Self(text: text, range: range)
    }

    func unchanged(_ current: Selection?) -> Bool {
        guard let range, let current, current.range == range else { return false }
        return text.utf8.elementsEqual(current.text.utf8)
    }

    static func wantsEdit(_ request: String) -> Bool {
        let opening = #"(?i)^(?:(?:can|could|would|will) you )?(?:please )?"#
        let verb = #"(?:rewrite|rephrase|fix|edit|shorten|expand|translate|reformat|continue|correct|replace|polish|revise|improve|change|make)"#
        let subject = #"(?:this|it|that|these|those|(?:(?:my|the) )?(?:selected |highlighted )?(?:text|selection|paragraph|sentence|spelling|grammar|punctuation|typos?|wording|draft))"#
        return request.range(of: opening + verb + #"\s+"# + subject + #"\b"#, options: .regularExpression) != nil
    }
}
