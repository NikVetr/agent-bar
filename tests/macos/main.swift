// Exercise AppKit's actual menu and button actions without opening personal chats.
import AppKit
import WebKit

enum CoverCommand: UInt8 { case enterFullScreen = 1, exitFullScreen, leaveRoom, fillDesktop, stackWindows, floatAcrossEdge }

// Use a second application so WindowServer decides desktop and full-screen ordering.
if CommandLine.arguments.dropFirst().first == "--cover" {
    let app = NSApplication.shared
    let previous = NSWorkspace.shared.frontmostApplication
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Agent Bar placement test"
    window.contentView = NSTextField(labelWithString: "Checking Agent Bar at each screen edge…")
    window.setFrame(NSScreen.screens.first!.visibleFrame, display: true)
    window.collectionBehavior = [.fullScreenPrimary]
    window.orderFrontRegardless()
    let second = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    second.title = "Agent Bar secondary placement test"
    let entered = URL(fileURLWithPath: CommandLine.arguments[2])
    NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { _ in
        try! Data().write(to: entered)
    }
    NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
        try! FileManager.default.removeItem(at: entered)
    }
    FileHandle.standardInput.readabilityHandler = { reader in
        let command = reader.availableData.first.flatMap(CoverCommand.init(rawValue:))
        DispatchQueue.main.async {
            if command == .enterFullScreen {
                app.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                window.toggleFullScreen(nil)
            } else if command == .exitFullScreen {
                window.toggleFullScreen(nil)
            } else if command == .stackWindows || command == .floatAcrossEdge {
                let desktop = NSScreen.screens.first!.visibleFrame
                let small = desktop.insetBy(dx: desktop.width / 3, dy: desktop.height / 3)
                window.minSize = .zero
                window.setFrame(command == .stackWindows ? desktop : small, display: true)
                window.minSize = window.frame.size
                window.orderFrontRegardless()
                second.level = command == .stackWindows ? .normal : .floating
                second.setFrame(command == .stackWindows ? small : desktop, display: true)
                second.orderFrontRegardless()
            } else if command == .leaveRoom || command == .fillDesktop {
                second.orderOut(nil)
                let desktop = NSScreen.screens.first!.visibleFrame
                let frame = command == .fillDesktop ? desktop : desktop.insetBy(dx: desktop.width / 4, dy: desktop.height / 4)
                window.minSize = frame.size
                window.setFrame(frame, display: true)
                window.orderFrontRegardless()
            } else {
                previous?.activate(options: [])
                app.terminate(nil)
            }
        }
    }
    FileHandle.standardOutput.write(Data("\(window.windowNumber)\n".utf8))
    _ = Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { _ in app.terminate(nil) }
    app.run()
    exit(0)
}

// Exercise the exact request writer after a scheduler has already closed stdin.
let broken = Pipe()
try broken.fileHandleForReading.close()
do {
    try Panel.sendSchedulerInput(Data("{}".utf8), to: broken.fileHandleForWriting)
    fatalError("A scheduler with closed stdin accepted the request")
} catch {
    let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
    let posix = (error as NSError).domain == NSPOSIXErrorDomain ? error as NSError : underlying
    precondition(posix?.domain == NSPOSIXErrorDomain && posix?.code == Int(EPIPE), "Unexpected pipe error: \(error)")
}
print("Closed scheduler stdin reported a broken pipe; the app stayed alive")

