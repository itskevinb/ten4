import AppKit

/// The text highlighted in the focused app, for "Hey Claude, rewrite this".
enum Selection {
    static let maxLength = 20_000

    /// Accessibility first. Only when the app doesn't expose its selection that way, fall back to
    /// ⌘C with the clipboard put back. An app that answers "nothing selected" gets no ⌘C, because
    /// some editors (VS Code) copy the whole current line when nothing is selected.
    @MainActor
    static func read() async -> String? {
        switch accessibilitySelection() {
        case .text(let s): return trimmed(s)
        case .empty: return nil
        case .unsupported: return await copySelection()
        }
    }

    private enum AXResult { case text(String), empty, unsupported }

    private static func accessibilitySelection() -> AXResult {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .unsupported }
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value)
        guard err == .success else { return .unsupported }
        guard let text = value as? String, !text.isEmpty else { return .empty }
        return .text(text)
    }

    @MainActor
    private static func copySelection() async -> String? {
        let pb = NSPasteboard.general
        let saved = Paster.snapshot(pb)
        let before = pb.changeCount

        let src = CGEventSource(stateID: .privateState)
        let cKey: CGKeyCode = 8
        let down = CGEvent(keyboardEventSource: src, virtualKey: cKey, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: cKey, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(200))

        guard pb.changeCount != before else { return nil }
        let copied = pb.string(forType: .string)
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
        return copied.flatMap(trimmed)
    }

    private static func trimmed(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(maxLength))
    }
}
