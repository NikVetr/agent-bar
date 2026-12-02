import AppKit
import ApplicationServices

/// Main-thread observations decide when to fit. Slow replies from another app run on a serial queue.
final class WindowPlacement {
    private struct Observation: Equatable {
        let pid: pid_t
        let id: Int
        let frame, area: CGRect
    }
    private let worker = DispatchQueue(label: "AgentBar.window-placement", qos: .userInitiated)
    private var previous: Observation?
    private var pending: Operation?
    var enabled = false

    static func requestAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    func reset() {
        previous = nil
        pending?.cancel()
        pending = nil
    }

    func observe(pid: pid_t, id: Int, frame: CGRect, available: CGRect, overlapsBar: Bool) {
        if NSEvent.pressedMouseButtons != 0 { reset(); return }
        let current = Observation(pid: pid, id: id, frame: frame, area: available)
        guard current != previous else { return }
        previous = current
        pending?.cancel()
        guard overlapsBar else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled else { return }
            Self.fit(current, focused: front, operation: operation)
        }
        pending = operation
        worker.async { operation.start() }
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func read<T>(_ window: AXUIElement, _ attribute: String, _ type: AXValueType, into result: inout T) -> Bool {
        guard let v = value(window, attribute), CFGetTypeID(v) == AXValueGetTypeID() else { return false }
        return withUnsafeMutablePointer(to: &result) { AXValueGetValue(v as! AXValue, type, $0) }
    }

    private static func fit(_ current: Observation, focused: Bool, operation: Operation) {
        func interrupted() -> Bool {
            operation.isCancelled || CGEventSource.buttonState(.combinedSessionState, button: .left)
        }
        let app = AXUIElementCreateApplication(current.pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let obj = value(app, focused ? kAXFocusedWindowAttribute : kAXMainWindowAttribute),
              CFGetTypeID(obj) == AXUIElementGetTypeID(), !interrupted() else { return }
        let win = obj as! AXUIElement
        AXUIElementSetMessagingTimeout(win, 0.25)
        guard value(win, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              value(win, "AXFullScreen") as? Bool == false,
              value(win, kAXMinimizedAttribute) as? Bool == false else { return }
        var point = CGPoint.zero, size = CGSize.zero, movable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(win, kAXPositionAttribute as CFString, &movable) == .success, movable.boolValue,
              read(win, kAXPositionAttribute, .cgPoint, into: &point),
              read(win, kAXSizeAttribute, .cgSize, into: &size),
              abs(point.x-current.frame.minX) <= 1, abs(point.y-current.frame.minY) <= 1,
              abs(size.width-current.frame.width) <= 1, abs(size.height-current.frame.height) <= 1,
              !interrupted() else { return }
        let area = current.area, original = size
        var requested = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        let resize = requested != original
        func restore() {
            guard resize, !interrupted() else { return }
            var previousSize = original
            AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &previousSize)!)
        }
        if resize {
            guard AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &requested)!) == .success else { return }
            guard read(win, kAXSizeAttribute, .cgSize, into: &size), size.width <= area.width+1, size.height <= area.height+1 else {
                restore()
                return
            }
        }
        guard !interrupted() else { return }
        point.x = max(area.minX, min(point.x, area.maxX-size.width))
        point.y = max(area.minY, min(point.y, area.maxY-size.height))
        if AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &point)!) != .success { restore() }
    }
}
