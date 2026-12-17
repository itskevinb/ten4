import AppKit

private final class PermissionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor final class ToolPermission: NSObject {
    private var panel: NSPanel?
    private var answer: CheckedContinuation<Bool, Never>?

    func ask(_ job: Claude.Job, timeout: TimeInterval = 60,
             present: @MainActor (ToolPermission) -> Void = { $0.show() }) async -> Bool {
        defer { withExtendedLifetime(self) {} }
        return await withCheckedContinuation { continuation in
            answer = continuation
            job.onCancel { [weak self] in DispatchQueue.main.async { self?.cancel() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.cancel() }
            present(self)
        }
    }

    private func show() {
        let window = PermissionPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 155),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Allow Claude to use tools with selected text?"
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let label = NSTextField(wrappingLabelWithString: "Tools may access files or external services. Only allow this if you trust the selection and want tools for this request. Also available in the Ten4 menu. Cancels after one minute.")
        label.frame = NSRect(x: 20, y: 62, width: 390, height: 72)
        window.contentView?.addSubview(label)
        let buttons = NSStackView(views: [
            NSButton(title: "Cancel", target: self, action: #selector(cancel)),
            NSButton(title: "Allow tools once", target: self, action: #selector(allow))
        ])
        buttons.frame = NSRect(x: 180, y: 16, width: 230, height: 32)
        window.contentView?.addSubview(buttons)
        panel = window
        window.center()
        window.orderFrontRegardless()
    }

    @objc func cancel() { finish(false) }
    @objc func allow() { finish(true) }

    private func finish(_ allowed: Bool) {
        panel?.orderOut(nil)
        panel = nil
        answer?.resume(returning: allowed)
        answer = nil
    }
}
