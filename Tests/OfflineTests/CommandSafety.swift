import ApplicationServices
import XCTest
@testable import Ten4

/// What a command must never do: reach Claude by a misheard word, paste into a shell, ignore "stop" or lose saved text.
final class CommandSafetyTests: XCTestCase {
    private static let address = "1 Example Street\nSampletown"

    private func pipeline(_ snippets: [String: String] = ["office address": "1 Example Street"], fixes: [String: String] = [:]) -> Pipeline {
        let p = Pipeline()
        p.cfg.snippets = snippets
        p.cfg.replacements = fixes
        return p
    }

    private func handled(_ request: String, _ config: Config) -> (any VoiceCommand)? { VoiceCommands.match(request, config: config) }

    // MARK: The recognized words decide

    func testSnippetNamesWithNumbers() async {
        for (name, requests) in [
            ("104", ["Insert 104.", "insert ten four", "insert ten-four", "insert one oh four", "insert one hundred and four", "insert 10-4"]),
            ("ten four", ["insert 104", "insert ten four"]),
            ("room 1", ["Insert room one.", "insert the room 1", "insert room one please"]),
            ("room one", ["insert room 1", "insert room one"]),
            ("Atlas Two", ["insert Atlas 2", "insert Atlas two"]),
            ("desk twenty-one", ["insert desk 21", "insert desk twenty one"]),
            ("1,250 form", ["insert twelve fifty form", "insert the 1250 form"]),
            ("4:30 pm", ["insert four thirty pm"]),
            ("the one", ["insert one"]),
        ] {
            for request in requests {
                let p = pipeline([name: "text", "other": "wrong"])
                await p.ask(request)
                XCTAssertEqual(p.sent, ["text"], "\(request) for \(name)")
                XCTAssertTrue(p.messages.isEmpty, request)
            }
        }
    }

    func testWordFixesCannotHideACommand() async {
        for (request, name, fixes) in [
            ("Insert the office address", "office address", ["the office": "HQ"]),
            ("insert office address", "office address", ["insert": "in cert"]),
            ("paste sign-off", "sign off", ["sign off": "signature"]),
            ("insert cube notes", "K8s notes", ["cube": "K8s"]),
            // Only the corrected words name a snippet.
            ("insert snippet sine off", "sign off", ["sine off": "sign off"]),
        ] {
            let p = pipeline([name: "text"], fixes: fixes)
            await p.ask(request)
            XCTAssertEqual(p.sent, ["text"], request)
            XCTAssertTrue(p.messages.isEmpty, request)
        }
    }

