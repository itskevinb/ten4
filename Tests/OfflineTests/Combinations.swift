import XCTest
@testable import Ten4

/// Notes, bot messages, snippets and screen questions set up together. Each has its own tests; these are about which one
/// gets a request, and about two of them running at once. The vault and the window are made up and Orca is never started.
final class CombinationTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var inputs = [String]()
        func add(_ input: String) { lock.withLock { inputs.append(input.components(separatedBy: "\n\n")[0]) } }
        var all: [String] { lock.withLock { inputs } }
    }

    private static let receipt = Orca.Answer.exited(0, Data(#"{"ok":true,"result":{"messageId":"msg_1"}}"#.utf8))
    private var vault: Vault!
    private var sends = Log(), pictures = Log()
    private var records = [Record]()

    override func setUpWithError() throws { try reset() }
    override func tearDown() {
        Orca.launch = { _, _, _ in XCTFail("Orca must be faked"); return .notStarted }
        Vault.removeAll()
    }

    private func reset() throws {
        vault = try Vault()
        VoiceNotes.shared = vault.notes // never the real private folder
        (sends, pictures) = (Log(), Log())
        records = []
        Orca.launch = { [sends] _, _, input in sends.add(input); return Self.receipt }
    }

    /// The snippets have the names most likely to get in the way.
    private func pipeline() -> Pipeline {
        let p = Pipeline()
        p.cfg.notesVault = vault.root.path
        p.cfg.bots = ["Atlas": "Atlas", "Atlas Two": "Atlas-2"]
        p.cfg.orcaPath = "/usr/bin/true" // Never run: the launch is replaced.
        p.cfg.snippets = ["office address": "address", "note to self": "self text", "Atlas": "atlas text", "scratch that": "scratch text",
                          "kube notes": "kube text", "Café number 4": "table", "what's this error": "error text"]
        p.cfg.screenQuestions = true
        p.app.liveConfig = { [unowned p] in p.cfg }
        p.app.windowPicture = window()
        p.app.confirm = { _, _, _ in .apply }
        p.app.performQuick = { _ in XCTFail("quick command"); return "" }
        p.app.append = { self.records.append($0) }
        return p
    }

    /// One window, and nothing that speaks against a picture of it.
    private func window() -> WindowPicture {
        let frame = CGRect(x: 10, y: 20, width: 800, height: 600)
        var w = WindowPicture()
        w.request = { XCTFail("asked macOS for access"); return false }
        w.allowed = { true }
        w.secureInput = { false }
        w.secureField = { _ in false }
        w.subrole = { _ in "AXStandardWindow" }
        w.frame = { _ in frame }
        w.windows = { [.init(id: 7, pid: 1, frame: frame)] }
        w.capture = { [pictures] _, _, ready in
            guard await ready() else { return nil }
            pictures.add("picture")
            return ScreenQuestionTests.drawing()
        }
        return w
    }

    /// Everything that was added to the daily note, without the times.
    private var noted: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: vault.url("Journal").path)) ?? []
        return files.sorted().flatMap { (vault.text("Journal/" + $0) ?? "").split(separator: "\n").map { String($0.dropFirst("- 14:05 ".count)) } }
    }

    /// What the settings page is told.
    private func state(_ p: Pipeline) -> [String: Any] {
        let body = p.app.handleWeb(.init(method: "GET", path: "/api/state", query: [:], headers: [:], body: Data())).body
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }

    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0..<250 where !done() { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    // MARK: Who gets it

    func testOneCommandGetsTheRequest() async throws {
        enum Went: Equatable { case note(String), bot(String), snippet(String), nowhere(String) }
        for (request, went) in [
            ("Tell Atlas to make a note to self", .bot("to make a note to self")),
            ("Ask Atlas: note to self, call back", .bot("note to self, call back")),
            ("Tell Atlas to insert the office address", .bot("to insert the office address")),
            ("Tell Atlas to scratch that", .bot("to scratch that")),
            ("Make a note to self, tell Atlas to rest", .note("tell Atlas to rest")),
            ("Note to self: ask Atlas Two about the build", .note("ask Atlas 2 about the build")),
            ("Note to self, insert the office address", .note("insert the office address")),
            ("Note to self, scratch that", .note("scratch that")),
            ("Scratch that", .nowhere("scratch")),
            // A name that is also a command counts only behind "insert" or "paste".
            ("Insert note to self", .snippet("self text")),
            ("Paste Atlas", .snippet("atlas text")),
            ("insert scratch that", .snippet("scratch text")),
            ("Note to self", .nowhere("note")),
            ("Tell Atlas", .nowhere("bot message")),
        ] as [(String, Went)] {
            for wake in ["", "Hey Claude, "] {
                try reset()
                let p = pipeline()
                await p.ask(wake + request, .selected(p.item))
                var note = [String](), bot = [String](), snippet = [String](), kind = ""
                switch went {
                case .note(let text): (note, kind) = ([text], "note")
                case .bot(let text): (bot, kind) = ([text], "bot message")
                case .snippet(let text): (snippet, kind) = ([text], "snippet")
                case .nowhere(let by): kind = by
                }
                XCTAssertEqual(noted, note, wake + request)
                XCTAssertEqual(sends.all, bot, wake + request)
                XCTAssertEqual(p.sent, snippet, wake + request)
                XCTAssertEqual(records.map(\.outputMode), [kind], wake + request)
                XCTAssertTrue(p.messages.isEmpty && p.withheld.isEmpty && pictures.all.isEmpty, wake + request)
                XCTAssertEqual(vault.pending, "")
            }
        }
    }

    /// A question about the screen comes after every command, so the same words inside one never take a picture. With or
    /// without the setting, and with or without highlighted text, a command gets exactly what it gets on its own.
    func testScreenQuestionWordsInsideACommand() async throws {
        for (request, kind, text) in [
            ("Note to self, what's this error?", "note", "what's this error?"),
            ("Tell Atlas what's this error", "bot message", "what's this error"),
            ("Ask Atlas: what's on my screen?", "bot message", "what's on my screen?"),
            ("Insert what's this error", "snippet", "error text"),
            ("Paste snippet what's this error?", "snippet", "error text"),
            // Hesitations are words of the note or message like any other. Only a question loses them.
            ("Um, note to self, um, what's this, uh, error?", "note", "um, what's this, uh, error?"),
            ("Note to self, um, order more, uh, cable", "note", "um, order more, uh, cable"),
            ("Note, uh, to self, what's this error?", "note", "what's this error?"),
            ("Um, tell Atlas, um, what's this, uh, error?", "bot message", "um, what's this, uh, error?"),
            ("Tell Atlas, um, the build, uh, passed", "bot message", "um, the build, uh, passed"),
            ("Um, insert what's this error", "snippet", "error text"),
        ] {
            for wake in ["", "Hey Claude, "] {
                for highlight in [Highlight.empty, .selected(Pipeline().item), .unsupported] {
                    for on in [true, false] {
                        try reset()
                        let p = pipeline(), label = "\(wake)\(request), setting \(on)"
                        p.cfg.screenQuestions = on
                        await p.ask(wake + request, highlight)
                        XCTAssertEqual([noted, sends.all, p.sent], [kind == "note" ? [text] : [], kind == "bot message" ? [text] : [], kind == "snippet" ? [text] : []], label)
                        XCTAssertEqual(records.map(\.outputMode), [kind], label)
                        XCTAssertTrue(p.messages.isEmpty && pictures.all.isEmpty, label)
                    }
                }
            }
        }
    }

    /// The question itself, next to a snippet with its name and with everything else set up.
    func testScreenQuestionWithEverythingSetUp() async throws {
        for request in ["What's this error?", "What's this, uh, error?", "Hey Claude, um, what's this error?"] {
            try reset()
            let p = pipeline()
            await p.ask(request)
            XCTAssertEqual(pictures.all.count, 1, request)
            XCTAssertTrue(p.messages.count == 1 && p.messages[0].contains(#""image""#), request)
            XCTAssertEqual(records.map(\.outputMode), ["screen question"], request)
            // Highlighted text is sent instead of a picture.
            await p.ask(request, .selected(p.item))
            XCTAssertEqual(pictures.all.count, 1, request)
            XCTAssertTrue(p.messages.count == 2 && p.messages[1].contains("selectedText"), request)
            XCTAssertTrue(noted.isEmpty && sends.all.isEmpty && p.sent.isEmpty, request)
        }
    }

    /// Nothing set up, as after an update. Claude gets everything as it was said, apart from what says that it isn't set up.
    func testEverythingOff() async throws {
        for request in ["Tell Atlas what's this error", "Ask Atlas: what's on my screen?", "Tell bot Nobody hello", "Insert what's this error",
                        "What's this, uh, error?", "What's on my screen?", "Um, tell Atlas the build, uh, passed"] {
            try reset()
            let p = pipeline()
            (p.cfg.notesVault, p.cfg.bots, p.cfg.snippets, p.cfg.screenQuestions) = ("", [:], [:], false)
            await p.ask(request)
            XCTAssertEqual(p.messages, [request])
            XCTAssertEqual(records.map(\.outputMode), ["local"], request)
            XCTAssertTrue(pictures.all.isEmpty && sends.all.isEmpty && p.sent.isEmpty, request)
        }
        for (request, reply) in [("Note to self, what's this error?", "Voice notes are not set up yet."), ("Insert snippet office address", "There is no snippet"),
                                 ("Scratch that", "“Scratch that” is not set up yet.")] {
            try reset()
            let p = pipeline()
            (p.cfg.notesVault, p.cfg.bots, p.cfg.snippets, p.cfg.screenQuestions) = ("", [:], [:], false)
            await p.ask(request)
            XCTAssertTrue(p.messages.isEmpty && pictures.all.isEmpty && noted.isEmpty, request)
            XCTAssertTrue(p.screen.messages.last?.hasPrefix(reply) == true, p.screen.messages.last ?? request)
        }
    }

    /// Every row of the phrase file, with each feature on or off. One that is off changes nothing for the others.
    func testPhrasesWithEachFeatureOnOrOff() throws {
        let rows = try String(contentsOfFile: "test-phrases/commands.tsv", encoding: .utf8).split(separator: "\n").map { $0.components(separatedBy: "\t") }
        XCTAssertGreaterThan(rows.count, 190)
        for setup in 0..<8 {
            var cfg = pipeline().cfg
            let (notes, bots, snippets) = (setup & 1 > 0, setup & 2 > 0, setup & 4 > 0)
            if !notes { cfg.notesVault = "" }
            if !bots { cfg.bots = [:] }
            if !snippets { cfg.snippets = [:] }
            for row in rows {
                let words = SpokenWords(Fillers.apply(row[0])).words // hesitations in the opening don't count
                var expected = row[1]
                // Not set up: only the plain wording says so. An unknown snippet is always reported.
                if !notes, expected == "note" || expected == "-" { expected = words.starts(with: ["note", "to", "self"]) ? "note" : "-" }
                if !bots, expected == "bot message" { expected = "-" }
                if !snippets, expected == "snippet", words.dropFirst().first != "snippet" { expected = "-" }
                let found = VoiceCommands.match(Dictation.text(row[0], fillers: nil), config: cfg)
                XCTAssertEqual(found.map { type(of: $0).kind } ?? "-", expected, "\(row[0]), notes \(notes), bots \(bots), snippets \(snippets)")
            }
        }
    }

    /// A command that isn't sure asks. None of the others, and not Claude either, gets the words instead.
    func testDoubtfulCommandsAskAndStop() async throws {
        for (request, kind, reply) in [
            ("Note to sell Atlas the old desk", "note", "Did you mean “note to self”?"),
            ("Note to self employed people, tell Atlas to rest", "note", "Did you mean “note to self”?"),
            ("Tell Atlus to make a note to self", "bot message", "Did you mean Atlas?"),
            ("Ask Atlus, note to self, call back", "bot message", "Did you mean Atlas?"),
            ("Insert snippet Atlus", "snippet", "There is no snippet called “atlus”."),
            ("Insert snippet note to sell", "-", ""), // "to" makes it a sentence, which Claude gets as before
        ] {
            try reset()
            let p = pipeline()
            p.app.confirm = { _, _, _ in XCTFail(request); return .apply }
            await p.ask(request, .selected(p.item))
            XCTAssertTrue(noted.isEmpty && sends.all.isEmpty && p.sent.isEmpty && p.withheld.isEmpty, request)
            XCTAssertEqual(vault.pending, "", request)
            guard kind != "-" else { XCTAssertEqual(p.messages.count, 1, request); continue }
            XCTAssertTrue(p.messages.isEmpty, request)
            XCTAssertEqual(records.map(\.outputMode), [kind], request)
            XCTAssertTrue(p.screen.messages.last?.hasPrefix(reply) == true, p.screen.messages.last ?? request)
        }
    }

    /// A hesitation in the opening doesn't send private words to Claude. The text after it stays as it was said.
    func testHesitationsInAnOpening() async throws {
        for (request, kind, text) in [
            ("Tell, um, Atlas, review, um, this", "bot message", "review, um, this"), ("Tell um Atlas um two people are coming", "bot message", "um 2 people are coming"),
            ("Tell bot, uh, Atlas, review this code", "bot message", "review this code"), ("Mhm, tell Atlas: -5 degrees", "bot message", "-5 degrees"),
            ("Ask... ummm... Atlas... is it done?", "bot message", "is it done?"), ("Tell, mm, Back, u-uh, Room, hello", "bot message", "hello"),
            ("Tell, uh, Um, the build, um, passed", "bot message", "the build, um, passed"), ("Tell Um, um, hello", "bot message", "um, hello"),
            ("Mhm, please tell, erm, Atlas hello", "bot message", "hello"), ("Tell, um, at last, hello", "bot message", "hello"),
            ("Mm, note to self, review, uh, this code", "note", "review, uh, this code"), ("U-um, note to self, .env is missing", "note", ".env is missing"),
            ("Note to, mhm, self, um, call Sam", "note", "um, call Sam"), ("Okay, mm, make a note, mhm, to, hmm, self: -12 degrees", "note", "-12 degrees"),
            ("Insert, um, the office address", "snippet", "address"), ("Insert the, uh, office, mm, address", "snippet", "address"),
            ("Mm, paste, uhh, Hmm Café", "snippet", "hmm text"), ("Scratch, um, that", "scratch", ""),
            // A doubt asks, here too.
            ("Tell, um, Atlus, review this code", "bot message", "Did you mean Atlas?"), ("Mm, note to sell review this code", "note", "Did you mean “note to self”?"),
            ("Tell, uh, Atlas", "bot message", "Say what to tell Atlas."), ("Insert, um, snippet nothing", "snippet", "There is no snippet called “nothing”."),
        ] {
            for wake in ["", "Hey Claude, ", "Mhm, hey Claude, ", "Hey, um, Claude, "] {
                for fn in [false, true] where !fn || wake == "Hey Claude, " {
                    try reset()
                    let p = pipeline(), label = "\(fn ? "fn" : "ask"): \(wake)\(request)"
                    p.cfg.removeFillers = false // it is about dictation only
                    p.cfg.bots.merge(["Back Room": "back-room", "at last": "Atlas"]) { a, _ in a }
                    if request.contains("Um,") { p.cfg.bots["Um"] = "Um" } // a real name comes first
                    p.cfg.snippets["Hmm Café"] = "hmm text"
                    if fn { await p.run(wake + request, .selected(p.item)) } else { await p.ask(wake + request, .selected(p.item)) }
                    XCTAssertTrue(p.messages.isEmpty && pictures.all.isEmpty, label)
                    let got = noted + sends.all + p.sent
                    if fn {
                        XCTAssertTrue(p.screen.messages.last?.hasPrefix("For this command, hold left ⌃⌥") == true, label)
                        XCTAssertEqual(got, [], label)
                        continue
                    }
                    XCTAssertEqual(records.map(\.outputMode), [kind], label)
                    if got.isEmpty { XCTAssertTrue(text.isEmpty || p.screen.messages.last?.hasPrefix(text) == true, label) } else { XCTAssertEqual(got, [text], label) }
                }
            }
        }
    }

    /// Ordinary requests keep their hesitations and go where they went.
    func testHesitationsInOrdinaryRequests() async throws {
        for request in ["Tell, um, my boss that the build passed", "Ask, uh, Atlas-related people", "Insert, um, a table here", "Mm, what's the weather like in, uh, spring?",
                        "Tell me, um, about Atlas", "Um, tell a joke about, uh, notes", "Mhm, tell Nobody hello"] {
            try reset()
            let p = pipeline()
            await p.ask(request)
            XCTAssertEqual(p.messages, [request])
        }
    }

    private static let leadIns = ["Okay, ", "Ok ", "So ", "And ", "Also, ", "Oh, ", "Well, ", "Alright, ", "All right, ", "Hey, ", "Claude, ", "Just ",
                                  "Actually, ", "Right. ", "Yeah, ", "Yes. ", "Then ", "But ", "Please ", "Can you ", "Could you please ", "Would you ",
                                  "Will you ", "I would like to ", "Let me ", "I want to ", "I need to ", "I have to ", "I'd like to ", "I’d like to ",
                                  "Um, okay, ", "Okay, um, so ", "So, can you, uh, just ", "Mm, hey, Claude, okay, could you, hmm, please "]

    /// What people say first doesn't send private words to Claude. The message after the name stays as it was said.
    func testLeadInsInFrontOfAMessageOrSnippet() async throws {
        for lead in Self.leadIns {
            for (request, kind, text) in [
                ("tell Atlas, okay, so, um, review: -5 degrees, please", "bot message", "okay, so, um, review: -5 degrees, please"),
                ("ask, um, Atlas Two about .env", "bot message", "about .env"), ("message bot Atlas: just a test", "bot message", "just a test"),
                ("insert the office address", "snippet", "address"), ("paste Atlas, please", "snippet", "atlas text"),
                ("tell Atlus the build passed", "bot message", "Did you mean Atlas?"), ("insert snippet nothing", "snippet", "There is no snippet called “nothing”."),
            ] {
                for (wake, fn) in [("", false), ("Hey Claude, ", false), ("Hey Claude, ", true)] {
                    try reset()
                    let p = pipeline(), label = "\(fn ? "fn" : "ask"): \(wake)\(lead)\(request)"
                    if fn { await p.run(wake + lead + request, .selected(p.item)) } else { await p.ask(wake + lead + request, .selected(p.item)) }
                    XCTAssertTrue(p.messages.isEmpty && pictures.all.isEmpty && noted.isEmpty, label)
                    let got = sends.all + p.sent
                    if fn {
                        XCTAssertTrue(p.screen.messages.last?.hasPrefix("For this command, hold left ⌃⌥") == true && got.isEmpty, label)
                        continue
                    }
                    XCTAssertEqual(records.map(\.outputMode), [kind], label)
                    if got.isEmpty { XCTAssertTrue(p.screen.messages.last?.hasPrefix(text) == true, label) } else { XCTAssertEqual(got, [text], label) }
                }
            }
            // What follows decides, as without them.
            for request in ["tell me about Atlas", "tell everyone to wait", "insert a table here", "ask Claude to help", "tell Atlas-related people", "paste the song",
                            "I told Atlas", "see what Atlas says", "insert the office address into an email"] {
                try reset()
                let p = pipeline()
                await p.ask(lead + request)
                XCTAssertEqual(p.messages.count, 1, lead + request)
                XCTAssertTrue(sends.all.isEmpty && p.sent.isEmpty && noted.isEmpty, lead + request)
            }
        }
    }

    /// As few hesitations as possible are left out, so a name or a message that has one keeps it.
    func testFewestHesitationsAreLeftOut() async throws {
        for (request, text) in [
            ("Insert Um, uh, ticket", "um text"), ("Insert, uh, Um ticket", "um text"), ("Insert er, uh, ticket", "er text"), ("Insert ER, uh, ticket", "er text"),
            ("Insert, um, uh, ticket", "um text"), ("Insert, hmm, uh, ticket", "plain text"), ("Insert, mm, hmm, mhm, uh, hmm, ticket", "plain text"),
            ("Hey Claude, hey Claude, tell Atlas, replace er with or", "replace er with or"), ("Hey Cloud, hey Cloud, tell Atlas, replace er with or", "replace er with or"),
            ("Hey Claude, hey Claude, note to self, replace er with or", "replace er with or"),
            ("Um, uh, tell, um, uh, Atlas, replace er with or", "replace er with or"),
            ("Mm, tell, mm, bot, mm, mm, mm, Atlas, replace er with or", "replace er with or"),
        ] {
            for wake in request.hasPrefix("Hey") ? [""] : ["", "Hey Claude, "] {
                try reset()
                let p = pipeline()
                p.cfg.snippets.merge(["ticket": "plain text", "Um ticket": "um text", "ER ticket": "er text"]) { a, _ in a }
                await p.ask(wake + request, .selected(p.item))
                XCTAssertEqual(noted + sends.all + p.sent, [text], wake + request)
                XCTAssertTrue(p.messages.isEmpty, wake + request)
            }
        }
    }

    /// "At, um, last" is still the phrase a word fix is for. Each fix is applied once.
    func testWordFixWithAHesitationInside() async throws {
        for (request, kind, text) in [
            ("Tell at, um, last, review um this cube", "bot message", "review um this kube"), ("Tell bot at uh last, review this code", "bot message", "review this code"),
            ("Note, um, to shelf, call the kube's owner", "note", "call the kube's owner"), ("Okay, paste cube, mm, pages", "snippet", "kube text"),
            ("Tell, um, at, um, last, 20 uh people", "bot message", "20 uh people"), ("Tell at, um, last", "bot message", "Say what to tell Atlas."),
        ] {
            for wake in ["", "Hey Claude, ", "Hey, um, Claude, "] {
                for fn in [false, true] where !fn || wake == "Hey Claude, " {
                    try reset()
                    let p = pipeline(), label = "\(fn ? "fn" : "ask"): \(wake)\(request)"
                    p.cfg.replacements = ["at last": "Atlas", "to shelf": "to self", "cube pages": "kube notes", "cube": "kube", "kube": "KUBE twice"]
                    if fn { await p.run(wake + request, .selected(p.item)) } else { await p.ask(wake + request, .selected(p.item)) }
                    XCTAssertTrue(p.messages.isEmpty, label)
                    let got = noted + sends.all + p.sent
                    if fn {
                        XCTAssertTrue(p.screen.messages.last?.hasPrefix("For this command, hold left ⌃⌥") == true && got.isEmpty, label)
                        continue
                    }
                    XCTAssertEqual(records.map(\.outputMode), [kind], label)
                    let expected = text.replacingOccurrences(of: "the kube", with: "the KUBE twice")
                    if got.isEmpty { XCTAssertTrue(p.screen.messages.last?.hasPrefix(text) == true, label) } else { XCTAssertEqual(got, [expected], label) }
                }
            }
        }
        // Without the hesitation it is no command either.
        for request in ["Tell at, um, least one person", "Ask, um, at the desk at last"] {
            try reset()
            let p = pipeline()
            p.cfg.replacements = ["at last": "Atlas"]
            await p.ask(request)
            XCTAssertEqual(p.messages.count, 1, request)
        }
    }

    /// After a number only "mm" is a unit, and only in an opening. Dictation keeps every one of them.
    func testHesitationAfterANumber() async throws {
        for (request, kind, text) in [
            ("Tell 10 uh 4, 5 um people", "bot message", "5 um people"), ("Tell 10 mmm 4, hello", "bot message", "hello"), ("Tell ten er four, hello", "bot message", "hello"),
            ("Note 2 mhm self, 5 mm is enough", "note", "5 mm is enough"), ("Insert room 1, uh, 2", "snippet", "room text"),
            ("Insert 5 uh", "snippet", "five text"), ("Insert five um", "snippet", "five text"),
            ("Insert 5 mm", "-", ""), ("Insert 5 Mm", "-", ""), ("Insert 5  mm", "-", ""), ("Insert 5 \t MM", "-", ""), ("Insert five mm", "-", ""),
            ("Insert five   Mm", "-", ""),
        ] {
            for wake in ["", "Hey Claude, "] {
                try reset()
                let p = pipeline()
                p.cfg.bots["104"] = "Radio"
                p.cfg.snippets.merge(["five": "five text", "room twelve": "room text"]) { a, _ in a }
                await p.ask(wake + request)
                XCTAssertEqual(p.messages.count, kind == "-" ? 1 : 0, wake + request)
                XCTAssertEqual(noted + sends.all + p.sent, kind == "-" ? [] : [text], wake + request)
            }
        }
        for text in ["10 uh 4 people", "5 um", "5 mm wide"] { XCTAssertEqual(Fillers.apply(text), text) }
    }

    /// The four offline edits work with a hesitation, so the highlighted text stays on this Mac.
    func testHesitationsInAnOfflineEdit() async {
        for (request, text) in [("Uh, turn this into bullet points", "• original"), ("Um, number these lines", "1. original"), ("Make this, um, uppercase", "ORIGINAL"),
                                ("Mm, remove the, uh, extra spaces.", "original"), ("number these lines, um", "1. original")] {
            for wake in ["", "Hey Claude, ", "Um, hey Claude, ", "Mhm, hey, um, Claude, "] {
                let p = pipeline()
                await p.ask(wake + request, .selected(p.item))
                XCTAssertEqual(p.sent, [text], wake + request)
                XCTAssertTrue(p.messages.isEmpty, wake + request)
            }
            let fn = pipeline()
            await fn.run("Hey Claude, " + request, .selected(fn.item))
            XCTAssertTrue(fn.screen.messages.last?.hasPrefix("For offline edits, select text and hold left ⌃⌥") == true, request)
            XCTAssertTrue(fn.messages.isEmpty && fn.sent.isEmpty, request)
            // Plain dictation of the same words stays local too.
            let typed = pipeline()
            typed.cfg.outputMode = .claude
            typed.app.polish = { text, _, _ in XCTFail(text); return text }
            await typed.run(request)
            XCTAssertEqual(typed.sent, [Dictation.text(request, fillers: typed.cfg.fillerWords)])
        }
        for request in ["Um, turn this into a poem", "Okay, make this uppercase", "Uh, number these pages"] {
            let p = pipeline()
            p.replies = ["done"]
            await p.ask(request, .selected(p.item))
            XCTAssertEqual(p.messages.count, 1, request)
        }
    }

    /// Recognition puts its commas where it likes, and the highlight stays on the Mac all the same.
    func testCommasInAnOfflineEdit() async {
        for (words, text) in [("turn this into|bullet points", "• original"), ("number|these lines", "1. original"), ("number these|lines", "1. original"),
                              ("make this|uppercase", "ORIGINAL"), ("make|this upper case", "ORIGINAL"), ("remove the|extra spaces", "original")] {
            for pause in [" um ", ", um ", " um, ", ", um, ", "... um ", " – um – ", " — um, ", "… um… ", ", um, uh "] {
                let request = words.replacingOccurrences(of: "|", with: pause)
                for wake in ["", "Hey Claude, ", "Hey, um Claude, "] {
                    let p = pipeline()
                    await p.ask(wake + request, .selected(p.item))
                    XCTAssertEqual(p.sent, [text], wake + request)
                    XCTAssertTrue(p.messages.isEmpty, wake + request)
                }
                let fn = pipeline()
                await fn.run("Hey Claude, " + request, .selected(fn.item))
                XCTAssertTrue(fn.screen.messages.last?.hasPrefix("For offline edits, select text and hold left ⌃⌥") == true, request)
                XCTAssertTrue(fn.messages.isEmpty && fn.sent.isEmpty, request)
                // Dictation keeps the punctuation it had.
                let typed = pipeline()
                await typed.run(request)
                XCTAssertEqual(typed.sent, [Dictation.text(request, fillers: typed.cfg.fillerWords)])
            }
        }
        // It is still the whole request and nothing else.
        for request in ["Number, uh these lines, and sort them", "Make this, um uppercase or lowercase", "Number, um these pages", "So, number, uh these lines",
                        "Turn this into, um bullet", "Turn this, um bullet points", "Make this, um uppercase + bold"] {
            XCTAssertNil(LocalEdit.requested(request), request)
        }
    }

    /// The menu drops its Cancel as soon as it is too late for one, whatever the request is.
    func testMenuRefreshesWhenItIsTooLate() async {
        let requests: [(String, (Pipeline, @escaping () async -> Void) -> Void)] = [
            ("pause the music", { p, work in p.app.performQuick = { _ in await work(); return "Paused" } }),
            ("tell Atlas the build passed", { _, work in Orca.launch = { _, _, _ in await work(); return Self.receipt } }),
        ]
        for (request, hook) in requests {
            let p = pipeline(), entered = expectation(description: request), gate = AsyncStream<Void>.makeStream()
            nonisolated(unsafe) var seen = [Bool?]()
            p.app.refreshMenu = { [unowned p] in seen.append(self.state(p)["agentLate"] as? Bool) }
            hook(p) {
                entered.fulfill()
                for await _ in gate.stream {}
            }
            let asking = Task { await p.ask(request) }
            await fulfillment(of: [entered], timeout: 5)
            await MainActor.run {}
            XCTAssertEqual(seen, [true], request)
            gate.continuation.finish()
            await asking.value
            await p.run("Hey Claude, stop")
            XCTAssertEqual(p.screen.messages.last, "Claude isn't working on anything")
        }
    }

    /// Commands are looked for many times in a long request with many hesitations. That must not be noticeable.
    func testLongRequestIsMatchedQuickly() {
        var cfg = pipeline().cfg
        cfg.replacements = Dictionary(uniqueKeysWithValues: (0..<40).map { ("wrong phrase \($0)", "right \($0)") })
        let text = "Explain " + String(repeating: "um, ", count: 24) + String(repeating: "this project ", count: 425)
        let clock = ContinuousClock()
        let times = (0..<5).map { _ in
            clock.measure {
                XCTAssertNil(VoiceCommands.match(heard: [text, nil], corrected: [Dictation.text(cfg.applyReplacements(text), fillers: nil), nil], config: cfg))
            }
        }
        print("LONG REQUEST", times.map { "\($0)" }.joined(separator: " "))
        XCTAssertLessThan(times.min()!, .milliseconds(150)) // far less in a release build
    }

    /// A hesitation and a word fix together. The wake phrase counts after both.
    func testWordFixAfterAHesitationAndTheWakePhrase() async throws {
        for (request, fix, kind, text) in [
            ("tell at last, review this code", ["at last": "Atlas"], "bot message", "review this code"),
            ("note to shelf, review this code", ["shelf": "self"], "note", "review this code"),
            ("paste cube notes", ["cube": "kube"], "snippet", "kube text"),
        ] {
            for start in ["", "Um, ", "Hey Claude, ", "Um, hey Claude, ", "Uh, hey Cloud, ", "Please, hey Claude, ", "Um, hey Claude, um, ", "Mhm, hey Claude, "] {
                try reset()
                let p = pipeline()
                p.cfg.replacements = fix
                await p.ask(start + request, .selected(p.item))
                XCTAssertEqual(noted + sends.all + p.sent, [text], start + request)
                XCTAssertEqual(records.map(\.outputMode), [kind], start + request)
                XCTAssertTrue(p.messages.isEmpty, start + request)
            }
        }
        // With fn a hesitation in front is still ordinary dictation.
        let p = pipeline()
        await p.run("Um, hey Claude, tell Atlas the build passed")
        XCTAssertEqual(p.sent, ["Hey Claude, tell Atlas the build passed"])
    }

    /// A word fix settles a doubt, but never as another kind of command.
    func testWordFixCannotChangeTheKindOfCommand() async throws {
        for (request, fix, kind, text) in [
            ("Tell Atlus review this code", ["Atlus": "Atlas"], "bot message", "review this code"),
            ("Note to sell review this code", ["sell": "self"], "note", "review this code"),
            ("Tell Atlus review this code", ["tell Atlus": "note to self"], "bot message", ""),
            ("Tell Atlas", ["tell Atlas": "insert Atlas"], "bot message", ""),
            ("Note to sell review this code", ["note to sell": "tell Atlas"], "note", ""),
            ("Note to sell review this code", ["note to sell": "what's this error"], "note", ""),
            ("Insert snippet Atlus", ["insert snippet": "tell Atlas"], "snippet", ""),
        ] {
            for wake in ["", "Hey Claude, "] {
                try reset()
                let p = pipeline()
                p.cfg.replacements = fix
                await p.ask(wake + request)
                XCTAssertEqual(noted + sends.all + p.sent, text.isEmpty ? [] : [text], wake + request)
                XCTAssertEqual(records.map(\.outputMode), [kind], wake + request)
                XCTAssertTrue(p.messages.isEmpty && pictures.all.isEmpty, wake + request)
            }
        }
    }

    /// One bad snippet stops every save. Pictures go off all the same, and can't come on.
    @MainActor func testPicturesGoOffWhenTheFileCannotBeSaved() async throws {
        let p = Pipeline(), url = vault.store.appendingPathComponent("config.json")
        p.cfg.snippets = ["bad": ""]
        p.cfg.screenQuestions = true
        p.app.windowPicture = window()
        try p.cfg.encoded().write(to: url)
        p.app.settings = ConfigFile(url)
        try p.app.loadSettings {}
        p.app.windowPicture.request = { XCTFail("asked macOS for access"); return false }
        p.app.toggleScreenQuestions()
        XCTAssertFalse(p.app.liveConfig().screenQuestions)
        let said = p.screen.messages.last ?? ""
        XCTAssertTrue(said.hasPrefix("Screen questions are off, but only until Ten4 restarts or you reload the config") && said.contains("could not be saved"), said)
        p.cfg = p.app.liveConfig()
        await p.ask("what's this warning?")
        XCTAssertTrue(pictures.all.isEmpty)
        p.app.toggleScreenQuestions()
        XCTAssertFalse(p.app.liveConfig().screenQuestions)
        XCTAssertEqual(p.screen.messages.last, "Could not save settings. Check config.json and reload.")
        XCTAssertTrue(try JSONDecoder().decode(Config.self, from: Data(contentsOf: url)).screenQuestions, "the file is left alone")
    }

    // MARK: Text

    func testMinusBeforeANumberStays() async {
        let p = pipeline()
        await p.ask("Note to self, -5 tonight, cover the plants")
        await p.ask("Okay, note to self: -$10 from Sam")
        await p.ask("Note to self - 12 bags")
        await p.ask("Tell Atlas: -5 degrees")
        XCTAssertEqual(noted, ["-5 tonight, cover the plants", "-$10 from Sam", "12 bags"])
        XCTAssertEqual(sends.all, ["-5 degrees"])
    }

    /// Saved the way the settings page does it.
    @MainActor func testSavedWordFixesReachEveryCommand() async throws {
        let p = pipeline(), url = vault.store.appendingPathComponent("config.json"), settings = AppDelegate()
        settings.hud = Screen()
        settings.settings = ConfigFile(url)
        try JSONEncoder().encode(p.cfg).write(to: url)
        try settings.loadSettings {}
        let fixes: [String: Any] = ["replacements": ["cube": "kube", "Atlus": "Atlas", "note to sell": "note to self"],
                                    "basedOn": ["replacements": try XCTUnwrap(p.cfg.revisions["replacements"])]]
        let saved = settings.handleWeb(.init(method: "PUT", path: "/api/config", query: [:], headers: [:], body: try JSONSerialization.data(withJSONObject: fixes)))
        XCTAssertEqual(saved.status, 200)
        p.cfg = try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))

        // In the text, and in the words that make it a command.
        for request in ["Note to self, the cube is up", "Note to sell the cube is down", "Tell Atlas the cube is up", "Tell Atlus the cube is down",
                        "Insert cube notes", "Paste Atlus"] { await p.ask(request) }
        XCTAssertEqual(noted, ["the kube is up", "the kube is down"])
        XCTAssertEqual(sends.all, ["the kube is up", "the kube is down"])
        XCTAssertEqual(p.sent, ["kube text", "atlas text"])
        XCTAssertTrue(p.messages.isEmpty)
    }

    // MARK: Two at once

    /// A stop closes the preview. The note was kept before that, so it still arrives.
    func testStopWithAPreviewOpenWhileANoteIsAdded() async {
        let p = pipeline(), gate = DispatchSemaphore(value: 0), open = expectation(description: "preview")
        nonisolated(unsafe) var settling = false
        vault.notes.settle = { settling = true; gate.wait() }
        p.app.confirm = { job, text, review in
            await EditPreview().ask(job, text: text, review: review) { _, _ in open.fulfill() }
        }
        p.app.paster.lastResult = "newer text"
        let note = Task { await p.ask("note to self, order more cable") }
        await wait("note kept") { settling }
        let message = Task { await p.ask("tell Atlas the build passed") }
        await fulfillment(of: [open], timeout: 5)

        // The preview still waits for an answer, so nothing else starts.
        await p.run("Hey Claude, tell me a story")
        XCTAssertEqual(p.screen.messages.last, "Ten4 is still working on your last request.\nHold fn and say “Hey Claude, stop” to cancel.")
        XCTAssertEqual(state(p)["agentLate"] as? Bool, false)
        XCTAssertTrue(p.messages.isEmpty)

        await p.run("Hey Claude, stop")
        await message.value
        XCTAssertEqual(p.screen.messages.last, "Cancelled the request")
        XCTAssertEqual(records.map(\.claudeError), ["cancelled"])
        XCTAssertEqual(p.app.paster.lastResult, "newer text")

        // Only the note is left. It can't be stopped, and nobody waits for it.
        await p.run("Hey Claude, stop")
        XCTAssertTrue(p.screen.messages.last?.hasPrefix("Too late to cancel.") == true)
        await p.run("Hey Claude, tell me a story")
        XCTAssertEqual(p.messages.count, 1)
        gate.signal()
        await note.value
        XCTAssertEqual(p.screen.messages.last, "Noted.")
        XCTAssertEqual(noted, ["order more cable"])
        XCTAssertTrue(sends.all.isEmpty)
        XCTAssertEqual(Claude.cancel(), .nothing)
    }

    /// Where Ten4 doesn't listen for "Hey Claude", fn would type the words, so the busy text points to the menu.
    func testBusyTextWhereFnWouldTypeTheWords() async {
        let (fn, menu) = ("Hold fn and say “Hey Claude, stop” to cancel.", "To cancel, choose Cancel request in the Ten4 menu.")
        for (what, off, profiles, hint) in [("normal", false, [:], fn), ("trigger off", true, [:], menu), ("profile", false, ["org.editor": "terminal"], menu),
                                            ("profile of another app", false, ["org.other": "terminal"], fn), ("both", true, ["org.editor": "email"], menu)] {
            let p = pipeline(), entered = expectation(description: what), gate = AsyncStream<Void>.makeStream()
            p.cfg.disableWake = off
            p.cfg.profiles = profiles
            p.app.transport = { _, _, _ in
                entered.fulfill()
                for await _ in gate.stream {}
                return #"{"type":"result","result":"done"}"#
            }
            let asking = Task { await p.ask("who wrote this book?") }
            await fulfillment(of: [entered], timeout: 5)
            await MainActor.run { p.app.showBusy() }
            XCTAssertEqual(p.screen.messages.last, "Claude is still working on “who wrote this book?”.\n" + hint, what)

            // Saying it does what the text promises.
            var target = p.target
            target.profile = target.recordingProfile(p.cfg)
            await p.process("Hey Claude, stop", "Editor", target)
            XCTAssertEqual(state(p)["agentBusy"] as? Bool, hint == menu, what)
            XCTAssertEqual(p.sent.isEmpty, hint == fn, what)
            _ = p.app.handleWeb(.init(method: "POST", path: "/api/agent/cancel", query: [:], headers: [:], body: Data()))
            gate.continuation.finish()
            await asking.value
            XCTAssertEqual(state(p)["agentBusy"] as? Bool, false, what)
        }
    }

    /// The note no longer holds Ask, so a question can follow at once. Stop ends the question and not the note.
    func testStopAScreenQuestionWhileANoteIsAdded() async {
        let p = pipeline(), gate = DispatchSemaphore(value: 0), entered = expectation(description: "capturing"), late = expectation(description: "answered late")
        let macOS = AsyncStream<Void>.makeStream()
        nonisolated(unsafe) var settling = false
        vault.notes.settle = { settling = true; gate.wait() }
        p.app.windowPicture.capture = { _, _, ready in
            entered.fulfill()
            for await _ in macOS.stream {}
            let go = await ready()
            XCTAssertFalse(go)
            late.fulfill()
            return nil
        }
        let note = Task { await p.ask("note to self, order more cable") }
        await wait("note kept") { settling }
        let question = Task { await p.ask("what's this error?") }
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertEqual(p.screen.messages.last, "Taking a picture of Editor’s front window…")
        await p.run("Hey Claude, tell me a story")
        XCTAssertEqual(p.screen.messages.last, "Claude is still working on “what's this error?”.\nHold fn and say “Hey Claude, stop” to cancel.")

        await p.run("Hey Claude, stop")
        await question.value
        XCTAssertEqual(p.screen.messages.last, "Cancelled the request")
        XCTAssertEqual(records.map(\.claudeError), ["cancelled"])
        macOS.continuation.finish()
        await fulfillment(of: [late], timeout: 5)
        XCTAssertTrue(p.messages.isEmpty)

        gate.signal()
        await note.value
        XCTAssertEqual(p.screen.messages.last, "Noted.")
        XCTAssertEqual(noted, ["order more cable"])
        XCTAssertEqual(vault.pending, "")
        XCTAssertEqual(Claude.cancel(), .nothing)
    }

    /// An open preview keeps Ask busy. One stop ends everything that waits, even a question that got past that.
    func testScreenQuestionWhileAPreviewIsOpen() async {
        let p = pipeline(), open = expectation(description: "preview"), entered = expectation(description: "capturing"), late = expectation(description: "answered late")
        let macOS = AsyncStream<Void>.makeStream()
        p.app.confirm = { job, text, review in
            await EditPreview().ask(job, text: text, review: review) { _, _ in open.fulfill() }
        }
        p.app.windowPicture.capture = { _, _, ready in
            entered.fulfill()
            for await _ in macOS.stream {}
            let go = await ready()
            XCTAssertFalse(go)
            late.fulfill()
            return nil
        }
        p.app.paster.lastResult = "newer text"
        let message = Task { await p.ask("tell Atlas the build passed") }
        await fulfillment(of: [open], timeout: 5)
        await p.run("Hey Claude, what's the error budget?") // the same check as for the Ask key
        XCTAssertTrue(p.screen.messages.last?.hasPrefix("Ten4 is still working") == true)
        XCTAssertTrue(p.messages.isEmpty && pictures.all.isEmpty)

        let question = Task { await p.ask("what's this error?") } // past the check
        await fulfillment(of: [entered], timeout: 5)
        await p.run("Hey Claude, stop")
        await message.value
        await question.value
        XCTAssertEqual(p.screen.messages.last, "Cancelled the request")
        XCTAssertEqual(records.map(\.claudeError), ["cancelled", "cancelled"])
        macOS.continuation.finish()
        await fulfillment(of: [late], timeout: 5)
        XCTAssertTrue(p.messages.isEmpty && sends.all.isEmpty)
        XCTAssertEqual(p.app.paster.lastResult, "newer text")
        XCTAssertEqual(Claude.cancel(), .nothing)

        // Ask is free again.
        p.app.windowPicture = window()
        await p.ask("what's this error?")
        XCTAssertEqual(pictures.all.count, 1)
        XCTAssertEqual(p.messages.count, 1)
    }

    /// Only a kept note frees Ask early. A message may still fail, and sending it twice has to be a choice.
    func testAskWaitsWhileAMessageIsSent() async {
        let p = pipeline(), release = DispatchSemaphore(value: 0), started = expectation(description: "launched")
        Orca.launch = { [sends] _, _, input in
            sends.add(input)
            started.fulfill()
            await withCheckedContinuation { c in DispatchQueue.global().async { release.wait(); c.resume() } }
            return Self.receipt
        }
        let message = Task { await p.ask("tell Atlas the build passed") }
        await fulfillment(of: [started], timeout: 5)
        try? await Task.sleep(for: .milliseconds(50)) // time for Ask to be freed, if it were
        await p.run("Hey Claude, tell me a story")
        XCTAssertTrue(p.messages.isEmpty)
        // Nothing here is Claude, and there is nothing left to stop.
        XCTAssertEqual(p.screen.messages.last, "Ten4 is still working on your last request.")
        XCTAssertEqual(state(p)["agentBusy"] as? Bool, true)
        XCTAssertEqual(state(p)["agentLate"] as? Bool, true)
        await p.run("Hey Claude, stop")
        XCTAssertTrue(p.screen.messages.last?.hasPrefix("Too late to cancel.") == true)
        release.signal()
        await message.value
        XCTAssertTrue(p.screen.messages.last?.hasPrefix("Sent to Atlas.") == true)
        await p.run("Hey Claude, tell me a story")
        XCTAssertEqual(p.messages.count, 1)
        XCTAssertEqual(sends.all, ["the build passed"])
    }

    /// Each request arrives once, whatever the one before it is still doing.
    func testTwoRequestsInARow() async {
        let p = pipeline(), gate = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var settling = false
        vault.notes.settle = { settling = true; gate.wait(); gate.signal() }
        let first = Task { await p.ask("note to self, order more cable") }
        await wait("note kept") { settling }
        await p.ask("tell Atlas the build passed")
        XCTAssertEqual(p.screen.messages.last, "Sent to Atlas. Its answer will be in Atlas's chat in Orca.")
        await p.ask("insert the office address")
        let second = Task { await p.ask("note to self, call Sam") }
        await wait("second note kept") { vault.pending.contains("call Sam") }
        gate.signal()
        await first.value
        await second.value
        XCTAssertEqual(noted, ["order more cable", "call Sam"])
        XCTAssertEqual(sends.all, ["the build passed"])
        XCTAssertEqual(p.sent, ["address"])
        XCTAssertEqual(vault.pending, "")
        XCTAssertEqual(Claude.cancel(), .nothing)
    }
}
