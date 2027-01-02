import AppKit

enum LocalEdit: String, CaseIterable {
    case bullets = "turn this into bullet points"
    case uppercase = "make this uppercase"
    case spaces = "remove the extra spaces"
    case numbers = "number these lines"

    /// The whole request, apart from hesitations. Only the words count: "Number, uh these lines" keeps its comma.
    static func parse(_ request: String) -> Self? {
        let words = Fillers.apply(request).lowercased().components(separatedBy: .punctuationCharacters.union(.whitespacesAndNewlines))
        return Self(rawValue: words.filter { !$0.isEmpty }.joined(separator: " ").replacingOccurrences(of: "upper case", with: "uppercase"))
    }

    /// The same, with or without the wake phrase in front.
    static func requested(_ request: String) -> Self? { parse(request) ?? Wake.wakeRequest(Fillers.apply(request)).flatMap(parse) }

    func apply(_ text: String) -> String {
        switch self {
        case .uppercase: return text.uppercased()
        case .spaces: return text.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
        case .bullets, .numbers:
            var index = 0
            var output = "", line = ""
            func flush() {
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                    output += self == .bullets ? "• " : "\(index). "
                }
                output += line
                line = ""
            }
            // Swift treats CRLF as one Character. Keep each original separator.
            for c in text {
                if c == "\r" || c == "\n" || c == "\r\n" {
                    flush()
                    output.append(c)
                } else { line.append(c) }
            }
            flush()
            return output
        }
    }
}

enum Highlight {
    case unsupported, empty, selected(Selection)
}

struct Selection {
    static let maxLength = 20_000
    let text: String
    let range: NSRange?
    var tooLong: Bool { text.count > Self.maxLength }

    static func classify(status: AXError, text: String?, range: NSRange?) -> Highlight {
        guard status == .success, let text else { return .unsupported }
        if let range, range.length != text.utf16.count { return .unsupported }
        if text.isEmpty { return .empty }
        return .selected(Self(text: text, range: range))
    }

