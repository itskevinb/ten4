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
        XCTAssertEqual(p.screen.messages.last, "Ten4 is still working on your last request.\nSay “Hey Claude, stop” to cancel.")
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
        XCTAssertEqual(p.screen.messages.last, "Claude is still working on “what's this error?”.\nSay “Hey Claude, stop” to cancel.")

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