let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temp) }
let file = temp.appendingPathComponent("snapshot.json")
let command = temp.appendingPathComponent("capture")
let args = temp.appendingPathComponent("args")
try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"${0%/*}/args\"\n".write(to: command, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
let now = Date().timeIntervalSince1970
func writeSnapshot(_ updated: Double, _ reviewed: Bool, empty: Bool = false) throws {
    let chats = [("codex", "first", 20), ("codex", "older", 10), ("claude", "other", 15)]
    let rows = (empty ? [] : chats).map {
        (provider, key, at) -> [String: Any] in
        ["key": key, "window": "window-" + key, "project": "Shared name", "title": key,
         "state": "finished", "provider": provider, "target": ["kind": "tab"], "unread_at": reviewed ? [:] : ["Reply finished": at]]
    }
    let data: [String: Any] = ["updated": updated, "cutoff": now, "rows": rows,
        "counts": ["working": 1, "waiting": 0, "done": 2, "queues": 3],
        "usage": ["codex": ["as_of": now, "limits": [["key": "weekly", "name": "Weekly", "left": 49.5]]]],
        "messages": ["stranded": ["older"]], "tickets": ["open": [["body": "Review results", "ready": true, "after": ["queue:1"]]]],
        "scheduler": "on", "queue_updated": now, "queue_counts": ["Shared name": ["done": 2, "total": 3]]]
    let bytes = try JSONSerialization.data(withJSONObject: data)
    try bytes.write(to: file, options: .atomic)
}
try writeSnapshot(now, false)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let preferences = UserDefaults(suiteName: UUID().uuidString)!
preferences.set(false, forKey: "fitWindowsBelowRow")
preferences.set(false, forKey: "moveDesktopWidgets") // Always leave the real desktop alone during tests.
preferences.set(true, forKey: "queuesExtension")
let bar = MenuBar(python: command, file: file, settings: preferences, settingsFile: temp.appendingPathComponent("settings.json"), clusterFile: temp.appendingPathComponent("cluster.json"))
precondition(bar.shortcuts.count == 3 && bar.providerButtons.count == 2)
func checkLogo(_ button: NSButton) {
    precondition(button.title.isEmpty && button.imagePosition == .imageOnly, "Unexpected logo button title \(button.title.debugDescription), image position \(button.imagePosition.rawValue)")
    precondition(button.image != nil && button.accessibilityLabel() == "Agent Bar")
}
checkLogo(bar.menuButton)
precondition(bar.providerButtons["codex"]?.title == "2/2")
for (provider, item) in bar.providerButtons {
    let icon = item.image!
    precondition(!icon.isTemplate && item.imagePosition == .imageLeading)
    let bitmap = NSBitmapImageRep(data: icon.tiffRepresentation!)!
    let hasProviderColor = (0..<bitmap.pixelsWide).contains { x in
        (0..<bitmap.pixelsHigh).contains { y in
            guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                  pixel.alphaComponent > 0.8 else { return false }
            let redMinusGreen = pixel.redComponent - pixel.greenComponent
            return provider == "claude" ? redMinusGreen > 0.15 : redMinusGreen < -0.15
        }
    }
    precondition(hasProviderColor)
    for row in bar.snapshot!.rows where row.provider == provider {
        precondition(bar.shortcuts[row.key]?.item.button?.image === icon)
    }
}
precondition(Set(bar.shortcuts.values.compactMap { $0.item.button?.title }).count == 3)
bar.menuNeedsUpdate(bar.menu)
precondition(bar.menu.items.count == 8)
func expectClick(_ key: String) throws {
    let deadline = Date().addingTimeInterval(4)
    while bar.opening && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    let lines = try String(contentsOf: args, encoding: .utf8).split(separator: "\n").map(String.init)
    precondition(Array(lines.prefix(5)) == ["-m", "agent_bar", "focus", key, "window-" + key])
    precondition(Double(lines[5]) == now)
    try FileManager.default.removeItem(at: args)
}
bar.providerButtons["codex"]!.performClick(nil)
try expectClick("older")
bar.providerButtons["claude"]!.performClick(nil)
try expectClick("other")
for key in ["first", "older", "other"] {
    bar.shortcuts[key]!.item.button!.performClick(nil)
    try expectClick(key)
}
let stack = bar.desktopRow!.stack
let controls = stack.arrangedSubviews.compactMap { $0 as? NSButton }
bar.desktopRow!.contentView!.layoutSubtreeIfNeeded()
precondition(stack.frame.width >= bar.desktopRow!.frame.width - 25)
precondition(controls.allSatisfy { !$0.isHidden && $0.frame.width > 0 })
precondition(controls.map { $0.identifier!.rawValue } == ["menu", "older", "other", "first", "claude", "codex", "quota.codex", "working", "mail", "tickets", "queues", "windows"])
precondition(!bar.main.isVisible && !bar.shortcuts["first"]!.item.isVisible)
precondition(bar.menuForControl("tickets")!.items.last?.title == "Review results")
precondition(bar.menuForControl("queues")!.items.last?.title == "Shared name · 2/3 finished")
precondition(bar.menuForControl("quota.codex")!.items.contains { $0.title == "Weekly · 49% left" })
bar.menuForControl("mail")!.performActionForItem(at: 2)
try expectClick("older")
controls.first { $0.identifier?.rawValue == "codex" }!.performClick(nil)
try expectClick("older")
controls.first { $0.identifier?.rawValue == "first" }!.performClick(nil)
try expectClick("first")
bar.toggleDesktopRow()
precondition(bar.desktopRow == nil && bar.main.isVisible && !preferences.bool(forKey: "showDesktopRow"))
let host = bar.main.button!
host.layoutSubtreeIfNeeded()
let grouped = [bar.menuButton, bar.providerButtons["claude"]!, bar.providerButtons["codex"]!]
var previousRight: CGFloat = 0
for control in grouped {
    precondition(control.isDescendant(of: host) && control.window === host.window)
    let rect = control.convert(control.bounds, to: host)
    precondition(rect.minX >= previousRight && rect.width > 0 && rect.maxX <= host.bounds.width)
    let center = host.convert(CGPoint(x: rect.midX, y: rect.midY), to: host.superview)
    precondition(host.hitTest(center) === control)
    previousRight = rect.maxX
}
bar.toggleDesktopRow()
precondition(bar.desktopRow != nil && preferences.bool(forKey: "showDesktopRow"))
bar.menu.performActionForItem(at: 0)
try expectClick("first")
try writeSnapshot(now, true)
bar.refresh()
precondition(bar.shortcuts.isEmpty)
let codexMenu = bar.providerMenus["codex"]!
bar.menuNeedsUpdate(codexMenu)
precondition(codexMenu.items.count == 2)
codexMenu.performActionForItem(at: 1)
try expectClick("older")
try writeSnapshot(now, false, empty: true)
bar.refresh()
precondition(bar.providerButtons["codex"]?.title == "0/0")
precondition(bar.providerButtons["codex"]?.image != nil)
bar.menuNeedsUpdate(codexMenu)
precondition(codexMenu.items.first?.title == "No open Codex chats in VS Code")
try writeSnapshot(now - 60, false)
bar.refresh()
precondition(bar.shortcuts.isEmpty && bar.snapshot == nil)
precondition(bar.providerButtons["codex"]?.title == "?")
try writeSnapshot(now, false)
bar.refresh()
bar.providerButtons["codex"]!.performClick(nil)
try expectClick("older")
print("Persistent provider counters, per-chat clicks, idle menus, and stale status passed")

// Widget windows may touch or overlap. Only the selected edge and display count.
let sampleDesktop = CGRect(x: 0, y: 0, width: 1000, height: 800)
let widgets = [CGRect(x: 8, y: 608, width: 180, height: 180), CGRect(x: 8, y: 428, width: 360, height: 180),
               CGRect(x: 188, y: 608, width: 180, height: 180), CGRect(x: -1250, y: 0, width: 350, height: 800)]
precondition(BarPosition.left.clearStrip(in: sampleDesktop, widgets: widgets) == CGRect(x: 0, y: 0, width: 52, height: 428))
precondition(BarPosition.top.clearStrip(in: sampleDesktop, widgets: widgets) == CGRect(x: 368, y: 772, width: 632, height: 28))
precondition(BarPosition.right.clearStrip(in: sampleDesktop, widgets: widgets) == BarPosition.right.bar(in: sampleDesktop))
precondition(BarPosition.left.clearStrip(in: sampleDesktop, widgets: [sampleDesktop]).isEmpty)

func plannedMoves(_ frames: [CGRect], edge: BarPosition = .left) -> [WidgetMove] {
    let widgets = frames.enumerated().map { DesktopWidget(pid: 1, id: $0.offset, frame: $0.element) }
    return WidgetMove.sidebarPlan(edge: edge, desktop: sampleDesktop, widgets: widgets)
}
let full = plannedMoves(widgets)
precondition(full.count == 3 && full.first?.widget.id == 2)
precondition(full.allSatisfy { $0.destination == $0.widget.frame.offsetBy(dx: 52, dy: 0) })
precondition(plannedMoves(full.map(\.destination)).isEmpty)
precondition(plannedMoves(widgets, edge: .top).isEmpty)
let mirrored = widgets.map { CGRect(x: sampleDesktop.maxX - $0.maxX, y: $0.minY, width: $0.width, height: $0.height) }
precondition(plannedMoves(mirrored, edge: .right).map(\.destination) == full.map { mirrored[$0.widget.id].offsetBy(dx: -52, dy: 0) })
precondition(plannedMoves([sampleDesktop]).isEmpty)

// Each position stays within its designated edge of the usable primary display.
let desktop = NSScreen.screens.first!.visibleFrame
for edge in BarPosition.allCases {
    bar.setPosition(edge)
    precondition(bar.position == edge)
    if edge == .menu {
        precondition(bar.desktopRow == nil && bar.main.isVisible)
    } else {
        let strip = bar.desktopRow!
        strip.contentView!.layoutSubtreeIfNeeded()
        precondition(strip.frame == strip.stripFrame(on: NSScreen.screens.first!, windows: strip.onScreenWindows()))
        checkLogo(strip.menuButton)
        if edge == .top {
            let surface = strip.contentView!
            let backing = surface.subviews.first { $0 is RowBackground }!
            let windows = strip.onScreenWindows
            strip.onScreenWindows = { [] }
            strip.placement.enabled = true
            strip.placeOnDesktop()
            precondition(backing.isHidden && !strip.usesMenuBar)
            let pixels = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
            surface.cacheDisplay(in: surface.bounds, to: pixels)
            for x in [1, pixels.pixelsWide / 2, pixels.pixelsWide - 2] {
                precondition(pixels.colorAt(x: x, y: 1)?.alphaComponent == 0, "The row paints across the desktop")
            }
            let background = backing as! RowBackground
            for mode in ["wallpaper", "solid", "gradient"] {
                let style = BarBackground(["mode":mode, "start":"#000000", "end":"#FFFFFF"])!
                strip.setBackground(style)
                strip.placeOnDesktop()
                precondition(!background.isHidden)
                let sample = background.bitmapImageRepForCachingDisplay(in: background.bounds)!
                background.cacheDisplay(in: background.bounds, to: sample)
                let left = sample.colorAt(x: 2, y: 1)!.usingColorSpace(.sRGB)!
                let right = sample.colorAt(x: sample.pixelsWide - 3, y: 1)!.usingColorSpace(.sRGB)!
                precondition(left.alphaComponent == 1 && right.alphaComponent == 1)
                if mode != "wallpaper" {
                    precondition(left.redComponent < 0.02)
                    precondition(mode == "gradient" ? right.redComponent > 0.98 : right.redComponent < 0.02)
                    precondition(background.ink(at: .zero) == .white)
                    precondition(background.ink(at: NSPoint(x: background.bounds.maxX, y: 0)) == (mode == "gradient" ? .black : .white))
                    strip.setBackground(BarBackground(["mode":mode, "start":"#000000", "end":"#ffffff", "startOpacity":"0", "endOpacity":"75"])!)
                    let translucent = background.bitmapImageRepForCachingDisplay(in: background.bounds)!
                    background.cacheDisplay(in: background.bounds, to: translucent)
                    precondition(translucent.colorAt(x: 1, y: 1)!.alphaComponent < 0.02)
                    let farAlpha = translucent.colorAt(x: translucent.pixelsWide - 2, y: 1)!.alphaComponent
                    precondition(abs(farAlpha - (mode == "gradient" ? 0.75 : 0)) < 0.02)
                }
            }
            strip.setBackground(BarBackground())
            strip.placement.enabled = false
            strip.onScreenWindows = windows
            strip.placeOnDesktop()
            precondition(!backing.isHidden)
        }
        if edge.vertical {
            precondition(strip.frame.width == 52)
            let counter = strip.stack.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "codex" }!
            precondition(counter.imagePosition == .imageAbove && counter.toolTip?.isEmpty == false)
        }
        let rest = edge.remaining(desktop)
        precondition(!rest.intersects(strip.frame) && rest.union(strip.frame) == desktop)
        precondition(strip.stack.orientation == (edge.vertical ? .vertical : .horizontal))
        precondition(!bar.main.isVisible)
        let frames = strip.stack.arrangedSubviews.compactMap { $0 as? NSButton }.map { $0.convert($0.bounds, to: strip.contentView) }
        precondition(frames.allSatisfy { $0.width > 0 && $0.height > 0 && strip.contentView!.bounds.insetBy(dx: -1, dy: -1).contains($0) })
        for (first, second) in zip(frames, frames.dropFirst()) { precondition(!first.intersects(second)) }
    }
}
bar.setPosition(.top)
let menuButton = bar.desktopRow!.stack.arrangedSubviews.compactMap { $0 as? NSButton }.first!
let panel = bar.panel!
func evaluate(_ script: String) -> String {
    var done = false, value = ""
    panel.web.evaluateJavaScript(script) { response, error in
        value = error?.localizedDescription ?? (response as? String ?? "")
        done = true
    }
    let deadline = Date().addingTimeInterval(4)
    while !done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.03)) }
    return value
}
func waitFor(_ check: String, _ expected: String) {
    let deadline = Date().addingTimeInterval(12)
    var actual = ""
    repeat {
        actual = evaluate(check)
        if actual == expected { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    } while Date() < deadline
    fatalError("Expected \(expected), got \(actual): \(evaluate("document.body?.innerText"))")
}
func pointsToSidebar(_ row: DesktopRow) -> Bool {
    guard let window = panel.web.window, window.isVisible else { return false }
    let body = window.convertToScreen(panel.web.convert(panel.web.bounds, to: nil))
    let anchor = row.convertToScreen(row.menuButton.convert(row.menuButton.bounds, to: nil))
    let gap = row.edge == .left ? body.minX - anchor.maxX : anchor.minX - body.maxX
    return (0...25).contains(gap) && anchor.midY < body.maxY - 20 && anchor.midY > body.minY + 20
}
// Check the silhouette relative to the visible dashboard, including the last two points at the tip.
func checkDropdownTaper(_ row: DesktopRow) {
    let window = panel.web.window!
    let frame = window.contentView!.superview!
    let path = (frame.layer?.mask as? CAShapeLayer)!.path!
    let body = frame.convert(panel.web.bounds, from: panel.web)
    let button = row.menuButton
    let rect = frame.convert(window.convertFromScreen(row.convertToScreen(button.convert(button.bounds, to: nil))), from: nil)
    func inside(across: CGFloat, out: CGFloat) -> Bool {
        let point: CGPoint
        switch row.edge {
        case .top: point = CGPoint(x: rect.midX + across, y: body.maxY + out)
        case .bottom: point = CGPoint(x: rect.midX + across, y: body.minY - out)
        case .left: point = CGPoint(x: body.minX - out, y: rect.midY + across)
        case .right: point = CGPoint(x: body.maxX + out, y: rect.midY + across)
        case .menu: fatalError("Expected a desktop edge")
        }
        return path.contains(point)
    }
    precondition(inside(across: 0, out: 18) && !inside(across: 0, out: 20))
    for sign: CGFloat in [-1, 1] {
        precondition(inside(across: sign * 5, out: 2) && !inside(across: sign * 8, out: 2))
        precondition(inside(across: sign * 2, out: 10) && !inside(across: sign * 4, out: 10))
        precondition(!inside(across: sign, out: 17))
    }
}
precondition(panel.web.window?.isVisible != true)
waitFor("document.querySelector('#content article') ? 'ready' : ''", "ready")
menuButton.performClick(nil)
waitFor("document.querySelector('nav button')?.textContent", "Chats")
waitFor("document.querySelector('nav')?.textContent.includes('Queues') && !document.querySelector('nav')?.textContent.includes('Cluster') ? 'ok' : ''", "ok")
// A transparent HTML background alone can still leave an opaque WebKit canvas over the pointer's material.
let corner = WKSnapshotConfiguration()
corner.rect = NSRect(x: 0, y: 0, width: 3, height: 3)
var cornerAlpha: CGFloat?
panel.web.takeSnapshot(with: corner) { image, _ in
    cornerAlpha = image?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.colorAt(x: 1, y: 1)?.alphaComponent
}
let snapshotDeadline = Date().addingTimeInterval(8)
while cornerAlpha == nil && Date() < snapshotDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
precondition(cornerAlpha == 0, "The dashboard canvas hides the native popover material")
_ = evaluate("document.getElementById('prefs').click()")
waitFor("document.querySelector('[data-position][aria-pressed=true]')?.dataset.position", "top")
let backgroundSelect = "document.querySelector('select[aria-label=\"Bar background\"]')"
_ = evaluate("var mode = \(backgroundSelect); mode.value = 'gradient'; mode.dispatchEvent(new Event('change'))")
waitFor("String(document.querySelectorAll('.bar-colors:not([hidden]) .color-stop:not([hidden]) input[type=range]').length)", "2")
waitFor("document.querySelector('.bar-colors:not([hidden]) input')?.parentElement.textContent", "From")
_ = evaluate("var swatch = document.querySelector('.bar-colors input'); swatch.value = '#ff9900'; swatch.onchange().then(() => window.colorSaved = 'yes'); void 0")
waitFor("window.colorSaved", "yes")
precondition(preferences.dictionary(forKey: "barBackground")?["start"] as? String == "#ff9900")
_ = evaluate("var opacity = document.querySelector('[aria-label=\"To opacity\"]'); opacity.value = '35'; opacity.dispatchEvent(new Event('input'));")
waitFor("document.querySelector('[aria-label=\"To opacity\"]')?.getAttribute('aria-valuetext')", "35%")
precondition(bar.desktopRow!.contentView!.subviews.compactMap { $0 as? RowBackground }.first!.style.endOpacity == 35)
precondition(preferences.dictionary(forKey: "barBackground")?["endOpacity"] as? String == "100")
_ = evaluate("opacity.onchange().then(() => window.opacitySaved = 'yes'); void 0")
waitFor("window.opacitySaved", "yes")
_ = evaluate("document.querySelector('[data-position=top]').click()")
waitFor("document.querySelector('[data-position=top][aria-pressed=true]')?.textContent", "Top row")
_ = evaluate("document.querySelector('[data-position=right]').click()")
waitFor("document.querySelector('[data-position=right][aria-pressed=true]')?.textContent", "Right")
precondition(bar.position == .right && panel.web.window?.isVisible == true)
waitFor("document.querySelector('.bar-colors input')?.value", "#ff9900")
let sidebarBackground = bar.desktopRow!.contentView!.subviews.compactMap { $0 as? RowBackground }.first!
precondition(sidebarBackground.vertical && sidebarBackground.style.mode == .gradient)
precondition(sidebarBackground.style.startOpacity == 100 && sidebarBackground.style.endOpacity == 35)
precondition(BarBackground(["mode":"solid", "start":"oops", "end":"#ffffff"]) == nil)
print("Native WebKit dashboard, optional tabs, placement selector, and all five layouts passed")

let resumeSwitch = "document.querySelector('[aria-label=\"Resume Claude after reset\"]')"
waitFor("String(\(resumeSwitch)?.disabled)", "true")
_ = evaluate("document.querySelector('[aria-label=\"Wake idle chats\"]').click()")
waitFor("String(\(resumeSwitch)?.disabled)", "false")
precondition((bar.panelSettings()["collector"] as? [String:Any])?["wake"] as? Bool == true)
precondition(commandEnvironment["PATH"]?.split(separator: ":").contains("/opt/homebrew/bin") == true)

// Keep scheduler commands disconnected while exercising collector changes in WebKit.
let originalStatus = try Data(contentsOf: file)
var dashboard = try JSONSerialization.jsonObject(with: originalStatus) as! [String:Any]
dashboard["scheduler"] = "off"
let failed: [String:Any] = ["id":1, "body":"Report", "ready":true, "status":"open",
                            "deliver_to":"codex:a", "delivery_error":"Chat closed", "retry_at":now + 600]
dashboard["tickets"] = ["open":[failed]]
for completed in [1, 4, 8] {
    let queue: [String:Any] = ["id":"q", "label":"Demo", "project":"Shared name", "done":completed, "total":10]
    dashboard["queues"] = [queue]
    try JSONSerialization.data(withJSONObject: dashboard).write(to: file, options: .atomic)
    _ = evaluate(completed == 1 ? "window.showTab('Queues'); 'ok'" : "window.refreshPanel(); 'ok'")
    waitFor("document.querySelector('[data-queue] .meta')?.textContent.includes('\(completed)/10 jobs') ? 'ok' : ''", "ok")
    if completed == 1 {
        _ = evaluate("document.querySelector('[data-project]').open = true; var draft = document.createElement('input'); draft.value = '23'; document.querySelector('[data-queue]').append(draft); draft.focus()")
    } else {
        waitFor("document.querySelector('[data-project]').open && draft === document.activeElement && draft.value === '23' ? 'ok' : ''", "ok")
    }
}
_ = evaluate("window.showTab('Tickets'); 'ok'")
waitFor("document.querySelector('#content article .meta')?.textContent.includes('Delivery failed · To codex:a · Chat closed · Retry') ? 'ok' : ''", "ok")
try originalStatus.write(to: file, options: .atomic)
print("Wake opt-in, queue refresh with a focused draft and failed delivery display passed")

// A malformed entry must not hide a healthy chat. A limit counts as its own
// event; a queues-only button shows the count and can be cleared without focusing.
var fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String:Any]
var chats = fixture["rows"] as! [[String:Any]]
chats[0]["limited"] = ["at":now]
chats[0]["unread_at"] = ["Turn failed":now]
chats[1]["unread_at"] = ["Queues finished":now]
chats[1]["queue_counts"] = ["done":2, "total":3]
fixture["rows"] = chats + [["title":"Incomplete"]]
fixture["updated"] = Date().timeIntervalSince1970
try JSONSerialization.data(withJSONObject: fixture).write(to: file, options: .atomic)
bar.refresh()
precondition(bar.snapshot?.$rows == 1 && bar.snapshot?.rows.count == 3)
precondition(bar.shortcuts["first"] == nil && bar.shortcuts["older"]?.item.button?.title.contains("Q 2/3") == true)
let queueSelection = bar.destinations["older"]!
bar.open(queueSelection, markReviewed: true)
let deadline = Date().addingTimeInterval(4)
while bar.opening && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
let acknowledged = try String(contentsOf: args, encoding: .utf8).split(separator:"\n").map(String.init)
precondition(acknowledged == ["-m","agent_bar","ack","older",String(now)])
try bar.saveCollectorSettings(["quickReasons":["Usage limit"]])
bar.modified = nil
bar.refresh()
precondition(Set(bar.shortcuts.keys) == ["first"])
print("Isolated snapshot errors, review preferences, queue-only buttons and acknowledgement passed")

