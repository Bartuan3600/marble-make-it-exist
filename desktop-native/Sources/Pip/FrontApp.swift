import AppKit
import ApplicationServices

/// What the pill needs to know about the app in front to place the pill: which screen its window is
/// on, whether that window is full screen, and where the person is typing.
enum FrontApp {
    struct Window {
        var screen: NSScreen
        /// The window reaches the screen's bottom edge over its whole width (full screen):
        /// the Dock is not there, so the pill sits on the real edge.
        var coversBottomEdge: Bool
    }

    /// The front app's front window. The window list gives owner and bounds without any
    /// permission; titles are not read.
    static func window() -> Window? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for window in windows {   // front to back
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.width > 40, bounds.height > 40 else { continue }
            let frame = flipped(bounds, primary: primary)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }) else {
                continue
            }
            let covers = frame.minY <= screen.frame.minY + 1 && frame.minX <= screen.frame.minX + 1
                && frame.maxX >= screen.frame.maxX - 1
            return Window(screen: screen, coversBottomEdge: covers)
        }
        return nil
    }

    /// Where an app's front window is, in AppKit screen coordinates. Needs no permission.
    static func windowFrame(of pid: pid_t) -> CGRect? {
        guard let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid
            && window[kCGWindowLayer as String] as? Int == 0 {
            guard let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.width > 300, bounds.height > 200 else { continue }
            return flipped(bounds, primary: primary)
        }
        return nil
    }

    /// nil without Accessibility, or when the app does not answer in time.
    static func focusedWindowTitle(of pid: pid_t) -> String? {
        guard canReadFocus else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var window: CFTypeRef?, title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
              AXUIElementCopyAttributeValue(unsafeDowncast(window, to: AXUIElement.self), kAXTitleAttribute as CFString,
                                            &title) == .success else { return nil }
        return title as? String
    }

    /// True when macOS lets this app use Accessibility. Never prompts.
    static var canReadFocus: Bool { AXIsProcessTrusted() }

    /// The frame of the control that has the keyboard, in AppKit screen coordinates.
    /// Only its position and size are read, never its text.
    static func focusedControlFrame() -> CGRect? {
        guard canReadFocus, let primary = NSScreen.screens.first else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)   // a busy app must not hold the pill back
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = axValue(of: element, kAXPositionAttribute), AXValueGetValue(position, .cgPoint, &origin),
              let extent = axValue(of: element, kAXSizeAttribute), AXValueGetValue(extent, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return flipped(CGRect(origin: origin, size: size), primary: primary)
    }

    private static func axValue(of element: AXUIElement, _ attribute: String) -> AXValue? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(raw, to: AXValue.self)
    }

    /// Quartz and Accessibility rectangles have their origin at the top-left of the primary
    /// screen; AppKit's is at its bottom-left.
    private static func flipped(_ rect: CGRect, primary: NSScreen) -> CGRect {
        CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}
