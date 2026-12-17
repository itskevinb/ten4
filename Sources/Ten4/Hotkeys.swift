import AppKit

enum Mode: String, Codable { case dictate, agent }

/// Gestures:
///   fn              hold = dictate. Add Shift (or press fn+Shift) = lock: keeps recording after
///                   you let go, until 2.5 s of quiet or the next fn press. No double-tap on fn:
///                   tapping fn opens macOS's Emoji picker, and an app can't stop that.
///   left ctrl+opt   hold = agent,   double-tap = hands-free agent
/// Needs Accessibility permission for the global monitors.
final class Hotkeys {
    var onStart: (Mode) -> Void = { _ in }
    var onStop: (Mode) -> Void = { _ in }
    var onCancel: (Mode) -> Void = { _ in }

    private enum State {
        case idle
        case holding(Date)
        case pendingTap          // short tap: waiting to see if a second tap follows
        case armingHandsFree     // second tap is down
        case handsFree
        case stoppingHandsFree   // the stop tap is down
    }

    private final class Trigger {
        let mode: Mode
        var state: State = .idle
        var isDown = false
        var tapTimer: Timer?
        let doubleTap: Bool
        init(_ mode: Mode, doubleTap: Bool) { self.mode = mode; self.doubleTap = doubleTap }
    }

    private let fn = Trigger(.dictate, doubleTap: false)
    private let ctrlOpt = Trigger(.agent, doubleTap: true)
    /// Shift is down: locks an fn recording.
    private var lockDown = false
    private var monitors: [Any] = []
    private var resyncTimer: Timer?
    /// The real modifier state, for the resync timer. Swappable so tests can simulate keys.
    nonisolated(unsafe) static var liveFlags: () -> NSEvent.ModifierFlags = {
        NSEvent.ModifierFlags(rawValue: UInt(CGEventSource.flagsState(.combinedSessionState).rawValue))
    }

    /// Last real key press or click anywhere (not modifiers alone).
    private(set) var lastInput = Date.distantPast

    private static let holdThreshold: TimeInterval = 0.3
    private static let doubleTapWindow: TimeInterval = 0.35

    // Device-dependent modifier bits (IOLLEvent.h)
    private static let leftCtrl: UInt = 0x0000_0001
    private static let leftOpt: UInt = 0x0000_0020

    static func isUserKey(_ tag: Int64?) -> Bool { tag != Paster.eventTag }

    // During Copy, ordinary typing cancels an edit but a shortcut or click
    // may also indicate that the next pasteboard write belongs to the user.
    var duringCopy: ((_ possibleCopy: Bool) -> Void)?

    func keyDown(tag: Int64?, shortcut: Bool = false) {
        guard Self.isUserKey(tag) else { return }
        duringCopy?(shortcut)
        lastInput = Date()
        otherKeyPressed()
    }

    func handleKey(_ event: NSEvent) {
        keyDown(tag: event.cgEvent?.getIntegerValueField(.eventSourceUserData),
                shortcut: !event.modifierFlags.intersection([.command, .control]).isEmpty)
    }

    func mouseDown() {
        duringCopy?(true)
        lastInput = Date()
    }

    func start() {
        let flags: (NSEvent) -> Void = { [weak self] e in self?.flagsChanged(e) }
        let keys: (NSEvent) -> Void = { [weak self] in self?.handleKey($0) }
        // Clicks move the cursor, so they count as input for spacing back-to-back dictations.
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.mouseDown()
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keys) as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { flags($0); return $0 } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { keys($0); return $0 } as Any)
    }

    func flagsChanged(_ e: NSEvent) {
        apply(e.modifierFlags)
    }

    func apply(_ f: NSEvent.ModifierFlags) {
        let raw = f.rawValue
        let fnDown = f.contains(.function)
            && !f.contains(.command) && !f.contains(.control) && !f.contains(.option)
        lockDown = f.contains(.shift)
        let ctrlOptDown = raw & Self.leftCtrl != 0 && raw & Self.leftOpt != 0
            && f.contains(.control) && f.contains(.option)
            && !f.contains(.command) && !f.contains(.shift)
        update(fn, down: fnDown)
        // Shift added while fn is held: lock the recording that's already running.
        if lockDown, case .holding = fn.state { fn.state = .armingHandsFree }
        update(ctrlOpt, down: ctrlOptDown)
        syncResyncTimer()
    }

    /// While a key is (or might be) held, re-read the real modifier state twice a second.
    /// The global monitor can miss a key-up (secure input, app switches); without this the
    /// mic would stay open until the next modifier event.
    private func syncResyncTimer() {
        let active = [fn, ctrlOpt].contains { t in
            if case .idle = t.state { return t.isDown }
            return true
        }
        if active, resyncTimer == nil {
            resyncTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.apply(Hotkeys.liveFlags())
            }
        } else if !active {
            resyncTimer?.invalidate()
            resyncTimer = nil
        }
    }

    /// A real shortcut (fn+arrow, ctrl+opt+key) is not a dictation: drop a hold in progress.
    private func otherKeyPressed() {
        for t in [fn, ctrlOpt] {
            switch t.state {
            case .holding, .pendingTap, .armingHandsFree:
                t.tapTimer?.invalidate()
                t.state = .idle
                onCancel(t.mode)
            default:
                break
            }
        }
    }

    private func update(_ t: Trigger, down: Bool) {
        guard down != t.isDown else { return }
        t.isDown = down
        if down { pressed(t) } else { released(t) }
    }

    private func pressed(_ t: Trigger) {
        switch t.state {
        case .idle:
            // fn+Shift pressed together starts already locked.
            t.state = (t === fn && lockDown) ? .armingHandsFree : .holding(Date())
            onStart(t.mode)
        case .pendingTap:
            t.tapTimer?.invalidate()
            t.state = .armingHandsFree // recording from the first tap keeps going
        case .handsFree:
            t.state = .stoppingHandsFree
            onStop(t.mode)
        default:
            break
        }
    }

    private func released(_ t: Trigger) {
        switch t.state {
        case .holding(let start):
            if Date().timeIntervalSince(start) >= Self.holdThreshold {
                t.state = .idle
                onStop(t.mode)
            } else if !t.doubleTap {
                t.state = .idle
                onCancel(t.mode)
            } else {
                t.state = .pendingTap
                t.tapTimer = Timer.scheduledTimer(withTimeInterval: Self.doubleTapWindow, repeats: false) { [weak self] _ in
                    guard case .pendingTap = t.state else { return }
                    t.state = .idle
                    self?.onCancel(t.mode)
                }
            }
        case .armingHandsFree:
            t.state = .handsFree
        case .stoppingHandsFree:
            t.state = .idle
        default:
            break
        }
    }

    func isHandsFree(_ mode: Mode) -> Bool {
        if case .handsFree = (mode == .dictate ? fn : ctrlOpt).state { return true }
        return false
    }

    /// The app ended a hands-free recording itself (silence): the next tap starts fresh.
    func endHandsFree(_ mode: Mode) {
        let t = mode == .dictate ? fn : ctrlOpt
        if case .handsFree = t.state { t.state = .idle }
    }

    /// Called by the app when it refuses a start (already busy), so the trigger doesn't get stuck.
    func reset(_ mode: Mode) {
        let t = mode == .dictate ? fn : ctrlOpt
        t.tapTimer?.invalidate()
        t.state = .idle
    }
}
