import XCTest
import ApplicationServices
import AppKit
@testable import Ten4

private final class Board: Ten4.Pasteboard {
    private var written = [NSPasteboardItem]()
    var changeCount = 0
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

private final class Screen: Feedback, @unchecked Sendable {
    var messages = [String]()
    func show(_ text: String, seconds: TimeInterval?) { messages.append(text) }
    func hide() {}
}

/// Runs the production pipeline from recognition through delivery. AX handles here
/// are opaque identities only. All focus, clipboard and child operations are fakes.
private final class Pipeline: @unchecked Sendable {
    let app = AppDelegate()
    let screen = Screen()
    let order = DeliveryOrder()
    var cfg = Config()
    let item = Selection(text: "original", range: NSRange(location: 1, length: 8))
    let target = Focus(pid: 1, window: ElementID(element: AXUIElementCreateApplication(1)),
                       control: ElementID(element: AXUIElementCreateApplication(2)))
    var messages = [String]()
    var args = [[String]]()
    var replies = [String]()
    var copies = [String]()
    var sent = [String]()
    var copied = [String]()
    var allowed = false

    init(reader: FocusReader? = nil) {
        app.hud = screen
        app.performQuick = { _ in "fake transport" }
        app.append = { _ in }
        app.polish = { text, _, _ in text }
        app.confirm = { [unowned self] _ in allowed }
        if let reader { app.focusReader = reader }
        else { app.currentFocus = { [unowned self] in target } }
        app.snapshot = { [unowned self] _ in .selected(item) }
        app.copySelection = { [unowned self] valid in
            guard valid(), !copies.isEmpty else { return nil }
            return copies.removeFirst()
        }
        app.sendPaste = { [unowned self] text, valid in
            if valid() { sent.append(text); return .attempted }
            copied.append(text)
            return .copied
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

    func process(_ text: String, _ name: String?, _ target: Focus, _ selection: Highlight = .empty,
                 slot: DeliveryOrder.Slot? = nil) async {
        app.recognize = { _, _ in (text, "fake") }
        await app.process(.dictate, slot: slot ?? order.reserve(), samples: [], rate: 16000, seconds: 1,
                          mic: "", released: Date(), stages: "", app: name, target: target, highlight: selection, cfg: cfg)
    }
}

final class PipelineTests: XCTestCase {
    func testDelivery() async {
        let p = Pipeline()
        p.app.currentFocus = { Focus(pid: 3) }
        await p.run("sample")
        XCTAssertEqual(p.sent, [])
        XCTAssertEqual(p.copied, ["sample"])
        p.cfg.disableWake = true
        await p.run("Hey Claude, explain this", .selected(p.item))
        XCTAssertEqual(p.messages.count, 0)
        XCTAssertEqual(p.copied.count, 2)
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
            XCTAssertEqual(p.sent, ["sample"])
            XCTAssertTrue(p.copied.isEmpty)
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
                XCTAssertEqual(p.sent, ax == nil ? ["sample"] : [])
                XCTAssertEqual(p.copied, ax == nil ? [] : ["sample"])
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
                        XCTAssertEqual(p.sent, switched ? [] : ["sample"])
                        XCTAssertEqual(p.copied, switched ? ["sample"] : [])
                    }
                }
            }
        }
    }

    func testSpacingAcrossSources() async {
        var fallback = false
        let p = Pipeline(reader: FocusReader(workspace: { .init(pid: 11, name: "Editor") },
            accessibility: { fallback ? (.cannotComplete, nil) : (.success, .init(pid: 12, name: "Editor")) },
            attributes: { _ in nil }))
        for word in ["first", "second"] {
            let (name, target) = p.app.beginCapture {}
            await p.process(word, name, target)
            fallback.toggle()
        }
        XCTAssertEqual(p.sent, ["first", " second"])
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
                if request == "what is this" && !highlighted {
                    XCTAssertEqual(p.screen.messages.last, "fake transport")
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
                    .init(pid: end && switched ? 22 : 11, name: end && switched ? "Other" : "Editor")
                }, accessibility: {
                    if end ? endError : startError { return (.cannotComplete, nil) }
                    return (.success, .init(pid: end && switched ? 22 : 11, name: end && switched ? "Other" : "Editor"))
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
                XCTAssertEqual(p.sent, switched ? [] : ["first", " second"], label)
                XCTAssertEqual(p.copied, switched ? ["first", "second"] : [], label)
                end = false
                let (name, target) = p.app.beginCapture {}
                end = true
                await p.process("Hey Claude, tell me a joke", name, target)
                XCTAssertTrue(p.args.last?.joined().contains("Frontmost app when they spoke: Editor.") == true, label)
            }
        }
    }

    func testDifferentProcessIDsAcrossSources() async {
        // The AX process differs from the frontmost workspace process. The
        // workspace alone can be compared across the two observations.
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
                XCTAssertEqual(p.sent, switched ? [] : ["sample"])
                XCTAssertEqual(p.copied, switched ? ["sample"] : [])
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
            p.app.readRole = { _ in kAXTextFieldRole }
            let (name, target) = p.app.beginCapture {}
            end = true
            await p.process("sample", name, target)
            XCTAssertEqual(p.copied, ["sample"])
            XCTAssertTrue(p.sent.isEmpty)
        }
    }

    func testFallbackCopyWindow() async {
        for hasWindow in [true, false] {
            var inspected = 0
            let p = Pipeline(reader: FocusReader(workspace: { .init(pid: 11, name: "Editor") },
                accessibility: { (.cannotComplete, nil) }, attributes: { app in
                    XCTAssertTrue(CFEqual(app, AXUIElementCreateApplication(11)))
                    inspected += 1
                    guard hasWindow else { return nil }
                    var error = AXError.noValue
                    return [AXUIElementCreateApplication(12), AXValueCreate(.axError, &error)!]
                }))
            p.copies = ["original", "original"]
            p.replies = [Claude.replaceMarker + "\nedited"]
            let (name, target) = p.app.beginCapture {}
            await p.process("Hey Claude, rewrite this", name, target, .unsupported)
            XCTAssertGreaterThan(inspected, 0)
            XCTAssertEqual(p.sent, hasWindow ? ["edited"] : [])
            XCTAssertEqual(p.messages.count, hasWindow ? 1 : 0)
            XCTAssertEqual(p.copies.count, hasWindow ? 0 : 2)
        }
    }

    func testIgnoreLoginWindowDuringStart() async {
        var recording = false
        let p = Pipeline(reader: FocusReader(workspace: {
            recording ? .init(pid: 11, name: "Editor") : .init(pid: 42, name: "loginwindow")
        }, accessibility: { (.success, .init(pid: 11, name: "Editor")) }, attributes: { _ in nil }))
        let (name, target) = p.app.beginCapture { recording = true }
        XCTAssertEqual(name, "Editor")
        await p.process("sample", name, target)
        XCTAssertEqual(p.sent, ["sample"])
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
            XCTAssertEqual(p.sent, ["sample"])
            await p.process("Hey Claude, tell me a joke", name, target)
            XCTAssertTrue(p.args.last?.joined().contains("Frontmost app when they spoke: unknown.") == true)
        }
    }

    func testLiveRoles() async {
        for role in [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXGroupRole, nil] {
            let p = Pipeline()
            var current = p.target
            current.control = ElementID(element: AXUIElementCreateApplication(3))
            p.app.currentFocus = { current }
            let old = p.target.control
            p.app.readRole = { $0 == old ? role : kAXTextFieldRole }
            await p.run("sample")
            XCTAssertEqual(p.sent.isEmpty, role != nil && role != kAXGroupRole)
        }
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
        p.copies = ["sample"]
        await p.run("Hey Claude, rewrite this", .empty)
        p.app.currentFocus = { Focus(pid: 1) }
        await p.run("Hey Claude, rewrite this", .unsupported)
        XCTAssertEqual(p.copies, ["sample"])
        XCTAssertEqual(p.messages.count, 1)
    }

    func testDictationAndVoiceStopWhileWaiting() async {
        let p = Pipeline()
        let visible = expectation(description: "waiting for tool permission")
        p.replies = [Claude.escalate]
        p.app.confirm = { job in
            await ToolPermission().ask(job, timeout: 2) { _ in visible.fulfill() }
        }
        let asking = Task { await p.run("Hey Claude, explain this", .selected(p.item)) }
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
        p.replies = [Claude.escalate, "done"]
        p.allowed = true
        await p.run("Hey Claude, explain this", .selected(p.item))
        XCTAssertEqual(p.messages.count, 3)
        XCTAssertFalse(p.args.last?.contains("--tools") ?? true)
    }

    func testEdits() async {
        let p = Pipeline()
        p.replies = Array(repeating: Claude.replaceMarker + "\nreplacement", count: 3)
        await p.run("Hey Claude, explain this", .selected(p.item))
        XCTAssertEqual(p.sent, [])
        XCTAssertEqual(p.copied, ["replacement"])
        XCTAssertFalse(p.screen.messages.joined().contains(Claude.replaceMarker))
        await p.run("Hey Claude, reword this", .selected(p.item))
        XCTAssertEqual(p.sent, ["replacement"])
        p.app.snapshot = { _ in .selected(Selection(text: "modified", range: NSRange(location: 1, length: 8))) }
        await p.run("Hey Claude, reword this", .selected(p.item))
        XCTAssertEqual(p.sent.count, 1)
        XCTAssertEqual(p.copied.count, 2)
    }

    func testCopyFallback() async {
        let p = Pipeline()
        p.replies = Array(repeating: Claude.replaceMarker + "\nnew", count: 3)
        p.copies = ["original","original","original","changed","original"]
        for _ in 0..<4 { await p.run("Hey Claude, rewrite this", .unsupported) }
        XCTAssertEqual(p.sent, ["new"])
        XCTAssertEqual(p.copied, ["new","new"])
        XCTAssertEqual(p.messages.count, 3)
    }

    @MainActor func testPendingRestoreDuringCopy() async {
        let p = Pipeline(), board = Board()
        let paster = p.app.paster
        paster.board = board
        p.app.sendPaste = paster.paste
        p.app.copySelection = paster.copySelection
        var pending: DispatchWorkItem?
        paster.schedule = { pending = $0 }
        paster.post = { _ in true }
        board.setString("original clipboard")
        await p.run("first")
        XCTAssertEqual(board.text, "first")
        var poll = 0
        paster.tick = {
            poll += 1
            if poll == 1 {
                XCTAssertTrue(pending?.isCancelled == true)
                if pending?.isCancelled == false { pending?.perform() }
            }
            if poll == 8 { board.setString("selection") }
        }
        await p.run("Hey Claude, explain this", .unsupported)
        XCTAssertTrue(p.messages.last?.contains("selection") == true)
        XCTAssertFalse(p.messages.last?.contains("original clipboard") == true)
        XCTAssertEqual(board.text, "original clipboard")
    }

    @MainActor func testTypingBeforeEditPaste() async {
        let p = Pipeline(), board = Board()
        let paster = p.app.paster
        paster.board = board
        paster.post = { _ in XCTFail("Pasted after typing"); return false }
        p.app.sendPaste = paster.paste
        p.replies = [Claude.replaceMarker + "\nnew"]
        var copies = 0
        p.app.copySelection = { [weak app = p.app] valid in
            guard valid() else { return nil }
            copies += 1
            if copies == 2 { app?.hotkeys.keyDown(tag: nil) }
            return "selection"
        }
        await p.run("Hey Claude, rewrite this", .unsupported)
        XCTAssertEqual(copies, 2)
        XCTAssertEqual(board.text, "new")
        XCTAssertTrue(p.screen.messages.last?.contains("clipboard") == true)
    }

    @MainActor func testClipboardDuringVerification() async {
        for action in ["typed", "copy", "copy after typing"] {
            let p = Pipeline(), board = Board()
            let paster = p.app.paster
            paster.board = board
            p.app.copySelection = paster.copySelection
            p.app.sendPaste = paster.paste
            p.replies = [Claude.replaceMarker + "\nnew"]
            var copies = 0, poll = 0
            paster.post = { code in
                XCTAssertEqual(code, 8)
                copies += 1
                poll = 0
                return true
            }
            board.setString("saved")
            paster.tick = { [weak app = p.app] in
                poll += 1
                if poll == 1 { board.setString("selection") }
                guard copies == 2 else { return }
                if poll == 2 { app?.hotkeys.keyDown(tag: nil, shortcut: action == "copy") }
                if action != "typed" && poll == 3 { board.setString("user copy") }
            }
            await p.run("Hey Claude, rewrite this", .unsupported)
            XCTAssertEqual(copies, 2)
            XCTAssertEqual(board.text, action == "typed" ? "new" : "user copy")
            XCTAssertEqual(paster.lastResult, "new")
            XCTAssertTrue(p.screen.messages.last?.contains(action == "typed" ? "clipboard" : "Copy last result") == true)
        }
    }

    @MainActor func testCopyInputEvents() throws {
        let keys = Hotkeys()
        var events = [Bool]()
        keys.duringCopy = { events.append($0) }
        keys.mouseDown()
        for flags in [CGEventFlags.maskCommand, .maskControl, .maskShift] {
            let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true))
            key.flags = flags
            keys.handleKey(try XCTUnwrap(NSEvent(cgEvent: key)))
        }
        XCTAssertEqual(events, [true, true, true, false])
    }

    @MainActor func testPasteInterruptsCopy() async {
        let p = Pipeline(), board = Board()
        let paster = p.app.paster
        paster.board = board
        paster.post = { _ in true }
        board.setString("saved")
        var poll = 0
        paster.tick = { [weak app = p.app] in
            poll += 1
            if poll == 1 {
                XCTAssertEqual(app?.paster.paste("new") { false }, .copied)
                // Typing sees the new paste, which must not be taken for our Copy.
                app?.hotkeys.keyDown(tag: nil)
            }
        }
        do {
            _ = try await paster.copySelection { true }
            XCTFail("Copy must report loss of clipboard ownership")
        } catch {}
        XCTAssertEqual(board.text, "new")
    }

    @MainActor func testEarlyNonTextCopy() async {
        for (response, arrival) in [("image", 10), ("empty string", 10), ("clear", 10), ("image", 102), ("clear", 102)] {
            let p = Pipeline(), board = Board()
            let paster = p.app.paster
            paster.board = board
            paster.post = { code in XCTAssertEqual(code, 8); return true }
            p.app.copySelection = paster.copySelection
            board.setString("saved")
            var poll = 0
            paster.tick = {
                poll += 1
                guard poll == arrival else { return }
                switch response {
                case "image": board.setString("image", forType: .png)
                case "empty string": board.setString("")
                default: _ = board.clearContents()
                }
            }
            await p.run("Hey Claude, rewrite this", .unsupported)
            for _ in 0..<20 where arrival == 102 && poll < 107 { await Task.yield() }
            XCTAssertTrue(p.messages.isEmpty)
            XCTAssertEqual(board.text, response == "clear" ? nil : "saved", response)
            if response == "clear" { XCTAssertNil(board.pasteboardItems) }
        }
    }

    @MainActor func testLateCopyBoundaries() async {
        for action in ["window", "paste", "clear", "empty", "image", "timeout", "pending"] {
            let p = Pipeline(), board = Board()
            let paster = p.app.paster
            paster.board = board
            paster.post = { _ in true }
            paster.schedule = { _ in }
            p.app.copySelection = paster.copySelection
            board.setString("saved")
            if action == "pending" { XCTAssertEqual(paster.paste("temporary") { true }, .attempted) }
            var poll = 0
            paster.tick = { [weak app = p.app] in
                poll += 1
                guard poll == 104 else { return }
                switch action {
                case "window":
                    app?.currentFocus = { Focus(pid: 1) }
                    board.setString("other window")
                case "paste": XCTAssertEqual(app?.paster.paste("new") { false }, .copied)
                case "clear": _ = board.clearContents()
                case "empty": board.setString("")
                case "image": board.setString("image", forType: .png)
                case "pending":
                    XCTAssertEqual(board.text, "saved")
                    board.setString("late")
                default: break
                }
            }
            await p.run("Hey Claude, rewrite this", .unsupported)
            for _ in 0..<20 where poll < 104 { await Task.yield() }
            XCTAssertGreaterThanOrEqual(poll, 104, action)
            XCTAssertTrue(p.messages.isEmpty)
            switch action {
            case "window": XCTAssertEqual(board.text, "other window")
            case "paste":
                XCTAssertEqual(board.text, "new")
                XCTAssertEqual(poll, 104)
            case "clear": XCTAssertNil(board.pasteboardItems)
            case "empty": XCTAssertEqual(board.text, "")
            case "image": XCTAssertEqual(board.string(forType: .png), "image")
            case "timeout": XCTAssertEqual(poll, 303)
            default: XCTAssertEqual(board.text, "saved")
            }
        }
    }

    @MainActor func testUserCopyAfterTimeout() async {
        let p = Pipeline(), board = Board()
        let paster = p.app.paster
        paster.board = board
        paster.post = { _ in true }
        p.app.copySelection = paster.copySelection
        board.setString("saved")
        var poll = 0
        paster.tick = { [weak app = p.app] in
            poll += 1
            if poll == 104 {
                app?.hotkeys.keyDown(tag: nil, shortcut: true)
                board.setString("user copy")
            }
        }
        await p.run("Hey Claude, rewrite this", .unsupported)
        await Task.yield()
        XCTAssertEqual(board.text, "user copy")
        XCTAssertTrue(p.messages.isEmpty)
    }

    @MainActor func testSlowAndInterruptedCopy() async {
        for arrival in [1, 102, 130] {
            let slow = arrival > 1
            let p = Pipeline(), board = Board()
            let paster = p.app.paster
            paster.board = board
            paster.post = { code in XCTAssertEqual(code, 8); return true }
            p.app.copySelection = paster.copySelection
            board.setString("saved")
            var poll = 0
            paster.tick = { [weak app = p.app] in
                poll += 1
                if poll == arrival { board.setString("selection") }
                if !slow && poll == 2 { app?.hotkeys.keyDown(tag: nil) }
            }
            await p.run("Hey Claude, rewrite this", .unsupported)
            XCTAssertTrue(p.messages.isEmpty)
            for _ in 0..<20 where poll < arrival + 3 && slow { await Task.yield() }
            XCTAssertEqual(board.text, "saved")
            if slow { XCTAssertGreaterThanOrEqual(poll, arrival + 3) }
        }
    }

    @MainActor func testProbe() async {
        for writes in [[1], [1, 1], [1, 3], [1, 12], [70], [100]] {
            var poll = 0, count = 0
            var clipboard: String? = "original"
            let text = await Paster.probe(count: { count }, validate: { true }, copy: { true },
                                          read: { clipboard }, restoreOriginal: { observed in
                XCTAssertEqual(observed, writes.count)
                clipboard = "original"
            }, tick: {
                poll += 1
                count += writes.filter { $0 == poll }.count
                if count > 0 { clipboard = count == writes.count ? "selected" : nil }
            })
            XCTAssertEqual(text, "selected")
            XCTAssertEqual(clipboard, "original")
            XCTAssertGreaterThanOrEqual(poll, writes.last! + 3)
        }
    }

    @MainActor func testCopyRechecks() async {
        for change in ["input", "focus", "during read", "new copy"] {
            var valid = true, count = 0, read = false
            let text = await Paster.probe(count: { count }, validate: { valid }, copy: {
                count = 1
                return true
            }, read: {
                read = true
                if change == "during read" { valid = false }
                if change == "new copy" { count += 1 }
                return "selection"
            }, restoreOriginal: { _ in XCTFail("Overwrote a newer clipboard") }, tick: {
                if change == "input" || change == "focus" { valid = false }
            })
            XCTAssertNil(text)
            XCTAssertEqual(read, change == "during read" || change == "new copy")
        }
    }

    func testWindowSwitchDuringCopy() async {
        let p = Pipeline()
        p.app.copySelection = { valid in
            XCTAssertTrue(valid())
            p.app.currentFocus = { Focus(pid: 1) }
            return valid() ? "wrong window" : nil
        }
        await p.run("Hey Claude, rewrite this", .unsupported)
        XCTAssertTrue(p.messages.isEmpty)
        p.app.copySelection = { _ in nil }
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
        p.copies = ["unrelated"]
        for selection in [Highlight.empty, .selected(p.item), .unsupported] {
            await p.run("Hey Claude, turn this song up", selection)
        }
        XCTAssertEqual(p.copies, ["unrelated"])
        await p.run("Hey Claude, explain this", .empty)
        await p.run("Hey Claude, explain the text I have selected", .empty)
        XCTAssertEqual(p.messages.count, 4)
        XCTAssertFalse(p.messages.contains { $0.contains("selectedText") })
        XCTAssertFalse(p.args.contains { $0.contains("--tools") })
        await p.run("Hey Claude, explain the text I have selected", .selected(p.item))
        XCTAssertTrue(p.messages.last?.contains("original") == true)
    }
}
