import AppKit

struct Target<Element: Equatable> {
    var pid: pid_t?
    var window: Element?
    var control: Element?
    var controlUnavailable = false
    var workspacePID: pid_t?
    // Set only after validating embedding, AX ownership and both observations.
    var helperBundleID: String?
    var fromWorkspace = false
    var overlaysOnly = false

    func confirmedWindow(_ other: Self) -> Bool {
        matches(other) && window != nil
    }

    func recordingProfile(_ config: Config) -> Profile? {
        appIdentified ? config.profile(bundleID) : nil
    }

    // Only the process owning the checked AX field may receive the key.
    var destinationPID: pid_t? { identified ? pid : nil }
    var identified: Bool { appIdentified && (window != nil || windowNumber != nil) }
    var appIdentified: Bool {
        guard let pid, pid > 0, let bundleID, !bundleID.isEmpty else { return false }
        if let workspacePID, workspacePID != pid {
            guard workspacePID > 0, helperBundleID != nil, window != nil, control != nil else { return false }
        } else if helperBundleID != nil { return false }
        return !controlUnavailable && !overlaysOnly && !fromWorkspace
    }

    func matches(_ other: Self) -> Bool {
        identified && other.identified && pid == other.pid && bundleID == other.bundleID &&
            workspacePID == other.workspacePID && helperBundleID == other.helperBundleID &&
            window == other.window &&
            windowNumber == other.windowNumber && control == other.control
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

    /// True too when Accessibility can't say, for example after a timeout.
    var maybeWebTerminal: Bool {
        var classes: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, "AXDOMClassList" as CFString, &classes)
        return Self.maybeWebTerminal(error, classes)
    }

    /// xterm.js, the terminal in VS Code and most web apps, marks its input field with this class.
    /// Chromium and WebKit pass class names on to Accessibility. Other fields don't have the attribute.
    static func maybeWebTerminal(_ error: AXError, _ classes: CFTypeRef?) -> Bool {
        switch error {
        case .success: return (classes as? [String])?.contains("xterm-helper-textarea") == true
        case .attributeUnsupported, .noValue: return false
        default: return true
        }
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
        var bundleURL: URL?

        func embedded(in host: App) -> Bool {
            guard let root = host.bundleURL, let nested = bundleURL,
                  root.pathExtension == "app", nested.pathExtension == "app" else { return false }
            return nested.path.hasPrefix(root.path + "/Contents/")
        }

        var systemOverlay: Bool {
            bundleID == "com.apple.notificationcenterui" || bundleID == "com.apple.loginwindow" ||
                name?.lowercased() == "loginwindow"
        }

        static func info(_ app: NSRunningApplication) -> App {
            App(pid: app.processIdentifier, name: app.localizedName, bundleID: app.bundleIdentifier,
                bundleURL: app.bundleURL?.resolvingSymlinksInPath())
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

    var owner: (ElementID) -> pid_t? = { element in
        var pid: pid_t = 0
        return AXUIElementGetPid(element.element, &pid) == .success ? pid : nil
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
        var (status, focused) = accessibility()
        // One additional bounded read for a transient AX timeout. Never
        // retry away a conflicting panel, disabled access or a workspace switch.
        if status == .cannotComplete, focused == nil, let first = frontmost() {
            (status, focused) = accessibility()
            guard let last = frontmost(), last.pid == first.pid, last.bundleID == first.bundleID else {
                return (nil, Focus(controlUnavailable: true))
            }
        }
        let ax = status == .success && focused?.systemOverlay == false ? focused : nil
        let reported = workspace()
        let front = usable(reported)
        guard let app = ax ?? front else {
            let both = status == .success && focused?.systemOverlay == true && reported?.systemOverlay == true
            return (nil, Focus(overlaysOnly: both))
        }

        // The workspace must corroborate a switch while the recorder started.
        if let before, let front, before.pid != front.pid || before.bundleID != front.bundleID {
            var original = inspect(before.pid, workspacePID: before.pid, fromWorkspace: true)
            original.bundleID = before.bundleID
            original.controlUnavailable = true
            return (before.name, original)
        }
        var result = inspect(app.pid, workspacePID: front?.pid, fromWorkspace: ax == nil)
        // A workspace-only reading cannot distinguish a hidden document from
        // the panel above it. AX may lack a field, but must identify the app.
        guard let front, let ax, ax.pid != getpid(), let id = front.bundleID, !id.isEmpty,
              let axID = ax.bundleID, !axID.isEmpty else { return (app.name, result) }
        if front.pid != ax.pid {
            // A stable PID pair or a shared name is insufficient. Require a
            // nested helper and independent agreement about its AX elements.
            guard ax.embedded(in: front), let window = result.window, let field = result.control,
                  let reported = attributes(AXUIElementCreateApplication(front.pid)), reported.count == 2,
                  ElementID.identify(reported[0]) == window, ElementID.identify(reported[1]) == field
            else { return (nil, result) }
            result.helperBundleID = axID
        } else if axID != id { return (nil, result) }
        result.bundleID = id
        return (front.name, result)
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
        target.controlUnavailable = unavailable ||
            [target.window, control].compactMap { $0 }.contains { owner($0) != pid }
        return target
    }
}
