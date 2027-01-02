import Foundation

/// "So, um, the plan" → "So the plan". Drops filler sounds from local dictation.
///
/// Runs on the transcript after word fixes and before spoken numbers and punctuation, so "twenty, uh, five"
/// still becomes 25 and a spoken "comma" next to a filler survives as the comma the speaker asked for.
/// Only the pasted dictation goes through it: a "Hey Claude" request and a Claude polish see the words as heard.
///
/// Rules (windows/Core/Fillers.cs is a line-for-line port; test-phrases/fillers.tsv checks both):
/// - Whole words, any case, stretched ("ummm", "uhhh") or stuttered ("u-um"). "r" doesn't stretch, so "to err" stays.
/// - Left alone: a word in capitals ("ER"), one right after a number ("5 mm"), and anything touching quotes,
///   a hyphen, a slash or a dot inside a word ("uh-huh", "mm-mm", "\"um\"", "file.um").
/// - Fillers next to each other ("um, uh") are one stretch. A comma after it goes with it, as does a comma before
///   one that ends a phrase ("so, um, the plan" → "so the plan", "Okay, um let's go" → "Okay, let's go"). A full
///   stop or question mark after it moves to the word before, unless the stretch opened a sentence.
///   "Um, let's go" → "Let's go". Brackets left empty go too: "said (um) nothing" → "said nothing".
///
/// No regular expressions: a scan over UTF-16 code units, the same on both platforms and linear in the text,
/// whatever words the user adds.
enum Fillers {
    static let defaults = ["um", "uh", "er", "erm", "hm", "hmm", "mm", "mhm"]

    // MARK: Compiled words

    private enum Elem: Equatable {
        /// A run of one ASCII letter (lowercase), at least `count` long; "r" must be exactly `count` long.
        case letter(UInt16, count: Int)
        case blanks
        case literal(UInt16)
    }

    private struct Word {
        let elems: [Elem]
        /// Lengths of the letter-only prefixes a stutter may repeat ("u" in "u-um"), longest first.
        let stutters: [Int]
    }

    private static func compile(_ word: String) -> Word? {
        let units = Array(word.utf16)
        var a = 0, b = units.count
        while a < b, isBlank(units[a]) { a += 1 }
        while b > a, isBlank(units[b - 1]) { b -= 1 }
        guard a < b else { return nil }
        var elems: [Elem] = []
        for u in units[a..<b] {
            if isLetter(u) {
                let lo = lower(u)
                if case .letter(let l, let n)? = elems.last, l == lo { elems[elems.count - 1] = .letter(l, count: n + 1) }
                else { elems.append(.letter(lo, count: 1)) }
            } else if isBlank(u) {
                if elems.last != .blanks { elems.append(.blanks) }
            } else {
                elems.append(.literal(u))
            }
        }
        var leading = 0
        for e in elems { if case .letter = e { leading += 1 } else { break } }
        let longest = min(leading, elems.count - 1)
        return Word(elems: elems, stutters: longest > 0 ? Array((1...longest).reversed()) : [])
    }

    private static var cache: (key: [String], words: [Word]) = ([], [])
    private static let cacheLock = NSLock()

    private static func compiled(_ list: [String]) -> [Word] {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if cache.key == list { return cache.words }
        // Longest first, so "erm" is tried before "er".
        let words = list.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }.filter { !$0.isEmpty }
            .sorted { $0.utf16.count != $1.utf16.count ? $0.utf16.count > $1.utf16.count : Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
            .compactMap(compile)
        cache = (list, words)
        return words
    }

    // MARK: Characters (UTF-16 code units, so Swift and C# see the same text)