func waitForWindow(_ label: String, _ ready: () -> Bool) {
    let end = Date().addingTimeInterval(12)
    while Date() < end {
        if ready() { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
    }
    fatalError(label)
}

let sample = try JSONSerialization.data(withJSONObject: ["updated":now, "hosts":[]] as [String:Any])
try sample.write(to: bar.clusterSource)
preferences.set(true, forKey: "clusterExtension")
bar.refresh()
waitForWindow("Missing background cluster sample") { bar.clusterData == sample }
try FileManager.default.removeItem(at: bar.clusterSource)
bar.refresh()
waitForWindow("Cluster read failure was not reported") { bar.clusterError != nil }
precondition(bar.clusterData == sample)
try bar.configureExtension("cluster", connect: false)
precondition(bar.clusterData == nil)

func onScreenWindowIDs() -> [Int] {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String:Any]] ?? []
    return windows.compactMap { $0[kCGWindowNumber as String] as? Int }
}

func appearsAbove(_ front: Int, _ back: Int) -> Bool {
    let ids = onScreenWindowIDs()
    guard let a = ids.firstIndex(of: front), let b = ids.firstIndex(of: back) else { return false }
    return a < b
}

let cover = Process(), coverOutput = Pipe(), commands = Pipe()
let fullScreen = temp.appendingPathComponent("entered-full-screen")
cover.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
cover.arguments = ["--cover", fullScreen.path]
cover.standardInput = commands
cover.standardOutput = coverOutput
try cover.run()
defer { try? commands.fileHandleForWriting.close(); cover.waitUntilExit() }
let identifier = String(decoding: coverOutput.fileHandleForReading.availableData, as: UTF8.self)
guard let coverID = Int(identifier.trimmingCharacters(in: .whitespacesAndNewlines)) else {
    fatalError("The covering test window did not report its window number")
}
for edge in [BarPosition.top, .left, .right, .bottom, .menu] {
    _ = evaluate("window.showTab('Settings'); 'ok'")
    waitFor("document.querySelector('[data-position=\(edge.rawValue)]')?.dataset.position", edge.rawValue)
    _ = evaluate("document.querySelector('[data-position=\(edge.rawValue)]').click(); 'ok'")
    waitFor("document.querySelector('[data-position][aria-pressed=true]')?.dataset.position", edge.rawValue)
    precondition(bar.position == edge)
    if edge == .menu { precondition(bar.desktopRow == nil && bar.main.isVisible); break }
    let strip = bar.desktopRow!
    waitForWindow("Settings or its \(edge) strip is obscured") {
        strip.frame == strip.stripFrame(on: NSScreen.screens.first!, windows: strip.onScreenWindows()) && appearsAbove(strip.windowNumber, coverID)
            && panel.web.window.map { appearsAbove($0.windowNumber, coverID) } == true
    }

    // This navigation goes to our capture executable; it closes the real popover.
    _ = evaluate("window.webkit.messageHandlers.agentBar.postMessage(['cli','focus-window','fixture']).catch(()=>{}); 'ok'")
    waitForWindow("The closed dropdown should leave the entire bar above the test window") {
        panel.web.window?.isVisible != true && appearsAbove(strip.windowNumber, coverID)
    }
    if edge == .top {
        try commands.fileHandleForWriting.write(contentsOf: Data([CoverCommand.enterFullScreen.rawValue]))
        waitForWindow("The bar should leave the screen in native full screen") {
            FileManager.default.fileExists(atPath: fullScreen.path) && !onScreenWindowIDs().contains(strip.windowNumber)
        }
        // Allow the normal refresh timer to fire while the full-screen Space is active.
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        precondition(!onScreenWindowIDs().contains(strip.windowNumber))
        try commands.fileHandleForWriting.write(contentsOf: Data([CoverCommand.exitFullScreen.rawValue]))
        waitForWindow("The bar should return above the document after full screen") {
            !FileManager.default.fileExists(atPath: fullScreen.path) && appearsAbove(strip.windowNumber, coverID)
        }
    }
    if edge == .left {
        // Keep the Air's own desktop windows outside the fixture. Both test windows
        // still come from WindowServer in their real stacking order.
        let allWindows = strip.onScreenWindows
        strip.onScreenWindows = { allWindows().filter { $0[kCGWindowOwnerPID as String] as? Int32 == cover.processIdentifier } }
        let testWindows = strip.onScreenWindows
        precondition(testWindows().contains { $0[kCGWindowNumber as String] as? Int == coverID })
        strip.placement.enabled = true
        bar.refresh()
        precondition(!strip.usesMenuBar, "A momentary overlap hid the sidebar")
        strip.onScreenWindows = { [] }
        bar.refresh()
        RunLoop.current.run(until: Date().addingTimeInterval(2.1))
        precondition(!strip.usesMenuBar && !bar.main.isVisible)
        strip.onScreenWindows = testWindows
        try commands.fileHandleForWriting.write(contentsOf: Data([CoverCommand.stackWindows.rawValue]))
        waitForWindow("An overlapping window must keep its controls exposed") {
            bar.refresh()
            let docs = strip.onScreenWindows().filter { $0[kCGWindowLayer as String] as? Int == 0 }
            return docs.count == 2 && docs.first?[kCGWindowNumber as String] as? Int != coverID
                && strip.usesMenuBar && strip.ignoresMouseEvents && bar.main.isVisible
        }
        bar.menuButton.performClick(nil)
        waitFor("document.querySelector('nav button')?.textContent", "Chats")
        _ = evaluate("document.getElementById('prefs').click()")
        waitFor("document.querySelector('[data-position][aria-pressed=true]')?.dataset.position", "left")
        try commands.fileHandleForWriting.write(contentsOf: Data([CoverCommand.leaveRoom.rawValue]))
        waitForWindow("The sidebar should return when the window leaves room") {
            bar.refresh()
            return !strip.usesMenuBar && !strip.ignoresMouseEvents && !bar.main.isVisible && pointsToSidebar(strip)
        }
        waitFor("document.querySelector('[data-position][aria-pressed=true]')?.dataset.position", "left")
        try commands.fileHandleForWriting.write(contentsOf: Data([CoverCommand.floatAcrossEdge.rawValue]))
        waitForWindow("A floating window reaching the edge must also keep its content exposed") {
            bar.refresh()
            return strip.usesMenuBar && bar.main.isVisible
        }
        strip.placement.enabled = false
        try commands.fileHandleForWriting.write(contentsOf: Data([CoverCommand.fillDesktop.rawValue]))
    }
    strip.menuButton.performClick(nil)
    waitForWindow("The \(edge) bar should open the dropdown above the test window") {
        appearsAbove(strip.windowNumber, coverID) && panel.web.window.map { appearsAbove($0.windowNumber, coverID) } == true
    }
    checkDropdownTaper(strip)
    if edge.vertical { precondition(pointsToSidebar(strip), "Dropdown must point sideways to the logo") }
}
print("All four edges stayed above ordinary windows. Native full screen hid the bar and restored it on exit.")

