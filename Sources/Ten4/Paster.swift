import AppKit

/// Types text into the focused app: clipboard + synthetic ⌘V, then puts the old clipboard back.
/// Needs Accessibility permission to post the key events.
enum Paster {
    /// The user's clipboard from before the first of a run of quick pastes.
    private static var original: [NSPasteboardItem]?
    private static var restoreWork: DispatchWorkItem?
    /// Tells clipboard managers (Maccy, Raycast, …) not to record our temporary contents.
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func paste(_ text: String) {
        let pb = NSPasteboard.general
        if let pending = restoreWork {
            // A previous paste hasn't restored yet: keep its snapshot, which is the user's real clipboard.
            pending.cancel()
        } else {
            original = snapshot(pb)
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        pb.setString("", forType: transient)
        let ours = pb.changeCount

        // Private source: only the flags we set, so a still-held fn/⌃/⌥ can't turn this into another shortcut.
        let src = CGEventSource(stateID: .privateState)
        let vKey: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        let work = DispatchWorkItem {
            restoreWork = nil
            defer { original = nil }
            // Only restore if nothing else has touched the clipboard since.
            guard pb.changeCount == ours, let saved = original, !saved.isEmpty else { return }
            pb.clearContents()
            pb.writeObjects(saved)
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    /// Puts text on the clipboard and leaves it there (used when the target app changed).
    static func copy(_ text: String) {
        restoreWork?.cancel()
        restoreWork = nil
        original = nil
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    static func snapshot(_ pb: NSPasteboard) -> [NSPasteboardItem] {
        (pb.pasteboardItems ?? []).compactMap { item in
            let copy = NSPasteboardItem()
            var any = false
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type); any = true }
            }
            return any ? copy : nil
        }
    }
}