    private static func isLetter(_ u: UInt16) -> Bool { (65...90).contains(u) || (97...122).contains(u) }
    private static func isLower(_ u: UInt16) -> Bool { (97...122).contains(u) }
    private static func isUpper(_ u: UInt16) -> Bool { (65...90).contains(u) }
    private static func isDigit(_ u: UInt16) -> Bool { (48...57).contains(u) }
    private static func lower(_ u: UInt16) -> UInt16 { isUpper(u) ? u + 32 : u }
    private static func isBlank(_ u: UInt16) -> Bool { u == 32 || u == 9 }
    private static func isSpace(_ u: UInt16) -> Bool { isBlank(u) || (10...13).contains(u) }
    /// Non-ASCII punctuation; any other non-ASCII unit counts as part of a word ("é", "ü").
    private static let unicodePunct: Set<UInt16> = [0x2018, 0x2019, 0x201C, 0x201D, 0x2013, 0x2014, 0x2026, 0x00A0]
    private static func isWord(_ u: UInt16) -> Bool {
        isLetter(u) || isDigit(u) || u == 95 || (u >= 0x80 && !unicodePunct.contains(u))
    }
    private static func units(_ s: String) -> Set<UInt16> { Set(s.utf16) }
    private static let notBefore = units("'’‘\"“`/\\@#-")
    private static let notAfter = units("'’\"”`/\\@#-")
    private static let hardMarks = units(".!?")
    private static let sentenceEnds = units(".!?…\n\r")
    /// Text that hangs on the word before it: no space in front.
    private static let attaching = units(")]}\"”’':;,.!?…")
    private static let closers = units("\"”’')]")
    private static let openers = units("([{“‘")
    private static let comma: UInt16 = 44, dash: UInt16 = 45, dot: UInt16 = 46, space: UInt16 = 32

    // MARK: Matching

    private static func matchElems(_ s: [UInt16], _ elems: ArraySlice<Elem>, from start: Int) -> Int? {
        var p = start
        for e in elems {
            switch e {
            case .letter(let l, let count):
                var c = 0
                while p + c < s.count, isLetter(s[p + c]), lower(s[p + c]) == l { c += 1 }
                if l == 114 ? c != count : c < count { return nil }  // 114 = "r"
                p += c
            case .blanks:
                var c = 0
                while p + c < s.count, isBlank(s[p + c]) { c += 1 }
                if c == 0 { return nil }
                p += c
            case .literal(let u):
                guard p < s.count, s[p] == u else { return nil }
                p += 1
            }
        }
        return p
    }

    /// `units` is false where a number in front doesn't make it a unit.
    private static func boundaryBefore(_ s: [UInt16], _ i: Int, units: Bool) -> Bool {
        guard i > 0 else { return true }
        let p = s[i - 1]
        if isWord(p) || notBefore.contains(p) { return false }
        if p == dot, i > 1, isWord(s[i - 2]) { return false }            // "file.um"
        guard units else { return true }
        if isBlank(p), i > 1, isDigit(s[i - 2]) { return false }         // "5 mm"
        if isBlank(p), i + 1 < s.count, s[i] == 109, s[i+1] == 109 {
            var j = i - 1
            while j > 0 && isLetter(s[j-1]) { j -= 1 }
            let word = String(decoding: s[j..<(i-1)], as: UTF16.self).lowercased()
            if SpokenNumbers.isMeasurementWord(word) { return false }
        }
        return true
    }

    private static func boundaryAfter(_ s: [UInt16], _ e: Int) -> Bool {
        guard e < s.count else { return true }
        let c = s[e]
        if isWord(c) || notAfter.contains(c) { return false }
        if c == dot, e + 1 < s.count, isWord(s[e + 1]) { return false }  // "um.txt"
        return true
    }

    /// The end of the filler word starting at i, or nil.
    private static func filler(_ s: [UInt16], at i: Int, _ words: [Word], units: Bool = true) -> Int? {
        guard i < s.count, boundaryBefore(s, i, units: units) else { return nil }
        for w in words {
            // Stutters ("u-", "u-u-") first, then the word itself from the last stutter back to the start.
            var starts = [i]
            var p = i
            stutter: while true {
                for n in w.stutters {
                    if let r = matchElems(s, w.elems.prefix(n), from: p), r < s.count, s[r] == dash {
                        p = r + 1
                        starts.append(p)
                        continue stutter
                    }
                }
                break
            }
            for st in starts.reversed() {
                if let e = matchElems(s, w.elems[...], from: st), boundaryAfter(s, e) { return e }
            }
        }
        return nil
    }

