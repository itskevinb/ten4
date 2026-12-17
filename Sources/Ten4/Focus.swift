import AppKit

struct Target<Element: Equatable> {
    var pid: pid_t?
    var window: Element?
    var control: Element?

    func matches(_ other: Self) -> Bool {
        if let pid, let current = other.pid, pid != current { return false }
        if let window, let current = other.window, window != current { return false }
        if let control, let current = other.control, control != current { return false }
        return true
    }
}

struct ElementID: Equatable {
    let element: AXUIElement
    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }

    func attribute(_ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    func child(_ name: String) -> Self? {
        guard let value = attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let child = value as! AXUIElement
        AXUIElementSetMessagingTimeout(child, 0.05)
        return Self(element: child)
    }
}

typealias Focus = Target<ElementID>

extension Target where Element == ElementID {
    static func current(_ pid: pid_t?) -> Self {
        guard let pid else { return Self() }
        let app = ElementID(element: AXUIElementCreateApplication(pid))
        AXUIElementSetMessagingTimeout(app.element, 0.05)
        let window = app.child(kAXFocusedWindowAttribute)
        let control = app.child(kAXFocusedUIElementAttribute)
        return Self(pid: pid, window: window, control: control)
    }
}
