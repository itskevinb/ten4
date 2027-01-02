import XCTest
@testable import Ten4

final class CommandTests: XCTestCase {
    private static let address = "1 Example Street\nSampletown"

    private func pipeline() -> Pipeline {
        let p = Pipeline()
        p.cfg.snippets = ["office address": Self.address, "Café number 4": "table", "greeting": "  Hello, "]
        p.cfg.bots = ["Atlas": "Atlas", "Atlas Two": "Atlas-2", "me": "Wrong", "Claude": "Wrong"]
        return p
    }

    /// With a vault, so every wording of a note counts.
    private func noting() -> Pipeline {
        let p = pipeline()
        p.cfg.notesVault = "/nonexistent/vault"
        return p
    }

    private func rows(_ file: String) throws -> [[String]] {
        try String(contentsOfFile: "test-phrases/" + file, encoding: .utf8).split(separator: "\n").map { $0.components(separatedBy: "\t") }
    }

    private func kind(_ text: String, _ config: Config) -> String? {
        VoiceCommands.match(Dictation.text(text, fillers: nil), config: config).map { type(of: $0).kind }
    }

    // MARK: Routing

    func testCommandPhrases() throws {
        for row in try rows("commands.tsv") {
            XCTAssertEqual(kind(row[0], noting().cfg) ?? "-", row[1], row[0])
        }
    }

    func testSelectionPhrasesAreNotCommands() throws {
        let phrases = try rows("selection.tsv")
        XCTAssertGreaterThan(phrases.count, 200)
        for row in phrases { XCTAssertNil(kind(row[0], noting().cfg), row[0]) }
    }

    /// Every existing request still does with the Ask gesture what it did before the commands.
    func testSelectionPhrasesWithAskGesture() async throws {
        for row in try rows("selection.tsv") where QuickCommands.match(row[0]) == nil {
            for highlighted in [true, false] {
                let p = pipeline()
                p.replies = [Claude.replaceMarker + "\nnew"]
                await p.ask(row[0], highlighted ? .selected(p.item) : .empty)
                let label = "\(row[0]), highlighted \(highlighted)"
                if let edit = LocalEdit.parse(row[0]) {
                    XCTAssertEqual(p.sent, highlighted ? [edit.apply("original")] : [], label)
                    XCTAssertTrue(p.messages.isEmpty, label)
                    continue
                }
                let stop = !highlighted && ["edit", "required"].contains(row[1])
                XCTAssertEqual(p.messages.count, stop ? 0 : 1, label)
                XCTAssertEqual(p.messages.first?.contains("selectedText") ?? false, highlighted && row[1] != "none", label)
                XCTAssertEqual(p.sent, highlighted && ["edit", "optionalEdit"].contains(row[1]) ? ["new"] : [], label)
            }
        }
    }

    func testDictationTypesCommands() async throws {
        for row in try rows("commands.tsv") where row[1] != "-" {
            let p = noting()
            p.app.confirm = { _, _, _ in XCTFail(row[0]); return .cancel }
            await p.run(row[0])
            XCTAssertEqual(p.sent, [Dictation.text(row[0], fillers: p.cfg.fillerWords)])
            XCTAssertTrue(p.messages.isEmpty)
        }
    }

