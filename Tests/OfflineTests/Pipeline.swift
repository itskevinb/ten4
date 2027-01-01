import XCTest
import ApplicationServices
import AppKit
@testable import Ten4

final class Board: Ten4.Pasteboard {
    private var written = [NSPasteboardItem]()
    var changeCount = 0
    var types: [NSPasteboard.PasteboardType]? = []
    var pasteboardItems: [NSPasteboardItem]?
    var text: String? { string(forType: .string) }
    func clearContents() -> Int {
        changeCount += 1
        pasteboardItems = nil
        return changeCount
    }
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
        pasteboardItems = objects as? [NSPasteboardItem]
        guard let pasteboardItems else { return false }
        for item in pasteboardItems {
            XCTAssertFalse(written.contains { $0 === item }, "A pasteboard item can only be written once")
            written.append(item)
        }
        return true
    }
    func string(forType type: NSPasteboard.PasteboardType) -> String? {
        pasteboardItems?.first?.string(forType: type)
    }
    @discardableResult func setString(_ string: String, forType type: NSPasteboard.PasteboardType = .string) -> Bool {
        _ = clearContents()
        let item = NSPasteboardItem()
        pasteboardItems = [item]
        return item.setString(string, forType: type)
    }
}

final class Screen: Feedback, @unchecked Sendable {
    var messages = [String]()
    func show(_ text: String, seconds: TimeInterval?) { messages.append(text) }
    func hide() {}
}

/// Runs the production pipeline from recognition through delivery. AX handles here
/// are opaque identities only. All focus, clipboard and child operations are fakes.
final class Pipeline: @unchecked Sendable {
    let app = AppDelegate()
    let screen = Screen()
    let order = DeliveryOrder()
    var cfg = Config()
    let item = Selection(text: "original", range: NSRange(location: 1, length: 8))
    let target = Focus(pid: 1, window: ElementID(element: AXUIElementCreateApplication(1)),
                       control: ElementID(element: AXUIElementCreateApplication(2)), bundleID: "org.editor")
    var messages = [String]()
    var args = [[String]]()
    var replies = [String]()
    var sent = [String]()
    var withheld = [String]()

    init(reader: FocusReader? = nil) {
        app.hud = screen
        app.performQuick = { _ in "fake transport" }
        app.append = { _ in }
        app.polish = { text, _, _ in text }
        app.preview = { _, _ in .apply }
        if var reader {
            reader.windowNumber = { _ in 123 }
            app.focusReader = reader
        }
        else { app.currentFocus = { [unowned self] in target } }
        app.snapshot = { [unowned self] _ in .selected(item) }
        app.webTerminal = { _ in false }
        app.sendPaste = { [unowned self] text, _, valid, commit in
            if valid() {
                guard commit() else { return .cancelled }
                sent.append(text)
                return .attempted
            }
            withheld.append(text)
            return .withheld
        }
        app.transport = { [unowned self] argv, message, _ in
            args.append(argv)
            messages.append(message)
            let reply = replies.isEmpty ? "done" : replies.removeFirst()
            return String(decoding: try JSONEncoder().encode(["type":"result", "result":reply]), as: UTF8.self)
        }
    }

    func run(_ text: String, _ selection: Highlight = .empty, slot: DeliveryOrder.Slot? = nil) async {
        await process(text, nil, target, selection, slot: slot)
    }

    /// The Ask gesture.
    func ask(_ text: String, _ selection: Highlight = .empty, target: Focus? = nil, slot: DeliveryOrder.Slot? = nil) async {
        app.recognize = { _, _ in (text, "fake") }
        await app.process(.agent, slot: slot ?? order.reserve(), samples: [], rate: 16000, seconds: 1,
                          mic: "", released: Date(), stages: "", app: "Editor", target: target ?? self.target, highlight: selection, cfg: cfg)
    }

    func process(_ text: String, _ name: String?, _ target: Focus, _ selection: Highlight = .empty,
                 slot: DeliveryOrder.Slot? = nil) async {
        app.recognize = { _, _ in (text, "fake") }
        await app.process(.dictate, slot: slot ?? order.reserve(), samples: [], rate: 16000, seconds: 1,
                          mic: "", released: Date(), stages: "", app: name, target: target, highlight: selection, cfg: cfg)
    }
}

