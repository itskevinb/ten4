import XCTest
@testable import Ten4

/// Nothing here starts the real Orca. The pipeline tests replace the launch, and the launch tests run a
/// small stand-in script.
final class BotMessageTests: XCTestCase {
    private struct Call: Equatable { let path: String, arguments: [String], input: String }
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = [Call](), records = [Record](), previews = [(String, Review)]()
        func add(_ call: Call) { lock.withLock { calls.append(call) } }
        func add(_ record: Record) { lock.withLock { records.append(record) } }
        func show(_ text: String, _ review: Review) { lock.withLock { previews.append((text, review)) } }
        var shown: [(String, Review)] { lock.withLock { previews } }
        var sent: [Call] { lock.withLock { calls } }
        var history: [Record] { lock.withLock { records } }
    }

    private let receipt = #"{"ok":true,"result":{"messageId":"msg_1"}}"#
    private var log = Log()

    override func setUp() {
        log = Log()
        answer(.exited(0, Data(receipt.utf8)))
    }
    /// Left in place afterwards, so no other test can start Orca either.
    override func tearDown() {
        Orca.launch = { _, _, _ in XCTFail("Orca must be faked"); return .notStarted }
    }

    private func answer(_ answer: Orca.Answer) {
        Orca.launch = { [log] path, arguments, input in
            log.add(Call(path: path, arguments: arguments, input: input))
            return answer
        }
    }

    private func pipeline(_ decision: Decision = .apply) -> Pipeline {
        let p = Pipeline()
        p.cfg.bots = ["Atlas": "Atlas", "at last": "Atlas", "Atlas Prime": "Atlas-P"]
        p.cfg.orcaPath = "/usr/bin/true" // Never run: the launch is replaced.
        p.app.confirm = { _, _, _ in decision }
        p.app.performQuick = { _ in XCTFail("Spotify"); return "" }
        p.app.append = { [log] in log.add($0) }
        return p
    }

    private func match(_ text: String, _ bots: [String: String]) -> BotMessage? {
        var cfg = Config()
        cfg.bots = bots
        return BotMessage.match(SpokenWords(text), config: cfg)
    }

    // MARK: Who gets it

    func testExactNames() {
        let bots = ["Atlas": "Atlas", "at last": "Atlas", "Atlas Prime": "Atlas-P", "Bot Helper": "Helper", "The Librarian": "Books"]
        for (text, bot, message) in [("tell Atlas the back room keeps dropping out", "Atlas", "the back room keeps dropping out"),
                                     ("Ask atlas, whether the build passed?", "Atlas", "whether the build passed?"),
                                     ("tell at last the build passed", "Atlas", "the build passed"),
                                     ("tell Atlas Prime it works", "Atlas-P", "it works"),
                                     ("tell Atlas to pause the music", "Atlas", "to pause the music"),
                                     ("tell Bot Helper hi", "Helper", "hi"), ("tell bot Atlas hi", "Atlas", "hi"),
                                     ("tell the librarian to order it", "Books", "to order it")] {
            let found = match(text, bots)
            XCTAssertEqual(found?.bot, bot, text)
            XCTAssertEqual(found?.message, message, text)
            XCTAssertNil(found?.problem, text)
        }
    }

    func testNearMissesStop() {
        let bots = ["Atlas": "Atlas", "Atlas Prime": "Atlas-P", "Moonlight": "Moonlight", "Back Room": "Back Room", "Juno": "Juno", "you know": "Juno"]
        for (heard, meant) in [("Alas", "Atlas"), ("Atlus", "Atlas"), ("Altas", "Atlas"), ("Atlass", "Atlas"), ("at las", "Atlas"),
                               ("Atlas Prima", "Atlas Prime"), ("Atlus Prime", "Atlas Prime"), ("Moonlit", "Moonlight"),
                               ("moon light", "Moonlight"), ("Noonlights", "Moonlight"),
                               ("backroom", "Back Room"), ("Juna", "Juno"), ("bot Atlus", "Atlas")] {
            for verb in ["tell", "ask", "message"] {
                let found = match("\(verb) \(heard) the build passed", bots)
                XCTAssertNotNil(found, heard)
                XCTAssertNil(found?.bot, heard)
                XCTAssertEqual(found?.problem, "Did you mean \(meant)? Nothing sent.", heard)
            }
        }
    }

    func testOrdinarySentencesAreNotNearMisses() {
        let names = ["Atlas", "Nova", "Juno", "Otto", "Iris", "Theo", "Wren", "Sami", "Samir", "Joker", "Mother Ship", "Other Half", "Talos",
                     "Scout", "Otter", "Sable", "Wifi", "Tess", "Teal", "Kiki", "Tim", "Pam", "Max", "Ada", "Hex", "Thea", "Theia", "Yuri",
                     "Porter", "Falcon", "Jarvis", "Marcella", "Christine", "Moonlight", "Back Room", "Claude Two", "Home Base", "Reader", "at last", "Two Face",
                     "Librarian", "Anyona", "Storey", "Boris", "Alexi", "Abbot", "Everest", "Quest", "Questor", "Inception", "Sawyer", "Forme", "Mercury", "Whale"]
        let bots = Dictionary(uniqueKeysWithValues: names.map { ($0, $0) })
        for text in ["tell Sam I'll be late", "tell Sam I am running late", "tell Sam to call me", "tell me a joke", "tell me what time it is",
                     "tell me about Atlas", "tell them the build passed", "tell him dinner is ready", "tell her I said hi", "tell us more",
                     "tell everyone the meeting moved", "tell everybody to leave", "tell someone to fix this", "tell anyone who asks",
                     "tell the team we shipped", "tell the other team we shipped", "tell my boss I'm sick", "tell my mother I called",
                     "tell Mom I'm on my way", "tell Dad dinner is ready", "tell mother I called", "tell people to wait", "tell others about it",
                     "tell your friends", "tell their manager", "tell that story again", "tell this to the team", "tell jokes", "tell stories",
                     "tell a story", "tell tales", "tell time in French", "tell lies", "tell Chris time is up", "tell Marc all about it",
                     "ask Claude to explain this", "ask for help", "ask for me at the desk", "ask about the weather", "ask if it will rain",
                     "ask whether the build passed", "ask when it starts", "ask what this means", "ask who wrote this", "ask why it failed",
                     "ask where it is", "ask how it works", "ask questions", "ask a question", "ask permission", "ask around", "ask again later",
                     "ask Siri", "ask Alexa to stop", "ask Google", "ask other people", "ask another person", "ask support", "ask sales for a quote",
                     "ask the office", "ask reception for a key", "ask security", "ask lawyers about it", "ask the kids", "ask your wife", "ask customers", "ask HR about it",
                     "message history", "message me when it's done", "message my wife", "message the group", "message board rules",
                     "message received", "message everyone", "message them back", "message someone else", "message Jordan about lunch",
                     "tell Nora's brother", "tell Atlas's owner the build passed", "tell Atlas' owner the build passed", "tell",
                     "ask readers what they think", "tell moon lights apart", "message back rooms", "ask by email", "tell no one", "ask at the desk",
                     "tell 2 people to wait", "tell two people to wait", "tell back Rome it works"] {
            let found = match(text, bots)
            XCTAssertNil(found, "\(text) → \(found?.bot ?? found?.problem ?? "")")
        }
    }

    func testReservedWordsAreNeverNames() {
        for word in ["me", "him", "her", "them", "us", "you", "it", "everyone", "Everybody", "someone", "anyone", "Claude", "the", "my", "about"] {
            XCTAssertNil(match("tell \(word) the build passed", [word: "Atlas"]), word)
        }
    }

    func testNumberedNames() {
        func name(_ names: [String]) -> [String: String] { Dictionary(uniqueKeysWithValues: names.map { ($0, $0) }) }
        let pair = name(["Atlas One", "Atlas Two"]), nested = name(["Atlas", "Atlas Two", "Atlas Twenty Two"])
        for (text, bots, bot, message) in [("tell Atlas Two thirty people came", pair, "Atlas Two", "thirty people came"),
                                           ("Tell Atlas one, it works", pair, "Atlas One", "it works"),
                                           ("tell Atlas 1 it works", pair, "Atlas One", "it works"),
                                           ("tell Atlas two it works", name(["Atlas 2"]), "Atlas 2", "it works"),
                                           ("tell Atlas 2 it works", name(["Atlas 2"]), "Atlas 2", "it works"),
                                           ("tell Atlas twenty two it works", name(["Atlas 22"]), "Atlas 22", "it works"),
                                           ("tell Atlas one hundred four it works", name(["Atlas 104"]), "Atlas 104", "it works"),
                                           ("tell Atlas two thirty people came", nested, "Atlas Two", "thirty people came"),
                                           ("tell Atlas twenty-two thirty people came", nested, "Atlas Twenty Two", "thirty people came"),
                                           ("tell Atlas 22 it works", nested, "Atlas Twenty Two", "it works"),
                                           ("tell Atlas twenty people came", nested, "Atlas", "twenty people came"),
                                           ("Tell Atlas 21 build ready", name(["Atlas Twenty One"]), "Atlas Twenty One", "build ready"),
                                           ("tell Atlas twenty-one build ready", name(["Atlas 21", "Atlas Twenty", "Atlas"]), "Atlas 21", "build ready"),
                                           ("tell Atlas twenty one people came", name(["Atlas Twenty", "Atlas"]), "Atlas Twenty", "one people came"),
                                           ("tell Atlas 2 people are waiting", name(["Atlas"]), "Atlas", "2 people are waiting"),
                                           ("tell Atlas two people are waiting", name(["Atlas"]), "Atlas", "two people are waiting"),
                                           ("tell Atlas 2 people are waiting", name(["Atlas", "Atlas 2"]), "Atlas 2", "people are waiting"),
                                           ("tell Atlas the build passed", nested, "Atlas", "the build passed")] {
            let found = match(text, bots)
            XCTAssertEqual(found?.bot, bot, text)
            XCTAssertEqual(found?.message, message, text)
        }
        for (text, bots, meant) in [("tell Atlas 230 people came", pair, "Atlas One or Atlas Two"),
                                    ("tell Atlas 230 people came", nested, "Atlas or Atlas Two"), ("tell Atlas too thirty people came", nested, "Atlas Two"),
                                    ("tell Atlus two it works", pair, "Atlas Two")] {
            XCTAssertNil(match(text, bots)?.bot, text)
            XCTAssertEqual(match(text, bots)?.problem, "Did you mean \(meant)? Nothing sent.", text)
        }
        XCTAssertEqual(match("tell Atlas two hi", ["Atlas 2": "One", "Atlas Two": "Other"])?.problem,
                       "“Atlas 2” is the name of more than one bot in Ten4's config. Nothing sent.")
    }

    /// A comma or full stop ends the name, and a name never takes the first part of "2:30".
    func testWhereTheNameEnds() {
        func name(_ names: String...) -> [String: String] { Dictionary(uniqueKeysWithValues: names.map { ($0, $0) }) }
        let two = name("Atlas", "Atlas Two"), twelve = name("Atlas 1", "Atlas 12")
        for (text, bots, bot, message) in [("tell Atlas, 2:30 works", two, "Atlas", "2:30 works"), ("tell Atlas 2:30 works", two, "Atlas", "2:30 works"),
                                           ("tell Atlas 2.5 inches fell", two, "Atlas", "2.5 inches fell"), ("tell Atlas 1/2 is done", name("Atlas", "Atlas 1"), "Atlas", "1/2 is done"),
                                           ("tell Atlas 2,500 people came", two, "Atlas", "2,500 people came"), ("tell Atlas 2-3 people came", two, "Atlas", "2-3 people came"),
                                           ("tell Atlas twenty-two people came", name("Atlas", "Atlas Twenty"), "Atlas", "twenty-two people came"),
                                           ("tell Atlas, two people called", two, "Atlas", "two people called"), ("tell Atlas: two people called", two, "Atlas", "two people called"),
                                           ("tell Atlas; two people called", two, "Atlas", "two people called"), ("tell Atlas. Two people called", two, "Atlas", "Two people called"),
                                           ("tell Atlas! Two people called", two, "Atlas", "Two people called"), ("tell Atlas? Two people called", two, "Atlas", "Two people called"),
                                           ("tell Atlas, 230 people came", two, "Atlas", "230 people came"), ("tell Atlas -2 degrees", two, "Atlas", "-2 degrees"),
                                           ("tell Atlas 1, 2 servers are down", twelve, "Atlas 1", "2 servers are down"),
                                           ("tell Atlas 12 servers are down", twelve, "Atlas 12", "servers are down"),
                                           ("tell Atlas twenty, two people came", name("Atlas 20", "Atlas 22"), "Atlas 20", "two people came"),
                                           ("tell Atlas, prime the pump", name("Atlas", "Atlas Prime"), "Atlas", "prime the pump"),
                                           ("tell Atlas, prim roses arrived", name("Atlas", "Atlas Prime"), "Atlas", "prim roses arrived"),
                                           ("tell Atlas 1.5 it works", name("Atlas 1", "Atlas 1.5"), "Atlas 1.5", "it works"),
                                           ("tell bot Atlas, two people called", two, "Atlas", "two people called"),
                                           ("tell Atlas two people called", two, "Atlas Two", "people called")] {
            let found = match(text, bots)
            XCTAssertEqual(found?.bot, bot, text)
            XCTAssertEqual(found?.message, message, text)
        }
    }

    /// Only the first word of a longer name was heard, and no listed name fits.
    func testPartOfANameStops() {
        let pair = ["Atlas One": "Atlas One", "Atlas Two": "Atlas Two"], prime = ["Atlas Prime": "Atlas Prime"]
        let rooms = ["Back Room 1": "Back Room 1", "Back Room 2": "Back Room 2"]
        for (text, bots, meant) in [("tell Atlas hello", prime, "Atlas Prime"), ("tell Atlas hello", pair, "Atlas One or Atlas Two"), ("tell Atlas", prime, "Atlas Prime"),
                                    ("tell Atlas won hello", pair, "Atlas One or Atlas Two"), ("tell Atlas to pause the music", pair, "Atlas One or Atlas Two"),
                                    ("tell bot Atlas to pause the music", ["Atlas Two": "Atlas Two"], "Atlas Two"),
                                    ("tell Atlas three it works", pair, "Atlas One or Atlas Two"), ("tell Atlas 21 build ready", pair, "Atlas One or Atlas Two"),
                                    ("tell Atlas, two people called", ["Atlas Two": "Atlas Two"], "Atlas Two"),
                                    ("tell Atlas twenty-two people came", ["Atlas Twenty": "Atlas Twenty"], "Atlas Twenty"),
                                    ("tell blue ski hello", ["Blue Sky": "Blue Sky"], "Blue Sky"),
                                    ("tell Atlas-3, the build passed", pair, "Atlas One or Atlas Two"), ("tell bot Atlas-three hello", pair, "Atlas One or Atlas Two"),
                                    // Everyday words too, when only the last word is missing or wrong.
                                    ("tell Back Room three, the link is down", rooms, "Back Room 1 or Back Room 2"), ("tell Back Room the link is down", rooms, "Back Room 1 or Back Room 2"),
                                    ("tell Back Room-3 the link is down", rooms, "Back Room 1 or Back Room 2")] {
            XCTAssertNil(match(text, bots)?.bot, text)
            XCTAssertEqual(match(text, bots)?.problem, "Did you mean \(meant)? Nothing sent.", text)
        }
        for text in ["tell Atlas' owner hello", "ask Atlas-trained staff", "tell Atlas's owner hello"] { XCTAssertNil(match(text, prime), text) }
        XCTAssertNil(match("ask Atlas-3-style bots about it", pair))
        for text in ["tell back office to call", "ask Back Room-based staff", "tell Back Room' owner hello"] { XCTAssertNil(match(text, rooms), text) }
    }

    /// "Bot" on its own names nobody.
    func testTheWordBotAlone() {
        for text in ["Ask bot owners to reply", "tell bot jokes", "tell bot Nobody hi", "message bot support", "message bot developers about the outage", "tell bot Atlas' owner hi", "tell bot"] {
            XCTAssertNil(match(text, ["Atlas": "Atlas", "Joker": "Joker"]), text)
            XCTAssertNil(match(text, [:]), text)
        }
    }

    func testHyphens() {
        let bots = ["Atlas": "Atlas", "Atlas Two": "Atlas-2"]
        for text in ["tell Atlas-related people the build passed", "message Atlas-based teams", "ask Atlas-2-style bots", "Tell Atlas-like stories",
                     "ask Atlas-trained staff for help", "tell atlas-themed artists to join us"] { XCTAssertNil(match(text, bots), text) }
        for (text, bot, message) in [("tell Atlas - related news is in", "Atlas", "related news is in"),
                                     ("tell Atlas-the back room keeps dropping out", "Atlas", "the back room keeps dropping out"),
                                     ("ask Atlas-how are you", "Atlas", "how are you"),
                                     ("tell Atlas-two it works", "Atlas-2", "it works"),
                                     // A longer name doesn't take the first half of a hyphenated word.
                                     ("tell Atlas two-factor authentication failed", "Atlas", "two-factor authentication failed"),
                                     ("tell Atlas 2-day shipping works", "Atlas", "2-day shipping works"),
                                     ("tell Atlas-two-factor authentication failed", "Atlas", "two-factor authentication failed")] {
            XCTAssertEqual(match(text, bots)?.bot, bot, text)
            XCTAssertEqual(match(text, bots)?.message, message, text)
        }
        let prime = ["Atlas": "Atlas", "Atlas Prime": "Atlas Prime"]
        XCTAssertEqual(match("tell Atlas prime-time television is back", prime)?.bot, "Atlas")
        XCTAssertEqual(match("tell Atlas prime-time television is back", prime)?.message, "prime-time television is back")
        for text in ["tell Atlas Prime-related staff to wait", "ask Atlas Prime-trained staff"] { XCTAssertNil(match(text, prime), text) }
        // With nothing shorter listed, the rest is the message.
        XCTAssertEqual(match("tell Atlas Two-the code changed", ["Atlas Two": "Atlas Two"])?.message, "the code changed")
    }

    /// The words as recognized and the corrected ones are both tried, and an exact name beats a guess.
    func testWordFixesAndNames() {
        var cfg = Config()
        cfg.bots = ["Atlas": "Atlas"]
        cfg.replacements = ["Atlus": "Atlas", "atlas": "telegraph", "Sam": "Atlas", "cube": "kube"]
        for request in ["um, tell Atlus the cube is up", "tell Atlas the cube is up", "tell Sam the cube is up"] {
            let found = VoiceCommands.match(request, config: cfg) as? BotMessage
            XCTAssertEqual(found?.bot, "Atlas", request)
            XCTAssertEqual(found?.message, "the kube is up", request)
        }
        cfg.replacements = [:]
        XCTAssertEqual((VoiceCommands.match("tell Atlus hi", config: cfg) as? BotMessage)?.exact, false)
    }

    /// From what was said to the preview, the program and Copy last result.
    func testSignsInFrontOfTheMessage() async {
        for (said, message) in [("-12 degrees by tomorrow", "-12 degrees by tomorrow"), (".5 inches fell", ".5 inches fell"), (".env is missing", ".env is missing"),
                                ("-$10 is the change", "-$10 is the change"), ("- call back", "call back")] {
            for decision in [Decision.apply, .cancel] {
                log = Log()
                answer(.exited(0, Data(receipt.utf8)))
                let p = pipeline(decision)
                p.app.confirm = { [log] _, text, review in log.show(text, review); return decision }
                await p.ask("Tell Atlas, " + said)
                XCTAssertEqual(log.shown.map(\.0), [message + "\n\n" + BotMessage.lastLine])
                XCTAssertEqual(log.sent.map(\.input), decision == .apply ? [message + "\n\n" + BotMessage.lastLine] : [])
                XCTAssertEqual(p.app.paster.lastResult, decision == .apply ? nil : message)
            }
        }
    }

    func testUnusableNamesStop() {
        // Two spellings of one name for different bots: never a guess. For the same bot they're fine.
        let two = match("tell Atlas hi", ["Atlas": "One", "atlas": "Two"])
        XCTAssertNil(two?.bot)
        XCTAssertEqual(two?.problem, "“Atlas” is the name of more than one bot in Ten4's config. Nothing sent.")
        XCTAssertEqual(match("tell Atlas hi", ["Atlas": "Atlas", "atlas": " atlas "])?.bot?.lowercased(), "atlas")
        for value in ["", "  ", "a\nb", "a\u{1B}b", String(repeating: "x", count: 65)] {
            let found = match("tell Atlas hi", ["Atlas": value])
            XCTAssertNil(found?.bot)
            XCTAssertEqual(found?.problem, "Ten4's config has no usable Orca name for “Atlas”. Nothing sent.")
        }
    }

    func testStopsNeverAskOrSend() async {
        for (request, reply) in [("tell Atlus the build passed", "Did you mean Atlas? Nothing sent."), ("tell Atlas Prim it works", "Did you mean Atlas-P? Nothing sent."),
                                 ("tell bot Atlus hi", "Did you mean Atlas?"), ("Tell Atlas.", "Say what to tell Atlas")] {
            let p = pipeline()
            p.cfg.bots["Atlas-P"] = "Atlas-P"
            p.app.confirm = { _, _, _ in XCTFail(request); return .apply }
            await p.ask(request, .selected(p.item))
            XCTAssertTrue(p.screen.messages.last?.hasPrefix(reply) == true, p.screen.messages.last ?? "")
            XCTAssertTrue(p.screen.messages.last?.contains("Nothing sent.") == true)
            XCTAssertEqual(p.app.paster.lastResult, request)
            XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty && p.withheld.isEmpty)
        }
        XCTAssertTrue(log.sent.isEmpty)
        XCTAssertEqual(log.history.count, 4)
    }

    // MARK: The preview

    func testPreviewShowsWhatIsSent() async {
        for lost in [false, true] {
            log = Log()
            answer(.exited(0, Data(receipt.utf8)))
            let p = pipeline()
            if lost { p.app.currentFocus = { Focus(pid: 9) } } // It goes into no window, so a changed one doesn't matter.
            p.app.confirm = { [log] _, text, review in
                XCTAssertTrue(log.sent.isEmpty)
                log.show(text, review)
                return .apply
            }
            await p.ask("Tell Atlas, the “back room” keeps dropping out; it's --bad & $(odd)", .selected(p.item))
            let text = "the “back room” keeps dropping out; it's --bad & $(odd)\n\nSent by voice from Ten4. Answer in this chat; a mail reply cannot be delivered."
            XCTAssertEqual(log.shown.count, 1)
            XCTAssertEqual(log.shown.first?.0, text)
            XCTAssertEqual(log.shown.first?.1.title, "To: Atlas")
            XCTAssertEqual(log.shown.first?.1.action, "Send")
            XCTAssertEqual(log.sent, [Call(path: "/usr/bin/true", arguments: [
                "orchestration", "send", "--from", "ten4-app", "--to", "bot:Atlas", "--type", "handoff",
                "--subject", "the “back room” keeps dropping out; it's --bad & $(odd)", "--body-file", "-", "--json"], input: text)])
            XCTAssertEqual(p.screen.messages.last, "Sent to Atlas. Its answer will be in Atlas's chat in Orca.")
            XCTAssertNil(p.app.paster.lastResult)
            XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty && p.withheld.isEmpty)
            XCTAssertEqual(log.history.map(\.claudeText), ["Sent to Atlas. Its answer will be in Atlas's chat in Orca."])
        }
    }

    func testSubject() {
        XCTAssertEqual(BotMessage.subject("the build passed"), "the build passed")
        XCTAssertEqual(BotMessage.subject("--help\n me  now"), "help me now")
        let long = BotMessage.subject("the back room keeps dropping out whenever somebody turns the lights on and off")
        XCTAssertEqual(long, "the back room keeps dropping out whenever somebody turns the…")
        XCTAssertEqual(BotMessage.subject(String(repeating: "x", count: 500)).count, 61)
    }

    func testWithoutSendNothingIsSent() async {
        let cancelled = pipeline(.cancel)
        await cancelled.ask("tell Atlas the build passed")
        XCTAssertEqual(cancelled.screen.messages.last, "Cancelled. Nothing sent. Your message is in Copy last result.")
        XCTAssertEqual(cancelled.app.paster.lastResult, "the build passed")

        let copied = pipeline(.copy), board = Board()
        copied.app.paster.board = board
        await copied.ask("tell Atlas the build passed")
        XCTAssertEqual(board.text, "the build passed")
        XCTAssertEqual(copied.screen.messages.last, "Copied. Nothing sent.")

        // "Hey Claude, stop" that lands together with Send.
        let stopped = pipeline()
        stopped.app.paster.lastResult = "newer text"
        stopped.app.confirm = { _, _, _ in Claude.cancelAgent(); return .apply }
        await stopped.ask("tell Atlas the build passed")
        XCTAssertEqual(stopped.screen.messages, [], "a stopped request ends quietly")
        XCTAssertEqual(stopped.app.paster.lastResult, "newer text")
        XCTAssertTrue(log.sent.isEmpty)
        XCTAssertTrue(log.history.allSatisfy { $0.outputMode == "bot message" })
    }

    /// The real panel's buttons, without showing it.
    func testPanelButtons() async {
        typealias Press = @MainActor (EditPreview) -> Void
        let presses: [(String, TimeInterval, Int, Press)] = [
            ("double click", 60, 1, { $0.apply(); $0.apply() }),
            ("send then cancel", 60, 1, { $0.apply(); $0.cancel() }),
            ("cancel then send", 60, 0, { $0.cancel(); $0.apply() }),
            ("no answer", 0.02, 0, { _ in }),
            ("late click", 0.02, 0, { panel in DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { panel.apply() } }),
            ("stop", 60, 0, { _ in Claude.cancelAgent() }),
            ("stop then send", 60, 0, { Claude.cancelAgent(); $0.apply() }),
        ]
        for (name, timeout, count, press) in presses {
            log = Log()
            answer(.exited(0, Data(receipt.utf8)))
            let p = pipeline()
            p.app.confirm = { job, text, review in
                await EditPreview().ask(job, text: text, review: review, timeout: timeout) { panel, _ in press(panel) }
            }
            await p.ask("tell Atlas the build passed")
            try? await Task.sleep(for: .milliseconds(name == "late click" ? 150 : 1))
            XCTAssertEqual(log.sent.count, count, name)
        }
    }

    // MARK: Answers from Orca

    func testFailures() async {
        let names = "Zephyr, Quill"
        func refusal(_ code: String, _ data: String = "null") -> Orca.Answer {
            .exited(1, Data(#"{"ok":false,"error":{"code":"\#(code)","message":"its bots: \#(names)","data":\#(data)}}"#.utf8))
        }
        let unsure = "Could not confirm. Check Atlas's chat in Orca before sending again."
        let cases: [(Orca.Answer, String)] = [
            (refusal("bot_not_found"), "Orca has no bot called Atlas. Nothing sent."),
            (refusal("bot_paused"), "Atlas is paused in Orca. Nothing sent."),
            (refusal("bots_disabled"), "Bots are turned off in Orca. Nothing sent."),
            (refusal("runtime_unavailable", #"{"requestSent":false,"nextSteps":["\#(names)"]}"#), "Orca isn't running. Nothing sent."),
            (refusal("runtime_timeout", #"{"requestSent":false}"#), "Could not reach Orca. Nothing sent."),
            (.notStarted, "Could not start the Orca command. Nothing sent."),
            // The request may have gone out before these, so they never say "nothing sent".
            (refusal("runtime_unavailable"), unsure), (refusal("runtime_timeout", #"{"requestSent":true}"#), unsure),
            (refusal("anything_else"), unsure), (refusal("anything_else", #""\#(names)""#), unsure),
            (.unanswered, unsure), (.exited(0, Data()), unsure), (.exited(0, Data(names.utf8)), unsure),
            (.exited(0, Data(#"{"ok":true,"result":{}}"#.utf8)), unsure), (.exited(1, Data(receipt.utf8)), unsure),
            (.exited(0, Data(#"{"ok":true,"result":{"messageId":" "}}"#.utf8)), unsure),
            (.exited(1, Data(#"{"ok":false,"result":{"messageId":"msg_1"},"error":{"code":"bot_paused","message":""}}"#.utf8)), unsure),
        ]
        for (answer, reply) in cases {
            log = Log()
            self.answer(answer)
            let p = pipeline()
            await p.ask("tell Atlas the build passed")
            XCTAssertEqual(p.screen.messages.last, reply + " Your message is in Copy last result.")
            XCTAssertEqual(p.app.paster.lastResult, "the build passed")
            XCTAssertEqual(log.sent.count, 1, "never retried")
            XCTAssertEqual(log.history.map(\.claudeError), [reply + " Your message is in Copy last result."])
            let kept = String(decoding: (try? JSONEncoder().encode(log.history)) ?? Data(), as: UTF8.self) + p.screen.messages.joined()
            XCTAssertFalse(kept.contains("Zephyr") || kept.contains("Quill"))
            XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty)
        }
    }

    /// Once Send has started the program, "stop" can't take the message back, and mustn't say it did.
    func testStopWhileSendingIsTooLate() async {
        let p = pipeline()
        Orca.launch = { [receipt] _, _, _ in
            XCTAssertEqual(Claude.cancel(), .tooLate)
            return .exited(0, Data(receipt.utf8))
        }
        await p.ask("tell Atlas the build passed")
        XCTAssertEqual(p.screen.messages.last, "Sent to Atlas. Its answer will be in Atlas's chat in Orca.")
        XCTAssertEqual(Claude.cancel(), .nothing)

        // It may still fail, so "stop" doesn't claim that it was sent.
        let failing = pipeline()
        Orca.launch = { _, _, _ in
            await failing.run("Hey Claude, stop")
            return .notStarted
        }
        await failing.ask("tell Atlas the build passed")
        XCTAssertEqual(failing.screen.messages.suffix(2), ["Too late to cancel. It may already have been sent or pasted.",
                                                          "Could not start the Orca command. Nothing sent. Your message is in Copy last result."])
    }

    /// An earlier dictation that finishes late must not replace the text a message promised.
    func testKeptTextWaitsItsTurn() async {
        for (request, kept) in [("tell Atlas hello", "hello"), ("tell Atlus hello", "tell Atlus hello")] {
            let p = pipeline(.cancel), earlier = p.order.reserve(), slot = p.order.reserve()
            let asking = Task { await p.ask(request, slot: slot) }
            try? await Task.sleep(for: .milliseconds(60))
            XCTAssertFalse(p.screen.messages.contains { $0.contains("Copy last result") }, request)
            p.app.paster.lastResult = "earlier dictation"
            earlier.finish()
            await asking.value
            XCTAssertEqual(p.app.paster.lastResult, kept)
        }
    }

    func testFindingOrca() async {
        for path in ["/nonexistent/orca", "orca", "/usr/bin"] {
            let p = pipeline()
            p.cfg.orcaPath = path
            p.app.confirm = { _, _, _ in XCTFail(path); return .apply }
            await p.ask("tell Atlas the build passed")
            XCTAssertEqual(p.screen.messages.last, "Cannot find the Orca command. Nothing sent. Your message is in Copy last result.")
            XCTAssertEqual(p.app.paster.lastResult, "the build passed")
        }
        XCTAssertTrue(log.sent.isEmpty)
        let home = NSHomeDirectory() + "/.local/bin/orca", app = "/Applications/Orca.app/Contents/Resources/bin/orca"
        XCTAssertEqual(Orca.find("") { _ in true }, home)
        XCTAssertEqual(Orca.find("") { $0 == app }, app)
        XCTAssertNil(Orca.find("") { _ in false })
        XCTAssertEqual(Orca.find("~/tools/orca") { _ in true }, NSHomeDirectory() + "/tools/orca")
        XCTAssertNil(Orca.find("/elsewhere/orca") { $0 == home }, "a wrong setting must not fall back to another program")
    }

    func testDictationGoesOnWhileSending() async {
        let p = pipeline(), release = DispatchSemaphore(value: 0), started = expectation(description: "launched")
        Orca.launch = { _, _, _ in
            started.fulfill()
            await withCheckedContinuation { c in DispatchQueue.global().async { release.wait(); c.resume() } }
            return .unanswered
        }
        let sending = Task { await p.ask("tell Atlas the build passed") }
        await fulfillment(of: [started], timeout: 5)
        await p.run("next")
        XCTAssertEqual(p.sent, ["next"])
        release.signal()
        await sending.value
        XCTAssertTrue(p.screen.messages.last?.hasPrefix("Could not confirm.") == true)
    }

    // MARK: Running the program

    /// A stand-in for the Orca command that notes how it was run.
    private func standIn(_ body: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("orca")
        try Data("#!/bin/bash\ncd \"$(dirname \"$0\")\"\necho run >> runs\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    private func runs(_ file: URL) -> Int {
        ((try? String(contentsOf: file.deletingLastPathComponent().appendingPathComponent("runs"), encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    func testProgramGetsSeparateArgumentsAndInput() async throws {
        setenv("ORCA_TERMINAL_HANDLE", "someone-else", 1)
        setenv("ORCA_AGENT_SESSION_ID", "someone-else", 1)
        defer { unsetenv("ORCA_TERMINAL_HANDLE"); unsetenv("ORCA_AGENT_SESSION_ID") }
        let file = try standIn(#"printf '%s\0' "$@" > arguments; cat > input; env > environment; echo '{"ok":true}'; exit 3"#)
        let arguments = Orca.arguments(bot: "Atlas; $(touch bad)", subject: "it's `odd` \"$HOME\" *")
        let input = "--first\n'quotes' $(touch bad) é 🎛\n" + String(repeating: "long ", count: 5_000)
        let answer = await Orca.run(file.path, arguments, input)
        XCTAssertEqual(answer, .exited(3, Data("{\"ok\":true}\n".utf8)))
        let dir = file.deletingLastPathComponent()
        func read(_ name: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) }
        XCTAssertEqual(try read("arguments").split(separator: "\0").map(String.init), arguments)
        XCTAssertEqual(try read("input"), input)
        XCTAssertFalse(try read("environment").contains("ORCA_"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("bad").path))
        XCTAssertEqual(runs(file), 1)
    }

    func testSlowProgramIsStoppedAndNotRepeated() async throws {
        let file = try standIn("echo $$ > pid; exec /bin/sleep 30")
        let start = Date()
        let late = await Orca.run(file.path, [], "hello", timeout: 1)
        XCTAssertEqual(late, .unanswered)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)

        XCTAssertEqual(runs(file), 1)
        try await Task.sleep(for: .milliseconds(300))
        let pid = Int32(try String(contentsOf: file.deletingLastPathComponent().appendingPathComponent("pid"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(pid, 0)
        XCTAssertNotEqual(kill(pid, 0), 0, "still running")
    }

    func testProgramThatNeverStarts() async throws {
        let missing = await Orca.run("/nonexistent/orca", [], "hello")
        XCTAssertEqual(missing, .notStarted)
        let file = try standIn("exit 0")
        // More than the program could be handed at once: a cut-off message must not go out.
        let long = await Orca.run(file.path, [], String(repeating: "x", count: 1_000_000))
        XCTAssertEqual(long, .notStarted)
        XCTAssertEqual(runs(file), 0)
    }
}
