import AppKit
import Carbon
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Takes one picture of the window in front, if nothing speaks against it. The picture only exists in memory.
/// Everything that asks macOS something can be replaced in tests.
struct WindowPicture {
    struct Window: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect

        func fits(_ other: CGRect, _ owner: pid_t) -> Bool {
            pid == owner && abs(frame.minX - other.minX) < 1 && abs(frame.minY - other.minY) < 1 &&
                abs(frame.width - other.width) < 1 && abs(frame.height - other.height) < 1
        }
    }
    typealias Problem = ScreenQuestion.Problem

    /// Never prompts.
    var allowed: () -> Bool = { CGPreflightScreenCaptureAccess() }
    /// Opens macOS's own prompt the first time. Only the menu calls it.
    var request: () -> Bool = { CGRequestScreenCaptureAccess() }
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    var secureField: (ElementID) -> Bool? = { field in
        func read(_ name: String) -> (AXError, CFTypeRef?) {
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(field.element, name as CFString, &value)
            return (error, value)
        }
        return secure(role: read(kAXRoleAttribute), subrole: read(kAXSubroleAttribute))
    }
    /// What kind of window it is. nil if Accessibility can't say.
    var subrole: (ElementID) -> String? = { $0.attribute(kAXSubroleAttribute) as? String }
    var frame: (ElementID) -> CGRect? = { window in
        var origin = CGPoint.zero, size = CGSize.zero
        guard let position = window.attribute(kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let extent = window.attribute(kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
    /// Every window on screen, without names or contents.
    var windows: () -> [Window] = {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard let id = window[kCGWindowNumber as String] as? CGWindowID, let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return Window(id: id, pid: pid, frame: frame)
        }
    }
    /// The second argument says whether windows attached to this one are in the picture. The third is the last look,
    /// right before the picture is taken. No picture if it says no.
    var capture: (Window, Bool, @escaping () async -> Bool) async throws -> CGImage? = Self.shoot
    var timeout: TimeInterval = 10

    /// True for a password field. nil if Accessibility can't say, for example after a timeout or for a field of unknown kind.
    static func secure(role: (AXError, CFTypeRef?), subrole: (AXError, CFTypeRef?)) -> Bool? {
        func known(_ value: (AXError, CFTypeRef?)) -> String? {
            guard value.0 == .success, let name = value.1 as? String, name != kAXUnknownRole,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return name
        }
        if known(subrole) == kAXSecureTextFieldSubrole { return true }
        // Most fields have no subrole. Their role has to say what they are.
        let plain = subrole.0 == .attributeUnsupported || subrole.0 == .noValue
        return known(role) != nil && (plain || known(subrole) != nil) ? false : nil
    }

    // MARK: Checks

    /// The one window the question is about, or why there must be no picture of it.
    private func find(_ target: Focus, name: String, blocked: [String], now: Focus) throws -> Window {
        // Without a name the notice can't say which app it is, and a name on the list can't be compared.
        let title = Self.entry(name)
        guard !title.isEmpty, let element = target.window else { throw Problem.window }
        guard target.confirmedWindow(now) else { throw Problem.moved }
        let apps = [target.bundleID, target.helperBundleID].compactMap { $0?.lowercased() }
        // An entry also covers the identifiers under it, such as an app's helpers.
        let listed = blocked.map(Self.entry).contains { entry in
            !entry.isEmpty && (entry == title || apps.contains { $0 == entry || $0.hasPrefix(entry + ".") })
        }
        guard !listed else { throw Problem.blocked(name) }
        guard !secureInput() else { throw Problem.secureInput }
        guard let control = target.control, let secure = secureField(control) else { throw Problem.field(name) }
        guard !secure else { throw Problem.password }
        guard let frame = frame(element), let pid = target.pid else { throw Problem.window }
        let found = windows().filter { $0.fits(frame, pid) }
        guard found.count == 1 else { throw Problem.window }
        return found[0]
    }

    /// "com.example.*" and "com.example." → "com.example". App names can hold invisible marks.
    private static func entry(_ text: String) -> String {
        var text = String(text.unicodeScalars.filter { $0.properties.generalCategory != .format })
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while let last = text.last, "*.".contains(last) { text.removeLast() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The picture as JPEG. Checks everything before it is announced, right before it is taken, and before it is used.
    /// `now` gives the focus and the blocked apps of that moment, or throws if there must be no picture any more.
    /// `name` is what macOS calls the app. Empty if it doesn't say.
    func take(_ job: Claude.Job, target: Focus, name: String, now: @escaping @MainActor () throws -> (focus: Focus, blocked: [String]),
              announce: @escaping @MainActor () -> Void) async throws -> Data {
        let check = { @MainActor @Sendable () throws -> Window in
            try job.check()
            let live = try now(), window = try find(target, name: name, blocked: live.blocked, now: live.focus)
            try job.check()
            return window
        }
        let (window, attached) = try await MainActor.run {
            guard allowed() else { throw Problem.permission }
            let window = try check()
            let attached = target.window.flatMap(subrole) == kAXStandardWindowSubrole
            announce()
            return (window, attached)
        }
        let image: CGImage?
        do {
            image = try await Self.first(job, within: timeout) { waiting in
                try await capture(window, attached) {
                    guard waiting() else { return false }
                    let same = await (try? check()) == window
                    return same && waiting()
                }
            }
        } catch let problem as Problem { throw problem } catch {
            try job.check()
            throw Problem.capture
        }
        guard try await check() == window else { throw Problem.moved }
        guard let image else { throw Problem.capture }
        guard !Self.blank(image) else { throw Problem.blank }
        guard let data = Self.encode(image) else { throw Problem.capture }
        try job.check()
        return data
    }

    /// The first of a result, an error, the time limit and a stop. Whatever comes later is dropped.
    private static func first<T>(_ job: Claude.Job, within seconds: TimeInterval,
                                 _ work: @escaping (_ waiting: @escaping () -> Bool) async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let result = ChildResult(continuation)
            job.onCancel { result.resume(throwing: Ten4Error.claude("cancelled")) }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak result] in result?.resume(throwing: Problem.timeout) }
            Task {
                do { result.resume(returning: try await work { !result.finished }) } catch { result.resume(throwing: error) }
            }
        }
    }

    // MARK: Taking the picture

    private static func shoot(_ window: Window, attached: Bool, ready: @escaping () async -> Bool) async throws -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let found = content.windows.filter { $0.windowID == window.id && $0.owningApplication?.processID == window.pid }
            guard found.count == 1 else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: found[0])
            let options = options(filter.contentRect.size, scale: CGFloat(filter.pointPixelScale), attached: attached)
            guard await ready() else { return nil }
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: options)
        } catch let error as SCStreamError where error.code == .userDeclined { throw Problem.permission }
    }

    /// With attached windows on, which is macOS's default, the picture of a dialog is its whole parent window shrunk to the
    /// dialog's size. So they are only on for a standard window. Anything else is pictured alone.
    static func options(_ points: CGSize, scale: CGFloat, attached: Bool) -> SCStreamConfiguration {
        let options = SCStreamConfiguration()
        (options.width, options.height) = size(points, scale: scale)
        options.showsCursor = false
        options.ignoreShadowsSingleWindow = true
        options.captureResolution = .best
        if #available(macOS 14.2, *) { options.includeChildWindows = attached }
        return options
    }

    static let longEdge = 1568

    /// Pixels for a window of this many points, with a long edge of at most `longEdge`.
    static func size(_ points: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        let width = points.width * scale, height = points.height * scale
        let shrink = min(1, CGFloat(longEdge) / max(width, height, 1))
        return (max(1, Int((width * shrink).rounded())), max(1, Int((height * shrink).rounded())))
    }

    /// Every pixel is the same, as for a window that macOS refuses to show.
    static func blank(_ image: CGImage) -> Bool {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return true }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return true }
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt32.self), count: width * height)
        return pixels.allSatisfy { $0 == pixels[0] }
    }

    static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        // This option would enlarge a smaller picture.
        CGImageDestinationAddImage(file, image, [kCGImageDestinationImageMaxPixelSize: min(longEdge, max(image.width, image.height)),
                                                 kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
