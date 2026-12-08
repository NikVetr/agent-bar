import AppKit
import ApplicationServices

/// Fit each app's windows front to back, without waiting for other apps to answer.
final class WindowPlacement {
    struct Observation: Equatable {
        let pid: pid_t
        let id: Int
        let frame, area: CGRect
        let point: CGPoint
        let frontDocument: Bool
    }
    private struct Batch {
        let windows: [Observation]
        let operation: Operation
        let attempts: Int
    }
    private let workers: OperationQueue
    private var batches: [pid_t: Batch] = [:]
    private var checkScheduled = false
    private var observedPID: pid_t?
    private var observer: AXObserver?
    private let registration = DispatchQueue(label: "AgentBar.window-notifications", qos: .utility)
    var needsLayout: (() -> Void)?
    var enabled = false

    init(workers: OperationQueue) { self.workers = workers }

    convenience init() {
        let queue = OperationQueue()
        queue.name = "AgentBar.window-placement"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 3
        self.init(workers: queue)
    }

    static func openAccessibilitySettings() {
        let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        if NSWorkspace.shared.open(pane) { return }
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    // Observe the foreground app once per activation. Background windows and apps that
    // omit AX notifications are still covered by the regular desktop refresh.
    func watch(_ pid: pid_t?) {
        guard pid != observedPID else { return }
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observer = nil
        observedPID = pid
        guard let pid else { return }
        registration.async { [weak self] in
            guard let self else { return }
            var result: AXObserver?
            let status = AXObserverCreate(pid, { _, _, _, context in
                guard let context else { return }
                Unmanaged<WindowPlacement>.fromOpaque(context).takeUnretainedValue().scheduleCheck()
            }, &result)
            guard status == .success, let result else { return }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            let context = Unmanaged.passUnretained(self).toOpaque()
            for name in [kAXWindowCreatedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] {
                _ = AXObserverAddNotification(result, app, name as CFString, context)
            }
            DispatchQueue.main.async {
                guard self.observedPID == pid, self.observer == nil else { return }
                self.observer = result
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(result), .commonModes)
            }
        }
    }

    deinit {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
    }

    func reset() {
        for batch in batches.values { batch.operation.cancel() }
        batches.removeAll()
    }

    func observe(_ windows: [Observation]) {
        guard !windows.isEmpty, NSEvent.pressedMouseButtons == 0 else { reset(); return }
        let byApp = Dictionary(grouping: windows, by: \.pid)
        for pid in batches.keys where byApp[pid] == nil {
            batches.removeValue(forKey: pid)?.operation.cancel()
        }
        for (pid, windows) in byApp {
            let previous = batches[pid]
            var attempts = 0
            if let previous, previous.windows == windows {
                guard previous.operation.isFinished, previous.attempts < 3 else { continue }
                attempts = previous.attempts
            }
            let operation = BlockOperation()
            if let previous, !previous.operation.isFinished {
                previous.operation.cancel()
                operation.addDependency(previous.operation)
            }
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let operation else { return }
                var moved = false
                for window in windows {
                    if operation.isCancelled { break }
                    if Self.fit(window, operation: operation) { moved = true }
                }
                if moved { DispatchQueue.main.async { [weak self] in self?.scheduleCheck() } }
            }
            batches[pid] = Batch(windows: windows, operation: operation, attempts: attempts + 1)
            workers.addOperation(operation)
        }
    }

    private func scheduleCheck() {
        guard !checkScheduled else { return }
        checkScheduled = true
        // Let WindowServer publish the frames and coalesce a burst of moves into one check.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.checkScheduled = false
            self?.needsLayout?()
        }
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

    static func windowFrame(_ window: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard read(window, kAXPositionAttribute, .cgPoint, into: &origin),
              read(window, kAXSizeAttribute, .cgSize, into: &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func matchingFrame(_ window: AXUIElement, _ observed: CGRect) -> CGRect? {
        guard let frame = windowFrame(window),
              abs(frame.minX-observed.minX) <= 1, abs(frame.minY-observed.minY) <= 1,
              abs(frame.width-observed.width) <= 1, abs(frame.height-observed.height) <= 1 else { return nil }
        return frame
    }

    private static func window(at current: Observation, in app: AXUIElement) -> AXUIElement? {
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(app, Float(current.point.x), Float(current.point.y), &hit) == .success, let hit {
            let element = value(hit, kAXRoleAttribute) as? String == kAXWindowRole ? hit : value(hit, kAXWindowAttribute)
            if let element, CFGetTypeID(element) == AXUIElementGetTypeID() {
                let window = element as! AXUIElement
                if matchingFrame(window, current.frame) != nil { return window }
            }
        }
        if current.frontDocument {
            let focused = NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid
            if let element = value(app, focused ? kAXFocusedWindowAttribute : kAXMainWindowAttribute),
               CFGetTypeID(element) == AXUIElementGetTypeID() {
                let window = element as! AXUIElement
                if matchingFrame(window, current.frame) != nil { return window }
            }
        }
        // Some apps, including Excel, list a background window but return no element at the overlap.
        // Identical frames alone cannot tell us which of two stacked documents to move.
        guard let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var match: AXUIElement?
        for window in windows where matchingFrame(window, current.frame) != nil {
            guard match == nil else { return nil }
            match = window
        }
        return match
    }

    private static func fit(_ current: Observation, operation: Operation) -> Bool {
        func interrupted() -> Bool {
            operation.isCancelled || CGEventSource.buttonState(.combinedSessionState, button: .left)
        }
        let app = AXUIElementCreateApplication(current.pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard !interrupted(), let win = window(at: current, in: app) else { return false }
        AXUIElementSetMessagingTimeout(win, 0.25)
        guard value(win, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              value(win, "AXFullScreen") as? Bool == false,
              value(win, kAXMinimizedAttribute) as? Bool == false else { return false }
        var movable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(win, kAXPositionAttribute as CFString, &movable) == .success, movable.boolValue,
              let frame = matchingFrame(win, current.frame), !interrupted() else { return false }
        var point = frame.origin, size = frame.size
        let area = current.area, original = size
        var requested = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        let resize = requested != original
        func restore() {
            guard resize, !interrupted() else { return }
            var previousSize = original
            AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &previousSize)!)
        }
        if resize {
            guard AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &requested)!) == .success else { return false }
            guard read(win, kAXSizeAttribute, .cgSize, into: &size), size.width <= area.width+1, size.height <= area.height+1 else {
                restore()
                return false
            }
        }
        guard !interrupted() else { return false }
        point.x = max(area.minX, min(point.x, area.maxX-size.width))
        point.y = max(area.minY, min(point.y, area.maxY-size.height))
        if AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &point)!) != .success {
            restore()
            return false
        }
        return true
    }
}