    func testWakePhraseGivesReminder() async throws {
        for row in try rows("commands.tsv") where row[1] != "-" {
            for lost in [false, true] {
                let p = noting()
                if lost { p.app.currentFocus = { Focus(pid: 9) } }
                await p.run("Hey Claude, " + row[0], .selected(p.item))
                XCTAssertTrue(p.screen.messages.last?.contains("⌃⌥") == true, row[0])
                XCTAssertEqual(p.app.paster.lastResult, Dictation.text(row[0], fillers: nil))
                XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty && p.withheld.isEmpty, row[0])
            }
        }
        let p = noting()
        p.cfg.disableWake = true
        await p.run("Hey Claude, scratch that")
        XCTAssertEqual(p.sent, ["Hey Claude, scratch that"])
    }

    /// Nothing that matches reaches Claude, Spotify or a window, whether or not the feature is set up.
    func testUnfinishedCommandsStop() async {
        for (request, configured) in [("note to self, order cable", false), ("note to self, pause the music", false),
                                      ("scratch that", true), ("tell Atlas to pause the music", true),
                                      ("tell bot Nobody hello", true), ("tell bot Nobody hello", false),
                                      ("Hey Claude, note to self, order cable", false)] {
            for lost in [false, true] {
                let p = pipeline()
                if !configured { p.cfg = Config() } else { p.cfg.notesVault = "/nonexistent/vault" }
                if lost { p.app.currentFocus = { Focus(pid: 9) } }
                p.app.performQuick = { _ in XCTFail(request); return "" }
                var records = [Record]()
                p.app.append = { records.append($0) }
                await p.ask(request, .selected(p.item))
                XCTAssertTrue(p.screen.messages.last?.contains("not set up yet") == true, request)
                XCTAssertEqual(p.app.paster.lastResult, request)
                XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty && p.withheld.isEmpty, request)
                XCTAssertEqual(records.count, 1)
                XCTAssertEqual(records.first?.localText, request)
                XCTAssertTrue(["note", "scratch", "bot message"].contains(records.first?.outputMode), request)
                XCTAssertTrue(records.first?.claudeError?.contains("not set up yet") == true)
            }
        }
    }

    func testUnlistedNamesGoToClaude() async {
        let p = pipeline()
        p.cfg.bots = [:]
        for request in ["tell Atlas the build passed", "tell me about Atlas", "insert the meeting agenda"] { await p.ask(request) }
        XCTAssertEqual(p.messages.count, 3)
    }

    func testParsedWords() {
        let cfg = pipeline().cfg
        func bot(_ text: String) -> BotMessage? { BotMessage.match(SpokenWords(Dictation.text(text, fillers: nil)), config: cfg) }
        XCTAssertEqual(bot("Tell atlas, the “Back Room” dropped.")?.message, "the “Back Room” dropped.")
        XCTAssertEqual(bot("tell Atlas two it works")?.bot, "Atlas-2")
        XCTAssertEqual(bot("tell Atlas it works")?.bot, "Atlas")
        XCTAssertEqual(bot("tell bot Atlas hi")?.bot, "Atlas")
        XCTAssertNil(bot("tell bot Nobody hi")?.bot)
        XCTAssertEqual(VoiceNote.match(SpokenWords("Note to self: call Zoë at 4:30."), config: cfg)?.text, "call Zoë at 4:30.")
        XCTAssertEqual(VoiceNote.match(SpokenWords("note to self"), config: cfg)?.text, "")
        XCTAssertEqual(SpokenWords("Don’t STOP, café!").words, ["don't", "stop", "cafe"])
        XCTAssertEqual(SpokenWords("").words, [])
    }

    /// A saved name matches as recognized, and after word fixes and spoken numbers.
    func testNamesMatchAsHeard() {
        var cfg = Config()
        cfg.snippets = ["desk ten four": "a", "kube notes": "b"]
        cfg.replacements = ["cube": "kube", "kube": "K8s"]
        for request in ["insert desk ten four", "insert desk 10-4", "insert the kube notes", "insert cube notes"] {
            XCTAssertEqual(VoiceCommands.match(request, config: cfg).map { type(of: $0).kind }, "snippet", request)
        }
    }

    // MARK: Snippets

    func testSnippetPastesExactText() async {
        let p = pipeline()
        var records = [Record]()
        p.app.append = { records.append($0) }
        await p.run("first")
        await p.ask("Insert the office address.")
        await p.ask("paste greeting")
        XCTAssertEqual(p.sent, ["first", Self.address, "  Hello, "])
        XCTAssertTrue(p.messages.isEmpty)
        XCTAssertEqual(records.map(\.outputMode), ["local", "snippet", "snippet"])
        XCTAssertEqual(records[1].pasted, "attempted snippet")
        let history = String(decoding: (try? JSONEncoder().encode(records)) ?? Data(), as: UTF8.self)
        XCTAssertFalse(history.contains("Example Street") || history.contains("Hello"))
    }

    @MainActor func testSnippetClipboardAndChangedWindow() async {
        let p = pipeline(), board = Board(), paster = p.app.paster
        board.setString("copied by hand")
        paster.board = board
        var restore: DispatchWorkItem?, posts = [String]()
        paster.schedule = { restore = $0 }
        paster.post = { _ in posts.append(board.text ?? ""); return true }
        p.app.sendPaste = paster.paste
        await p.ask("insert the office address")
        XCTAssertEqual(posts, [Self.address])
        restore?.perform()
        XCTAssertEqual(board.text, "copied by hand")

        let changes = board.changeCount
        for change in ["window", "typing", "unknown app"] {
            var target = p.target
            paster.lastResult = nil
            p.app.currentFocus = { p.target }
            if change == "window" { p.app.currentFocus = { Focus(pid: 9) } }
            if change == "typing" { target.inputAtStart = .distantFuture }
            if change == "unknown app" { target.bundleID = nil }
            await p.ask("insert the office address", target: target)
            XCTAssertEqual(paster.lastResult, Self.address, change)
            XCTAssertTrue(p.screen.messages.last?.contains("Copy last result") == true, change)
        }
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(board.changeCount, changes)
        XCTAssertTrue(p.messages.isEmpty)
    }

    func testSnippetLineBreaksInTerminals() async {
        for (app, profile, text, held) in [("com.apple.Terminal", nil, "a\nb", true), ("org.editor", "terminal", "ls\t", true),
                                           ("com.googlecode.iterm2", nil, "a\u{2028}b", true), ("com.apple.Terminal", "casual", "a\nb", true),
                                           ("com.apple.Terminal", nil, "ls -la", false), ("org.editor", "technical", "a\nb", true),
                                           ("org.editor", "email", "a\nb", false)] {
            let p = pipeline()
            p.cfg.snippets = ["setup": text]
            if let profile { p.cfg.profiles = [app: profile] }
            var target = p.target
            target.bundleID = app
            p.app.currentFocus = { target }
            var records = [Record]()
            p.app.append = { records.append($0) }
            await p.ask("insert setup", target: target)
            XCTAssertEqual(p.sent, held ? [] : [text], app)
            XCTAssertTrue(p.withheld.isEmpty)
            if held {
                XCTAssertEqual(p.app.paster.lastResult, text)
                XCTAssertTrue(records.first?.claudeError?.contains("line breaks") == true)
            }
        }
    }

    func testSnippetProblemsStop() async {
        let p = pipeline()
        p.cfg.snippets = ["Sign off": "a", "the sign-off": "b", "blank": ""]
        for (request, problem) in [("insert sign off", "More than one"), ("insert the blank", "empty"),
                                   ("paste snippet nothing", "no snippet called “nothing”"), ("insert snippet", "Say which")] {
            await p.ask(request)
            XCTAssertTrue(p.screen.messages.last?.contains(problem) == true, request)
        }
        XCTAssertTrue(p.sent.isEmpty && p.withheld.isEmpty && p.messages.isEmpty)
    }

    func testSnippetWaitsForEarlierDictation() async {
        let p = pipeline()
        let first = p.order.reserve(), second = p.order.reserve(), third = p.order.reserve()
        let snippet = Task { await p.ask("insert the office address", slot: second) }
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(p.sent.isEmpty)
        first.finish()
        await snippet.value
        XCTAssertEqual(p.sent, [Self.address])
        await third.wait()
    }

    func testStopWhileSnippetWaits() async {
        let p = pipeline()
        let first = p.order.reserve(), second = p.order.reserve()
        let snippet = Task { await p.ask("insert the office address", slot: second) }
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(Claude.cancelAgent())
        first.finish()
        await snippet.value
        // Whoever stopped it has said so already.
        XCTAssertTrue(p.screen.messages.isEmpty && p.sent.isEmpty && p.messages.isEmpty)
    }

    /// A command that doesn't paste lets the dictations after it through.
    func testOtherCommandsDoNotHoldUpDictation() async {
        let p = pipeline()
        let earlier = p.order.reserve(), command = p.order.reserve(), next = p.order.reserve()
        let note = Task { await p.ask("note to self, order cable", slot: command) }
        try? await Task.sleep(for: .milliseconds(50))
        earlier.finish()
        await next.wait()
        await note.value
        XCTAssertEqual(p.app.paster.lastResult, "note to self, order cable")
    }

    func testSnippetSettings() {
        func problem(_ snippets: [String: String]) -> String? {
            var cfg = Config()
            cfg.snippets = snippets
            return Snippet.problem(in: cfg)
        }
        XCTAssertNil(problem([:]))
        XCTAssertNil(problem(["office address": Self.address, "tabs": "a\tb"]))
        XCTAssertNotNil(problem(["Office Address": "a", "my office-address": "b"]))
        for name in ["", "!?", "the", "a\nb", String(repeating: "x", count: 100)] { XCTAssertNotNil(problem([name: "a"]), name) }
        for text in ["", "a\u{1B}[A", "a\rb", String(repeating: "x", count: 10_001)] { XCTAssertNotNil(problem(["name": text])) }
        XCTAssertNil(problem(Dictionary(uniqueKeysWithValues: (1...100).map { ("item \($0)", "x") })))
        XCTAssertNotNil(problem(Dictionary(uniqueKeysWithValues: (1...101).map { ("item \($0)", "x") })))
    }

    @MainActor func testSavingSnippets() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let app = AppDelegate()
        app.hud = Screen()
        app.settings = ConfigFile(url)
        var cfg = Config()
        cfg.bots = ["Atlas": "Atlas"]
        cfg.notesVault = "/nonexistent/vault"
        try cfg.encoded().write(to: url)
        try app.loadSettings {}
        func put(_ body: String) -> WebServer.Response {
            app.handleWeb(.init(method: "PUT", path: "/api/config", query: [:], headers: [:], body: Data(body.utf8)))
        }
        let base = #","basedOn":{"snippets":"\#(cfg.revisions["snippets"]!)"}}"#
        let saved = put(#"{"snippets":{"office address":"1 Example Street"}"# + base)
        XCTAssertEqual(saved.status, 200)
        XCTAssertFalse(String(decoding: saved.body, as: UTF8.self).contains("Atlas"))
        cfg.snippets = ["office address": "1 Example Street"]
        let next = #","basedOn":{"snippets":"\#(cfg.revisions["snippets"]!)"}}"#
        XCTAssertEqual(put(#"{"snippets":{"a one":"x","the a one":"y"}"# + next).status, 400)
        // Settings the page can't change are ignored, not stored.
        XCTAssertEqual(put(#"{"notesVault":"/elsewhere","bots":{"x":"y"},"orcaPath":"/bin/sh"}"#).status, 200)
        let after = try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
        XCTAssertEqual(after.snippets, ["office address": "1 Example Street"])
        XCTAssertEqual(after.bots, ["Atlas": "Atlas"])
        XCTAssertEqual(after.notesVault, "/nonexistent/vault")
        XCTAssertEqual(after.orcaPath, "")
    }

    // MARK: Shared pieces

    func testNewSettings() throws {
        let old = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        for cfg in [old, Config()] {
            XCTAssertTrue(cfg.snippets.isEmpty && cfg.bots.isEmpty && cfg.notesVault.isEmpty && cfg.orcaPath.isEmpty)
            XCTAssertFalse(cfg.screenQuestions || cfg.onDeviceCleanup)
            XCTAssertTrue(cfg.screenBlockedApps.contains("com.apple.Passwords"))
        }
        var cfg = Config()
        cfg.snippets = ["a": "b"]; cfg.bots = ["c": "d"]; cfg.notesVault = "/e"; cfg.orcaPath = "/f"
        cfg.screenQuestions = true; cfg.onDeviceCleanup = true; cfg.screenBlockedApps = ["org.example"]
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: cfg.encoded()).encoded(), try cfg.encoded())
        let web = cfg.forWeb
        XCTAssertTrue(web.bots.isEmpty && web.notesVault.isEmpty && web.orcaPath.isEmpty && web.screenBlockedApps.isEmpty)
        XCTAssertEqual(web.snippets, ["a": "b"])
    }

    func testChildEnvironment() {
        let env = Claude.childEnvironment(["ORCA_TERMINAL_HANDLE": "x", "ORCA_AGENT_SESSION_ID": "x", "ANTHROPIC_API_KEY": "x",
                                           "CLAUDE_CODE_USE_BEDROCK": "1", "AWS_BEARER_TOKEN_BEDROCK": "x",
                                           "USER": "someone", "CLAUDE_CODE_OAUTH_TOKEN": "y", "PATH": "/x"])
        XCTAssertEqual(Set(env.keys), ["USER", "CLAUDE_CODE_OAUTH_TOKEN", "PATH"])
        XCTAssertEqual(env["USER"], "someone")
    }

    @MainActor func testPreviewWording() async {
        func words(_ panel: NSPanel) -> [String] {
            let stack = panel.contentView?.subviews.compactMap { $0 as? NSStackView }.first
            return [panel.title] + (stack?.views.compactMap { ($0 as? NSButton)?.title } ?? [])
        }
        let job = Claude.begin()
        defer { Claude.end(job) }
        var seen = [[String]]()
        let choice = await EditPreview().ask(job, text: "hello", review: Review(title: "To: Atlas", action: "Send", label: "Message")) { preview, text in
            seen.append(words(preview.makePanel(text)))
            preview.apply()
        }
        XCTAssertEqual(choice, .apply)
        _ = await EditPreview().ask(job) { preview, text in
            seen.append(words(preview.makePanel(text)))
            preview.cancel()
        }
        XCTAssertEqual(seen, [["To: Atlas · Cancels after one minute", "Cancel", "Copy", "Send"],
                              ["Review rewrite · Cancels after one minute", "Cancel", "Copy", "Apply"]])
    }
}
