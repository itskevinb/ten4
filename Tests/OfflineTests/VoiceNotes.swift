import XCTest
@testable import Ten4

/// A made-up vault in a temporary folder, and a private folder for the notes still waiting.
final class Vault: @unchecked Sendable {
    let root: URL, store: URL, outside: URL
    let notes: VoiceNotes
    private let base: URL

    init(_ settings: String? = #"{"folder":"Journal"}"#, folder: String? = "Journal") throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("ten4-notes-" + UUID().uuidString)
        Vault.made.append(base)
        root = base.appendingPathComponent("vault")
        store = base.appendingPathComponent("private")
        outside = base.appendingPathComponent("outside")
        for dir in [root.appendingPathComponent(".obsidian"), store, outside] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if let folder { try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
        notes = Vault.engine(store)
        if let settings { try write(".obsidian/daily-notes.json", settings) }
    }

    /// After each test. Not in deinit: the closures a test sets can keep its vault alive.
    static func removeAll() {
        made.forEach { try? FileManager.default.removeItem(at: $0) }
        made = []
    }
    nonisolated(unsafe) private static var made = [URL]()

    /// Ten4 started again: same private folder, nothing in memory.
    func relaunched() -> VoiceNotes { Vault.engine(store) }
    private static func engine(_ store: URL) -> VoiceNotes {
        let notes = VoiceNotes(folder: store)
        notes.settle = {}
        return notes
    }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: url(path), options: .atomic) }
    func text(_ path: String = "Journal/2027-03-09.md") -> String? { (try? Data(contentsOf: url(path))).map { String(decoding: $0, as: UTF8.self) } }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }
    var pendingFile: URL { store.appendingPathComponent("pending-notes.jsonl") }
    var pending: String { (try? String(contentsOf: pendingFile, encoding: .utf8)) ?? "" }
    var outsideFiles: [String] { (try? FileManager.default.contentsOfDirectory(atPath: outside.path)) ?? [] }

    @discardableResult func say(_ text: String, _ said: Date = Vault.at("2027-03-09T14:05:00Z"), zone: TimeZone = .gmt,
                                with notes: VoiceNotes? = nil) async -> VoiceNotes.Result {
        await (notes ?? self.notes).add(text, said: said, zone: zone, vault: root.path)
    }

    static func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
}

final class VoiceNoteTests: XCTestCase {
    private static let today = "Journal/2027-03-09.md"
    private static let line = "- 14:05 order more cable\n"

    override func tearDown() { Vault.removeAll() }

    // MARK: Adding

    func testAppendsToTodaysNote() async throws {
        for (before, after) in [
            ("# Tuesday\n\ntext\n", "# Tuesday\n\ntext\n- 14:05 order more cable\n"),
            ("# Tuesday\n\ntext", "# Tuesday\n\ntext\n- 14:05 order more cable\n"),
            ("one\r\ntwo\r\n", "one\r\ntwo\r\n- 14:05 order more cable\r\n"),
            ("one\r\ntwo", "one\r\ntwo\r\n- 14:05 order more cable\r\n"),
            ("one\r\ntwo\n", "one\r\ntwo\n- 14:05 order more cable\n"),
            ("text\n\n\n", "text\n\n\n- 14:05 order more cable\n"),
            ("text\n- ", "text\n- \n- 14:05 order more cable\n"),
            ("", "- 14:05 order more cable\n"),
            ("\u{FEFF}café 🙂\n", "\u{FEFF}café 🙂\n- 14:05 order more cable\n"),
        ] {
            let v = try Vault()
            try v.write(Self.today, before)
            let result = await v.say("order more cable")
            XCTAssertEqual(result, VoiceNotes.Result())
            XCTAssertEqual(v.text().map { Array($0.utf8) }, Array(after.utf8), before)
            XCTAssertEqual(v.pending, "")
        }
    }

    /// Appending keeps the same file, so an editor that has it open still has the right one.
    func testAppendsInPlace() async throws {
        let v = try Vault()
        try v.write(Self.today, "text\n")
        let open = try FileHandle(forReadingFrom: v.url(Self.today))
        try open.seekToEnd()
        await v.say("order more cable")
        XCTAssertEqual(try open.readToEnd(), Data(Self.line.utf8))
    }

    func testLeavesOtherEncodingsAlone() async throws {
        let v = try Vault()
        let bytes = "text\n".data(using: .utf16)!
        for data in [bytes, Data([0x66, 0xE9, 0x0A]), "text\n".data(using: .utf16LittleEndian)!] {
            try data.write(to: v.url(Self.today))
            let result = await v.say("order more cable")
            XCTAssertEqual(result.problem, .notText)
            XCTAssertEqual(try Data(contentsOf: v.url(Self.today)), data)
        }
    }

    func testTextStaysOnOneLineAndReadsAsSpoken() {
        for (said, saved) in [
            ("one\ntwo\r\nthree\u{2028}four\u{85}five\tsix", "one two three four five six"),
            ("  spaced   out  ", "spaced out"),
            ("# not a heading", "# not a heading"), ("- [ ] not a task", "- [ ] not a task"),
            ("---", "---"), ("2 * 3_4 costs $5", "2 * 3_4 costs $5"), ("see [[Projects]] #cable", "see [[Projects]] #cable"),
            ("100%% sure %%%", "100%\\% sure %\\%\\%"), ("a $$ b", "a $\\$ b"),
            ("bell\u{7}\u{1B}[31m", "bell [31m"), ("👩‍🔧 zoë", "👩‍🔧 zoë"), ("\n\u{0}\r", ""),
        ] { XCTAssertEqual(VoiceNotes.clean(said), saved, said.debugDescription) }
    }

