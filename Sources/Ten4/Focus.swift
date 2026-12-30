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
        matches(other) && window != nil
    }

    private var helper: Bool { workspacePID != nil && workspacePID != pid }
    var destinationPID: pid_t? { workspacePID ?? pid }
    var identified: Bool {
        guard let pid, pid > 0, let bundleID, !bundleID.isEmpty else { return false }
        return !controlUnavailable && !overlaysOnly
    }

    func matches(_ other: Self) -> Bool {
        if helper || other.helper {
            guard helper && other.helper, workspacePID == other.workspacePID,
                  window != nil, control != nil, !fromWorkspace, !other.fromWorkspace,
                  bundleID != nil, bundleID == other.bundleID else { return false }
        }
        guard !overlaysOnly, !other.overlaysOnly, !controlUnavailable, !other.controlUnavailable,
              let pid, pid > 0, pid == other.pid, sameApp(other) != false,
              workspacePID == nil || other.workspacePID == nil || workspacePID == other.workspacePID,
              window == other.window, control == other.control else { return false }
        // A stable window can suffice when neither observation exposes a field.
        return window != nil || (windowNumber != nil && windowNumber == other.windowNumber)
    }

    var windowNumber: Int?
    var bundleID: String?
    var inputAtStart: Date?
    var profile: Profile?

}

struct ElementID: Equatable {
    let element: AXUIElement
    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }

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

    var windowNumber: (pid_t) -> Int? = { _ in nil }

    static func uniqueWindow(_ pid: pid_t) -> Int? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let matches = windows.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
        }
        return matches.count == 1 ? matches[0][kCGWindowNumber as String] as? Int : nil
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
        if let before, let front, before.pid != front.pid {
            var original = inspect(before.pid, workspacePID: before.pid, fromWorkspace: true)
            original.bundleID = before.bundleID
            original.controlUnavailable = true
            return (before.name, original)
        }
        var result = inspect(app.pid, workspacePID: front?.pid, fromWorkspace: ax == nil)
        result.bundleID = (front ?? app).bundleID
        if let front, front.pid != app.pid, result.window == nil || result.control == nil {
            result.controlUnavailable = true
        }
        return (front?.name ?? app.name, result)
    }

    private func inspect(_ pid: pid_t, workspacePID: pid_t?, fromWorkspace: Bool) -> Focus {
        var target = Focus(pid: pid, workspacePID: workspacePID, fromWorkspace: fromWorkspace)
        guard let results = attributes(AXUIElementCreateApplication(pid)), results.count == 2 else {
            target.windowNumber = windowNumber(pid)
            return target
        }
        let control = ElementID.identify(results[1])
        var error = AXError.failure
        if CFGetTypeID(results[1]) == AXValueGetTypeID() {
            _ = AXValueGetValue(results[1] as! AXValue, .axError, &error)
        }
        let unavailable = control == nil && error != .noValue && error != .attributeUnsupported
        target.window = ElementID.identify(results[0])
        if target.window == nil { target.windowNumber = windowNumber(pid) }
        target.control = control
        target.controlUnavailable = unavailable
        return target
    }
}
