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
    /// `commit` is asked last, right before the key is posted.
    static func send(validate: () -> Bool, owned: () -> Bool, commit: () -> Bool = { true }, inject: () -> Bool) -> Delivery {
        let matches = validate()
        guard owned() else { return .failed }
        guard matches else { return .withheld }
        guard commit() else { return .cancelled }
        return inject() ? .attempted : .failed
    }

    case attempted
    case withheld = "Cannot verify destination. Use Copy last result in the menu."
    case unreadable = "Cannot preserve all clipboard formats. Use Copy last result when ready."
    case cancelled = "Cancelled. Use Copy last result in the menu."
    case failed = "Paste failed. Use Copy last result in the menu."
}

protocol Pasteboard {
    var changeCount: Int { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
    var types: [NSPasteboard.PasteboardType]? { get }
    @discardableResult func clearContents() -> Int
    @discardableResult func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
    func string(forType type: NSPasteboard.PasteboardType) -> String?
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool
}

extension NSPasteboard: Pasteboard {}

final class Paster {

    lazy var board: Pasteboard = NSPasteboard.general
    var post = Paster.postKey
    var schedule: (DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: $0) }

    static let eventTag: Int64 = 0x54454e34
    private var lease = ClipboardLease<[NSPasteboardItem]?>()
    private var restoreWork: DispatchWorkItem?
    var lastResult: String?
    private let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private var revision = 0

    private static func postKey(_ pid: pid_t) -> Bool {
        let code: CGKeyCode = 9
        guard let src = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false),
              AXIsProcessTrusted() else { return false }
        for key in [down, up] {
            key.flags = .maskCommand
            key.setIntegerValueField(.eventSourceUserData, value: eventTag)
            key.postToPid(pid)
        }
        return true
    }

    func paste(_ text: String, pid: pid_t?, validate: () -> Bool, commit: () -> Bool = { true }) -> Delivery {
        lastResult = text
        guard let pid, pid > 0, validate() else { return .withheld }
        let pb = board
        let before = pb.changeCount
        guard let original = lease.original(before, snapshot: { snapshot(pb) }) else { return .unreadable }
        guard validate(), before == pb.changeCount else { return .failed }
        restoreWork?.cancel()
        let item = NSPasteboardItem()
        let token = UUID().uuidString
        let marker = NSPasteboard.PasteboardType("org.ten4.temporary")
        guard item.setString(token, forType: marker), item.setString(text, forType: .string), item.setString("", forType: transient) else {
            restore()
            return .failed
        }
        guard pb.changeCount == before else { return .failed }
        let cleared = pb.clearContents()
        guard pb.changeCount == cleared, pb.writeObjects([item]) else {
            if pb.changeCount == cleared && !original.isEmpty { pb.writeObjects(original) }
            return .failed
        }
        let ours = pb.changeCount
        guard pb.string(forType: marker) == token, pb.changeCount == ours else { return .failed }
        lease.own(ours, original: original)
        let result = Delivery.send(validate: validate, owned: { pb.changeCount == ours }, commit: commit) {
            post(pid)
        }
        switch result {
        case .failed, .unreadable: restore(); return result
        case .withheld, .cancelled: restore(); return result
        case .attempted: break
        }
        revision += 1
        let ticket = revision
        let work = DispatchWorkItem { [weak self] in
            if self?.revision == ticket { self?.restore() }
        }
        restoreWork = work
        schedule(work)
        return .attempted
    }

    func restore() {
        revision += 1
        restoreWork?.cancel()
        restoreWork = nil
        let pb = board
        guard let saved = lease.take(pb.changeCount) ?? nil else { return }
        let cleared = pb.clearContents()
        if pb.changeCount == cleared && !saved.isEmpty { pb.writeObjects(saved) }
    }

    func copyLast() -> Bool {
        revision += 1
        guard let text = lastResult else { return false }
        restoreWork?.cancel()
        lease = ClipboardLease()
        let pb = board
        let cleared = pb.clearContents()
        return pb.changeCount == cleared && pb.setString(text, forType: .string)
    }

    func snapshot(_ pb: Pasteboard) -> [NSPasteboardItem]? {
        var result: [NSPasteboardItem] = []
        let items = pb.pasteboardItems ?? []
        // Board-wide types include legacy aliases and conversions (e.g. TIFF
        // for PNG). AppKit regenerates them from the actual item payloads.
        guard !items.isEmpty || pb.types?.isEmpty == true else { return nil }
        for item in items {
            let copy = NSPasteboardItem()
            guard !item.types.isEmpty else { return nil }
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else { return nil }
            }
            result.append(copy)
        }
        return result
    }
}
