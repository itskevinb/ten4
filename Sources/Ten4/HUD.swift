import AppKit

protocol Feedback: Sendable {
    func show(_ text: String, seconds: TimeInterval?)
    func hide()
}
extension Feedback {
    func show(_ text: String) { show(text, seconds: nil) }
}

/// What an Ask request shows. Once it is stopped, it has nothing more to say.
struct JobFeedback: Feedback {
    let screen: Feedback
    let job: Claude.Job?
    func show(_ text: String, seconds: TimeInterval?) { if job?.cancelled != true { screen.show(text, seconds: seconds) } }
    func hide() { if job?.cancelled != true { screen.hide() } }
}

/// Small floating pill at the bottom of the screen. Never takes focus.
/// All panel access is dispatched to the main thread.
final class HUD: Feedback, @unchecked Sendable {
    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let bg = NSVisualEffectView()
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 14
        bg.layer?.masksToBounds = true

        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .labelColor
        label.preferredMaxLayoutWidth = 520
        label.isSelectable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -16),
            label.topAnchor.constraint(equalTo: bg.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -10),
        ])
        bg.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
        panel.contentView = bg
    }

    /// `seconds` nil = stay until replaced or hidden.
    func show(_ text: String, seconds: TimeInterval? = nil) {
        hideWork?.cancel()
        label.stringValue = text
        let fit = label.sizeThatFits(NSSize(width: 520, height: 10_000))
        let size = NSSize(width: max(140, min(552, ceil(fit.width) + 32)), height: ceil(fit.height) + 20)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            panel.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.minY + 60, width: size.width, height: size.height),
                           display: true)
        }
        panel.orderFrontRegardless()
        if let seconds {
            let work = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    func hide() {
        hideWork?.cancel()
        panel.orderOut(nil)
    }

    @objc private func clicked() { hide() }
}