    static func snapshot(_ control: ElementID?) -> Highlight {
        guard let control else { return .unsupported }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(control.element, kAXSelectedTextAttribute as CFString, &value)
        var range: NSRange?
        let parameter = control.attribute(kAXSelectedTextRangeAttribute)
        if let value = parameter, CFGetTypeID(value) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0 {
                range = NSRange(location: r.location, length: r.length)
            }
        }
        // Some editors expose AXStringForRange but no AXSelectedText.
        // Never synthesize Copy: its asynchronous result has no ownership token.
        if status != .success, let range, range.length > 0, range.length <= maxLength,
           let parameter {
            var result: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(control.element, kAXStringForRangeParameterizedAttribute as CFString,
                                                          parameter, &result) == .success, let text = result as? String,
               text.utf16.count == range.length {
                return .selected(Self(text: text, range: range))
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

    enum Scope: String {
        case none, optional, required, edit, optionalEdit

        var needsText: Bool { self == .required || self == .edit }
        var canReplace: Bool { self == .edit || self == .optionalEdit }
    }

    static func scope(_ request: String) -> Scope {
        let text = words(request)
        func has(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        if ["what is this", "what s this"].contains(text) { return .required }
        let explicit = has(#"\b(?:selection|(?:selected|highlighted) \w+|i (?:(?:have|ve) )?(?:selected|highlighted))\b"#)
            && !has(#"\b(?:make a selection|natural selection|selection of)\b"#)
        if !explicit {
            // Retain the broad pronoun default, except for commands about the environment.
            let object = #"(?:this|that|these|those|it)"#
            if has(#"\b(?:this|that|these|those) (?:songs?|tracks?|albums?|playlists?|music|artists?|videos?|movies?|shows?|podcasts?|rooms?|lights?|lamps?|switches?|fans?|speakers?|devices?|places?|cities|city|area|house|building|location|street|town|country|restaurant|door code)\b(?! description\b| do in the code\b)"#)
                || has(#"\b(?:turn|play|pause|resume|stop|skip|undo|dim|mute|unmute|close|minimize|maximize) "# + object + #"(?: (?:up|down|on|off|again|please|on repeat))*$"#)
                || has(#"\b(?:close|minimize|maximize|move) "# + object + #" (?:windows?|tabs?)\b"#)
                || has(#"\b(?:remind me (?:to|about|of|that)|play (?:more|something) like|add .* to my playlist|(?:change|fix) (?:my|the) (?:message notifications|email settings)|(?:is|are) (?:this|that|these|those) (?:thing )?(?:still )?(?:on|off|running)(?: please)?$)\b"#)
                || has(#"\b(?:change|set|make) "# + object + #" (?:to )?(?:(?:more|less|a bit|a little|a lot|much) )?(?:\d+(?: degrees?| percent)?|one (?:degree|percent)|on|off|bright(?:er)?|dim(?:mer)?|warm(?:er)?|cool(?:er)?|loud(?:er)?|quiet(?:er)?|blue|red|green|white)(?: please)?$"#)
                || has(#"\b(?:change|set|fix|replace) .+ (?:on|in) (?:my|the) (?:phone|computer|voicemail|front door|dryer)(?: please)?$"#) {
                return .none
            }
        }
        if let intent = edit(text) { return intent }
        if explicit { return .required }
        // A named document is context for a reading request, but not for
        // navigation or sending a separately identified message.
        let document = #"(?:this|that|these|those) (?:e ?mails?|messages?|articles?|pages?|documents?|notes?|reports?|drafts?|letters?|posts?|threads?|essays?|chapters?|replies|reply|transcripts?|instructions?)\b"#
        if has(#"\b(?:explain|read|summari[sz]e|review|paraphrase|interpret|analy[sz]e) "# + document)
            || has(#"\bwhat (?:does|do|is|are) "# + document + #" (?:say|mean|about)\b"#) {
            return .optional
        }
        if has(#"\b(?:book|reserve|schedule|reschedule) (?:this|that|these|those) for \w+$"#) { return .none }
        // Remove conjunctions, keeping standalone pronouns such as “explain that”.
        let clauses = #"\b(?:remind me|make sure|tell me|check|remember|ensure|confirm|know|think|say) that |\bthat (?:i|we|they|you|he|she|it|there|the|a|an|sounds|starts|ends|has|can|will|was|would|came|comes|is|are|tomorrow)\b"#
        let remaining = text.replacingOccurrences(of: clauses, with: " ", options: .regularExpression)
        // Demonstratives before everyday nouns ("that store", "those
        // tickets") are not consent to include a highlight. Look for a
        // standalone reference, text operation or a specific text object.
        let object = #"\b(?:this|that|these|those)\b"#
        let reference = object + #"(?:$| (?:please|to|into|for|in|as|out loud|look|sound|a scam|means?|says?|do|does|works?|(?:still )?correct|right|wrong|good|true|accurate|clear|grammatical|safe|valid|make sense|about|written|refer to)\b)"#
        let action = #"\b(?:explain|read|summari[sz]e|rewrite|reword|translate|proofread|simplify|paraphrase|shorten|polish|correct|rephrase|format|review) "# + object + #" (?:notification|tab|thermostat code|window function|again|more|briefly|carefully|step by step)\b"#
        let content = object + #" (?:words?|text|paragraphs?|sentences?|lines?|passage|snippet|equation|code|function|error|stack trace|track do in the code|window title|volume setting)\b"#
        let style = #"\bmake "# + object + #" .*\b(?:words?|sentences?|paragraphs?|bullet points|shorter|clearer|vivid|realistic|colder|sounding|brand|record|topic|tone|friendlier)\b"#
        return [reference, action, content, style, #"\b(?:summari[sz]e it|check (?:the )?spelling)\b"#].contains {
            remaining.range(of: $0, options: .regularExpression) != nil
        } ? .optional : .none
    }

    static func wantsEdit(_ request: String) -> Bool { scope(request).canReplace }

    private static func edit(_ text: String) -> Scope? {
        let opening = #"^(?:(?:(?:can|could|would|will) you|please|um|uh|just|kindly|i (?:want|need) you to|i d like you to|go ahead and) )*"#
        let verb = #"(?:rewrite|rephrase|reword|simplify|fix|edit|shorten|expand|translate|reformat|format|continue|correct|replace|polish|revise|improve|change|clean(?: up)?|convert|proofread|tighten|trim|condense|clarify)"#
        let noun = #"(?:text|selection|paragraphs?|sentences?|spelling|grammar|punctuation|typos?|wording|draft|e mail|email|message|reply|letter|notes?|document|code|mistakes?|errors?|parts?|lines?)"#
        let subject = #"(?:this|it|that|these|those|(?:all (?:of )?)?(?:(?:my|the|any) )?(?:(?:selected|highlighted) )?"# + noun + #")"#
        let edit = opening + "(?:" + verb + " " + subject + #"|remove (?:the )?typos?|(?:turn|make) (?:this|that|it|the selection|these notes|those notes|my notes|the notes) into \w+|make (?:this|that|it|the text) (?:a bit |a little )?(?:more|less|shorter|longer|clearer|simpler|formal|professional|concise|polite|friendly|readable|better|sound|a list|bullet points)\b|translate (?:to|into) \w+|(?:rewrite|rephrase|simplify|proofread|reword|shorten|polish)$)\b"#
        guard text.range(of: edit, options: .regularExpression) != nil else { return nil }
        // A later file or note name does not change the direct object in “fix this …”.
        let action = opening + "(?:" + verb + #"|turn|make) "#
        if text.range(of: action + #"this\b"#, options: .regularExpression) != nil { return .edit }
        // A named destination may use context but must never replace the local selection.
        if text.range(of: #"\b(?:(?:my|the) (?:notes?|document|email|message|draft|file) (?:from|about)|(?:notes?|document|email|message|draft|file) (?:called|named))\b"#,
                      options: .regularExpression) != nil { return .optional }
        let ambiguous = action + #"(?:it|(?:my|the) notes?)\b"#
        return text.range(of: ambiguous, options: .regularExpression) == nil ? .edit : .optionalEdit
    }
}
