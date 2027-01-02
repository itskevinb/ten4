import Foundation

/// "number four" → "number 4", "twenty-five" → "25", "two seventy seven" → "277",
/// "fifty percent" → "50%", "ten-four" → "10-4", "zero point four" → "0.4", "at four thirty" → "4:30",
/// "forty dollars" → "$40". A lone "one" stays a word ("the old one",
/// "no one"); it only becomes a digit inside a bigger number ("twenty-one", "one hundred").
enum SpokenNumbers {
    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                               "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
                               "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    private static let wordPattern = try! NSRegularExpression(pattern: #"[A-Za-z]+"#)

    private struct Token { let word: String; let range: NSRange }

    static func isMeasurementWord(_ word: String) -> Bool {
        ones.contains(word) || tens.contains(word) || word == "hundred" || word == "thousand"
    }

    /// "two" → "2", "thirty" → "30". Takes one lowercase word, and "one" counts here.
    static func digits(_ word: String) -> String? {
        (ones.firstIndex(of: word) ?? tens.firstIndex(of: word).map { ($0 + 2) * 10 }).map(String.init)
    }

    private static func convert(_ text: String) -> String {
        let ns = text as NSString
        let tokens = wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { Token(word: ns.substring(with: $0.range).lowercased(), range: $0.range) }
        guard tokens.contains(where: { isMeasurementWord($0.word) }) else { return units(text) }
        // What sits between token k and k + 1: numbers only join across one space or a hyphen.
        let gaps = tokens.indices.dropLast().map {
            ns.substring(with: NSRange(location: NSMaxRange(tokens[$0].range),
                                       length: tokens[$0 + 1].range.location - NSMaxRange(tokens[$0].range)))
        }
        func joins(_ k: Int, spaceOnly: Bool = false) -> Bool {
            k + 1 < tokens.count && (gaps[k] == " " || (!spaceOnly && gaps[k] == "-"))
        }
        func word(_ k: Int) -> String? { k < tokens.count ? tokens[k].word : nil }

        /// 0–99 starting at k: "seven", "seventeen", "seventy", "seventy-seven".
        func below100(_ k: Int) -> (Int, Int)? {
            guard let w = word(k) else { return nil }
            if let t = tens.firstIndex(of: w) {
                if joins(k), let o = ones.firstIndex(of: word(k + 1)!), (1...9).contains(o) { return ((t + 2) * 10 + o, k + 2) }
                return ((t + 2) * 10, k + 1)
            }
            return ones.firstIndex(of: w).map { ($0, k + 1) }
        }
        /// 0–999: "a hundred", "three hundred and five", or the spoken "two seventy seven" = 277.
        func below1000(_ k: Int) -> (Int, Int)? {
            var start = k, base = 0
            if word(k) == "a", joins(k), word(k + 1) == "hundred" {
                (base, start) = (100, k + 2)
            } else if word(k) == "hundred" {
                (base, start) = (100, k + 1)  // "the hundred and ten pages"
            } else if let (v, n) = below100(k), (1...9).contains(v), n == k + 1, joins(k), word(n) == "hundred" {
                (base, start) = (v * 100, n + 1)
            } else if let (v, n) = below100(k) {
                // Shorthand hundreds: a 1–19 word, a space, then a tens word ("nineteen eighty four").
                if (1...19).contains(v), n == k + 1, joins(k, spaceOnly: true), let w = word(n), tens.contains(w),
                   let (rest, m) = below100(n) {
                    return (v * 100 + rest, m)
                }
                return (v, n)
            } else {
                return nil
            }
            var end = start
            var at = start - 1
            if joins(at), word(start) == "and", joins(start) { at = start; end = start + 1 }
            if joins(at), let (rest, m) = below100(end) { return (base + rest, m) }
            return (base, start)
        }
        /// Up to 999,999: "two thousand", "a thousand and twelve".
        func number(_ k: Int) -> (Int, Int)? {
            var head: (Int, Int)?
            if word(k) == "a", joins(k), word(k + 1) == "thousand" { head = (1, k + 1) } else { head = below1000(k) }
            guard let (v, n) = head else { return nil }
            guard joins(n - 1), word(n) == "thousand" else { return (v, n) }
            var end = n + 1
            if joins(n), word(end) == "and", joins(end) { end += 1 }
            if joins(end - 1), let (rest, m) = below1000(end) { return (v * 1000 + rest, m) }
            return (v * 1000, n + 1)
        }

        /// "at four thirty" / "four thirty pm" → "4:30" (not the shorthand 430); "nine oh five" → "9:05".
        func time(_ k: Int) -> (String, Int)? {
            guard let h = ones.firstIndex(of: word(k) ?? ""), (1...12).contains(h), joins(k, spaceOnly: true) else { return nil }
            var minutes: (Int, Int)?
            if word(k + 1) == "oh", joins(k + 1, spaceOnly: true), let o = ones.firstIndex(of: word(k + 2) ?? ""), (1...9).contains(o) {
                minutes = (o, k + 3)
            } else if let (m, n) = below100(k + 1), (10...59).contains(m) {
                minutes = (m, n)
            }
            guard let (m, n) = minutes else { return nil }
            let before = k > 0 ? tokens[k - 1].word : ""
            guard timeWords.contains(before) || ["am", "pm"].contains(word(n) ?? "") else { return nil }
            return (String(format: "%d:%02d", h, m), n)
        }

        var out = ""
        var copied = 0
        var k = 0
        while k < tokens.count {
            var found = time(k)
            // “Five six-year-olds” is a count. “Five six years old” can be a range.
            if joins(k, spaceOnly: true), joins(k+1), joins(k+2),
               let count = ones.firstIndex(of: tokens[k].word), count > 0,
               ones.contains(tokens[k+1].word), tokens[k+2].word == "year",
               ["old", "olds"].contains(tokens[k+3].word) {
                found = ("\(count) \(tokens[k+1].word)-year-\(tokens[k+3].word)", k + 4)
            } else if word(k) == "ten", joins(k, spaceOnly: true), word(k + 1) == "four" {
                let clock = (k > 0 && timeWords.contains(tokens[k-1].word) && joins(k-1))
                    || (joins(k+1) && ["am", "pm"].contains(word(k+2) ?? ""))
                let past = k > 0 && joins(k-1) && word(k-1) == "past"
                if joins(k+1), word(k+2) == "years", joins(k+2), word(k+3) == "old" { found = ("10 4", k + 2) }
                else if !past { found = (clock ? "10:04" : "10-4", k + 2) }
            }
            if found == nil, let (value, next) = number(k) {
                var text = String(value), end = next
                // "zero point four" → "0.4"
                if word(end) == "point", joins(end - 1), joins(end) {
                    var j = end + 1, digits = ""
                    while let d = ones.firstIndex(of: word(j) ?? ""), d <= 9 {
                        digits += String(d)
                        j += 1
                        guard joins(j - 1) else { break }
                    }
                    if !digits.isEmpty { (text, end) = (text + "." + digits, j) }
                }
                // A lone "one" stays a word unless it starts a range: "one to eight", "one or two".
                let range = ["to", "or", "and", "through"].contains(word(k + 1) ?? "") && joins(k) && joins(k + 1)
                    && number(k + 2) != nil
                // …or sits in a counted list: "testing one, two, three", "one, 2, 3", "three, two, one".
                let after = ns.substring(from: NSMaxRange(tokens[k].range))
                let before = ns.substring(to: tokens[k].range.location)
                let list = Self.listNext.firstMatch(in: after, range: NSRange(location: 0, length: (after as NSString).length)) != nil
                    || Self.listPrev.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) != nil
                let bareOne = end == k + 1 && tokens[k].word == "one" && !range && !list
                found = bareOne ? nil : (text, end)
            }
            guard let (text, next) = found else { k += 1; continue }
            let start = tokens[k].range.location
            out += ns.substring(with: NSRange(location: copied, length: start - copied)) + text
            copied = NSMaxRange(tokens[next - 1].range)
            k = next
        }
        out += ns.substring(from: copied)
        return units(out)
    }

    private static func units(_ text: String) -> String {
        var out = text
        for (regex, template) in suffixes {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length),
                                                 withTemplate: template)
        }
        return out
    }

    private static let timeWords: Set = ["at", "by", "until", "till", "around", "before", "after", "from", "since"]

    /// Units written the way people usually type them: "50%", "$40", "$12.50". "a 500 dollar budget" stays.
    private static let numberWords = "zero|two|three|four|five|six|seven|eight|nine|ten"
    // A list needs three items, so "no one, 3 people came" stays a word.
    private static let item = #"(?:\d+|(?:"# + numberWords + #")\b)"#
    private static let listNext = try! NSRegularExpression(pattern: #"^,?\s*"# + item + #"\s*(?:,|and)?\s*"# + item, options: .caseInsensitive)
    private static let listPrev = try! NSRegularExpression(pattern: item + #"\s*,?\s*"# + item + #"\s*,?\s*$"#, options: .caseInsensitive)

    /// "ten-four": Parakeet Ultra writes it as "104", v2 as "ten four" (→ "10 4"). Only a standalone
    /// number: IPs (.104), decimals, longer numbers, money and percentages are left alone.
    private static let tenFour = try! NSRegularExpression(pattern: #"^\s*(?:104|10 4)(?=[.!?]*\s*$)"#)

    static func apply(_ text: String) -> String {
        let out = convert(text)
        return tenFour.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "10-4")
    }

    private static let suffixes: [(NSRegularExpression, String)] = [
        (#"\b(\d+(?:,\d{3})*) dollars and (\d) cents?\b"#, "\\$$1.0$2"),
        (#"\b(\d+(?:,\d{3})*) dollars and (\d\d) cents\b"#, "\\$$1.$2"),
        (#"\b(\d+(?:,\d{3})*(?:\.\d+)?) dollars\b"#, "\\$$1"),
        (#"(\d) percent\b"#, "$1%"),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: .caseInsensitive), $0.1) }
}
