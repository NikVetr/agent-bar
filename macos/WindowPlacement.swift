import AppKit
import ApplicationServices

/// Keep ordinary front windows below the row, using the exact window whose bounds we inspected.
final class WindowPlacement {
    private var attempted: (id: Int, frame: CGRect, area: CGRect)?
    var enabled = false

    static func requestAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    private func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private func read<T>(_ window: AXUIElement, _ attribute: String, _ type: AXValueType, into result: inout T) -> Bool {
        guard let v = value(window, attribute), CFGetTypeID(v) == AXValueGetTypeID() else { return false }
        return withUnsafeMutablePointer(to: &result) { AXValueGetValue(v as! AXValue, type, $0) }
    }

    func reset() { attempted = nil }

    func fit(pid: pid_t, id: Int, frame: CGRect, desktop: CGRect) {
        guard enabled, !desktop.intersection(frame).isEmpty,
              NSEvent.pressedMouseButtons == 0, AXIsProcessTrusted() else { return }
        if let last = attempted, last.id == id && last.frame == frame && last.area == desktop { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let isActive = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        guard let obj = value(app, isActive ? kAXFocusedWindowAttribute : kAXMainWindowAttribute), CFGetTypeID(obj) == AXUIElementGetTypeID() else { return }
        let win = obj as! AXUIElement
        AXUIElementSetMessagingTimeout(win, 0.25)
        guard value(win, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              value(win, "AXFullScreen") as? Bool == false,
              value(win, kAXMinimizedAttribute) as? Bool == false else { return }
        var point = CGPoint.zero, size = CGSize.zero
        guard read(win, kAXPositionAttribute, .cgPoint, into: &point),
              read(win, kAXSizeAttribute, .cgSize, into: &size),
              abs(point.x - frame.minX) <= 1, abs(point.y - frame.minY) <= 1,
              abs(size.width - frame.width) <= 1, abs(size.height - frame.height) <= 1 else { return }
        attempted = (id, frame, desktop)
        let previous = size
        var movable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(win, kAXPositionAttribute as CFString, &movable) == .success,
              movable.boolValue else { return }
        size = CGSize(width: min(size.width, desktop.width), height: min(size.height, desktop.height))
        if size != previous {
            guard AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!) == .success else { return }
        }
        point.x = min(max(point.x, desktop.minX), desktop.maxX - size.width)
        point.y = min(max(point.y, desktop.minY), desktop.maxY - size.height)
        if AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &point)!) != .success,
           size != previous {
            var restore = previous
            AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &restore)!)
        }
    }
}
