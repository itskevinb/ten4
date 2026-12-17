import AppKit

struct Target<Element: Equatable> {
    var pid: pid_t?
    var window: Element?
    var control: Element?

    func confirmedWindow(_ other: Self) -> Bool {
        pid != nil && pid == other.pid && window != nil && window == other.window &&
            (control == nil || control == other.control)
    }

    func matches(_ other: Self, isText: (Element) -> Bool = { _ in true }) -> Bool {
        if let pid, let current = other.pid, pid != current { return false }
        if let window, let current = other.window, window != current { return false }
        if let control, let current = other.control, control != current, isText(control), isText(current) { return false }
        return true
    }
}

struct ElementID: Equatable {
    let element: AXUIElement
    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }

    var liveTextField: Bool {
        guard let role = attribute(kAXRoleAttribute) as? String else { return false }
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

extension Target where Element == ElementID {
    static func current(_ pid: pid_t?) -> Self {
        guard let pid else { return Self() }
        let app = ElementID(element: AXUIElementCreateApplication(pid))
        // One bounded AX round trip, with independent fallbacks for unsupported attributes.
        AXUIElementSetMessagingTimeout(app.element, 0.15)
        let keys = [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(app.element, keys, [], &values) == .success,
              let results = values as? [AnyObject], results.count == 2 else { return Self(pid: pid) }
        return Self(pid: pid, window: ElementID.identify(results[0]), control: ElementID.identify(results[1]))
    }
}
