import AppKit

struct ClipboardLease<Value> {
    private var saved: (count: Int, value: Value)?
    func original(_ count: Int, snapshot: () -> Value) -> Value {
        if let saved, saved.count == count { return saved.value }
        return snapshot()
    }
    mutating func own(_ count: Int, original: Value) { saved = (count, original) }
    mutating func take(_ count: Int) -> Value? {
        defer { saved = nil }
        return saved?.count == count ? saved?.value : nil
    }
}

enum Delivery: String {
    static func send(validate: () -> Bool, owned: () -> Bool, inject: () -> Bool) -> Delivery {
        let matches = validate()
        guard owned() else { return .failed }
        guard matches else { return .copied }
        return inject() ? .attempted : .failed
    }

    case attempted
    case copied = "Target changed. Text is on the clipboard."
    case failed = "Paste failed. Use Copy last result in the menu."
}

enum Paster {
    static let eventTag: Int64 = 0x54454e34
    private static var lease = ClipboardLease<[NSPasteboardItem]>()
    private static var restoreWork: DispatchWorkItem?
    static var lastResult: String?
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private static var revision = 0

    private static func post(_ code: CGKeyCode) -> Bool {
        guard let src = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false),
              AXIsProcessTrusted() else { return false }
        for key in [down, up] {
            key.flags = .maskCommand
            key.setIntegerValueField(.eventSourceUserData, value: eventTag)
            key.post(tap: .cghidEventTap)
        }
        return true
    }

    @MainActor static func probe(count: () -> Int, validate: () -> Bool, copy: () -> Bool,
                                  read: () -> String?, restoreOriginal: (Int) -> Void,
                                  tick: () async -> Void = { try? await Task.sleep(for: .milliseconds(10)) }) async -> String? {
        let before = count()
        guard validate(), count() == before, copy() else { return nil }
        // Copy may clear, declare types and supply data in separate steps.
        var observed = before, stable = 0
        for poll in 1...103 {
            await tick()
            let current = count()
            if current != observed {
                observed = current
                stable = 0
            } else { stable += 1 }
            guard observed > before, stable == 3 || (poll == 103 && stable > 3) else { continue }
            guard validate(), count() == observed else { return nil }
            let text = read()
            guard count() == observed, validate(), count() == observed else { return nil }
            if text == nil && poll < 103 { continue }
            restoreOriginal(observed)
            return text
        }
        return nil
    }

    @MainActor static func copySelection(_ validate: () -> Bool) async -> String? {
        let pb = NSPasteboard.general
        let before = pb.changeCount, ticket = revision
        let original = lease.original(before) { snapshot(pb) }
        guard pb.changeCount == before else { return nil }
        // A pending paste restoration must not be mistaken for a late Copy.
        let pending = restoreWork
        pending?.cancel()
        defer { if pending != nil && revision == ticket { restore() } }
        return await probe(count: { pb.changeCount }, validate: {
            ticket == revision && validate()
        }, copy: { post(8) }, read: { pb.string(forType: .string) }, restoreOriginal: { observed in
            lease.own(observed, original: original)
            restore()
        })
    }

    static func paste(_ text: String, validate: () -> Bool) -> Delivery {
        revision += 1
        lastResult = text
        let pb = NSPasteboard.general
        let before = pb.changeCount
        let original = lease.original(before) { snapshot(pb) }
        guard before == pb.changeCount else { return .failed }
        restoreWork?.cancel()
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string), item.setString("", forType: transient) else {
            restore()
            return .failed
        }
        pb.clearContents()
        guard pb.writeObjects([item]) else {
            if !original.isEmpty { pb.writeObjects(original) }
            return .failed
        }
        let ours = pb.changeCount
        lease.own(ours, original: original)
        let result = Delivery.send(validate: validate, owned: { pb.changeCount == ours }) {
            post(9)
        }
        switch result {
        case .failed: restore(); return .failed
        case .copied: _ = lease.take(ours); return .copied
        case .attempted: break
        }
        let work = DispatchWorkItem { restore() }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        return .attempted
    }

    static func restore() {
        revision += 1
        restoreWork?.cancel()
        restoreWork = nil
        let pb = NSPasteboard.general
        guard let saved = lease.take(pb.changeCount) else { return }
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
    }

    static func copyLast() -> Bool {
        revision += 1
        guard let text = lastResult else { return false }
        restoreWork?.cancel()
        lease = ClipboardLease()
        let pb = NSPasteboard.general
        pb.clearContents()
        return pb.setString(text, forType: .string)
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
