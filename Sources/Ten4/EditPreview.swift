import AppKit

private final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

enum Decision { case apply, copy, cancel }

/// What the preview panel calls the text and the button that acts on it.
struct Review {
    var title = "Review rewrite"
    var action = "Apply"
    var label = "Proposed replacement"
}

@MainActor final class EditPreview: NSObject {
    private var panel: NSPanel?
    private var answer: CheckedContinuation<Decision, Never>?
    private var review = Review()

    func ask(_ job: Claude.Job, text: String = "", review: Review = Review(), timeout: TimeInterval = 60,
             present: @MainActor (EditPreview, String) -> Void = { $0.show($1) }) async -> Decision {
        defer { withExtendedLifetime(self) {} }
        self.review = review
        return await withCheckedContinuation { continuation in
            answer = continuation
            job.onCancel { [weak self] in DispatchQueue.main.async { self?.cancel() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.cancel() }
            present(self, text)
        }
    }

    private func show(_ text: String) {
        let window = makePanel(text)
        panel = window
        window.center()
        window.orderFrontRegardless()
    }

    func makePanel(_ text: String) -> NSPanel {
        let window = PreviewPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 320),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = review.title + " · Cancels after one minute"
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 20, y: 62, width: 500, height: 238)
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.isSelectable = false
        view.font = .systemFont(ofSize: 15)
        view.string = text
        view.setAccessibilityLabel(review.label)
        window.contentView?.addSubview(scroll)
        let buttons = NSStackView(views: [
            NSButton(title: "Cancel", target: self, action: #selector(cancel)),
            NSButton(title: "Copy", target: self, action: #selector(copyResult)),
            NSButton(title: review.action, target: self, action: #selector(apply))
        ])
        buttons.frame = NSRect(x: 240, y: 16, width: 280, height: 32)
        window.contentView?.addSubview(buttons)
        return window
    }

    @objc func cancel() { finish(.cancel) }
    @objc func apply() { finish(.apply) }
    @objc func copyResult() { finish(.copy) }

    private func finish(_ allowed: Decision) {
        panel?.orderOut(nil)
        panel = nil
        answer?.resume(returning: allowed)
        answer = nil
    }
}
