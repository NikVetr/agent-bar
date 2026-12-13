import AppKit

/// Widget frames use AppKit coordinates until a move is sent to Accessibility.
struct DesktopWidget: Equatable {
    let pid: pid_t
    let id: Int
    let frame: CGRect

    static func visible(on screen: NSScreen, windows: [[String:Any]]) -> [Self] {
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        return windows.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int, layer > iconLevel && layer < 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = window[kCGWindowNumber as String] as? Int,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32,
                  NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.notificationcenterui",
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            let frame = CGRect(x: rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
            guard !frame.intersection(screen.frame).isEmpty else { return nil }
            return Self(pid: pid, id: id, frame: frame)
        }
    }
}

struct WidgetMove: Equatable {
    let widget: DesktopWidget
    let destination: CGRect

    /// Shift widgets that touch the sidebar, including neighbors that would overlap.
    static func sidebarPlan(edge: BarPosition, desktop: CGRect, widgets: [DesktopWidget]) -> [Self] {
        guard edge.vertical else { return [] }
        let band = edge.bar(in: desktop)
        let dx = edge == .left ? band.width : -band.width
        let ordered = widgets.sorted {
            let a = edge == .left ? $0.frame.minX : -$0.frame.maxX
            let b = edge == .left ? $1.frame.minX : -$1.frame.maxX
            return a == b ? $0.id < $1.id : a < b
        }
        var moves: [Self] = []
        for widget in ordered {
            guard !band.intersection(widget.frame).isEmpty || moves.contains(where: {
                !$0.destination.intersection(widget.frame).isEmpty
            }) else { continue }
            let target = widget.frame.offsetBy(dx: dx, dy: 0)
            guard desktop.contains(widget.frame), desktop.contains(target) else { return [] }
            moves.append(Self(widget: widget, destination: target))
        }
        // Move the innermost widget first so each destination is free when used.
        var occupied = Dictionary(uniqueKeysWithValues: widgets.map { ($0.id, $0.frame) })
        let sequence = Array(moves.reversed())
        for move in sequence {
            occupied.removeValue(forKey: move.widget.id)
            guard !occupied.values.contains(where: { !$0.intersection(move.destination).isEmpty }) else { return [] }
            occupied[move.widget.id] = move.destination
        }
        return sequence
    }

    /// Preflight the entire group; if a write fails, put previously moved widgets back.
    static func apply(_ moves: [Self], screenTop: CGFloat) -> Bool {
        guard let pid = moves.first?.widget.pid, moves.allSatisfy({ $0.widget.pid == pid }) else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return false }
        func quartz(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX, y: screenTop - r.maxY, width: r.width, height: r.height)
        }
        var targets: [(AXUIElement, CGRect, CGRect)] = []
        for move in moves {
            let original = quartz(move.widget.frame)
            let matches = windows.filter { WindowPlacement.matchingFrame($0, original) != nil }
            var writable = DarwinBoolean(false)
            guard matches.count == 1, let window = matches.first,
                  AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &writable) == .success,
                  writable.boolValue else { return false }
            targets.append((window, original, quartz(move.destination)))
        }
        func setOrigin(_ window: AXUIElement, _ origin: CGPoint) -> Bool {
            var point = origin
            guard let position = AXValueCreate(.cgPoint, &point) else { return false }
            return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success
        }
        var applied: [(AXUIElement, CGRect, CGRect)] = []
        for (window, original, destination) in targets {
            guard WindowPlacement.matchingFrame(window, original) != nil, setOrigin(window, destination.origin),
                  let actual = WindowPlacement.windowFrame(window) else { break }
            applied.append((window, original, actual))
            if actual != destination { break }
        }
        if applied.count == targets.count && targets.allSatisfy({ WindowPlacement.matchingFrame($0.0, $0.2) != nil }) {
            return true
        }
        for (window, original, actual) in applied.reversed() {
            if WindowPlacement.matchingFrame(window, actual) != nil {
                _ = setOrigin(window, original.origin)
            }
        }
        return false
    }
}
