import XCTest
@testable import Ten4

/// Notes, bot messages and snippets set up together. Each has its own tests; these are about which one gets a
/// request, and about two of them running at once. The vault is made up and Orca is never started.
final class CombinationTests: XCTestCase {
    private final class Sends: @unchecked Sendable {
        private let lock = NSLock()
        private var inputs = [String]()
        func add(_ input: String) { lock.withLock { inputs.append(input.components(separatedBy: "\n\n")[0]) } }
        var all: [String] { lock.withLock { inputs } }
    }

    private static let receipt = Orca.Answer.exited(0, Data(#"{"ok":true,"result":{"messageId":"msg_1"}}"#.utf8))
    private var vault: Vault!
    private var sends = Sends()
    private var records = [Record]()

    override func setUpWithError() throws { try reset() }
    override func tearDown() {
        Orca.launch = { _, _, _ in XCTFail("Orca must be faked"); return .notStarted }
        Vault.removeAll()
    }

    private func reset() throws {
        vault = try Vault()
        VoiceNotes.shared = vault.notes // never the real private folder
        sends = Sends()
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
                          "kube notes": "kube text", "Café number 4": "table"]
        p.app.confirm = { _, _, _ in .apply }
        p.app.performQuick = { _ in XCTFail("quick command"); return "" }
        p.app.append = { self.records.append($0) }
        return p
    }

    /// Everything that was added to the daily note, without the times.
    private var noted: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: vault.url("Journal").path)) ?? []
        return files.sorted().flatMap { (vault.text("Journal/" + $0) ?? "").split(separator: "\n").map { String($0.dropFirst("- 14:05 ".count)) } }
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
                XCTAssertTrue(p.messages.isEmpty && p.withheld.isEmpty, wake + request)
                XCTAssertEqual(vault.pending, "")
            }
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
                let words = SpokenWords(row[0]).words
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
        XCTAssertTrue(p.screen.messages.last?.hasPrefix("Claude is still working") == true)
        XCTAssertTrue(p.messages.isEmpty)

        await p.run("Hey Claude, stop")
        await message.value
        XCTAssertEqual(p.screen.messages.last, "Cancelled the Claude request")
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
        XCTAssertTrue(p.screen.messages.last?.hasPrefix("Claude is still working") == true)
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
