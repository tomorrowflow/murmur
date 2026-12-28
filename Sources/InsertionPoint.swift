import AppKit
import ApplicationServices

/// Where text typed now would appear, in AppKit screen coordinates (bottom-left origin).
///
/// Apps report this in different ways, so each source is tried in turn and a rect is
/// only used when it is plausible. Web views (Safari, Chromium) often answer a
/// character-range query at the end of the text with an empty rect at (0, 0) instead
/// of an error; trusting that put the indicator in a screen corner.
enum InsertionPoint {
    enum Source: String {
        case caret = "text cursor"
        case textMarker = "text cursor (web)"
        case inputField = "input field"
        case window = "window"
        case none = "screen (nothing reported)"
    }

    static func locate(fallbackWindow: AXUIElement?) -> (point: NSPoint?, source: Source) {
        if let element = AXSafe.focusedElement() {
            if let rect = caretRect(element) { return (below(rect), .caret) }
            if let rect = textMarkerRect(element) { return (below(rect), .textMarker) }
            if let rect = inputFieldRect(element) {
                return (NSPoint(x: rect.minX + min(rect.width / 2, 160), y: rect.minY - 8), .inputField)
            }
        }
        if let frame = fallbackWindow.flatMap(screenFrame(of:)) {
            return (NSPoint(x: frame.midX, y: frame.minY + 60), .window)
        }
        return (nil, .none)
    }

    /// Bounds of the selection, or of the character next to the cursor. At the end of the
    /// text there is no character after the cursor, so the one before it is measured.
    private static func caretRect(_ element: AXUIElement) -> CGRect? {
        guard let range = AXSafe.selectedTextRange(element) else { return nil }
        var queries = [CFRange]()
        if range.length > 0 { queries.append(range) }
        queries.append(CFRange(location: range.location, length: 1))
        if range.location > 0 { queries.append(CFRange(location: range.location - 1, length: 1)) }
        for query in queries {
            var q = query
            guard let value = AXValueCreate(.cfRange, &q) else { continue }
            if let rect = plausible(boundsFor(element, kAXBoundsForRangeParameterizedAttribute, value)) {
                return rect
            }
        }
        return nil
    }

    /// WebKit and Chromium describe web text with opaque text markers; their bounds work
    /// in fields where character ranges don't.
    private static func textMarkerRect(_ element: AXUIElement) -> CGRect? {
        var marker: AnyObject?
        guard AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &marker) == .success,
              let marker else { return nil }
        return plausible(boundsFor(element, "AXBoundsForTextMarkerRange", marker))
    }

    /// The focused field itself, when it is a text input and small enough that "below it"
    /// is near where the user is typing.
    private static func inputFieldRect(_ element: AXUIElement) -> CGRect? {
        var role: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
        guard let role = role as? String, textRoles.contains(role),
              let frame = screenFrame(of: element),
              let rect = plausible(flipped(frame)), rect.height < 400 else { return nil }
        return flipped(rect)
    }

    /// An element's frame in AppKit coordinates (bottom-left origin).
    static func screenFrame(of element: AXUIElement) -> NSRect? {
        var position = CGPoint.zero, size = CGSize.zero
        guard AXSafe.value(element, kAXPositionAttribute, .cgPoint, into: &position),
              AXSafe.value(element, kAXSizeAttribute, .cgSize, into: &size) else { return nil }
        return flipped(CGRect(origin: position, size: size))
    }

    private static func boundsFor(_ element: AXUIElement, _ attribute: String, _ parameter: AnyObject) -> CGRect? {
        var raw: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &raw) == .success
        else { return nil }
        var rect = CGRect.zero
        return AXSafe.unwrap(raw, .cgRect, into: &rect) ? rect : nil
    }

    /// An AX rect (top-left origin) that has a size and lies on a screen.
    private static func plausible(_ rect: CGRect?) -> CGRect? {
        guard let rect, rect.width > 0 || rect.height > 0, rect.origin != .zero else { return nil }
        let onScreen = NSScreen.screens.contains { flipped($0.frame).intersects(rect) }
        return onScreen ? rect : nil
    }

    /// Converts between AX (top-left of the primary screen) and AppKit (bottom-left) coordinates.
    private static func flipped(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func below(_ axRect: CGRect) -> NSPoint {
        let rect = flipped(axRect)
        return NSPoint(x: rect.midX, y: rect.minY - 8)
    }
}
