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
        var subrole: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(field.element, kAXSubroleAttribute as CFString, &subrole)
        return secure(error, subrole)
    }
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
    /// The second argument is the last look, right before the picture is taken. No picture if it says no.
    var capture: (Window, @escaping () async -> Bool) async throws -> CGImage? = Self.shoot
    var timeout: TimeInterval = 10

    /// True for a password field. nil if Accessibility can't say, for example after a timeout.
    static func secure(_ error: AXError, _ subrole: CFTypeRef?) -> Bool? {
        switch error {
        case .success: return (subrole as? String).map { $0 == kAXSecureTextFieldSubrole }
        case .attributeUnsupported, .noValue: return false
        default: return nil
        }
    }

    // MARK: Checks

    /// The one window the question is about, or why there must be no picture of it.
    private func find(_ target: Focus, name: String, blocked: [String], now: Focus) throws -> Window {
        guard let element = target.window else { throw Problem.window }
        guard target.confirmedWindow(now) else { throw Problem.moved }
        let apps = [target.bundleID, target.helperBundleID].compactMap { $0?.lowercased() }
        let list = blocked.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        // An entry also covers the identifiers under it, such as an app's helpers.
        guard !apps.contains(where: { app in list.contains { app == $0 || app.hasPrefix($0 + ".") } }) else { throw Problem.blocked(name) }
        guard !secureInput() else { throw Problem.secureInput }
        guard let control = target.control, let secure = secureField(control) else { throw Problem.field }
        guard !secure else { throw Problem.password }
        guard let frame = frame(element), let pid = target.pid else { throw Problem.window }
        let found = windows().filter { $0.fits(frame, pid) }
        guard found.count == 1 else { throw Problem.window }
        return found[0]
    }

    /// The picture as JPEG. Checks everything before it is announced, right before it is taken, and before it is used.
    func take(_ job: Claude.Job, target: Focus, name: String, blocked: [String], focus: @escaping @MainActor () -> Focus,
              announce: @escaping @MainActor () -> Void) async throws -> Data {
        let check = { @MainActor @Sendable () throws -> Window in
            try job.check()
            let window = try find(target, name: name, blocked: blocked, now: focus())
            try job.check()
            return window
        }
        let window = try await MainActor.run {
            guard allowed() else { throw Problem.permission }
            let window = try check()
            announce()
            return window
        }
        let image: CGImage?
        do {
            image = try await Self.first(job, within: timeout) { waiting in
                try await capture(window) {
                    guard waiting() else { return false }
                    return await (try? check()) == window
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

    private static func shoot(_ window: Window, ready: @escaping () async -> Bool) async throws -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let found = content.windows.filter { $0.windowID == window.id && $0.owningApplication?.processID == window.pid }
            guard found.count == 1 else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: found[0])
            let options = SCStreamConfiguration()
            (options.width, options.height) = size(filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
            options.showsCursor = false
            options.ignoreShadowsSingleWindow = true
            options.captureResolution = .best
            // A dialog attached to the window belongs to the picture.
            if #available(macOS 14.2, *) { options.includeChildWindows = true }
            guard await ready() else { return nil }
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: options)
        } catch let error as SCStreamError where error.code == .userDeclined { throw Problem.permission }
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