    /// "ER": a word in capitals is an acronym, not a filler.
    private static func isAcronym(_ s: [UInt16], _ a: Int, _ b: Int) -> Bool {
        let letters = s[a..<b].filter(isLetter)
        return letters.count >= 2 && !letters.contains(where: isLower)
    }

    /// Commas, ellipses and dashes after a filler: (end, saw any).
    private static func soft(_ s: [UInt16], from start: Int) -> (Int, Bool) {
        var p = start, saw = false
        while true {
            var q = p
            while q < s.count, isBlank(s[q]) { q += 1 }
            guard q < s.count else { return (p, saw) }
            let c = s[q]
            if c == comma || c == 0x2026 || c == 0x2014 || c == 0x2013 {
                p = q + 1
            } else if c == dot, q + 1 < s.count, s[q + 1] == dot {
                p = q
                while p < s.count, s[p] == dot { p += 1 }
            } else if c == dash, q > p, q + 1 == s.count || isBlank(s[q + 1]) {
                p = q + 1
            } else {
                return (p, saw)
            }
            saw = true
        }
    }

    // MARK: Output helpers

    private static func trimBlanks(_ out: inout [UInt16]) {
        while let c = out.last, isBlank(c) { out.removeLast() }
    }

    private static func endsOpen(_ out: [UInt16]) -> Bool {
        guard let c = out.last else { return false }
        if openers.contains(c) { return true }
        // A straight quote after a space opens a quotation.
        return (c == 34 || c == 39) && (out.count == 1 || isSpace(out[out.count - 2]))
    }

    /// Nothing before, or the end of a sentence, a line or an opening bracket/quote.
    private static func atSentenceStart(_ out: [UInt16]) -> Bool {
        guard let c = out.last else { return true }
        if sentenceEnds.contains(c) || endsOpen(out) { return true }
        return closers.contains(c) && out.count > 1 && hardMarks.union([0x2026]).contains(out[out.count - 2])
    }

    // MARK: Apply

    static func apply(_ text: String, words list: [String] = defaults) -> String {
        let words = compiled(list)
        guard !words.isEmpty else { return text }
        let s = Array(text.utf16)
        let n = s.count
        var out: [UInt16] = []
        out.reserveCapacity(n)
        var capNext = false, changed = false
        var last = 0, i = 0

        func add(_ seg: ArraySlice<UInt16>) {
            guard !seg.isEmpty else { return }
            var seg = Array(seg)
            if capNext {
                capNext = false
                // Capitalise "let's", not "iPhone".
                let word = seg.prefix { !isSpace($0) }
                if isLower(seg[0]), !word.contains(where: isUpper) { seg[0] -= 32 }
            }
            out += seg
        }

        while i < n {
            guard let first = filler(s, at: i, words) else { i += 1; continue }
            if isAcronym(s, i, first) { i = first; continue }

            // The stretch of fillers: "um", "um, uh", "um... uh".
            var j = first, sawSoft = false
            while true {
                let (k, saw) = soft(s, from: j)
                var next = k
                while next < n, isBlank(s[next]) { next += 1 }
                sawSoft = sawSoft || saw
                if next > j, let e = filler(s, at: next, words), !isAcronym(s, next, e) { j = e; continue }
                j = k
                break
            }
            var hard: ArraySlice<UInt16>? = nil
            var k = j
            while k < n, isBlank(s[k]) { k += 1 }
            if k < n, hardMarks.contains(s[k]) {
                let h = k
                while k < n, hardMarks.contains(s[k]) { k += 1 }
                hard = s[h..<k]
                j = k
            }
            let beforeTrail = j
            while j < n, isBlank(s[j]) { j += 1 }
            let spaceAfter = j > beforeTrail

            add(s[last..<i])
            changed = true
            trimBlanks(&out)
            var end = j
            var restEmpty = s[end...].allSatisfy(isSpace)
            var attach = !spaceAfter && end < n && attaching.contains(s[end])
            if out.last == comma, sawSoft || hard != nil || restEmpty || attach {
                out.removeLast()
                trimBlanks(&out)
            }
            let start = atSentenceStart(out)
            if let hard, !start { out += hard }
            if start, isUpper(s[i]) { capNext = true }
            // "(um)": drop the brackets it leaves empty.
            if !spaceAfter, end < n, let o = out.last, (o == 40 && s[end] == 41) || (o == 91 && s[end] == 93) {
                out.removeLast()
                trimBlanks(&out)
                end += 1
                restEmpty = s[end...].allSatisfy(isSpace)
                attach = end < n && attaching.contains(s[end])
            }
            if !restEmpty, !attach, let c = out.last, !isSpace(c), !endsOpen(out), end < n, !isSpace(s[end]) {
                out.append(space)
            }
            last = end
            i = end
        }
        add(s[last..<n])
        guard changed else { return text }
        var a = 0, b = out.count
        while a < b, isBlank(out[a]) { a += 1 }
        while b > a, isBlank(out[b - 1]) { b -= 1 }
        return String(decoding: out[a..<b], as: UTF16.self)
    }