    func testWordFixesCannotChangeACommand() async {
        for fix in ["pause the music", "make this uppercase", "insert office address", "rewrite this"] {
            for request in ["Scratch that.", "Hey Claude, scratch that"] {
                let p = pipeline(fixes: ["scratch that": fix])
                p.app.performQuick = { _ in XCTFail("\(request) became \(fix)"); return "" }
                var records = [Record]()
                p.app.append = { records.append($0) }
                await p.ask(request, .selected(p.item))
                XCTAssertEqual(records.map(\.outputMode), ["scratch"], fix)
                await p.run("Hey Claude, scratch that", .selected(p.item))
                XCTAssertTrue(p.screen.messages.last?.contains("⌃⌥") == true, fix)
                XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty, fix)
            }
        }
    }

    func testWakePhraseAndWordFixes() async {
        for (request, fixes) in [("Hey Claude, scratch that", ["hey claude": "Hello"]), ("hey friend, scratch that", ["hey friend": "Hey Claude"]),
                                 ("Hey Claude, um, scratch that", ["claude": "Claudia"])] {
            let p = pipeline(fixes: fixes)
            await p.run(request, .selected(p.item))
            XCTAssertTrue(p.screen.messages.last?.contains("⌃⌥") == true, request)
            XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty, request)
        }
    }

    /// Ordinary requests need the wake phrase in the corrected text, or a word fix for it would no longer keep them here.
    func testAFixedWakePhraseSendsNothing() async {
        for request in ["send this to the team", "what is this", "rewrite this", "pause the music", "what time is it", "turn off the lights"] {
            for (fix, output) in [("Hi team", OutputMode.local), ("Hello", .claude)] {
                let p = pipeline(fixes: ["hey claude": fix])
                p.cfg.outputMode = output
                p.app.performQuick = { _ in XCTFail(request); return "" }
                await p.run("Hey Claude, " + request, .selected(p.item))
                XCTAssertTrue(p.messages.isEmpty, request)
                XCTAssertEqual(p.sent, ["\(fix), \(request)"])
            }
        }
        let p = pipeline(fixes: ["hey claude": "Hello"]), job = p.app.beginAsk()
        await p.run("Hey Claude, stop")
        XCTAssertTrue(job.cancelled && p.sent.isEmpty)
    }

    /// Both forms of the recognized words, with and without the wake phrase, come before the corrected ones.
    func testWordFixOnTheWakePhraseCannotChangeACommand() async {
        for (request, kind, sent) in [("scratch that", "scratch", []), ("note to self, call back", "note", []), ("insert office", "snippet", ["right"])] {
            let p = pipeline(["office": "right", "scratch that": "wrong", "note to self call back": "wrong", "insert office": "wrong"], fixes: ["hey claude": "insert"])
            var records = [Record]()
            p.app.append = { records.append($0) }
            await p.ask("Hey Claude, " + request)
            XCTAssertEqual(records.map(\.outputMode), [kind], request)
            XCTAssertEqual(p.sent, sent, request)
        }
    }

    func testStopPhrases() async {
        for (request, stops) in [("stop", true), ("stop, please", true), ("please stop", true), ("Um, please cancel that.", true), ("never mind please", true),
                                 ("please stop the music player", false), ("stop please and thank you", false)] {
            let p = pipeline(), job = p.app.beginAsk()
            await p.run("Hey Claude, " + request)
            XCTAssertEqual(job.cancelled, stops, request)
            XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty, request)
            Claude.end(job)
        }
    }

    /// "1.2" and "1/2" are not "12".
    func testNumbersKeepTheirSigns() async {
        for (request, name) in [("paste 1.2", "1.2"), ("insert one point two", "1.2"), ("insert 1/2", "1/2"), ("insert twelve", "12"), ("insert one two", "12"),
                                ("insert one oh four", "104"), ("insert ten-four", "104"), ("insert 1,250", "1250"), ("insert 4:30", "430")] {
            let names = ["1.2", "1/2", "12", "104", "1250", "430"]
            let p = pipeline(Dictionary(uniqueKeysWithValues: names.map { ($0, $0) }))
            await p.ask(request)
            XCTAssertEqual(p.sent, [name], request)
        }
        for request in ["paste 1.2", "insert 1/2", "insert 1.2.3", "insert 1+2"] {
            let p = pipeline(["12": "wrong", "123": "wrong"])
            await p.ask(request)
            XCTAssertTrue(p.sent.isEmpty, request)
        }
    }

    /// What follows the command is formatted once, apart from the command words.
    func testCommandTextIsFormattedOnItsOwn() {
        var cfg = Config()
        cfg.replacements = ["cube": "kube", "kube": "K8s", "note to self": "NTS", "tell atlas": "telegraph"]
        cfg.bots = ["Atlas": "Atlas", "Atlas Two": "Atlas-2"]
        XCTAssertEqual((handled("Note to self, call at four thirty about cube comma then rest.", cfg) as? VoiceNote)?.text,
                       "call at 4:30 about kube, then rest.")
        for (request, bot, message) in [
            ("Tell Atlas Two thirty people came", "Atlas-2", "30 people came"),
            ("Tell Atlas 2 thirty people came", "Atlas-2", "30 people came"),
            ("Tell Atlas thirty people came", "Atlas", "30 people came"),
            ("um, tell Atlas the cube is up", "Atlas", "the kube is up"),
        ] {
            let found = handled(request, cfg) as? BotMessage
            XCTAssertEqual(found?.bot, bot, request)
            XCTAssertEqual(found?.message, message, request)
        }
    }

    func testFillersAndPoliteness() async {
        for request in ["Um, scratch that.", "scratch that, please", "Uh, um... scratch that please.", "ummm scratch that", "er, scratch that",
                        "please scratch that", "Um, please, scratch that."] {
            for gesture in ["ask", "ask with wake", "fn"] {
                let p = pipeline()
                switch gesture {
                case "ask": await p.ask(request, .selected(p.item))
                case "ask with wake": await p.ask("Um, hey Claude, " + request, .selected(p.item))
                default: await p.run("Hey Claude, " + request, .selected(p.item))
                }
                XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty, "\(gesture): \(request)")
                XCTAssertTrue(p.screen.messages.last?.contains(gesture == "fn" ? "⌃⌥" : "not set up yet") == true, "\(gesture): \(request)")
            }
        }
        for request in ["scratch that idea", "scratch that idea please", "please scratch that idea", "please explain scratch that"] {
            let p = pipeline()
            await p.ask(request, .selected(p.item))
            XCTAssertEqual(p.messages.count, 1, request)
        }
        let p = pipeline(["office address": "a", "yes please": "b", "yes": "c", "er visit": "d"])
        for request in ["Um, insert the office address, please.", "insert yes please", "insert yes", "insert ER visit",
                        "Please insert the office address"] { await p.ask(request) }
        XCTAssertEqual(p.sent, ["a", "b", "c", "d", "a"])
    }

    func testOrdinaryRequestsAboutSnippets() async {
        for request in ["Paste the snippet into a document", "Insert snippet examples into the readme", "paste the snippet here",
                        "insert a snippet", "insert snippets"] {
            let p = pipeline()
            await p.ask(request)
            XCTAssertEqual(p.messages.count, 1, request)
        }
        // With nothing saved too.
        for (request, problem) in [("insert snippet", "Say which"), ("insert snippet office", "no snippet called “office”"),
                                   ("Paste the snippet into a document", nil), ("insert snippets", nil)] as [(String, String?)] {
            let none = pipeline([:])
            await none.ask(request)
            XCTAssertEqual(none.messages.isEmpty, problem != nil, request)
            if let problem { XCTAssertTrue(none.screen.messages.last?.contains(problem) == true, request) }
        }
        let p = pipeline()
        await p.ask("insert snippet greeting")
        XCTAssertTrue(p.messages.isEmpty)
        XCTAssertTrue(p.screen.messages.last?.contains("no snippet called “greeting”") == true)
        let both = pipeline(["office": "a", "snippet office": "b"])
        await both.ask("insert snippet office")
        XCTAssertTrue(both.sent.isEmpty && both.messages.isEmpty)
        XCTAssertTrue(both.screen.messages.last?.contains("More than one") == true)
    }

    // MARK: Where line breaks may go

    func testAppsThatCouldRunLines() async {
        for (app, helper, profiles, held) in [
            ("com.microsoft.VSCode", nil, [:], true), ("com.microsoft.VSCodeInsiders", nil, [:], true), ("com.jetbrains.goland", nil, [:], true),
            ("dev.zed.Zed-Preview", nil, [:], true), ("dev.zed.Zed", nil, [:], true), ("com.stablyai.orca", nil, [:], true),
            ("com.googlecode.iTerm2", nil, [:], true), ("dev.warp.Warp-Stable", nil, [:], true), ("org.editor", nil, [:], false),
            ("org.editor", nil, ["org.Editor": "terminal"], true), ("org.editor", nil, ["org.editor": "technical"], true),
            ("org.host", "com.apple.Terminal", [:], true), ("org.host", "org.shell", ["org.shell": "terminal"], true),
            ("org.host", "org.shell", ["org.host": "technical"], true), ("org.host", "org.shell", [:], false),
        ] as [(String, String?, [String: String], Bool)] {
            for text in ["one\ntwo", "a\tb", "plain"] {
                let p = pipeline(["setup": text])
                p.cfg.profiles = profiles
                var target = p.target
                target.bundleID = app
                if let helper { (target.workspacePID, target.helperBundleID) = (2, helper) }
                p.app.currentFocus = { target }
                await p.ask("insert setup", target: target)
                let stop = held && text != "plain"
                XCTAssertEqual(p.sent, stop ? [] : [text], "\(app) \(helper ?? "") \(profiles)")
                if stop { XCTAssertEqual(p.app.paster.lastResult, text, app) }
            }
        }
    }

    func testLineBreaksNeedAKnownField() async {
        for windowNumber in [nil, 7] {
            for (text, held) in [(Self.address, true), ("plain", false)] {
                let p = pipeline(["setup": text])
                var target = p.target
                target.control = nil
                if let windowNumber { (target.window, target.windowNumber) = (nil, windowNumber) }
                p.app.currentFocus = { target }
                await p.ask("insert setup", target: target)
                XCTAssertEqual(p.sent, held ? [] : [text])
                XCTAssertEqual(p.app.paster.lastResult == text, held)
            }
        }
    }

    func testWebTerminal() async {
        for text in [Self.address, "plain"] {
            let p = pipeline(["setup": text])
            p.app.webTerminal = { $0 == p.target.control }
            await p.ask("insert setup")
            XCTAssertEqual(p.sent, text == "plain" ? [text] : [])
        }
    }

    /// The field is looked up when it is the snippet's turn, and again until the key is posted.
    @MainActor func testWebTerminalFoundLate() async {
        for look in 1...4 {
            let p = pipeline(["setup": Self.address]), board = Board(), paster = p.app.paster
            board.setString("copied by hand")
            paster.board = board
            paster.schedule = { _ in }
            var looks = 0, posts = 0
            paster.post = { _ in posts += 1; return true }
            p.app.sendPaste = paster.paste
            p.app.webTerminal = { _ in looks += 1; return looks >= look }
            let earlier = p.order.reserve(), slot = p.order.reserve()
            let asking = Task { await p.ask("insert setup", slot: slot) }
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(looks, 0, "looked before its turn")
            earlier.finish()
            await asking.value
            XCTAssertEqual(posts, look == 4 ? 1 : 0, "look \(look)")
            guard look < 4 else { continue }
            XCTAssertEqual(board.text, "copied by hand")
            XCTAssertEqual(paster.lastResult, Self.address)
            XCTAssertTrue(p.screen.messages.last?.contains("may be a terminal") == true)
        }
    }

    func testWebTerminalAnswers() {
        let list = { (names: [String]) in names as CFArray }
        XCTAssertTrue(ElementID.maybeWebTerminal(.success, list(["a", "xterm-helper-textarea"])))
        XCTAssertFalse(ElementID.maybeWebTerminal(.success, list(["a"])))
        for error in [AXError.attributeUnsupported, .noValue] { XCTAssertFalse(ElementID.maybeWebTerminal(error, nil)) }
        for error in [AXError.cannotComplete, .failure, .invalidUIElement, .apiDisabled] { XCTAssertTrue(ElementID.maybeWebTerminal(error, nil)) }
    }

    /// A click or key press between pressing the keys and the first look at the field stops the paste.
    func testInputWhileRecordingStarts() {
        let field = [AXUIElementCreateApplication(71), AXUIElementCreateApplication(72)] as [AnyObject]
        let app = FocusReader.App(pid: 71, name: "Editor", bundleID: "org.editor")
        for input in ["none", "click", "key", "own paste"] {
            let p = Pipeline(reader: FocusReader(workspace: { app }, accessibility: { (.success, app) }, attributes: { _ in field }, owner: { _ in 71 }))
            p.cfg.snippets = ["office address": "text"]
            let (_, target) = p.app.beginCapture {
                switch input {
                case "click": p.app.hotkeys.mouseDown()
                case "key": p.app.hotkeys.keyDown(tag: nil)
                case "own paste": p.app.hotkeys.keyDown(tag: Paster.eventTag)
                default: break
                }
            }
            let done = expectation(description: input)
            Task { await p.ask("insert office address", target: target); done.fulfill() }
            wait(for: [done], timeout: 5)
            XCTAssertEqual(p.sent, ["none", "own paste"].contains(input) ? ["text"] : [], input)
        }
    }

    // MARK: Stop

    private func stop(_ app: AppDelegate) -> String {
        String(decoding: app.handleWeb(.init(method: "POST", path: "/api/agent/cancel", query: [:], headers: [:], body: Data())).body, as: UTF8.self)
    }

    private func process(_ p: Pipeline, _ mode: Mode, samples: [Float] = []) async {
        await p.app.process(mode, slot: p.order.reserve(), samples: samples, rate: 16000, seconds: 1, mic: "", released: Date(), stages: "",
                            app: "Editor", target: p.target, highlight: .selected(p.item), cfg: p.cfg)
    }

    func testStopDuringRecognition() async {
        for request in ["insert the office address", "what time is it in Paris", "rewrite this", "make this uppercase", "pause the music",
                        "note to self, call back", ""] {
            for how in ["web", "voice"] {
                let p = pipeline()
                p.app.performQuick = { _ in XCTFail(request); return "" }
                p.app.preview = { _, _ in XCTFail(request); return .apply }
                p.app.recognize = { samples, _ in
                    guard samples.isEmpty else { return ("Hey Claude, stop", "fake") }
                    if how == "web" {
                        XCTAssertTrue(self.stop(p.app).contains(#""cancelled":true"#), request)
                    } else {
                        await self.process(p, .dictate, samples: [1])
                        XCTAssertEqual(p.screen.messages.last, "Cancelled the Claude request")
                    }
                    return (request, "fake")
                }
                await process(p, .agent)
                XCTAssertTrue(p.sent.isEmpty && p.messages.isEmpty && p.withheld.isEmpty, "\(how): \(request)")
                XCTAssertFalse(Claude.cancelAgent(), request)
            }
        }
    }

    /// Stop at each look at the focused field. Whenever Ten4 says it cancelled, no key was posted.
    func testStopDuringTheLastChecks() async {
        for request in ["insert office address", "make this uppercase"] {
            for at in 1...8 {
                let p = pipeline(), board = Board(), paster = p.app.paster
                board.setString("copied by hand")
                paster.board = board
                var posts = 0, reads = 0, restore: DispatchWorkItem?
                var answer: String?
                paster.schedule = { restore = $0 }
                paster.post = { _ in
                    posts += 1
                    if answer == nil { answer = self.stop(p.app) } // too late
                    return true
                }
                p.app.sendPaste = paster.paste
                p.app.currentFocus = {
                    reads += 1
                    if reads == at { answer = self.stop(p.app) }
                    return p.target
                }
                await p.ask(request, .selected(p.item))
                XCTAssertEqual(posts, answer?.contains(#""cancelled":true"#) == true ? 0 : 1, "\(request), look \(at)")
                XCTAssertEqual(answer?.contains(#""late":true"#), posts == 1, "\(request), look \(at)")
                if posts == 0 { XCTAssertNil(paster.lastResult) }
                // The fourth look is the one right before the key. Until then the clipboard is left alone.
                if request.hasPrefix("insert"), at < 4 { XCTAssertEqual(board.changeCount, 1, "look \(at)") }
                restore?.perform()
                XCTAssertEqual(board.text, "copied by hand")
            }
        }
    }

    /// Ask is free right after a stop, even while an older dictation holds up what was stopped. That ends without a trace.
    func testStoppedRequestEndsQuietly() async {
        for (request, app) in [("insert office address", "org.editor"), ("insert lines", "com.apple.Terminal"), ("note to self, call back", "org.editor"),
                               ("explain the text I have selected", "org.editor")] {
            for how in ["web", "voice"] {
                let p = pipeline(["office address": "1 Example Street", "lines": Self.address]), board = Board(), paster = p.app.paster
                board.setString("copied by hand")
                paster.board = board
                paster.post = { _ in XCTFail(request); return false }
                p.app.sendPaste = paster.paste
                var target = p.target
                target.bundleID = app
                let asked = target
                p.app.currentFocus = { asked }
                var records = [Record]()
                p.app.append = { records.append($0) }
                let earlier = p.order.reserve(), slot = p.order.reserve()
                let asking = Task { await p.ask(request, .unsupported, target: asked, slot: slot) }
                try? await Task.sleep(for: .milliseconds(50))
                if how == "web" { XCTAssertTrue(stop(p.app).contains(#""cancelled":true"#)) } else { await stopByVoice(p) }
                XCTAssertEqual(p.screen.messages.last, "Cancelled the Claude request")
                XCTAssertTrue(stop(p.app).contains(#""cancelled":false"#), "stopped twice")
                XCTAssertEqual(Claude.cancel(), .nothing)
                await p.process("Hey Claude, tell me a story", nil, asked)
                XCTAssertEqual(p.messages.count, 1, "still busy")
                paster.lastResult = "newer text"
                let shown = p.screen.messages
                earlier.finish()
                await asking.value
                XCTAssertEqual(p.screen.messages, shown, request)
                XCTAssertEqual(paster.lastResult, "newer text", request)
                XCTAssertEqual(board.changeCount, 1, request)
                // History doesn't say that the text was kept either.
                let commands = records.filter { ["snippet", "note"].contains($0.outputMode) }
                XCTAssertEqual(commands.map(\.claudeError), request.hasPrefix("explain") ? [] : ["cancelled"], request)
                XCTAssertTrue(commands.allSatisfy { $0.pasted == nil && $0.claudeText == nil }, request)
            }
        }
    }

    /// The next paste doesn't wait for a stopped request that is still being recognized, only for what came before both.
    func testStopGivesUpItsTurn() async {
        for stoppedFirst in [false, true] {
            let p = pipeline(), job = p.app.beginAsk(), recognition = AsyncStream<Void>.makeStream()
            p.app.recognize = { _, _ in
                for await _ in recognition.stream {}
                return ("insert office address", "fake")
            }
            let earlier = p.order.reserve(), slot = p.order.reserve(), next = p.order.reserve()
            if stoppedFirst { _ = stop(p.app) }
            let asking = Task {
                await p.app.process(.agent, slot: slot, samples: [], rate: 16000, seconds: 1, mic: "", released: Date(), stages: "",
                                    app: "Editor", target: p.target, highlight: .empty, cfg: p.cfg, job: job)
            }
            try? await Task.sleep(for: .milliseconds(50))
            if !stoppedFirst { _ = stop(p.app) }
            let free = expectation(description: "free"), early = expectation(description: "before the earlier dictation")
            early.isInverted = true
            let waiting = Task { await next.wait(); early.fulfill(); free.fulfill() }
            await fulfillment(of: [early], timeout: 0.1)
            earlier.finish()
            await fulfillment(of: [free], timeout: 5)
            recognition.continuation.finish()
            await asking.value
            await waiting.value
            XCTAssertTrue(p.sent.isEmpty && p.withheld.isEmpty && p.messages.isEmpty)
        }
    }

    /// Giving up its turn doesn't replace how a stop closes the preview.
    func testStopClosesTheAskPreview() async {
        let p = pipeline(), visible = expectation(description: "preview")
        p.app.preview = { job, _ in await EditPreview().ask(job, timeout: 30) { _, _ in visible.fulfill() } }
        let done = expectation(description: "closed")
        Task { await p.ask("make this uppercase", .selected(p.item)); done.fulfill() }
        await fulfillment(of: [visible], timeout: 5)
        _ = stop(p.app)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertTrue(p.sent.isEmpty)
    }

    /// The same when recognition ends badly after the stop.
    func testStoppedRequestHidesNothing() async {
        struct Failed: Error {}
        for text in [nil, "", "um"] {
            let p = pipeline()
            p.app.recognize = { _, _ in
                _ = self.stop(p.app)
                guard let text else { throw Failed() }
                return (text, "fake")
            }
            await process(p, .agent)
            XCTAssertEqual(p.screen.messages, ["Cancelled the Claude request"])
        }
    }

    func testLateStopSaysSo() async {
        let p = pipeline()
        p.app.performQuick = { _ in
            await self.stopByVoice(p)
            return "Paused"
        }
        await p.ask("pause the music")
        XCTAssertTrue(p.screen.messages.contains("Too late to cancel. It may already have been sent or pasted."))
        XCTAssertFalse(p.screen.messages.contains { $0.hasPrefix("Cancelled") })
    }

    private func stopByVoice(_ p: Pipeline) async {
        p.app.recognize = { _, _ in ("Hey Claude, stop", "fake") }
        await process(p, .dictate)
    }

    func testRequestsEndHoweverTheyEnd() async {
        struct Failed: Error {}
        let p = pipeline()
        func free(_ label: String) async {
            XCTAssertFalse(Claude.cancelAgent(), label)
            let before = p.messages.count
            await p.run("Hey Claude, tell me a story")
            XCTAssertEqual(p.messages.count, before + 1, label)
        }
        p.app.recognize = { _, _ in throw Failed() }
        await process(p, .agent)
        await free("error")
        for request in ["", "insert office address", "scratch that", "make this uppercase", "pause the music", "what is this"] {
            await p.ask(request)
            await free(request)
        }
        for (samples, interrupted) in [([Float](), false), ([Float](repeating: 0, count: 100), false), ([Float](repeating: 0, count: 16000), true),
                                       ([Float](repeating: 0, count: 16000), false)] {
            let job = p.app.beginAsk()
            p.app.recognize = { _, _ in ("insert office address", "fake") }
            let work = p.app.recorded(.agent, samples: samples, rate: 16000, mic: "", interrupted: interrupted, released: Date(), stages: "",
                                 app: "Editor", target: p.target, highlight: .empty, cfg: p.cfg, job: job)
            await work?.value
            await free("\(samples.count) samples, interrupted \(interrupted)")
        }
        XCTAssertEqual(p.sent, [String](repeating: "1 Example Street", count: 2))
    }

    /// Two requests can overlap. Ending one leaves the other cancellable.
    func testStopReachesEveryRequest() {
        let first = Claude.begin(), second = Claude.begin(), third = Claude.begin()
        Claude.end(second)
        XCTAssertTrue(third.commit())
        XCTAssertEqual(Claude.cancel(), .cancelled)
        XCTAssertTrue(first.cancelled && !first.commit())
        XCTAssertFalse(second.cancelled || third.cancelled)
        Claude.end(first)
        XCTAssertEqual(Claude.cancel(), .tooLate)
        Claude.end(third)
        XCTAssertEqual(Claude.cancel(), .nothing)
    }

    // MARK: Copy last result

    /// An earlier dictation that finishes late must not replace the text a message just promised.
    func testHeldTextWaitsItsTurn() async {
        for (request, gesture, text) in [
            ("insert office address", "terminal", Self.address), ("insert office address", "lost", Self.address),
            ("note to self, call back", "ask", nil), ("scratch that", "ask", nil),
            ("make this uppercase", "ask", nil), ("explain the text I have selected", "ask", nil), ("book a table", "lost", nil),
            ("scratch that", "fn", nil),
        ] as [(String, String, String?)] {
            let p = pipeline(["office address": Self.address])
            let paster = p.app.paster
            paster.board = Board()
            p.app.sendPaste = paster.paste
            var target = p.target
            if gesture == "terminal" { target.bundleID = "com.apple.Terminal" }
            p.app.currentFocus = { gesture == "lost" ? Focus(pid: 9) : target }
            let earlier = p.order.reserve(), slot = p.order.reserve()
            let asking = Task {
                if gesture == "fn" { await p.run("Hey Claude, " + request, slot: slot) } else { await p.ask(request, .unsupported, target: target, slot: slot) }
            }
            try? await Task.sleep(for: .milliseconds(60))
            XCTAssertFalse(p.screen.messages.contains { $0.contains("Copy last result") }, request)
            paster.lastResult = "earlier dictation"
            earlier.finish()
            await asking.value
            XCTAssertEqual(paster.lastResult, text ?? request, "\(gesture): \(request)")
            XCTAssertTrue(p.screen.messages.last?.contains("Copy last result") == true, request)
            XCTAssertTrue(p.messages.isEmpty && p.sent.isEmpty, request)
        }
    }

    // MARK: Settings

    private func settings(_ json: String) throws -> (app: AppDelegate, screen: Screen, url: URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try Data(json.utf8).write(to: url)
        let app = AppDelegate(), screen = Screen()
        app.hud = screen
        app.settings = ConfigFile(url)
        return (app, screen, url)
    }

    private func put(_ app: AppDelegate, _ body: String) -> Int {
        app.handleWeb(.init(method: "PUT", path: "/api/config", query: [:], headers: [:], body: Data(body.utf8))).status
    }

    private static let unusable = [#"{"office":""}"#, #"{"office":"x\u0000y"}"#, #"{"office":"a","my office":"b"}"#, #"{"snippet office":"a"}"#,
                                   "{\"caf\u{E9}\":\"a\",\"cafe\u{301}\":\"b\"}"]

    @MainActor func testReloadKeepsValidSettings() throws {
        for snippets in Self.unusable {
            let (app, _, url) = try settings(#"{"maxColorTempKelvin":3100,"snippets":{"office":"saved"}}"#)
            try app.loadSettings {}
            XCTAssertEqual(app.homeAssistant.maxKelvin, 3100)
            let bad = Data("{\"maxColorTempKelvin\":3300,\"snippets\":\(snippets)}".utf8)
            try bad.write(to: url)
            XCTAssertThrowsError(try app.reloadSettings(), snippets)
            XCTAssertEqual(app.homeAssistant.maxKelvin, 3100)
            XCTAssertEqual(put(app, #"{"sounds":true}"#), 500)
            XCTAssertEqual(try Data(contentsOf: url), bad)
        }
    }

    @MainActor func testStartupKeepsOtherSettings() throws {
        for snippets in Self.unusable {
            let (app, screen, url) = try settings("{\"maxColorTempKelvin\":3300,\"snippets\":\(snippets)}")
            try app.loadSettings {}
            XCTAssertEqual(app.homeAssistant.maxKelvin, 3300)
            let message = try XCTUnwrap(screen.messages.last)
            XCTAssertTrue(message.hasPrefix("Snippets are off") && !message.contains("office") && !message.contains("caf"), message)
            // The file is left alone until it is fixed.
            let before = try Data(contentsOf: url)
            XCTAssertEqual(put(app, #"{"sounds":true}"#), 500, snippets)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
    }

    /// One unusable snippet turns them all off: which text a name stands for may be lost.
    func testNoSnippetIsInsertedFromABadFile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for snippets in Self.unusable {
            try Data("{\"snippets\":\(snippets.dropLast()),\"fine\":\"text\"}}".utf8).write(to: url)
            for request in ["insert fine", "insert office", "insert cafe", "insert snippet other", "insert snippet"] {
                let p = Pipeline()
                p.cfg = try ConfigFile(url).read(strict: false)
                await p.ask(request)
                let known = !["insert office", "insert cafe"].contains(request) || p.cfg.snippets.keys.contains { request.hasSuffix($0.folding(options: .diacriticInsensitive, locale: nil)) }
                XCTAssertTrue(p.sent.isEmpty && p.withheld.isEmpty, request)
                XCTAssertEqual(p.messages.isEmpty, known, "\(request) from \(snippets)")
                if known { XCTAssertTrue(p.screen.messages.last?.contains("Reload config") == true, request) }
            }
        }
        // Once it is fixed they work again.
        try Data(#"{"snippets":{"fine":"text"}}"#.utf8).write(to: url)
        let p = Pipeline()
        p.cfg = try ConfigFile(url).read(strict: false)
        await p.ask("insert fine")
        XCTAssertEqual(p.sent, ["text"])
    }

    func testUnusableSnippetsAreRefused() async {
        for (text, problem) in [("", "empty"), ("x\0y", "safely"), ("ls\r", "safely"), ("a\u{1B}b", "safely"), (String(repeating: "x", count: 10_001), "longer")] {
            let p = pipeline(["office": text])
            await p.ask("insert office")
            XCTAssertTrue(p.sent.isEmpty && p.withheld.isEmpty && p.messages.isEmpty)
            XCTAssertTrue(p.screen.messages.last?.contains(problem) == true, problem)
        }
    }

    @MainActor func testSavesNeedTheCurrentList() throws {
        for key in ["snippets", "replacements"] {
            let (app, _, url) = try settings("{\"\(key)\":{\"office\":\"saved\"}}")
            try app.loadSettings {}
            func list() throws -> [String: String] {
                let cfg = try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
                return key == "snippets" ? cfg.snippets : cfg.replacements
            }
            var cfg = Config()
            (cfg.snippets, cfg.replacements) = (["office": "saved"], ["office": "saved"])
            let based = #","basedOn":{"\#(key)":"\#(cfg.revisions[key]!)"}}"#
            XCTAssertEqual(put(app, "{\"\(key)\":{\"new\":\"x\"}}"), 409)
            XCTAssertEqual(try list(), ["office": "saved"])
            XCTAssertEqual(put(app, "{\"\(key)\":{\"office\":\"saved\",\"new\":\"x\"}" + based), 200)
            XCTAssertEqual(put(app, "{\"\(key)\":{\"other\":\"y\"}" + based), 409)
            XCTAssertEqual(try list(), ["office": "saved", "new": "x"])
            XCTAssertEqual(put(app, #"{"sounds":true}"#), 200)
        }
    }

    @MainActor func testNamesThatAreTheSame() throws {
        let (app, _, url) = try settings("{}")
        try app.loadSettings {}
        let before = try Data(contentsOf: url), based = #","basedOn":{"snippets":"\#(Config().revisions["snippets"]!)"}}"#
        for names in Self.unusable { XCTAssertEqual(put(app, "{\"snippets\":\(names)" + based), 400, names) }
        XCTAssertEqual(try Data(contentsOf: url), before)
        // A word fix doesn't rename a snippet, so saving one never fails over snippet names.
        var cfg = Config()
        cfg.snippets = ["chair": "a", "seat": "b"]
        cfg.replacements = ["chair": "seat"]
        XCTAssertNil(Snippet.problem(in: cfg))
    }

    func testAllowedSnippetsFitTheWebRequest() throws {
        func config(_ text: String, _ count: Int) -> Config {
            var cfg = Config()
            cfg.snippets = Dictionary(uniqueKeysWithValues: (0..<count).map { ("item \($0)", text) })
            return cfg
        }
        XCTAssertNotNil(Snippet.problem(in: config(String(repeating: "é", count: 10_000), 100)))
        // Quotes and line breaks double in JSON.
        for text in [String(repeating: "\"", count: 9_990), String(repeating: "\n", count: 9_990), String(repeating: "é", count: 4_990)] {
            let cfg = config(text, 40)
            XCTAssertNil(Snippet.problem(in: cfg))
            XCTAssertNotNil(Snippet.problem(in: config(text, 42)))
            let body = try JSONEncoder().encode(["snippets": cfg.snippets, "basedOn": ["snippets": cfg.revisions["snippets"]!]])
            let head = "PUT /api/config HTTP/1.1\r\nHost: a\r\nContent-Length: \(body.count)\r\n\r\n"
            guard case .ok(let request) = WebServer.parse(Data(head.utf8) + body) else { return XCTFail("\(body.count) bytes refused") }
            XCTAssertEqual(request.body.count, body.count)
        }
    }

    // MARK: Shared pieces

    func testSpokenWords() {
        XCTAssertTrue(SpokenWords("note to self-service users").hyphen(after: 3))
        for text in ["note to self, service", "note to self - service", "note to self", "note to self-", "note to self service-desk"] {
            XCTAssertFalse(SpokenWords(text).hyphen(after: 3), text)
        }
        XCTAssertEqual(SpokenWords("Um, uh... note to self, um, call").words, ["note", "to", "self", "um", "call"])
        for front in ["Um", "Please", "Uh, please", "please um"] { XCTAssertEqual(SpokenWords(front + ", note to self: Call Zoë, please").after(3), "Call Zoë, please") }
        for text in ["umbrella", "uh-huh", "Err's", "hmph"] { XCTAssertEqual(SpokenWords(text).text, text) }
        XCTAssertEqual(SpokenWords("um").words, [])
        // A sign that belongs to the next word stays. What only joins the two parts goes.
        for (text, rest) in [(" -12 degrees", "-12 degrees"), (", -12 degrees", "-12 degrees"), (" .5 inches", ".5 inches"), (": .env is missing", ".env is missing"),
                             (" -.5 degrees", "-.5 degrees"), (": -$10", "-$10"), (" -€2.50 today", "-€2.50 today"), (" - $10", "$10"), (" - 12 bags", "12 bags"), (" -- call", "call"), (" – 12 bags", "12 bags"), ("... call", "call"),
                             (". Call", "Call"), (" - call", "call"), (" -call", "call"), ("-12", "12"), (", 12 bags", "12 bags")] {
            XCTAssertEqual(SpokenWords("note to self" + text).after(3), rest, text)
            for vault in ["", "/nonexistent/vault"] {
                var cfg = Config()
                cfg.notesVault = vault
                XCTAssertEqual(VoiceNote.match(SpokenWords("note to self" + text, config: cfg), config: cfg)?.text, rest, text)
            }
        }
        XCTAssertEqual(SpokenWords("um").after(1), "")
        XCTAssertFalse(SpokenWords("").hyphen(after: 1))
        XCTAssertEqual(SpokenWords("Atlas Two").words, SpokenWords.name("atlas 2", config: Config()))
        XCTAssertEqual(SpokenWords.name("ER Atlas", config: Config()), ["er", "atlas"])
    }
}