final class PipelineTests: XCTestCase {
    @MainActor func testPrivatePasteboardTextAndApply() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let p = Pipeline()
        let paster = p.app.paster
        paster.board = board
        p.app.sendPaste = paster.paste
        var posts = [String]()
        var restore: DispatchWorkItem?
        paster.schedule = { restore = $0 }
        paster.post = { pid in
            XCTAssertEqual(pid, 1)
            posts.append(board.string(forType: .string) ?? "")
            return true
        }
        board.clearContents()
        XCTAssertTrue(board.setString("original", forType: .string))
        await p.run("first")
        XCTAssertEqual(posts, ["first"])
        restore?.perform()
        XCTAssertEqual(board.string(forType: .string), "original")
        paster.lastResult = "recovered"
        XCTAssertTrue(paster.copyLast())
        await p.run("second")
        XCTAssertEqual(posts.last?.trimmingCharacters(in: .whitespaces), "second")
        restore?.perform()
        XCTAssertEqual(board.string(forType: .string), "recovered")
        p.replies = [Claude.replaceMarker + "\nrevised"]
        await p.run("Hey Claude, rewrite this", .selected(p.item))
        XCTAssertEqual(posts.last, "revised")
        XCTAssertEqual(posts.count, 3)
        restore?.perform()
        XCTAssertEqual(board.string(forType: .string), "recovered")
    }

    func testFocusRetryAndOwnership() async {
        let app = FocusReader.App(pid: 71, name: "Editor", bundleID: "org.editor")
        for situation in ["retry", "foreign", "panel", "timeout", "disabled", "switched"] {
            var attempts = 0
            let reader = FocusReader(workspace: {
                if situation == "switched" && attempts > 1 {
                    return .init(pid: 70, name: "Other", bundleID: "org.other")
                }
                return app
            }, accessibility: {
                attempts += 1
                if situation == "disabled" { return (.apiDisabled, nil) }
                if situation == "panel" { return (.success, .init(pid: 73, name: "Panel", bundleID: "org.panel")) }
                if attempts == 1 || situation == "timeout" { return (.cannotComplete, nil) }
                return (.success, app)
            }, attributes: { _ in [AXUIElementCreateApplication(71), AXUIElementCreateApplication(72)] },
            owner: { element in
                situation == "foreign" && CFEqual(element.element, AXUIElementCreateApplication(72)) ? 555 : 71
            })
            let p = Pipeline(reader: reader)
            let (name, target) = p.app.beginCapture {}
            XCTAssertEqual(attempts, ["panel", "disabled"].contains(situation) ? 1 : 2, situation)
            await p.process("sample", name, target)
            XCTAssertEqual(p.sent, situation == "retry" ? ["sample"] : [], situation)
            if situation != "retry" {
                XCTAssertEqual(p.withheld, ["sample"])
                await p.process("Hey Claude, what's the weather tomorrow?", name, target)
                XCTAssertTrue(p.messages.isEmpty)
            }
        }
    }

    func testIndependentCommands() async {
        for change in ["app", "field", "no window"] {
            let p = Pipeline()
            var target = p.target
            if change == "no window" { target.window = nil }
            var current = target
            if change == "app" { current.pid = 4; current.bundleID = "org.other" }
            if change == "field" { current.control = ElementID(element: AXUIElementCreateApplication(3)) }
            p.app.currentFocus = { current }
            var quick = 0
            p.app.performQuick = { _ in quick += 1; return "paused" }
            await p.process("Hey Claude, pause the music", "OriginalApp", target, .selected(p.item))
            XCTAssertEqual(quick, 1, change)
            await p.process("Hey Claude, what's the weather tomorrow?", "OriginalApp", target, .selected(p.item))
            XCTAssertEqual(p.messages.count, 1, change)
            XCTAssertFalse(p.messages.joined().contains("selectedText"))
            XCTAssertFalse(p.args.flatMap { $0 }.joined().contains("OriginalApp"))
            for request in ["what's the weather tomorrow?", "close the current tab", "summarize this email", "explain this"] {
                p.app.recognize = { _, _ in (request, "fake") }
                await p.app.process(.agent, slot: p.order.reserve(), samples: [], rate: 16000, seconds: 1,
                    mic: "", released: Date(), stages: "", app: "OriginalApp", target: target,
                    highlight: .selected(p.item), cfg: p.cfg)
                if !request.contains("weather") { XCTAssertEqual(p.app.paster.lastResult, request, change) }
            }
            XCTAssertEqual(p.messages.count, 2, change)
            XCTAssertFalse(p.args.flatMap { $0 }.joined().contains("OriginalApp"))
            await p.process("Hey Claude, what's the weather tomorrow and close the current tab", "OriginalApp", target)
            XCTAssertEqual(p.messages.count, 2)
            p.cfg.disableWake = true
            await p.process("Hey Claude, pause the music", "OriginalApp", target)
            XCTAssertEqual(quick, 1)
            p.cfg.disableWake = false
            target.profile = .terminal
            await p.process("Hey Claude, pause the music", "OriginalApp", target)
            XCTAssertEqual(quick, 1)
            XCTAssertTrue(p.sent.isEmpty)
        }
    }

    func testPanelRouting() async {
        let reader = FocusReader(workspace: { .init(pid: 71, name: "Document", bundleID: "org.document") },
                                 accessibility: { (.success, .init(pid: 73, name: "Panel", bundleID: "org.panel")) },
                                 attributes: { _ in [AXUIElementCreateApplication(73), AXUIElementCreateApplication(73)] })
        let p = Pipeline(reader: reader)
        let board = Board()
        board.setString("keep")
        p.app.paster.board = board
        p.app.paster.schedule = { _ in }
        p.app.paster.post = { _ in XCTFail("unrelated panel"); return false }
        p.app.sendPaste = p.app.paster.paste
        p.cfg.outputMode = .claude
        p.app.polish = { _, _, _ in XCTFail("unverified app"); return "wrong" }
        let (name, target) = p.app.beginCapture {}
        await p.process("sample", name, target)
        XCTAssertEqual(p.app.paster.lastResult, "sample")
        await p.process("Hey Claude, explain this", name, target, .selected(p.item))
        XCTAssertTrue(p.messages.isEmpty)
        XCTAssertEqual(board.changeCount, 1)
        XCTAssertFalse(target.identified)
        p.cfg.profiles = ["org.document": "email", "org.panel": "terminal"]
        XCTAssertNil(target.recordingProfile(p.cfg))
    }

    func testDemonstratives() async {
        for request in ["Add milk to that shopping list", "Is that store on Bank Street open today",
                        "What are those northern lights called", "Email Sam about that invoice",
                        "How much do these tickets cost", "Play that album tomorrow", "Call this number tomorrow"] {
            for highlight in [Highlight.unsupported, .selected(Selection(text: "original", range: NSRange(location: 1, length: 8)))] {
                let p = Pipeline()
                await p.run("Hey Claude, " + request, highlight)
                XCTAssertEqual(p.messages.count, 1, request)
                XCTAssertFalse(p.messages.first?.contains("selectedText") == true)
            }
        }
    }

    func testUnknownCancellation() async {
        let p = Pipeline()
        var unknown = p.target
        unknown.bundleID = nil
        for target in [unknown, Focus()] {
            await p.process("Hey Claude, stop", nil, target)
            XCTAssertTrue(p.screen.messages.last?.contains("isn't working") == true)
        }
        XCTAssertTrue(p.sent.isEmpty && p.withheld.isEmpty && p.messages.isEmpty)
    }

    func testReadOnlySelection() async {
        let p = Pipeline()
        let readOnly = Highlight.selected(Selection(text: "sample", range: nil))
        p.app.snapshot = { _ in readOnly }
        await p.run("Hey Claude, explain this", readOnly)
        XCTAssertEqual(p.messages.count, 1)
        XCTAssertTrue(p.messages.last?.contains("sample") == true)
        XCTAssertEqual(p.args.first.map { Array($0.prefix(3)) }, ["-p", "--tools", ""])
        await p.run("Hey Claude, rewrite this", readOnly)
        p.app.snapshot = { _ in .selected(Selection(text: "changed", range: nil)) }
        await p.run("Hey Claude, explain this", readOnly)
        p.app.snapshot = { _ in readOnly }
        p.app.currentFocus = { Focus(pid: 4) }
        await p.run("Hey Claude, explain this", readOnly)
        XCTAssertEqual(p.messages.count, 1)
        XCTAssertTrue(p.sent.isEmpty)
    }

    func testReviewPrivacy() async {
        let p = Pipeline()
        for request in ["Explain this", "Summarize this", "What's wrong with this?", "Fix it",
                        "Explain this message", "Summarize this email", "What does this email say", "Read this article"] {
            await p.run("Hey Claude, " + request, .unsupported)
            XCTAssertTrue(p.screen.messages.last?.contains("Could not read") == true)
        }
        for edit in LocalEdit.allCases {
            await p.run("Hey Claude, " + edit.rawValue, .selected(p.item))
            XCTAssertTrue(p.screen.messages.last?.contains("⌃⌥") == true)
        }
        p.cfg.outputMode = .claude
        p.app.polish = { _, _, _ in XCTFail("unknown app must stay local"); return "" }
        await p.run("make this uppercase", .selected(p.item))
        await p.process("sample", nil, Focus())
        var unidentified = p.target
        unidentified.bundleID = nil
        await p.process("Hey Claude, tell a joke", nil, unidentified)
        await p.process("Hey Claude, tell a joke", nil, Focus())
        XCTAssertTrue(p.messages.isEmpty)
    }

    func testReviewHelpers() async {
        let unrelated = Target(pid: 73, window: 1, control: 2, workspacePID: 71, bundleID: "org.document")
        XCTAssertFalse(unrelated.matches(unrelated))
        XCTAssertNil(unrelated.destinationPID)
        for change in ["stable", "owner", "foreign", "field", "workspace", "bundle", "replaced", "missing"] {
            var end = false
            let reader = FocusReader(workspace: {
                .init(pid: end && change == "workspace" ? 45 : 41, name: "Editor", bundleID: "org.editor",
                      bundleURL: URL(fileURLWithPath: "/Example.app"))
            }, accessibility: {
                let nested = URL(fileURLWithPath: "/Example.app/Contents/Support/Helper.app")
                return (.success, .init(pid: 42, name: "Helper", bundleID: end && change == "replaced" ? "org.other" : "org.helper",
                                        bundleURL: end && change == "bundle" ? nil : nested))
            }, attributes: { app in
                if change == "missing" { return nil }
                let foreign = change == "foreign" && CFEqual(app, AXUIElementCreateApplication(41))
                return [AXUIElementCreateApplication(43),
                        AXUIElementCreateApplication(foreign || (end && change == "field") ? 46 : 44)]
            }, owner: { _ in end && change == "owner" ? 41 : 42 })
            let p = Pipeline(reader: reader)
            let (name, captured) = p.app.beginCapture {}
            var target = captured
            p.cfg.profiles = ["org.editor": "terminal", "org.helper": "email"]
            target.profile = target.recordingProfile(p.cfg)
            let board = Board()
            board.setString("keep")
            p.app.paster.board = board
            var posts = [pid_t]()
            p.app.paster.post = { posts.append($0); return true }
            p.app.paster.schedule = { _ in }
            p.app.sendPaste = p.app.paster.paste
            if change == "stable" {
                XCTAssertEqual(target.bundleID, "org.editor")
                XCTAssertEqual(target.profile, .terminal)
            }
            end = true
            await p.process("sample", name, target)
            XCTAssertEqual(posts, change == "stable" ? [42] : [], change)
            XCTAssertEqual(p.app.paster.lastResult, "sample")
            if change != "stable" { XCTAssertEqual(board.changeCount, 1, change) }
            p.app.paster.restore()
            XCTAssertEqual(board.text, "keep")
        }
    }

    func testReviewLines() {
        XCTAssertEqual(LocalEdit.numbers.apply("a\rb\r\nc\nd\r"), "1. a\r2. b\r\n3. c\n4. d\r")
        XCTAssertEqual(LocalEdit.bullets.apply("a\r\rb"), "• a\r\r• b")
    }

    @MainActor func testReviewClipboard() {
        let board = Board(), paster = Paster()
        board.setString("original")
        board.pasteboardItems?.append(NSPasteboardItem())
        paster.board = board
        paster.post = { _ in XCTFail(); return false }
        XCTAssertTrue(paster.paste("sample", pid: 1) { true }.rawValue.contains("clipboard"))
        XCTAssertEqual(paster.lastResult, "sample")
        XCTAssertEqual(board.text, "original")
        XCTAssertEqual(board.changeCount, 1)
        board.pasteboardItems?.removeLast()
        let provider = UnreadableFormat()
        board.pasteboardItems?.first?.setDataProvider(provider, forTypes: [.rtf])
        board.types = [.string, .rtf]
        XCTAssertEqual(paster.paste("missing type", pid: 1) { true }, .unreadable)
        board.pasteboardItems = nil
        board.types = [.string]
        XCTAssertEqual(paster.paste("another", pid: 1) { true }, .unreadable)
        XCTAssertEqual(board.changeCount, 1)
    }

    func testDelivery() async {
        let p = Pipeline()
        p.app.currentFocus = { Focus(pid: 3) }
        await p.run("sample")
        XCTAssertEqual(p.sent, [])
        XCTAssertEqual(p.withheld, ["sample"])
        p.cfg.disableWake = true
        await p.run("Hey Claude, explain this", .selected(p.item))
        XCTAssertEqual(p.messages.count, 0)
        XCTAssertEqual(p.withheld.count, 2)
    }

    func testCaptureStartsBeforeAX() {
        var recording = false
        let app = AppDelegate()
        app.focusReader = FocusReader(workspace: {
            recording ? .init(pid: 2, name: "changed") : .init(pid: 1, name: "original")
        }, accessibility: {
            XCTAssertTrue(recording)
            return (.success, .init(pid: 2, name: "changed"))
        }, attributes: { _ in
            XCTAssertTrue(recording)
            return nil
        })
        let (name, target) = app.beginCapture { recording = true }
        XCTAssertEqual(name, "original")
        XCTAssertEqual(target.pid, 1)
    }

    @MainActor func testMissedReleaseAndShortcut() async throws {
        let old = Hotkeys.liveFlags
        defer { Hotkeys.liveFlags = old }
        Hotkeys.liveFlags = { [] }
        let keys = Hotkeys()
        var events = [String]()
        keys.onStart = { _ in events.append("start") }
        keys.onCancel = { _ in events.append("discard") }
        keys.onStop = { _ in events.append("stop") }
        keys.apply(.function)
        keys.keyDown(tag: nil)
        keys.apply([])
        keys.apply(.function)
        // No release event. The monitor must recover from fake live flags.
        try await Task.sleep(for: .milliseconds(800))
        keys.apply([])
        XCTAssertEqual(events, ["start", "discard", "start", "stop"])
    }

    @MainActor func testBackgroundKeyDestination() async throws {
        // Only construct the monitor input in memory. Never post a key.
        let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: true))
        key.type = .flagsChanged
        key.flags = .maskSecondaryFn
        key.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid()))
        let event = try XCTUnwrap(NSEvent(cgEvent: key))
        XCTAssertEqual(event.cgEvent?.getIntegerValueField(.eventTargetUnixProcessID), Int64(getpid()))

        let editor = getpid() + 1
        for (before, front) in [(editor, editor), (getpid(), editor), (getpid(), getpid())] {
            let p = Pipeline(), keys = Hotkeys()
            let name = front == editor ? "Editor" : "Ten4"
            var recording = false
            var captured: (String?, Focus)?
            keys.onStart = { mode in
                XCTAssertEqual(mode, .dictate)
                p.app.focusReader = FocusReader(workspace: {
                    let pid = recording ? front : before
                    return .init(pid: pid, name: pid == editor ? "Editor" : "Ten4")
                }, accessibility: { (.success, .init(pid: front, name: name)) }, attributes: { _ in nil })
                captured = p.app.beginCapture { recording = true }
            }
            keys.flagsChanged(event)
            keys.apply([])
            keys.onStart = { _ in }
            let (app, destination) = try XCTUnwrap(captured)
            XCTAssertEqual(destination.pid, front)
            p.app.currentFocus = { Focus(pid: front) }
            p.app.recognize = { _, _ in ("sample", "fake") }
            p.app.append = { XCTAssertEqual($0.app, name) }
            await p.app.process(.dictate, slot: p.order.reserve(), samples: [], rate: 16000, seconds: 1,
                                mic: "", released: Date(), stages: "", app: app, target: destination,
                                highlight: .empty, cfg: p.cfg)
            XCTAssertTrue(p.sent.isEmpty)
            XCTAssertEqual(p.withheld, ["sample"])
        }
    }

    func testOnlyOverlaysAtPaste() async {
        let editor = FocusReader.App(pid: 11, name: "Editor")
        let overlays = [FocusReader.App(pid: 12, name: nil, bundleID: "com.apple.notificationcenterui"),
                        FocusReader.App(pid: 13, name: nil, bundleID: "com.apple.loginwindow")]
        for workspace in overlays {
            for ax in overlays.map(Optional.some) + [nil] {
                var end = false
                let p = Pipeline(reader: FocusReader(workspace: { end ? workspace : editor }, accessibility: {
                    guard end else { return (.success, editor) }
                    return ax == nil ? (.cannotComplete, nil) : (.success, ax)
                }, attributes: { _ in nil }))
                let (name, target) = p.app.beginCapture {}
                end = true
                await p.process("sample", name, target)
                XCTAssertEqual(p.sent, [])
                XCTAssertEqual(p.withheld, ["sample"])
            }
        }
    }

    func testSystemOverlays() async {
        let editor = FocusReader.App(pid: 11, name: "Editor")
        for bundle in ["com.apple.notificationcenterui", "com.apple.loginwindow"] {
            let overlay = FocusReader.App(pid: 42, name: "Localized", bundleID: bundle)
            for first in [true, false] {
                for inAX in [true, false] {
                    for switched in [true, false] {
                        var start = true
                        let reader = FocusReader(workspace: {
                            if start == first && !inAX { return overlay }
                            return !start && switched ? .init(pid: 22, name: "Other") : editor
                        }, accessibility: {
                            if start == first && inAX { return (.success, overlay) }
                            if start != first && !inAX { return (.cannotComplete, nil) }
                            return (.success, !start && switched ? .init(pid: 22, name: "Other") : editor)
                        }, attributes: { _ in nil })
                        let p = Pipeline(reader: reader)
                        let (name, target) = p.app.beginCapture {}
                        XCTAssertEqual(name, "Editor")
                        start = false
                        await p.process("sample", name, target)
                        XCTAssertTrue(p.sent.isEmpty)
                        XCTAssertEqual(p.withheld, ["sample"])
                    }
                }
            }
        }
    }

    func testWithholdWhenNeitherSourceCanCorroborate() async {
        var fallback = false
        let p = Pipeline(reader: FocusReader(workspace: { .init(pid: 11, name: "Editor") },
            accessibility: { fallback ? (.cannotComplete, nil) : (.success, .init(pid: 12, name: "Editor")) },
            attributes: { _ in nil }))
        for word in ["first", "second"] {
            let (name, target) = p.app.beginCapture {}
            await p.process(word, name, target)
            fallback.toggle()
        }
        XCTAssertEqual(p.withheld, ["first", "second"])
    }

    func testRequestBoundaries() async throws {
        let data = try String(contentsOfFile: "test-phrases/selection.tsv", encoding: .utf8)
        for row in data.split(separator: "\n") {
            let parts = row.components(separatedBy: "\t")
            let request = parts[0], expected = parts[1]
            for highlighted in [true, false] {
                let p = Pipeline()
                p.replies = [Claude.replaceMarker + "\nnew"]
                await p.run("Hey Claude, " + request, highlighted ? .selected(p.item) : .empty)
                let label = "\(request), highlighted \(highlighted)"
                if LocalEdit.parse(request) != nil {
                    XCTAssertTrue(p.messages.isEmpty)
                    XCTAssertTrue(p.screen.messages.last?.contains("⌃⌥") == true)
                    continue
                }
                let stop = !highlighted && ["edit", "required"].contains(expected)
                let send = highlighted && expected != "none"
                let replace = highlighted && ["edit", "optionalEdit"].contains(expected)
                XCTAssertEqual(p.messages.count, stop ? 0 : 1, label)
                XCTAssertEqual(p.screen.messages.last?.contains("Could not read"), stop, label)
                XCTAssertEqual(p.messages.first?.contains("selectedText") ?? false, send, label)
                XCTAssertEqual(p.args.first?.contains("--tools") ?? false, send, label)
                XCTAssertEqual(p.sent, replace ? ["new"] : [], label)
            }
        }
    }

    func testAppSources() async {
        for (startError, endError) in [(true, true), (true, false), (false, true), (false, false)] {
            for switched in [false, true] {
                let label = "start failure \(startError), end failure \(endError), switched \(switched)"
                var end = false
                let reader = FocusReader(workspace: {
                    .init(pid: end && switched ? 22 : 11, name: end && switched ? "Other" : "Editor", bundleID: "org.editor")
                }, accessibility: {
                    if end ? endError : startError { return (.cannotComplete, nil) }
                    return (.success, .init(pid: end && switched ? 22 : 11, name: end && switched ? "Other" : "Editor", bundleID: "org.editor"))
                }, attributes: { _ in nil })
                let p = Pipeline(reader: reader)
                var records = [Record]()
                p.app.append = { records.append($0) }
                for text in ["first", "second"] {
                    end = false
                    let (name, target) = p.app.beginCapture {}
                    end = true
                    await p.process(text, name, target)
                }
                XCTAssertEqual(records.compactMap(\.app), ["Editor", "Editor"], label)
                let verified = !switched && !startError && !endError
                XCTAssertEqual(p.sent, verified ? ["first", " second"] : [], label)
                XCTAssertEqual(p.withheld, verified ? [] : ["first", "second"], label)
                end = false
                let (name, target) = p.app.beginCapture {}
                end = true
                await p.process("Hey Claude, tell me a joke", name, target)
                XCTAssertEqual(p.args.last?.joined().contains("Frontmost app when they spoke: Editor.") == true, verified, label)
            }
        }
    }

    func testDifferentProcessIDsAcrossSources() async {
        // A workspace observation cannot independently verify a helper.
        for failFirst in [false, true] {
            for switched in [false, true] {
                var end = false
                let p = Pipeline(reader: FocusReader(workspace: {
                    .init(pid: end && switched ? 72 : 71, name: "Editor")
                }, accessibility: {
                    if end != failFirst { return (.cannotComplete, nil) }
                    return (.success, .init(pid: 73, name: "Editor"))
                }, attributes: { app in [app, NSNull()] }))
                let (name, target) = p.app.beginCapture {}
                end = true
                await p.process("sample", name, target)
                XCTAssertTrue(p.sent.isEmpty)
                XCTAssertEqual(p.withheld, ["sample"])
            }
        }
    }

    func testFallbackDetectsChangedWindowOrField() async {
        for changeWindow in [false, true] {
            var end = false
            let p = Pipeline(reader: FocusReader(workspace: { .init(pid: 11, name: "Editor") },
                accessibility: { (.apiDisabled, nil) }, attributes: { _ in
                    [AXUIElementCreateApplication(end && changeWindow ? 24 : 23),
                     AXUIElementCreateApplication(end && !changeWindow ? 26 : 25)]
                }))
            let (name, target) = p.app.beginCapture {}
            end = true
            await p.process("sample", name, target)
            XCTAssertEqual(p.withheld, ["sample"])
            XCTAssertTrue(p.sent.isEmpty)
        }
    }

    func testWithholdAfterLoginWindowDuringStart() async {
        var recording = false
        let p = Pipeline(reader: FocusReader(workspace: {
            recording ? .init(pid: 11, name: "Editor", bundleID: "org.editor") : .init(pid: 42, name: "loginwindow")
        }, accessibility: { (.success, .init(pid: 11, name: "Editor", bundleID: "org.editor")) }, attributes: { _ in nil }))
        let (name, target) = p.app.beginCapture { recording = true }
        XCTAssertEqual(name, "Editor")
        await p.process("sample", name, target)
        XCTAssertTrue(p.sent.isEmpty)
        XCTAssertEqual(p.withheld, ["sample"])
    }

    func testIgnoreLoginWindowAndBackgroundSelf() async {
        for app in [FocusReader.App(pid: 42, name: "loginwindow"),
                    .init(pid: 42, name: nil, bundleID: "com.apple.loginwindow"),
                    .init(pid: getpid(), name: "Ten4")] {
            let p = Pipeline(reader: FocusReader(workspace: { app }, accessibility: { (.cannotComplete, nil) },
                                                attributes: { _ in XCTFail(); return nil }))
            let (name, target) = p.app.beginCapture {}
            XCTAssertNil(name)
            XCTAssertNil(target.pid)
            await p.process("sample", name, target)
            XCTAssertTrue(p.sent.isEmpty)
            await p.process("Hey Claude, tell me a joke", name, target)
            XCTAssertTrue(p.args.isEmpty)
        }
    }

    func testProfiles() async throws {
        let p = Pipeline()
        p.cfg.profiles = ["org.example": "terminal"]
        let settings = try JSONDecoder().decode(Config.self, from: p.cfg.encoded())
        var target = p.target
        target.profile = settings.profile("org.example")
        XCTAssertNil(settings.profile(nil))
        p.cfg.outputMode = .claude
        p.app.polish = { _, _, _ in XCTFail(); return "" }
        await p.process("Hey Claude, um, foo_Bar slash.", nil, target)
        XCTAssertEqual(p.sent, ["Hey Claude, um, foo_Bar slash"])
        XCTAssertTrue(p.messages.isEmpty)
        XCTAssertEqual(Profile.email.format("Try getID"), "Try getID.")
        XCTAssertEqual(Profile.casual.format("Call me."), "Call me")
        XCTAssertEqual(Profile.technical.format("foo_Bar()"), "foo_Bar()")
    }

    func testPolishWait() async {
        let p = Pipeline()
        p.cfg.outputMode = .claude
        let first = p.order.reserve(), second = p.order.reserve()
        let ready = expectation(description: "polished")
        p.app.polish = { text, _, _ in ready.fulfill(); return text }
        let task = Task { await p.run("second", slot: second) }
        await fulfillment(of: [ready], timeout: 2)
        try? await Task.sleep(for: .milliseconds(80))
        let waiting = p.sent.isEmpty
        first.finish()
        await task.value
        XCTAssertTrue(waiting)
        XCTAssertEqual(p.sent, ["second"])
    }

    func testScope() async {
        let p = Pipeline()
        let huge = Highlight.selected(Selection(text: String(repeating: "x", count: 20001), range: nil))
        await p.run("Hey Claude, rewrite this", huge)
        XCTAssertTrue(p.messages.isEmpty)
        XCTAssertTrue(p.screen.messages.last?.contains("20,000") == true)
        await p.run("Hey Claude, what is on my calendar this afternoon?", huge)
        XCTAssertEqual(p.messages.count, 1)
        XCTAssertFalse(p.messages.first?.contains("selectedText") ?? true)
        XCTAssertFalse(p.args.first?.contains("--tools") ?? true)
        await p.run("Hey Claude, rewrite this", .empty)
        p.app.currentFocus = { Focus(pid: 1) }
        await p.run("Hey Claude, rewrite this", .unsupported)
        XCTAssertEqual(p.messages.count, 1)
    }

    func testDictationAndVoiceStopWhileWaiting() async {
        let p = Pipeline()
        let visible = expectation(description: "waiting for preview")
        p.replies = [Claude.replaceMarker + "new"]
        p.app.preview = { job, _ in
            await EditPreview().ask(job, timeout: 2) { _, _ in visible.fulfill() }
        }
        let asking = Task { await p.run("Hey Claude, rewrite this", .selected(p.item)) }
        await fulfillment(of: [visible], timeout: 1)
        await p.run("still working")
        await p.run("Hey Claude, stop")
        await asking.value
        XCTAssertEqual(p.sent, ["still working"])
        XCTAssertEqual(p.messages.count, 1)
        XCTAssertTrue(p.screen.messages.contains("Cancelled the Claude request"))
    }

    func testToolDecision() async {
        let p = Pipeline()
        p.replies = [Claude.escalate]
        await p.run("Hey Claude, explain this", .selected(p.item))
        XCTAssertEqual(p.messages.count, 1)
        XCTAssertTrue(p.messages.first?.contains("original") == true)
        XCTAssertTrue(p.args.first?.contains("--strict-mcp-config") == true)
        XCTAssertEqual(p.args.first.map { Array($0.prefix(3)) }, ["-p","--tools",""])
        XCTAssertTrue(p.screen.messages.last?.contains("disabled") == true)
    }

    func testLocalCommandsAndPreview() async {
        for (edit, expected) in [(LocalEdit.uppercase, "A  B\nC"), (.spaces, "a b\nc"),
                                 (.bullets, "• a  b\n• c"), (.numbers, "1. a  b\n2. c")] {
            let p = Pipeline()
            let item = Selection(text: "a  b\nc", range: NSRange(location: 0, length: 6))
            p.app.snapshot = { _ in .selected(item) }
            await p.run(edit.rawValue, .selected(item))
            XCTAssertEqual(p.sent, [edit.rawValue])
            for choice in [Decision.cancel, .apply] {
                p.app.preview = { _, text in XCTAssertEqual(text, expected); return choice }
                await p.app.process(.agent, slot: p.order.reserve(), samples: [], rate: 16000, seconds: 1,
                                    mic: "", released: Date(), stages: "", app: nil, target: p.target,
                                    highlight: .selected(item), cfg: p.cfg)
            }
            XCTAssertTrue(p.messages.isEmpty)
            XCTAssertEqual(p.sent, [edit.rawValue, expected])
        }
    }

    func testEdits() async {
        let p = Pipeline()
        p.replies = Array(repeating: Claude.replaceMarker + "\nreplacement", count: 3)
        await p.run("Hey Claude, explain this", .selected(p.item))
        XCTAssertEqual(p.sent, [])
        XCTAssertEqual(p.app.paster.lastResult, "replacement")
        XCTAssertFalse(p.screen.messages.joined().contains(Claude.replaceMarker))
        await p.run("Hey Claude, reword this", .selected(p.item))
        XCTAssertEqual(p.sent, ["replacement"])
        p.app.snapshot = { _ in .selected(Selection(text: "modified", range: NSRange(location: 1, length: 8))) }
        await p.run("Hey Claude, reword this", .selected(p.item))
        XCTAssertEqual(p.sent.count, 1)
        XCTAssertEqual(p.messages.count, 2)
        XCTAssertTrue(p.screen.messages.last?.contains("Nothing sent") == true)
    }

    @MainActor func testClipboardOwnershipAndFocusRaces() async {
        for event in ["before", "during", "after", "copy", "delayed", "normal"] {
            let p = Pipeline(), board = Board(), paster = p.app.paster
            board.setString("original")
            paster.board = board
            var posts = 0, reads = 0
            paster.post = { pid in XCTAssertEqual(pid, 42); posts += 1; return true }
            var work: DispatchWorkItem?
            paster.schedule = { work = $0 }
            let result = paster.paste("result", pid: 42) {
                reads += 1
                if event == "during" && reads == 2 || event == "copy" && reads == 3 { board.setString("user") }
                return event != "before" && !(event == "after" && reads == 3)
            }
            if event == "delayed" { board.setString("user") }
            work?.perform()
            XCTAssertEqual(board.text, ["during", "copy", "delayed"].contains(event) ? "user" : "original", event)
            XCTAssertEqual(paster.lastResult, "result")
            XCTAssertEqual(posts, ["delayed", "normal"].contains(event) ? 1 : 0)
            if event == "before" { XCTAssertEqual(board.changeCount, 1); XCTAssertEqual(result, .withheld) }
        }
    }

    @MainActor func testPreviewTypingAndExplicitCopy() async {
        let p = Pipeline(), board = Board()
        p.app.paster.board = board
        board.setString("old")
        var target = p.target
        target.inputAtStart = p.app.hotkeys.lastInput
        p.replies = [Claude.replaceMarker + "edited", Claude.replaceMarker + "edited"]
        p.app.preview = { _, _ in p.app.hotkeys.keyDown(tag: nil); return .apply }
        await p.process("Hey Claude, rewrite this", nil, target, .selected(p.item))
        XCTAssertTrue(p.sent.isEmpty)
        XCTAssertEqual(board.text, "old")
        target.inputAtStart = p.app.hotkeys.lastInput
        p.app.preview = { _, _ in .copy }
        await p.process("Hey Claude, rewrite this", nil, target, .selected(p.item))
        XCTAssertEqual(board.text, "edited")
        XCTAssertTrue(p.sent.isEmpty)
    }

    func testNoBlindCopyOrMusic() async {
        let p = Pipeline()
        for question in ["what is this?", "what’s this?", "rewrite this"] {
            await p.run("Hey Claude, " + question, .unsupported)
            XCTAssertTrue(p.screen.messages.last?.contains("Could not read") == true)
        }
        XCTAssertTrue(p.messages.isEmpty)
        XCTAssertNotNil(QuickCommands.match("What song is this?"))
    }

    func testPhrases() throws {
        let data = try String(contentsOfFile: "test-phrases/selection.tsv", encoding: .utf8)
        for row in data.split(separator: "\n") {
            let parts = row.components(separatedBy: "\t")
            let normalized = Dictation.text(parts[0], fillers: nil)
            XCTAssertEqual(Selection.scope(normalized).rawValue, parts[1], parts[0])
        }
    }

    func testOptionalSelection() async {
        let p = Pipeline()
        for selection in [Highlight.empty, .selected(p.item), .unsupported] {
            await p.run("Hey Claude, turn this song up", selection)
        }
        await p.run("Hey Claude, explain this", .empty)
        await p.run("Hey Claude, explain the text I have selected", .empty)
        XCTAssertEqual(p.messages.count, 4)
        XCTAssertFalse(p.messages.contains { $0.contains("selectedText") })
        XCTAssertFalse(p.args.contains { $0.contains("--tools") })
        await p.run("Hey Claude, explain the text I have selected", .selected(p.item))
        XCTAssertTrue(p.messages.last?.contains("original") == true)
    }
}