    // MARK: Openings (only here: Windows has no voice commands)

    /// The text as it is, then every way to leave out one filler, two and so on among the first four, then the first five,
    /// the first six and so on. The commas and dots around a filler go with it, and everything else is exactly as it was.
    /// Only looks at the start, where a command is.
    static func openings(_ text: String) -> [String] {
        let words = compiled(defaults), s = Array(text.utf16)
        let pause = { (u: UInt16) in isSpace(u) || [comma, dot, dash, 0x2013, 0x2014, 0x2026].contains(u) }
        var found = [Range<Int>](), i = 0
        while i < min(s.count, 300) {
            guard let end = filler(s, at: i, words, units: false) else { i += 1; continue }
            if isAcronym(s, i, end) || isMillimetres(s, i, end) { i = end; continue }
            var next = end
            while next < s.count, pause(s[next]) {
                // A sign that belongs to the next word stays: "-5", ".env".
                if [dot, dash].contains(s[next]), next + 1 < s.count, !pause(s[next + 1]) { break }
                next += 1
            }
            found.append(i..<next)
            i = next
        }
        let few = found.prefix(4)
        let choices = (0..<1 << few.count).sorted { ($0.nonzeroBitCount, $0) < ($1.nonzeroBitCount, $1) }
            .map { choice in few.indices.filter { choice >> $0 & 1 == 1 }.map { few[$0] } }
            + found.indices.dropFirst(4).map { Array(found[...$0]) }
        return choices.map { out in
            var kept = [UInt16](), last = 0
            for range in out {
                kept += s[last..<range.lowerBound]
                while let u = kept.last, pause(u) { kept.removeLast() }
                kept.append(space)
                last = range.upperBound
            }
            return String(decoding: kept + s[last...], as: UTF16.self)
        }
    }

    /// "Mm" right after a number, as in "5 mm" or "five  Mm".
    private static func isMillimetres(_ s: [UInt16], _ a: Int, _ b: Int) -> Bool {
        guard s[a..<b].map(lower) == [109, 109] else { return false }
        let before = s[..<a].reversed().drop(while: isBlank)
        guard before.count < a, let last = before.first else { return false }
        return isDigit(last) || SpokenNumbers.isMeasurementWord(String(decoding: before.prefix(while: isLetter).reversed().map(lower), as: UTF16.self))
    }
}

enum Dictation {
    /// A word-fixed transcript → the text a dictation pastes. `fillers` nil keeps them.
    static func text(_ heard: String, fillers: [String]?) -> String {
        SpokenPunctuation.apply(SpokenNumbers.apply(fillers.map { Fillers.apply(heard, words: $0) } ?? heard))
    }
}
