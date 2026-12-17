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

protocol Pasteboard {
    var changeCount: Int { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
    @discardableResult func clearContents() -> Int
    @discardableResult func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
    func string(forType type: NSPasteboard.PasteboardType) -> String?
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool
}

extension NSPasteboard: Pasteboard {}

final class Paster {
    private let hotkeys: Hotkeys
    init(hotkeys: Hotkeys) { self.hotkeys = hotkeys }

    lazy var board: Pasteboard = NSPasteboard.general
    var post = Paster.postKey
    var tick: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(10)) }
    var schedule: (DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: $0) }

    static let eventTag: Int64 = 0x54454e34
    private var lease = ClipboardLease<[NSPasteboardItem]>()
    private var restoreWork: DispatchWorkItem?
    var lastResult: String?
    private let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private var revision = 0

    private static func postKey(_ code: CGKeyCode) -> Bool {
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
                                  unsettled: (Int) -> Void = { _ in },
                                  tick: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(10)) }) async -> String? {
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
            if (text ?? "").isEmpty && poll < 103 { continue }
            restoreOriginal(observed)
            return text == "" ? nil : text
        }
        if observed != before { unsettled(observed) }
        return nil
    }

    private struct ClipboardChanged: Error {}

    @MainActor func copySelection(_ validate: @escaping () -> Bool) async throws -> String? {
        revision += 1
        let pb = board
        let before = pb.changeCount, ticket = revision
        let original = lease.original(before) { snapshot(pb) }
        guard pb.changeCount == before else { throw ClipboardChanged() }
        // A pending paste restoration must not be mistaken for a late Copy.
        let pending = restoreWork
        pending?.cancel()
        var atTyping: Int?
        var shortcut = false
        hotkeys.duringCopy = { possibleCopy in
            if possibleCopy { shortcut = true }
            else if atTyping == nil { atTyping = pb.changeCount }
        }
        defer { hotkeys.duringCopy = nil }
        var posted = false, restored = false, unsettled: Int?
        let text = await Self.probe(count: { pb.changeCount }, validate: {
            ticket == revision && !shortcut && validate()
        }, copy: {
            posted = post(8)
            return posted
        }, read: { pb.string(forType: .string) }, restoreOriginal: { observed in
            // Copy can supply an image or an empty string. A clear has no items.
            guard pb.pasteboardItems?.isEmpty == false, pb.changeCount == observed else { return }
            lease.own(observed, original: original)
            restore()
            restored = true
        }, unsettled: { unsettled = $0 }, tick: tick)
        if restored { return text }
        guard ticket == revision else { throw ClipboardChanged() }
        let current = pb.changeCount
        if current == unsettled && !shortcut && atTyping == nil {
            watchLateCopy(before: before, original: original, unsettled: current, validate: validate)
        } else if current != before {
            // Restore only the exact change already present at the first typed key.
            guard posted, !shortcut, current == atTyping, pb.pasteboardItems?.isEmpty == false,
                  pb.changeCount == current else { throw ClipboardChanged() }
            lease.own(current, original: original)
            restore()
        } else {
            if pending != nil { restore() }
            if posted && !shortcut && atTyping == nil {
                watchLateCopy(before: pb.changeCount, original: pending == nil ? original : nil, validate: validate)
            }
        }
        if shortcut { throw ClipboardChanged() }
        return nil
    }

    // The request has finished waiting. Only non-empty text can be a late Copy. Never forward it.
    @MainActor private func watchLateCopy(before: Int, original: [NSPasteboardItem]?, unsettled: Int? = nil,
                                          validate: @escaping () -> Bool) {
        let ticket = revision, input = hotkeys.lastInput
        Task { @MainActor in
            // Items already written by a pending restore cannot be written twice.
            guard ticket == revision, original != nil || board.changeCount == before else { return }
            let saved = original ?? snapshot(board)
            for _ in 0..<200 {
                await tick()
                guard revision == ticket, hotkeys.lastInput == input else { return }
                let observed = board.changeCount
                guard observed != before else { continue }
                for _ in 0..<3 { await tick() }
                guard revision == ticket, hotkeys.lastInput == input, validate(),
                      board.changeCount == observed else { return }
                // A change already observed in the initial wait may still be settling.
                let isEmpty = observed == unsettled ? board.pasteboardItems?.isEmpty : board.string(forType: .string)?.isEmpty
                guard isEmpty == false, board.changeCount == observed else { return }
                lease.own(observed, original: saved)
                restore()
                return
            }
        }
    }

    func paste(_ text: String, validate: () -> Bool) -> Delivery {
        revision += 1
        lastResult = text
        let pb = board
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
        let work = DispatchWorkItem { [weak self] in self?.restore() }
        restoreWork = work
        schedule(work)
        return .attempted
    }

    func restore() {
        revision += 1
        restoreWork?.cancel()
        restoreWork = nil
        let pb = board
        guard let saved = lease.take(pb.changeCount) else { return }
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
    }

    func copyLast() -> Bool {
        revision += 1
        guard let text = lastResult else { return false }
        restoreWork?.cancel()
        lease = ClipboardLease()
        let pb = board
        pb.clearContents()
        return pb.setString(text, forType: .string)
    }

    func snapshot(_ pb: Pasteboard) -> [NSPasteboardItem] {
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
