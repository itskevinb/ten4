import XCTest
@testable import Ten4

final class DeliveryTests: XCTestCase {
    func testSelection() {
        let r = NSRange(location: 1, length: 3)
        let s = Selection(text: " x ", range: r)
        guard case .selected(let captured) = Selection.classify(status: .success, text: s.text, range: r),
              case .empty = Selection.classify(status: .success, text: "", range: nil),
              case .empty = Selection.classify(status: .success, text: "", range: NSRange(location: 1, length: 0)),
              case .unsupported = Selection.classify(status: .cannotComplete, text: nil, range: NSRange(location: 1, length: 0)),
              case .unsupported = Selection.classify(status: .success, text: "x", range: NSRange(location: 1, length: 0)),
              case .unsupported = Selection.classify(status: .noValue, text: nil, range: nil),
              case .unsupported = Selection.classify(status: .cannotComplete, text: nil, range: nil),
              case .unsupported = Selection.classify(status: .attributeUnsupported, text: nil, range: nil)
        else { return XCTFail() }
        XCTAssertEqual(captured.text, " x ")
        XCTAssertTrue(s.unchanged(s))
        XCTAssertFalse(s.unchanged(Selection(text: "x", range: r)))
        XCTAssertFalse(s.unchanged(Selection(text: " x ", range: NSRange(location: 2, length: 3))))
        XCTAssertFalse(s.unchanged(Selection(text: " x ", range: nil)))
        XCTAssertTrue(Selection(text: String(repeating: "x", count: 20001), range: nil).tooLong)
        XCTAssertTrue(Selection.wantsEdit("Rewrite this"))
        XCTAssertTrue(Selection.wantsEdit("Please fix the grammar"))
        XCTAssertFalse(Selection.wantsEdit("Change the volume"))
        XCTAssertFalse(Selection.wantsEdit("Continue playing music"))
        XCTAssertFalse(Selection.wantsEdit("Explain how to rewrite this"))
        XCTAssertTrue(Claude.selectionArguments("test").contains("--strict-mcp-config"))
        XCTAssertEqual(Claude.selectionArguments("test").prefix(3), ["-p", "--tools", ""])
    }

    @MainActor func testOrder() async {
        let queue = DeliveryOrder()
        let first = queue.reserve(), skipped = queue.reserve(), last = queue.reserve()
        var events = [Int]()
        skipped.finish()
        let work = Task { await last.wait(); events.append(2); last.finish() }
        await Task.yield()
        events.append(1)
        first.finish()
        await work.value
        XCTAssertEqual(events, [1, 2])
    }

    func testRateChange() throws {
        let samples = try Recorder.join([([Float](repeating: 0.5, count: 4800), 48000),
                                         ([Float](repeating: -0.5, count: 4410), 44100)])
        XCTAssertEqual(samples.count, 3200, accuracy: 50)
        XCTAssertGreaterThan(samples[800], 0.1)
        XCTAssertLessThan(samples[2400], -0.1)
        let recorder = Recorder()
        recorder.restart { throw Ten4Error.audio("fake failure") }
        XCTAssertTrue(recorder.interrupted)
    }

    @MainActor func testPreview() async {
        let job = Claude.begin()
        defer { Claude.end(job) }
        let timeout = await EditPreview().ask(job, timeout: 0.01) { _, _ in }
        XCTAssertEqual(timeout, .cancel)
        let applied = await EditPreview().ask(job) { panel, _ in
            DispatchQueue.main.async { panel.apply(); panel.cancel() }
        }
        XCTAssertEqual(applied, .apply)
        let cancelled = await EditPreview().ask(job) { _, _ in Claude.cancelAgent() }
        XCTAssertEqual(cancelled, .cancel)
    }

    func testChildDeadline() async {
        let job = Claude.begin()
        XCTAssertTrue(Claude.cancelAgent())
        XCTAssertThrowsError(try job.check())
        Claude.end(job)
        let next = Claude.begin()
        defer { Claude.end(next) }
        do {
            _ = try await Claude.run([], stdin: "", cwd: FileManager.default.temporaryDirectory,
                                     claudePath: "/missing/test-child", timeout: 1, job: next)
            XCTFail()
        } catch { XCTAssertTrue(error.localizedDescription.contains("/missing/test-child")) }
        do {
            _ = try await Claude.run(["5"], stdin: String(repeating: "x", count: 2_000_000),
                                     cwd: FileManager.default.temporaryDirectory, claudePath: "/bin/sleep", timeout: 0.2, job: next)
            XCTFail()
        } catch { XCTAssertTrue(error.localizedDescription.contains("timed out")) }
    }

    func testFocus() {
        XCTAssertNil(QuickCommands.match("what is this?", highlight: .unsupported))
        let target = Target(pid: 1, window: 2, control: 3, bundleID: "org.editor")
        XCTAssertFalse(target.matches(.init(pid: 2)))
        XCTAssertFalse(target.matches(.init(pid: 1, window: 4)))
        XCTAssertFalse(target.matches(.init(pid: 1, window: 2, control: 5)))
        XCTAssertFalse(target.matches(.init(pid: 1, window: 2)))
        XCTAssertFalse(target.matches(.init(pid: 1)))
        XCTAssertFalse(target.confirmedWindow(.init(pid: 1, window: 2, control: 3, controlUnavailable: true)))
        let redraw = Target(pid: 1, window: 2, control: 5)
        XCTAssertFalse(target.matches(redraw))
        XCTAssertFalse(Target<Int>(pid: 1, window: 2).matches(.init(pid: 1, window: 2)))
        let limited = Target<Int>(pid: 1, window: 2, bundleID: "org.editor")
        XCTAssertTrue(limited.matches(limited))
    }

    func testDelivery() {
        let hotkeys = Hotkeys()
        hotkeys.keyDown(tag: Paster.eventTag)
        XCTAssertEqual(hotkeys.lastInput, .distantPast)
        hotkeys.keyDown(tag: nil)
        XCTAssertNotEqual(hotkeys.lastInput, .distantPast)
        XCTAssertFalse(Hotkeys.isUserKey(Paster.eventTag))
        XCTAssertTrue(Hotkeys.isUserKey(nil))
        XCTAssertTrue(Hotkeys.isUserKey(0))
        XCTAssertEqual(Delivery.send(validate: { false }, owned: { true }, inject: { XCTFail(); return true }), .withheld)
        XCTAssertEqual(Delivery.send(validate: { true }, owned: { false }, inject: { XCTFail(); return true }), .failed)
        XCTAssertEqual(Delivery.send(validate: { true }, owned: { true }, inject: { false }), .failed)
        XCTAssertEqual(Delivery.send(validate: { true }, owned: { true }, inject: { true }), .attempted)
    }

    func testClipboard() {
        var lease = ClipboardLease<String>()
        lease.own(1, original: "")
        XCTAssertEqual(lease.original(1) { "temporary" }, "")
        XCTAssertEqual(lease.original(2) { "new copy" }, "new copy")
        XCTAssertNil(lease.take(2))
        lease.own(3, original: "")
        XCTAssertEqual(lease.take(3), "")
        XCTAssertNil(lease.take(3))
    }
}