    func testDictatedMarkdownCannotStartABlock() async throws {
        let v = try Vault()
        try v.write(Self.today, "a paragraph\n")
        for text in ["---", "# heading\n# another", "```\ncode"] { await v.say(text) }
        XCTAssertEqual(v.text(), "a paragraph\n- 14:05 ---\n- 14:05 # heading # another\n- 14:05 ``` code\n")
    }

    // MARK: Creating today's note

    func testCreatesFromTemplate() async throws {
        let v = try Vault(#"{"folder":"/Journal/","format":"YYYY-MM-DD","template":"Templates/Day","autorun":true}"#)
        try FileManager.default.createDirectory(at: v.url("Templates"), withIntermediateDirectories: true)
        try v.write("Templates/Day.md", "---\ncreated: {{date}} {{time}}\n---\n# {{Title}}\n{{date:dddd, MMMM D, YYYY}} {{time:h:mm a}} {{DATE:[week] W}}\n{{date:}}\n\n## Notes")
        let result = await v.say("order more cable")
        XCTAssertNil(result.problem)
        XCTAssertEqual(v.text(), "---\ncreated: 2027-03-09 14:05\n---\n# 2027-03-09\nTuesday, March 9, 2027 2:05 pm week 10\n2027-03-09\n\n## Notes\n- 14:05 order more cable\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: v.url("Journal").path), ["2027-03-09.md"])
        await v.say("second")
        XCTAssertTrue((v.text() ?? "").hasSuffix("## Notes\n- 14:05 order more cable\n- 14:05 second\n"))
    }

    func testDefaultsWithoutSettings() async throws {
        for (settings, app, path) in [
            (nil, nil, "2027-03-09.md"), ("{}", nil, "2027-03-09.md"),
            (#"{"folder":"","format":"","template":""}"#, #"{"newFileLocation":"current"}"#, "2027-03-09.md"),
            (#"{"folder":"/"}"#, nil, "2027-03-09.md"),
            // Without a daily notes folder, Obsidian uses its folder for new notes.
            ("{}", #"{"newFileLocation":"folder","newFileFolderPath":"Journal"}"#, "Journal/2027-03-09.md"),
            (#"{"format":"[Day] YYYY.MM.DD"}"#, nil, "Day 2027.03.09.md"),
        ] as [(String?, String?, String)] {
            let v = try Vault(settings)
            if let app { try v.write(".obsidian/app.json", app) }
            await v.say("order more cable")
            XCTAssertEqual(v.text(path), Self.line, path)
        }
    }

    /// Obsidian makes the year and month folders of such a format too, and puts all of it in the title.
    func testFormatWithFolders() async throws {
        let v = try Vault(#"{"folder":"Journal","format":"YYYY/MM-MMMM/YYYY-MM-DD","template":"T.md"}"#)
        try v.write("T.md", "{{title}}\n")
        await v.say("order more cable")
        XCTAssertEqual(v.text("Journal/2027/03-March/2027-03-09.md"), "2027/03-March/2027-03-09\n" + Self.line)
    }

    /// Obsidian or a sync creates today's note just before Ten4 does.
    func testNeverReplacesANoteThatJustAppeared() async throws {
        let v = try Vault(#"{"folder":"Journal","template":"T"}"#)
        try v.write("T.md", "template\n")
        v.notes.ready = { if $0.lastPathComponent == "T.md" { try? v.write(Self.today, "from the phone\n") }; return true }
        let result = await v.say("order more cable")
        XCTAssertNil(result.problem)
        XCTAssertEqual(v.text(), "from the phone\n" + Self.line)
    }

    func testUnknownSettingsKeepTheNote() async throws {
        for (settings, template, problem) in [
            (#"{"format":"YYYY-ww"}"#, nil, .format), (#"{"format":"LL"}"#, nil, .format), (#"{"format":"YYYY-MM-DD HHmm"}"#, nil, .format),
            (#"{"format":"../YYYY-MM-DD"}"#, nil, .format), (#"{"format":"[.]YYYY"}"#, nil, .format),
            (#"{"format":"YYYY:MM"}"#, nil, .format), (#"{"folder":"../outside"}"#, nil, .folder), (#"{"folder":"Missing"}"#, nil, .folder),
            (#"{"folder":"Journal/../.."}"#, nil, .folder), (#"{"folder":5}"#, nil, .settings), ("not json", nil, .settings), ("[]", nil, .settings),
            (#"{"template":"Nowhere"}"#, nil, .noTemplate), (#"{"template":"../outside/T"}"#, nil, .noTemplate),
            (#"{"template":"T"}"#, "<% tp.date.now() %>", .template), (#"{"template":"T"}"#, "{{weather}}", .template),
            (#"{"template":"T"}"#, "{{ date }}", .template), (#"{"template":"T"}"#, "{{date:gggg}}", .template),
            (#"{"template":"T"}"#, "{{date+1d}}", .template),
        ] as [(String, String?, NoteProblem)] {
            let v = try Vault(settings)
            if let template { try v.write("T.md", template) }
            try Data("template".utf8).write(to: v.outside.appendingPathComponent("T.md"))
            let result = await v.say("order more cable")
            XCTAssertEqual(result.problem, problem, settings + (template ?? ""))
            XCTAssertTrue(v.pending.contains("order more cable"))
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: v.root.path)),
                           Set([".obsidian", "Journal"] + (template == nil ? [] : ["T.md"])), settings)
            XCTAssertEqual(v.outsideFiles, ["T.md"])
        }
    }

    func testDailyNotesTurnedOffInObsidian() async throws {
        for (plugins, off) in [(#"{"daily-notes":false,"graph":true}"#, true), (#"["graph","templates"]"#, true), ("[]", true),
                               (#"{"daily-notes":true}"#, false), (#"["graph","daily-notes"]"#, false), (#"{"graph":false}"#, false),
                               (#"{"daily-notes":"?"}"#, false), ("[1]", false), ("null", false), ("not json", false), ("", false)] {
            let v = try Vault()
            try v.write(".obsidian/core-plugins.json", plugins)
            let result = await v.say("order more cable")
            XCTAssertEqual(result.problem, off ? .off : nil, plugins)
            XCTAssertEqual(v.text(), off ? nil : Self.line, plugins)
            XCTAssertEqual(v.pending.isEmpty, !off, plugins)
            // Turned on again.
            try v.write(".obsidian/core-plugins.json", #"{"daily-notes":true}"#)
            await v.notes.retry(vault: v.root.path)
            XCTAssertEqual(v.text(), Self.line, plugins)
        }
    }

    /// An odd template only matters while today's note is missing.
    func testAddsOnceTheNoteExists() async throws {
        let v = try Vault(#"{"folder":"Journal","template":"T"}"#)
        try v.write("T.md", "<% tp.file.title %>\n")
        await v.say("first")
        XCTAssertFalse(v.exists(Self.today))
        try v.write(Self.today, "made by Obsidian\n")
        let result = await v.say("second")
        XCTAssertEqual(result, VoiceNotes.Result(earlier: 1))
        XCTAssertEqual(v.text(), "made by Obsidian\n- 14:05 first\n- 14:05 second\n")
    }

    // MARK: Dates

    func testMomentFormats() throws {
        let date = Vault.at("2027-01-03T00:07:09Z") // a Sunday, in ISO week 53 of 2026
        func text(_ format: String, _ when: Date = date) throws -> String { try MomentFormat.string(format, when, .gmt) }
        for (format, expected) in [
            ("YYYY-MM-DD", "2027-01-03"), ("dddd, MMMM D, YYYY", "Sunday, January 3, 2027"), ("ddd dd d E MMM M Mo", "Sun Su 0 7 Jan 1 1st"),
            ("YY Q Qo Y", "27 1 1st 2027"), ("Do DDD DDDo DDDD", "3rd 3 3rd 003"), ("GGGG-[W]WW W Wo GG", "2026-W53 53 53rd 26"),
            ("HH:mm:ss H:m:s", "00:07:09 0:7:9"), ("hh:mm A h a kk k", "12:07 AM 12 am 24 24"), ("Hmm hmm Hmmss hmmss", "007 1207 00709 120709"),
            ("[Today is] dddd [[x]]", "Today is Sunday [x]"), ("\\D D", "D 3"), ("YYYYMMDD", "20270103"), ("YYYY年M月", "2027年1月"),
            ("DDMMYYYY/TT", "03012027/TT"), ("[]", ""), ("[D", "[3"), ("D]", "3]"),
        ] { XCTAssertEqual(try text(format), expected, format) }
        for (day, name) in [("01", "1st"), ("02", "2nd"), ("11", "11th"), ("12", "12th"), ("13", "13th"), ("21", "21st"), ("23", "23rd"), ("30", "30th")] {
            XCTAssertEqual(try text("Do", Vault.at("2027-01-\(day)T14:00:00Z")), name)
        }
        for format in ["w", "ww", "gg", "gggg", "e", "L", "LL", "LT", "l", "x", "X", "Z", "ZZ", "z", "SSS", "N", "y", "YYYYY", "YYYYYY", "GGGGG", "wo"] {
            XCTAssertThrowsError(try text(format), format)
        }
        // Obsidian would use its own language for names, which Ten4 can't see.
        for format in ["dddd", "MMM", "Do", "A"] { XCTAssertThrowsError(try MomentFormat.string(format, date, .gmt, english: false), format) }
        XCTAssertEqual(try MomentFormat.string("YYYY-MM-DD", date, .gmt, english: false), "2027-01-03")
    }

    func testBelongsToTheDayItWasSaid() async throws {
        let v = try Vault(#"{"folder":"Journal","template":"T"}"#)
        try v.write("T.md", "{{date}} {{time}}\n")
        let newYork = TimeZone(identifier: "America/New_York")!
        await v.say("late", Vault.at("2027-03-10T04:59:59Z"), zone: newYork)
        await v.say("early", Vault.at("2027-03-10T05:00:00Z"), zone: newYork)
        XCTAssertEqual(v.text(), "2027-03-09 23:59\n- 23:59 late\n")
        XCTAssertEqual(v.text("Journal/2027-03-10.md"), "2027-03-10 00:00\n- 00:00 early\n")
        // Clocks go back on November 7: 1:30 comes twice, and both notes count.
        await v.say("same", Vault.at("2027-11-07T05:30:00Z"), zone: newYork)
        await v.say("same", Vault.at("2027-11-07T06:30:00Z"), zone: newYork)
        XCTAssertEqual(v.text("Journal/2027-11-07.md"), "2027-11-07 01:30\n- 01:30 same\n- 01:30 same\n")
        // They go forward on March 14: 1:59 is followed by 3:00.
        await v.say("before", Vault.at("2027-03-14T06:59:00Z"), zone: newYork)
        await v.say("after", Vault.at("2027-03-14T07:00:00Z"), zone: newYork)
        XCTAssertEqual(v.text("Journal/2027-03-14.md"), "2027-03-14 01:59\n- 01:59 before\n- 03:00 after\n")
    }

    func testYesterdaysNoteRetriedToday() async throws {
        let v = try Vault(#"{"folder":"Later","template":"T"}"#)
        try v.write("T.md", "{{date:dddd}}\n")
        await v.say("said yesterday", Vault.at("2027-03-09T04:30:00Z"), zone: TimeZone(identifier: "America/New_York")!)
        try FileManager.default.createDirectory(at: v.url("Later"), withIntermediateDirectories: true)
        // Retried after a trip to another time zone, too.
        let result = await v.say("said today", Vault.at("2027-03-10T09:00:00Z"), zone: TimeZone(identifier: "Europe/Paris")!, with: v.relaunched())
        XCTAssertEqual(result, VoiceNotes.Result(earlier: 1))
        XCTAssertEqual(v.text("Later/2027-03-08.md"), "Monday\n- 23:30 said yesterday\n")
        XCTAssertEqual(v.text("Later/2027-03-10.md"), "Wednesday\n- 10:00 said today\n")
    }

    // MARK: Waiting and trying again

    func testMissingVaultIsNeverCreated() async throws {
        let v = try Vault()
        let away = v.root.deletingLastPathComponent().appendingPathComponent("away")
        try FileManager.default.moveItem(at: v.root, to: away)
        let first = await v.say("order more cable"), second = await v.say("order more cable")
        XCTAssertEqual(first, VoiceNotes.Result(problem: .noVault))
        XCTAssertEqual(second, VoiceNotes.Result(problem: .noVault, waiting: 1, waitingFor: .noVault))
        await v.relaunched().retry(vault: v.root.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: v.root.path))
        XCTAssertEqual(v.pending.split(separator: "\n").count, 2)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: v.pendingFile.path)[.posixPermissions] as? Int, 0o600)

        try FileManager.default.moveItem(at: away, to: v.root)
        for _ in 0..<3 { await v.relaunched().retry(vault: v.root.path) }
        XCTAssertEqual(v.text(), Self.line + Self.line)
        XCTAssertEqual(v.pending, "")
    }

    func testOnlyAVaultIsWrittenTo() async throws {
        let v = try Vault()
        try FileManager.default.removeItem(at: v.url(".obsidian"))
        let result = await v.say("order more cable")
        XCTAssertEqual(result.problem, .notVault)
        XCTAssertFalse(v.exists(Self.today))
        for path in ["relative/vault", ""] {
            let other = await v.notes.add("x", said: Date(), vault: path)
            XCTAssertEqual(other.problem, .vaultPath)
        }
    }

    /// Ten4 quits after the line is written but before the saved copy is cleared, or just before the line is written.
    func testQuittingHalfway() async throws {
        for template in [nil, "template\n"] {
            let v = try Vault(template == nil ? #"{"folder":"Journal"}"# : #"{"folder":"Journal","template":"T"}"#)
            if let template { try v.write("T.md", template) } else { try v.write(Self.today, "before\n") }
            let start = v.text() ?? template ?? ""
            var saved = Data()
            v.notes.settle = { saved = (try? Data(contentsOf: v.pendingFile)) ?? Data() }
            await v.say("order more cable")
            XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains("order more cable"))
            XCTAssertEqual(v.text(), start + Self.line)

            try saved.write(to: v.pendingFile)
            await v.relaunched().retry(vault: v.root.path)
            XCTAssertEqual(v.text(), start + Self.line)
            XCTAssertEqual(v.pending, "")

            try saved.write(to: v.pendingFile)
            try v.write(Self.today, start)
            await v.relaunched().retry(vault: v.root.path)
            XCTAssertEqual(v.text(), start + Self.line)
        }
    }

    /// The same words in the same minute: one was added before Ten4 quit, the other never was.
    func testQuittingBetweenIdenticalNotes() async throws {
        let v = try Vault()
        try v.write(Self.today, Self.line)
        var saved = Data()
        v.notes.settle = { saved = (try? Data(contentsOf: v.pendingFile)) ?? Data() }
        await v.say("order more cable")
        XCTAssertEqual(v.text(), Self.line + Self.line)
        try saved.write(to: v.pendingFile)
        await v.say("order more cable", with: v.relaunched())
        XCTAssertEqual(v.text(), Self.line + Self.line + Self.line)
        XCTAssertEqual(v.pending, "")
    }

    func testVaultMovedAfterTheLineWasWritten() async throws {
        let v = try Vault()
        var saved = Data()
        v.notes.settle = { saved = (try? Data(contentsOf: v.pendingFile)) ?? Data() }
        await v.say("order more cable")
        try saved.write(to: v.pendingFile)
        let moved = v.root.deletingLastPathComponent().appendingPathComponent("moved")
        try FileManager.default.moveItem(at: v.root, to: moved)
        await v.relaunched().retry(vault: moved.path)
        XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent(Self.today), encoding: .utf8), Self.line)
        XCTAssertEqual(v.pending, "")
    }

    /// An editor or iCloud puts an older copy back right after the line is written.
    func testFileReplacedDuringTheWrite() async throws {
        for inPlace in [false, true] {
            let v = try Vault()
            try v.write(Self.today, "old\n")
            var swaps = 1
            v.notes.settle = {
                guard swaps > 0 else { return }
                swaps -= 1
                try! Data("old\nedited\n".utf8).write(to: v.url(Self.today), options: inPlace ? [] : .atomic)
            }
            let once = await v.say("order more cable")
            XCTAssertNil(once.problem)
            XCTAssertEqual(v.text(), "old\nedited\n" + Self.line)

            swaps = .max
            let always = await v.say("second")
            XCTAssertEqual(always.problem, .replaced)
            XCTAssertEqual(v.text(), "old\nedited\n")
            XCTAssertTrue(v.pending.contains("second"))
            await v.relaunched().retry(vault: v.root.path)
            XCTAssertEqual(v.text(), "old\nedited\n- 14:05 second\n")
        }
    }

    /// Another program adds text without a line break first, so the line lands behind it.
    func testLineGluedToOtherTextIsNotAddedAgain() async throws {
        let v = try Vault()
        try v.write(Self.today, "old\n")
        v.notes.settle = { try! v.write(Self.today, "old\nother- 14:05 order more cable\n") }
        await v.say("order more cable")
        XCTAssertEqual(v.text(), "old\nother- 14:05 order more cable\n")
        XCTAssertEqual(v.pending, "")
    }

    func testAnotherWriterAtTheSameTime() async throws {
        let v = try Vault()
        try v.write(Self.today, "start\n")
        let handle = open(v.url(Self.today).path, O_WRONLY | O_APPEND)
        defer { close(handle) }
        let other = Task.detached { for i in 0..<200 { let s = "other \(i)\n"; _ = s.withCString { write(handle, $0, strlen($0)) }; usleep(300) } }
        for i in 0..<25 { await v.say("note \(i)") }
        await other.value
        let lines = (v.text() ?? "").split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, "start")
        XCTAssertEqual(lines.filter { $0.hasPrefix("other") }, (0..<200).map { "other \($0)" })
        XCTAssertEqual(lines.filter { $0.hasPrefix("- ") }, (0..<25).map { "- 14:05 note \($0)" })
        XCTAssertEqual(v.pending, "")
    }

    func testNotesAtTheSameTime() async throws {
        let v = try Vault()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 { group.addTask { await v.say("note \(i)") } }
            group.addTask { await v.notes.retry(vault: v.root.path) }
        }
        XCTAssertEqual((v.text() ?? "").split(separator: "\n").map(String.init).sorted(), (0..<20).map { "- 14:05 note \($0)" }.sorted())
        XCTAssertEqual(v.pending, "")
    }

    func testFileHeldByAnotherProgram() async throws {
        let v = try Vault()
        try v.write(Self.today, "old\n")
        v.notes.patience = 0.2
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = expectation(description: "released")
        DispatchQueue.global().async {
            NSFileCoordinator().coordinate(writingItemAt: v.url(Self.today), options: .forMerging, error: nil) { _ in
                held.signal()
                release.wait()
            }
            done.fulfill()
        }
        DispatchQueue.global().sync { held.wait() }
        let result = await v.say("order more cable")
        XCTAssertEqual(result.problem, .busy)
        XCTAssertEqual(v.text(), "old\n")
        release.signal()
        await fulfillment(of: [done], timeout: 5)
        await v.notes.retry(vault: v.root.path)
        XCTAssertEqual(v.text(), "old\n" + Self.line)
    }

    /// iCloud keeps only a stand-in on this Mac until the file is downloaded.
    /// The saved note is enough to go on. The queue adds it whenever the vault answers, also if the hang began at launch.
    func testHangingVaultKeepsNobodyWaiting() async throws {
        for atLaunch in [false, true] {
            let v = try Vault(), gate = DispatchSemaphore(value: 0), stuck = expectation(description: "stuck")
            nonisolated(unsafe) var calls = 0
            v.notes.limit = 0.3
            v.notes.ready = { _ in calls += 1; if calls == 1 { stuck.fulfill(); gate.wait() }; return true }
            var retry: Task<Void, Never>?
            if atLaunch {
                v.notes.ready = { _ in false }
                await v.say("zero")
                v.notes.ready = { _ in calls += 1; if calls == 1 { stuck.fulfill(); gate.wait() }; return true }
                retry = Task { await v.notes.retry(vault: v.root.path) }
                await fulfillment(of: [stuck], timeout: 5)
            }
            let start = Date()
            for text in ["one", "two"] {
                let result = await v.say(text)
                XCTAssertEqual(result, VoiceNotes.Result(problem: .slow))
                XCTAssertTrue(v.pending.contains(text))
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 3)
            if !atLaunch { await fulfillment(of: [stuck], timeout: 5) }
            XCTAssertNil(v.text())
            gate.signal()
            await retry?.value
            await v.notes.retry(vault: v.root.path)
            XCTAssertEqual(v.text(), (atLaunch ? "- 14:05 zero\n" : "") + "- 14:05 one\n- 14:05 two\n")
            XCTAssertEqual(v.pending, "")
        }
    }

    /// Earlier days can take the rest of the time. What counts is that this note is in.
    func testAddedNoteIsNotCalledSlow() async throws {
        for readable in [true, false] {
            let v = try Vault(), gate = DispatchSemaphore(value: 0)
            v.notes.ready = { _ in false }
            await v.say("earlier", Vault.at("2027-03-08T09:00:00Z"))
            v.notes.ready = { _ in true }
            v.notes.limit = 0.5
            nonisolated(unsafe) var days = 0
            v.notes.settle = {
                days += 1
                guard days == 2 else { return }
                if !readable {
                    try! FileManager.default.removeItem(at: v.pendingFile)
                    try! FileManager.default.createDirectory(at: v.pendingFile, withIntermediateDirectories: false)
                }
                gate.wait()
            }
            let result = await v.say("order more cable")
            XCTAssertEqual(v.text(), Self.line)
            XCTAssertEqual(result, readable ? VoiceNotes.Result() : VoiceNotes.Result(problem: .slow))
            gate.signal()
            await v.notes.retry(vault: v.root.path)
        }
    }

    func testNotDownloaded() async throws {
        for missing in [Self.today, ".obsidian/daily-notes.json", "T.md"] {
            let v = try Vault(#"{"folder":"Journal","template":"T"}"#)
            try v.write("T.md", "template\n")
            if missing == Self.today { try v.write(missing, "on the phone\n") }
            v.notes.ready = { !$0.path.hasSuffix(missing) }
            let result = await v.say("order more cable")
            XCTAssertEqual(result.problem, .notDownloaded, missing)
            XCTAssertEqual(v.text(), missing == Self.today ? "on the phone\n" : nil)
            v.notes.ready = { _ in true }
            await v.notes.retry(vault: v.root.path)
            XCTAssertEqual(v.text(), (missing == Self.today ? "on the phone\n" : "template\n") + Self.line)
        }
        let v = try Vault()
        try v.write("Journal/.2027-03-09.md.icloud", "stand-in")
        let result = await v.say("order more cable")
        XCTAssertEqual(result.problem, .notDownloaded)
        XCTAssertFalse(v.exists(Self.today))
    }

    func testNoPermission() async throws {
        let v = try Vault()
        try v.write(Self.today, "old\n")
        XCTAssertEqual(chmod(v.url(Self.today).path, 0o444), 0)
        let result = await v.say("order more cable")
        XCTAssertEqual(result.problem, .noAccess)
        XCTAssertEqual(v.text(), "old\n")
        XCTAssertTrue(v.pending.contains("order more cable"))
    }

    /// One day that can't be written doesn't hold up the others.
    func testOtherDaysStillGetTheirNotes() async throws {
        let v = try Vault()
        try FileManager.default.createDirectory(at: v.url("Journal/2027-03-08.md"), withIntermediateDirectories: true)
        await v.say("stuck", Vault.at("2027-03-08T10:00:00Z"))
        let result = await v.say("order more cable")
        XCTAssertEqual(result, VoiceNotes.Result(waiting: 1, waitingFor: .notFile))
        XCTAssertEqual(v.text(), Self.line)
        XCTAssertTrue(v.pending.contains("stuck"))
    }

    // MARK: Links

    func testLinksAreNotFollowed() async throws {
        for link in ["Journal", Self.today, ".obsidian", ".obsidian/daily-notes.json", "T.md"] {
            let v = try Vault(#"{"folder":"Journal","template":"T"}"#)
            try v.write("T.md", "template\n")
            let real = v.outside.appendingPathComponent("real")
            if v.exists(link) { try FileManager.default.moveItem(at: v.url(link), to: real) } else { try Data("mine\n".utf8).write(to: real) }
            try FileManager.default.createSymbolicLink(at: v.url(link), withDestinationURL: real)
            let result = await v.say("order more cable")
            XCTAssertEqual(result.problem, .link, link)
            XCTAssertEqual(v.outsideFiles, ["real"])
            XCTAssertFalse(((try? String(contentsOf: real, encoding: .utf8)) ?? "").contains("cable"))
            XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: real.path), link == "Journal" ? [] : link == ".obsidian" ? ["daily-notes.json"] : nil)
        }
    }

    /// The owner's own setting may be a link. Nothing below it may.
    func testVaultSettingMayBeALink() async throws {
        let v = try Vault()
        let link = v.outside.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: v.root)
        let result = await v.notes.add("order more cable", said: Vault.at("2027-03-09T14:05:00Z"), zone: .gmt, vault: link.path)
        XCTAssertNil(result.problem)
        XCTAssertEqual(v.text(), Self.line)
    }

    // MARK: The private copy

    func testNothingIsAddedUnlessSavedFirst() async throws {
        let v = try Vault()
        try v.write(Self.today, "old\n")
        // Unreadable, so it must not be replaced either: it may hold notes.
        try FileManager.default.createDirectory(at: v.pendingFile, withIntermediateDirectories: true)
        let result = await v.say("order more cable")
        XCTAssertFalse(result.saved)
        XCTAssertEqual(v.text(), "old\n")
    }

    func testSavedBeforeTheVaultIsTouched() async throws {
        let v = try Vault()
        var seen = false
        v.notes.ready = { _ in seen = v.pending.contains("order more cable"); return false }
        await v.say("order more cable")
        XCTAssertTrue(seen)
    }

    func testUnreadableLinesSurvive() async throws {
        let v = try Vault()
        try Data("{\"from\":\"a newer version\"}\nnot json\n".utf8).write(to: v.pendingFile)
        await v.say("order more cable")
        XCTAssertEqual(v.text(), Self.line)
        XCTAssertEqual(v.pending, "{\"from\":\"a newer version\"}\nnot json\n")
    }
}

// MARK: Through the app

final class VoiceNoteCommandTests: XCTestCase {
    private var vault: Vault!
    private var records = [Record]()

    override func setUpWithError() throws {
        vault = try Vault()
        VoiceNotes.shared = vault.notes // never the real private folder
    }
    override func tearDown() { Vault.removeAll() }

    private func pipeline() -> Pipeline {
        let p = Pipeline()
        p.cfg.notesVault = vault.root.path
        p.app.append = { self.records.append($0) }
        p.app.performQuick = { _ in XCTFail("quick command"); return "" }
        return p
    }

    /// What the daily note for a moment in this Mac's time zone is called, and how its lines start.
    private func stamp(_ date: Date) -> (file: String, time: String) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return (String(format: "Journal/%04d-%02d-%02d.md", c.year!, c.month!, c.day!), String(format: "%02d:%02d", c.hour!, c.minute!))
    }

    private func say(_ text: String, _ p: Pipeline, released: Date) async {
        p.app.recognize = { _, _ in (text, "fake") }
        await p.app.process(.agent, slot: p.order.reserve(), samples: [], rate: 16000, seconds: 1, mic: "", released: released,
                            stages: "", app: "Editor", target: p.target, highlight: .selected(p.item), cfg: p.cfg)
    }

    func testAskGestureAddsANote() async throws {
        for lost in [false, true] {
            let p = pipeline(), released = Date()
            records = []
            if lost { p.app.currentFocus = { Focus(pid: 9) } }
            await say("Note to self, pause the music.", p, released: released)
            let (file, time) = stamp(released)
            XCTAssertTrue(vault.text(file)?.hasSuffix("- \(time) pause the music.\n") == true)
            XCTAssertEqual(p.screen.messages.last, "Noted.")
            XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty && p.withheld.isEmpty)
            XCTAssertNil(p.app.paster.lastResult)
            XCTAssertEqual(records.map(\.outputMode), ["note"])
            XCTAssertEqual(records.first?.localText, "Note to self, pause the music.")
            XCTAssertEqual(records.first?.claudeText, "Noted.")
        }
        XCTAssertEqual(vault.pending, "")
    }

    /// The release time has to come from the recording: recognition can finish after midnight.
    func testReleasedJustBeforeMidnightHandledAfter() async throws {
        let midnight = Calendar.current.startOfDay(for: Date()), before = midnight.addingTimeInterval(-1)
        await say("note to self, order more cable", pipeline(), released: before)
        XCTAssertEqual(stamp(before).time, "23:59")
        XCTAssertEqual(vault.text(stamp(before).file), "- 23:59 order more cable\n")
        XCTAssertNil(vault.text(stamp(Date()).file))
    }

    func testKeptNoteSaysWhyWithoutTheText() async throws {
        let p = pipeline()
        p.cfg.notesVault = "/nonexistent/vault"
        await p.ask("note to self, order more cable")
        let message = try XCTUnwrap(p.screen.messages.last)
        XCTAssertTrue(message.hasPrefix("Note kept, but not added yet. The notes folder isn't there."))
        XCTAssertFalse(message.contains("cable") || message.contains("nonexistent"))
        XCTAssertEqual(records.first?.claudeError, message)
        XCTAssertTrue(vault.pending.contains("order more cable"))

        // At the next launch.
        p.cfg.notesVault = vault.root.path
        VoiceCommands.launched(p.cfg)
        for _ in 0..<200 where !vault.pending.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(vault.pending, "")
        XCTAssertTrue(vault.text(stamp(Date()).file)?.hasSuffix(" order more cable\n") == true)
    }

    func testNoteTextAfterEachWording() {
        func text(_ request: String) -> String? { VoiceNote.match(SpokenWords(request, config: pipeline().cfg), config: pipeline().cfg)?.text }
        for start in ["Note to self,", "Note 2 self,", "note too self", "Note to myself:", "note to my self,", "A note to self,",
                      "Note for myself,", "note four self,", "Make a note to self,", "please make a note for myself:", "Um, note to self,",
                      "Note self,", "No to self.", "Note to self -", "Note to self –", "Okay, can you make a quick note, um, to self,",
                      "I need to note to myself", "Note to sell,", "note toself:", "Actually, one more note to self,", "Mhm, here’s a note to self,",
                      "Okay, note to sell,", "Note to self comma", "Note to self, comma,"] {
            XCTAssertEqual(text(start + " call Zoë to self-check"), "call Zoë to self-check", start)
        }
        XCTAssertEqual(text("Note to self, note to self"), "note to self")
    }

    /// A hyphen alone doesn't decide: recognition can write one into a real note, and that must not go to Claude.
    func testHyphenatedSelf() {
        func text(_ request: String) -> String? { VoiceNote.match(SpokenWords(request), config: pipeline().cfg)?.text }
        for request in ["Note to self-service users: sign in", "note to self-employed people, file early", "Make a note to self-storage customers"] {
            XCTAssertNil(text(request), request)
        }
        XCTAssertEqual(text("Note to self-order more cable"), "order more cable")
        XCTAssertEqual(text("Note to self, service the car"), "service the car")
        XCTAssertEqual(text("Note to self - service the car"), "service the car")
        XCTAssertEqual(text("Note to self service the car"), "service the car")
        XCTAssertEqual(text("Note to self, driving lesson"), "driving lesson")
        XCTAssertEqual(text("Note to my self-order more cable"), "order more cable")
        XCTAssertNil(VoiceNote.match(SpokenWords("Add a note to my self-review"), config: pipeline().cfg))
    }

    /// It may well have been a private note, so neither Claude nor the vault gets it.
    func testPerhapsMisheardAsks() async {
        for request in ["Note to sell the old desk", "note to cell call back", "note to itself call back", "note toself", "notes itself call back",
                        "note to self driving lesson on Monday", "Okay, note to self employed contractors about taxes"] {
            let p = pipeline()
            records = []
            await p.ask(request)
            XCTAssertTrue(p.screen.messages.last?.hasPrefix("Did you mean “note to self”?") == true, request)
            XCTAssertEqual(p.app.paster.lastResult, request)
            XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty, request)
            XCTAssertEqual(records.map(\.outputMode), ["note"], request)
        }
        XCTAssertEqual(vault.pending, "")
        // A word fix that settles it is believed.
        let p = pipeline()
        p.cfg.replacements = ["note to sell": "note to self"]
        await p.ask("note to sell call back")
        XCTAssertEqual(p.screen.messages.last, "Noted.")
    }

    /// Without a vault, Claude gets everything but the plain wording, as before voice notes.
    func testOnlyThePlainWordingCountsWithoutAVault() async {
        for request in ["make a note to self, call back", "okay, note to self, call back", "note to myself, call back", "note for myself, call back",
                        "not to self, call back", "note self, call back", "note to sell the car", "no to self checkout"] {
            let p = pipeline()
            p.cfg.notesVault = ""
            await p.ask(request)
            XCTAssertEqual(p.messages.count, 1, request)
            XCTAssertNil(p.app.paster.lastResult, request)
        }
        for request in ["Um, note to self, call back", "note to self-service users"] {
            let p = pipeline()
            p.cfg.notesVault = ""
            await p.ask(request)
            XCTAssertTrue(p.messages.isEmpty, request)
            XCTAssertTrue(p.screen.messages.last?.contains("not set up yet") == true, request)
        }
    }

    func testNothingSaid() async {
        let p = pipeline()
        for request in ["Note to self.", "note to self, \u{7}", "Make a note to self, please.", "note to self, um", "note to self comma"] {
            await p.ask(request)
            XCTAssertTrue(p.screen.messages.last?.hasPrefix("There was nothing to save") == true, request)
        }
        XCTAssertEqual(vault.pending, "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.url("Journal").path), [])

        // Only an empty note is refused. A real one keeps every word.
        await p.ask("note to self, please call back")
        XCTAssertEqual(p.screen.messages.last, "Noted.")
        XCTAssertTrue(vault.text(stamp(Date()).file)?.hasSuffix(" please call back\n") == true)
    }

    // MARK: Stop

    /// Stopped while the words are being recognized: not saved, so no retry can add it later.
    func testStoppedNoteIsNeverWritten() async throws {
        let p = pipeline()
        p.app.recognize = { _, _ in
            XCTAssertEqual(Claude.cancel(), .cancelled)
            return ("note to self, order more cable", "fake")
        }
        await p.app.process(.agent, slot: p.order.reserve(), samples: [], rate: 16000, seconds: 1, mic: "", released: Date(),
                            stages: "", app: "Editor", target: p.target, highlight: .empty, cfg: p.cfg)
        XCTAssertTrue(p.screen.messages.isEmpty) // whoever stopped it has said so
        XCTAssertNil(p.app.paster.lastResult)
        XCTAssertEqual(records.map(\.claudeError), ["cancelled"])
        try await nothingWritten()
    }

    /// Stopped just after that, before the note is saved.
    func testStoppedJustBeforeSaving() async throws {
        let p = pipeline(), job = Claude.begin()
        defer { Claude.end(job) }
        XCTAssertEqual(Claude.cancel(), .cancelled)
        let note = try XCTUnwrap(VoiceNote.match(SpokenWords("note to self, order more cable"), config: p.cfg))
        let reply = await note.run(CommandContext(
            request: "note to self, order more cable", said: Date(), config: p.cfg, target: p.target, job: job,
            hold: { _ in XCTFail("held") }, copy: { _ in false }, confirm: { _, _, _ in .cancel }, paste: { _ in .withheld }, webTerminal: { false }))
        XCTAssertNil(reply.message)
        try await nothingWritten()
    }

    private func nothingWritten() async throws {
        XCTAssertEqual(vault.pending, "")
        await vault.relaunched().retry(vault: vault.root.path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.url("Journal").path), [])
    }

    /// Once saved it will be added, now or by a retry, so a stop says it is too late.
    func testStopAfterSavingIsTooLate() async throws {
        let p = pipeline()
        var answers = [Claude.Cancel]()
        vault.notes.settle = { answers.append(Claude.cancel()) }
        await say("note to self, order more cable", p, released: Date())
        XCTAssertEqual(answers, [.tooLate])
        XCTAssertEqual(p.screen.messages.last, "Noted.")
        XCTAssertEqual(vault.pending, "")
    }

    /// Nothing can cancel the note any more, so the next request needn't wait for it.
    func testAskIsFreeWhileANoteIsAdded() async throws {
        let p = pipeline(), gate = DispatchSemaphore(value: 0), saved = expectation(description: "saved")
        vault.notes.settle = { saved.fulfill(); gate.wait() }
        let note = Task { await p.ask("note to self, order more cable") }
        await fulfillment(of: [saved], timeout: 5)
        XCTAssertEqual(Claude.cancel(), .tooLate)
        await p.run("Hey Claude, tell me a story")
        XCTAssertEqual(p.messages.count, 1)
        XCTAssertEqual(Claude.cancel(), .tooLate)
        gate.signal()
        await note.value
        XCTAssertEqual(p.screen.messages.last, "Noted.")
        XCTAssertEqual(Claude.cancel(), .nothing)

        // Anything else still blocks the next request until it ends.
        p.app.performQuick = { _ in await p.run("Hey Claude, tell me a story"); return "Paused" }
        await p.ask("pause the music")
        XCTAssertEqual(p.messages.count, 1)
        XCTAssertTrue(p.screen.messages.contains { $0.hasPrefix("Claude is still working") })
    }

    func testEverythingElseWorksWhileTheVaultHangs() async throws {
        let p = pipeline(), gate = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var calls = 0
        vault.notes.limit = 0.3
        vault.notes.ready = { _ in calls += 1; if calls == 1 { gate.wait() }; return true }
        await p.ask("note to self, order more cable")
        XCTAssertEqual(p.screen.messages.last, "Note kept and still being added. The notes folder is slow to answer.")
        XCTAssertEqual(Claude.cancel(), .nothing)
        await p.run("some text")
        await p.ask("what time is it in Paris")
        XCTAssertEqual(p.sent, ["some text"])
        XCTAssertEqual(p.messages.count, 1)
        gate.signal()
        await vault.notes.retry(vault: vault.root.path)
        XCTAssertEqual(vault.pending, "")
    }

    func testUnsavedNoteIsHeldForCopy() async throws {
        try FileManager.default.createDirectory(at: vault.pendingFile, withIntermediateDirectories: true)
        let p = pipeline()
        await p.ask("note to self, order more cable")
        XCTAssertEqual(p.app.paster.lastResult, "note to self, order more cable")
        XCTAssertTrue(p.screen.messages.last?.contains("Copy last result") == true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.url("Journal").path), [])
    }

    func testOffByDefault() async {
        let p = pipeline()
        p.cfg.notesVault = ""
        await p.ask("note to self, order more cable")
        VoiceCommands.launched(p.cfg)
        XCTAssertTrue(p.screen.messages.last?.contains("not set up yet") == true)
        XCTAssertEqual(vault.pending, "")
    }

    func testWording() {
        typealias Result = VoiceNotes.Result
        XCTAssertEqual(VoiceNote.message(Result(earlier: 1)), "Noted, with 1 earlier note.")
        XCTAssertEqual(VoiceNote.message(Result(earlier: 2, waiting: 3, waitingFor: .format)),
                       "Noted, with 2 earlier notes. Still waiting: 3 earlier notes. Ten4 doesn't support Obsidian's daily note date format.")
    }
}