// Exercise the real first-run alert using isolated preferences. Only its own buttons
// are clicked; running the suite never changes macOS privacy settings.
let setupKey = "didOfferWindowAccessSetup"
bar.setPosition(.menu)
bar.offerWindowAccessSetup(trusted: false)
precondition(!preferences.bool(forKey: setupKey))
bar.setPosition(.left)
bar.offerWindowAccessSetup(trusted: false)
precondition(!preferences.bool(forKey: setupKey)) // Fitting is still off.
bar.desktopRow!.placement.enabled = true

@MainActor func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
}
var setupAlerts = 0
let dismissSetup = Timer(timeInterval: 0.1, repeats: true) { _ in
    MainActor.assumeIsolated {
        guard let content = NSApp.modalWindow?.contentView else { return }
        let buttons = descendants(of: content).compactMap { $0 as? NSButton }
        precondition(buttons.contains { $0.title == "Open Accessibility Settings" })
        guard let later = buttons.first(where: { $0.title == "Not Now" }) else {
            fatalError("Missing action to defer Accessibility setup")
        }
        setupAlerts += 1
        later.performClick(nil)
    }
}
RunLoop.main.add(dismissSetup, forMode: .modalPanel)
bar.offerWindowAccessSetup(trusted: false)
precondition(setupAlerts == 1 && preferences.bool(forKey: setupKey))
bar.offerWindowAccessSetup(trusted: false)
preferences.removeObject(forKey: setupKey)
bar.offerWindowAccessSetup(trusted: true)
precondition(setupAlerts == 1 && preferences.bool(forKey: setupKey))
dismissSetup.invalidate()
print("First-run Accessibility alert, deferral, repeat suppression and existing grant passed")

// Exercise the Accessibility write using only our own test window.
app.finishLaunching()
let fixtureWindow = NSWindow(contentRect: desktop.insetBy(dx: 160, dy: 150), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
fixtureWindow.isReleasedWhenClosed = false
fixtureWindow.orderFrontRegardless()
let original = fixtureWindow.frame
let fixtureMove = WidgetMove(widget: .init(pid: ProcessInfo.processInfo.processIdentifier, id: fixtureWindow.windowNumber, frame: original),
                             destination: original.offsetBy(dx: 52, dy: 0))
precondition(WidgetMove.apply([fixtureMove], screenTop: NSScreen.screens.first!.frame.maxY))
precondition(fixtureWindow.frame == fixtureMove.destination)
fixtureWindow.close()
print("Full-height sidebar widget plans and one-time Accessibility move passed")
