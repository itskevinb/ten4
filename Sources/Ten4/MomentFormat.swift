import Foundation

/// Dates written the way Moment.js writes them, because Obsidian's date formats are Moment's. Only the parts
/// that mean the same on every English setup; the rest is refused, so a wrong file name is never guessed.
enum MomentFormat {
    struct Unsupported: Error {}

    /// Moment's own pattern: [literal text], then the longest token, then any single character.
    private static let tokens = try! NSRegularExpression(pattern:
        #"(\[[^\[]*\])|(\\)?([Hh]mm(ss)?|Mo|MM?M?M?|Do|DDDo|DD?D?D?|ddd?d?|do?|w[o|w]?|W[o|W]?|Qo?|N{1,5}|YYYYYY|YYYYY|YYYY|YY|"#
        + #"y{2,4}|yo?|gg(ggg?)?|GG(GGG?)?|e|E|a|A|hh?|HH?|kk?|mm?|ss?|S{1,9}|x|X|zz?|ZZ?|LTS|LT|LL?L?L?|l{1,4}|.)"#)
    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                                 "October", "November", "December"]
    private static let days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// `time`: false refuses hours, minutes and seconds. `english`: Obsidian writes names in its own language,
    /// which Ten4 can't see, so names are only trusted when the Mac is in English too.
    static func string(_ format: String, _ date: Date, _ zone: TimeZone, time: Bool = true,
                       english: Bool = Locale.preferredLanguages.first?.hasPrefix("en") == true) throws -> String {
        guard !format.contains(where: \.isNewline) else { throw Unsupported() }
        var calendar = Calendar(identifier: .gregorian), iso = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        iso.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date)
        let week = iso.dateComponents([.weekOfYear, .yearForWeekOfYear], from: date)
        guard let year = c.year, (1...9999).contains(year), let month = c.month, let day = c.day, let weekday = c.weekday,
              let hour = c.hour, let minute = c.minute, let second = c.second, let weekNumber = week.weekOfYear,
              let weekYear = week.yearForWeekOfYear, let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date)
        else { throw Unsupported() }
        let quarter = (month + 2) / 3, hour12 = (hour + 11) % 12 + 1

        func pad(_ n: Int, _ width: Int = 2) -> String { String(repeating: "0", count: max(0, width - String(n).count)) + String(n) }
        func named(_ text: String) throws -> String {
            guard english else { throw Unsupported() }
            return text
        }
        func ordinal(_ n: Int) throws -> String {
            let ending = n % 100 / 10 == 1 ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
            return try named("\(n)\(ending)")
        }
        func clock(_ text: String) throws -> String {
            guard time else { throw Unsupported() }
            return text
        }

        let source = format as NSString
        return try tokens.matches(in: format, range: NSRange(location: 0, length: source.length)).map { match in
            let token = source.substring(with: match.range)
            if match.range(at: 1).location != NSNotFound { return String(token.dropFirst().dropLast()) }
            if token.hasPrefix("\\") { return token.replacingOccurrences(of: "\\", with: "") }
            switch token {
            case "YYYY", "Y": return pad(year, 4)
            case "YY": return pad(year % 100)
            case "Q": return "\(quarter)"
            case "Qo": return try ordinal(quarter)
            case "M": return "\(month)"
            case "Mo": return try ordinal(month)
            case "MM": return pad(month)
            case "MMM": return try named(String(months[month - 1].prefix(3)))
            case "MMMM": return try named(months[month - 1])
            case "D": return "\(day)"
            case "Do": return try ordinal(day)
            case "DD": return pad(day)
            case "DDD": return "\(dayOfYear)"
            case "DDDo": return try ordinal(dayOfYear)
            case "DDDD": return pad(dayOfYear, 3)
            case "d": return "\(weekday - 1)"
            case "do": return try ordinal(weekday - 1)
            case "dd": return try named(String(days[weekday - 1].prefix(2)))
            case "ddd": return try named(String(days[weekday - 1].prefix(3)))
            case "dddd": return try named(days[weekday - 1])
            case "E": return "\((weekday + 5) % 7 + 1)"
            case "W": return "\(weekNumber)"
            case "Wo": return try ordinal(weekNumber)
            case "WW": return pad(weekNumber)
            case "GG": return pad(weekYear % 100)
            case "GGGG": return pad(weekYear, 4)
            case "H": return try clock("\(hour)")
            case "HH": return try clock(pad(hour))
            case "h": return try clock("\(hour12)")
            case "hh": return try clock(pad(hour12))
            case "k": return try clock("\(hour == 0 ? 24 : hour)")
            case "kk": return try clock(pad(hour == 0 ? 24 : hour))
            case "m": return try clock("\(minute)")
            case "mm": return try clock(pad(minute))
            case "s": return try clock("\(second)")
            case "ss": return try clock(pad(second))
            case "Hmm": return try clock("\(hour)" + pad(minute))
            case "hmm": return try clock("\(hour12)" + pad(minute))
            case "Hmmss": return try clock("\(hour)" + pad(minute) + pad(second))
            case "hmmss": return try clock("\(hour12)" + pad(minute) + pad(second))
            case "A": return try clock(named(hour < 12 ? "AM" : "PM"))
            case "a": return try clock(named(hour < 12 ? "am" : "pm"))
            default:
                // Anything left that Moment would replace is a token Ten4 doesn't support.
                guard token.count == 1, !"wNyeSxXzZLl".contains(token) else { throw Unsupported() }
                return token
            }
        }.joined()
    }
}
