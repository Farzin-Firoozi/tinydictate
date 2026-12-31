import AppKit
import ApplicationServices

/// Finds where the user is typing, through the Accessibility API. Slow apps can block, so call it off the main thread.
enum Caret {
    enum Source: String { case cursor, field, window, none }

    /// Electron and Chrome only describe their pages after being asked.
    static func prepare(pid: pid_t) {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// The rectangle uses top-left screen coordinates.
    static func locate(pid: pid_t) -> (CGRect, Source) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        if let field = element(app, kAXFocusedUIElementAttribute) {
            AXUIElementSetMessagingTimeout(field, 0.3)
            let frame = self.frame(field)
            if let r = cursor(field), frame == nil || frame!.insetBy(dx: -20, dy: -20).intersects(r) { return (r, .cursor) }
            let role = value(field, kAXRoleAttribute) as? String
            if let frame, frame.height > 0, [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) {
                return (frame, .field)
            }
        }
        if let window = element(app, kAXFocusedWindowAttribute), let frame = frame(window) { return (frame, .window) }
        return (.zero, .none)
    }

    private static func cursor(_ field: AXUIElement) -> CGRect? {
        if let v = value(field, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() {
            var range = CFRange()
            AXValueGetValue(v as! AXValue, .cfRange, &range)
            let end = range.location + range.length
            // Many apps give no rectangle for an empty range, so also try the character before the cursor.
            for (start, length) in [(end, 0), (end - 1, 1)] where start >= 0 {
                var r = CFRange(location: start, length: length)
                if let arg = AXValueCreate(.cfRange, &r),
                   let rect = bounds(field, kAXBoundsForRangeParameterizedAttribute, arg) {
                    return CGRect(x: length == 0 ? rect.minX : rect.maxX, y: rect.minY, width: 1, height: rect.height)
                }
            }
        }
        if let marker = value(field, "AXSelectedTextMarkerRange"),
           let rect = bounds(field, "AXBoundsForTextMarkerRange", marker) {
            return CGRect(x: rect.maxX, y: rect.minY, width: 1, height: rect.height)
        }
        return nil
    }

    private static func bounds(_ e: AXUIElement, _ name: String, _ arg: CFTypeRef) -> CGRect? {
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(e, name as CFString, arg, &out) == .success,
              let out, CFGetTypeID(out) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(out as! AXValue, .cgRect, &r), r.height > 4, r.height < 200 else { return nil }
        return r
    }

    private static func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &out) == .success ? out : nil
    }

    private static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = value(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = value(e, kAXPositionAttribute), let s = value(e, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &origin)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }
}
