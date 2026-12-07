// Build with macos/WindowPlacement.swift. Pass --self-test for the in-process AX test;
// no arguments measures the installed app with Accessibility and the left sidebar enabled.
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let screen = NSScreen.screens.first!
let selfTest = CommandLine.arguments.contains("--self-test")
// Keep the in-process test clear of the installed left sidebar.
let desktop = screen.visibleFrame.insetBy(dx: selfTest ? 96 : 0, dy: selfTest ? 48 : 0)
func window(_ index: Int, _ frame: CGRect) -> NSWindow {
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Agent Bar fitting test \(index)"
    window.setFrame(frame, display: true)
    window.orderFrontRegardless()
    return window
}

// Include identical stacked frames, differently sized documents and a window already clear.
let documents = (0..<6).map { index in
    window(index, index.isMultiple(of: 2) ? desktop : CGRect(x: desktop.minX, y: desktop.minY + 48,
           width: desktop.width * 0.65, height: desktop.height * 0.7))
}
let control = window(6, desktop.insetBy(dx: desktop.width / 3, dy: desktop.height / 3))
let initial = control.frame
let start = ProcessInfo.processInfo.systemUptime
// AppKit requires accessibility setters targeting the current process on its main thread.
let layout = WindowPlacement(workers: .main)
func checkStack() {
    let area = CGRect(x: desktop.minX + 52, y: screen.frame.maxY - desktop.maxY, width: desktop.width - 52, height: desktop.height)
    let candidates: [WindowPlacement.Observation] = documents.reversed().compactMap { document in
        let frame = CGRect(x: document.frame.minX, y: screen.frame.maxY - document.frame.maxY,
                           width: document.frame.width, height: document.frame.height)
        guard frame.minX < area.minX else { return nil }
        return .init(pid: ProcessInfo.processInfo.processIdentifier, id: document.windowNumber,
                     frame: frame, area: area, point: CGPoint(x: area.minX - 26, y: frame.midY), frontDocument: false)
    }
    layout.observe(candidates)
}
if selfTest {
    layout.needsLayout = checkStack
    checkStack()
}
var arrivals: [Int: Double] = [:]
while arrivals.count < documents.count && ProcessInfo.processInfo.systemUptime - start < 20 {
    if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) {
        app.sendEvent(event)
    }
    app.updateWindows()
    for (index, document) in documents.enumerated() where arrivals[index] == nil {
        if abs(document.frame.minX - desktop.minX - 52) <= 1 && document.frame.maxX <= desktop.maxX + 1 {
            arrivals[index] = ProcessInfo.processInfo.systemUptime - start
        }
    }
}
let untouched = control.frame == initial
if selfTest {
    var checks = 0
    layout.needsLayout = { checks += 1 }
    layout.watch(ProcessInfo.processInfo.processIdentifier)
    func pump(until end: Date) {
        while end.timeIntervalSinceNow > 0 {
            if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
            app.updateWindows()
        }
    }
    pump(until: Date().addingTimeInterval(0.6))
    let before = checks
    let moved = Date()
    control.setFrameOrigin(CGPoint(x: initial.minX + 20, y: initial.minY))
    while checks == before && Date().timeIntervalSince(moved) < 1.8 { pump(until: Date().addingTimeInterval(0.01)) }
    precondition(checks > before, "Window move did not trigger a layout check")
    print("Window move triggered a layout check in", String(format: "%.2f s", Date().timeIntervalSince(moved)))
    layout.watch(nil)
    pump(until: Date().addingTimeInterval(0.15))
    let stopped = checks
    control.setFrame(initial, display: true)
    pump(until: Date().addingTimeInterval(0.8))
    precondition(checks == stopped, "Retired placement received another layout check")
    // A background app may list its window while hit testing returns no element.
    layout.needsLayout = nil
    let frame = CGRect(x: desktop.minX, y: floor(desktop.midY), width: 245, height: 130)
    let rear = window(7, frame), twin = window(8, frame)
    precondition(rear.frame == frame && twin.frame == frame, "Fixture frames differ from requested bounds: \(rear.frame), \(twin.frame), \(frame)")
    let observed = WindowPlacement.Observation(pid: ProcessInfo.processInfo.processIdentifier, id: rear.windowNumber,
        frame: CGRect(x: frame.minX, y: screen.frame.maxY-frame.maxY, width: frame.width, height: frame.height),
        area: CGRect(x: desktop.minX+52, y: screen.frame.maxY-desktop.maxY, width: desktop.width-52, height: desktop.height),
        point: CGPoint(x: -500, y: -500), frontDocument: false)
    layout.observe([observed])
    pump(until: Date().addingTimeInterval(0.3))
    precondition(rear.frame == frame && twin.frame == frame, "An ambiguous window was moved")
    twin.close()
    layout.observe([observed])
    pump(until: Date().addingTimeInterval(0.5))
    precondition(abs(rear.frame.minX-observed.area.minX) <= 1, "The unique background window was missed")
    rear.close()
    print("Background window fitted by frame; identical frames were left alone")

}
for document in documents + [control] { document.close() }
let times = arrivals.values.sorted()
print("Windows fitted: \(times.count)/\(documents.count), seconds:", times.map { String(format: "%.2f", $0) }.joined(separator: ", "))
print("Window already clear of sidebar stayed in place:", untouched)
guard times.count == documents.count, untouched, times.last! - times.first! < 2 else { exit(1) }
