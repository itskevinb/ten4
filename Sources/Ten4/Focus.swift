import AppKit

struct Target<Element: Equatable> {
    var pid: pid_t?
    var window: Element?
    var control: Element?
    var controlUnavailable = false
    var workspacePID: pid_t?
    var fromWorkspace = false
    var overlaysOnly = false

    // Avoid comparing a workspace PID to an AX PID. Some apps report a
    // different process through each interface even without a focus change.
    func sameApp(_ other: Self) -> Bool? {
        let useWorkspace = fromWorkspace || other.fromWorkspace
        guard let original = useWorkspace ? workspacePID : pid,
              let current = useWorkspace ? other.workspacePID : other.pid else { return nil }
        return original == current
    }

    func confirmedWindow(_ other: Self) -> Bool {
        !controlUnavailable && !other.controlUnavailable && sameApp(other) == true &&
            pid == other.pid && window != nil && window == other.window &&
            (control == nil || control == other.control)
    }

    func matches(_ other: Self, isText: (Element) -> Bool = { _ in true }) -> Bool {
        if other.overlaysOnly { return false }
        let same = sameApp(other)
        if same == false { return false }
        // AX elements from different processes cannot establish a window switch.
        if let pid, let current = other.pid, pid != current { return same == true }
        if let window, let current = other.window, window != current { return false }
        if let control, let current = other.control, control != current, isText(control), isText(current) { return false }
        return true
    }
}

struct ElementID: Equatable {
    let element: AXUIElement
    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }

    static func liveTextField(_ role: String?) -> Bool {
        guard let role else { return false }
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
    }

    func attribute(_ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    static func identify(_ value: AnyObject) -> Self? {
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let child = value as! AXUIElement
        AXUIElementSetMessagingTimeout(child, 0.15)
        return Self(element: child)
    }
}

typealias Focus = Target<ElementID>

struct FocusReader {
    struct App {
        let pid: pid_t
        let name: String?
        var bundleID: String? = nil

        var systemOverlay: Bool {
            bundleID == "com.apple.notificationcenterui" || bundleID == "com.apple.loginwindow" ||
                name?.lowercased() == "loginwindow"
        }

        static func info(_ app: NSRunningApplication) -> App {
            App(pid: app.processIdentifier, name: app.localizedName, bundleID: app.bundleIdentifier)
        }
    }

    var workspace: () -> App? = { NSWorkspace.shared.frontmostApplication.map(App.info) }
    var accessibility: () -> (AXError, App?) = {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value)
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return (status, nil) }
        var pid: pid_t = 0
        let result = AXUIElementGetPid(value as! AXUIElement, &pid)
        guard result == .success, let app = NSRunningApplication(processIdentifier: pid) else { return (result, nil) }
        return (.success, App.info(app))
    }

    var attributes: (AXUIElement) -> [AnyObject]? = { app in
        AXUIElementSetMessagingTimeout(app, 0.15)
        let keys = [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(app, keys, [], &values) == .success else { return nil }
        return values as? [AnyObject]
    }

    func frontmost() -> App? { usable(workspace()) }

    private func usable(_ app: App?) -> App? {
        guard let app, app.pid != getpid(), !app.systemOverlay else { return nil }
        return app
    }

    func current(before: App? = nil) -> (String?, Focus) {
        let (status, focused) = accessibility()
        let ax = status == .success && focused?.systemOverlay == false ? focused : nil
        let reported = workspace()
        let front = usable(reported)
        guard let app = ax ?? front else {
            let both = status == .success && focused?.systemOverlay == true && reported?.systemOverlay == true
            return (nil, Focus(overlaysOnly: both))
        }

        // The workspace must corroborate a switch while the recorder started.
        if let before, before.pid != app.pid, front?.pid == app.pid {
            return (before.name, inspect(before.pid, workspacePID: before.pid, fromWorkspace: true))
        }
        return (app.name ?? (app.pid == front?.pid ? front?.name : nil),
                inspect(app.pid, workspacePID: front?.pid, fromWorkspace: ax == nil))
    }

    private func inspect(_ pid: pid_t, workspacePID: pid_t?, fromWorkspace: Bool) -> Focus {
        var target = Focus(pid: pid, workspacePID: workspacePID, fromWorkspace: fromWorkspace)
        guard let results = attributes(AXUIElementCreateApplication(pid)), results.count == 2 else { return target }
        let control = ElementID.identify(results[1])
        var error = AXError.failure
        if CFGetTypeID(results[1]) == AXValueGetTypeID() {
            _ = AXValueGetValue(results[1] as! AXValue, .axError, &error)
        }
        let unavailable = control == nil && error != .noValue && error != .attributeUnsupported
        target.window = ElementID.identify(results[0])
        target.control = control
        target.controlUnavailable = unavailable
        return target
    }
}
