import AppKit
import Darwin
import WebKit

final class PanelButton: NSButton {
    var barTint: NSColor? { didSet { updateLogo() } }

    convenience init(target: AnyObject, action: Selector) {
        self.init(frame: .zero)
        self.target = target
        self.action = action
        identifier = NSUserInterfaceItemIdentifier("menu")
        title = ""
        updateLogo()
        imagePosition = .imageOnly
        isBordered = false
        setContentHuggingPriority(.required, for: .horizontal)
        setAccessibilityLabel("Agent Bar")
        toolTip = "Agent Bar · Open chats"
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLogo()
    }

    private func updateLogo() {
        let white = barTint.map { $0 == .white } ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let logo = white ? Self.whiteLogo : Self.blackLogo
        if image !== logo { image = logo }
    }

    private static let whiteLogo: NSImage = {
        let url = Panel.assets.appendingPathComponent("agent-bar-white.svg")
        guard let icon = NSImage(contentsOf: url) else { preconditionFailure("Cannot load Agent Bar logo at \(url.path)") }
        icon.size = NSSize(width: 22, height: 22)
        return icon
    }()
    private static let blackLogo = NSImage(size: whiteLogo.size, flipped: false) { bounds in
        whiteLogo.draw(in: bounds)
        NSColor.black.setFill()
        bounds.fill(using: .sourceIn)
        return true
    }
}

/// The popover loads only bundled assets. User content reaches WebKit as JSON, never as JavaScript source.
final class Panel: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private static let preferredSize = NSSize(width: 690, height: 620)
    private let popover = NSPopover()
    private let surface = NSView(frame: NSRect(origin: .zero, size: preferredSize))
    private static let shoulderInset: CGFloat = 10
    let web: WKWebView
    fileprivate static let assets = Bundle.main.url(forResource: "Panel", withExtension: nil)
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Panel")
    private weak var bar: MenuBar?
    private var tab = "Chats"
    private var loaded = false
    private weak var pointerAnchor: NSView?
    private weak var pointerWindow: NSWindow?
    private let pointerMask = CAShapeLayer()
    private let outlineStroke = CAShapeLayer()

    init(bar: MenuBar) {
        self.bar = bar
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(origin: .zero, size: Self.preferredSize), configuration: configuration)
        super.init()
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "agentBar")
        web.navigationDelegate = self
        // On macOS the under-page color controls overscroll. WebKit also paints its own page canvas.
        if web.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            web.setValue(false, forKey: "drawsBackground")
        }
        web.underPageBackgroundColor = .clear
        let view = NSViewController()
        web.autoresizingMask = [.width, .height]
        surface.wantsLayer = true
        surface.layer?.masksToBounds = false
        surface.addSubview(web)
        view.view = surface
        popover.contentViewController = view
        popover.behavior = .transient
        popover.animates = false
        web.loadFileURL(Self.assets.appendingPathComponent("index.html"), allowingReadAccessTo: Self.assets)
    }

    func show(_ tab: String, from button: NSView, edge: BarPosition) {
        if popover.isShown { popover.close() }
        self.tab = tab
        attach(to: button, edge: edge)
        if loaded { selectTab() }
        else if !web.isLoading { web.loadFileURL(Self.assets.appendingPathComponent("index.html"), allowingReadAccessTo: Self.assets) }
    }

    func followSidebar(_ row: DesktopRow) {
        guard popover.isShown, row.edge.vertical, row.isOnActiveSpace,
              pointerAnchor?.window !== row else { return }
        let id = pointerAnchor?.identifier
        let control = row.stack.arrangedSubviews.first { id != nil && $0.identifier == id } ?? row.menuButton
        attach(to: control, edge: row.edge)
    }

    private func attach(to button: NSView, edge: BarPosition) {
        let size = button.window?.screen?.visibleFrame.size ?? NSSize(width: 900, height: 800)
        // Reserve the pointer shoulder outside the dashboard's normal content area.
        popover.contentSize = NSSize(
            width: min(Self.preferredSize.width + (edge.vertical ? Self.shoulderInset : 0), size.width - 40),
            height: min(Self.preferredSize.height + (edge.vertical ? 0 : Self.shoulderInset), size.height - 60)
        )
        let side: NSRectEdge
        switch edge { case .left: side = .maxX; case .right: side = .minX; case .bottom: side = .maxY; default: side = .minY }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: side)
        pointerAnchor = button
        if let window = web.window, pointerWindow !== window {
            if let old = pointerWindow { NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: old) }
            pointerWindow = window
            NotificationCenter.default.addObserver(self, selector: #selector(taperPointer), name: NSWindow.didMoveNotification, object: window)
        }
        taperPointer()
    }

    // AppKit positions and dismisses the popover. Shape its glass and inset the dashboard on the side facing the button.
    @objc private func taperPointer() {
        guard let anchor = pointerAnchor, let source = anchor.window, let window = web.window,
              let frame = surface.superview else { return }
        let body = frame.convert(surface.bounds, from: surface)
        let center = CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)
        let point = frame.convert(window.convertPoint(fromScreen: source.convertPoint(toScreen: anchor.convert(center, to: nil))), from: nil)
        let bounds = frame.bounds
        // AppKit can flip the requested edge when the button is near a screen corner.
        let sides: [(CGFloat, CGRectEdge)] = [(point.y - body.maxY, .maxYEdge), (body.minY - point.y, .minYEdge),
                                             (point.x - body.maxX, .maxXEdge), (body.minX - point.x, .minXEdge)]
        guard let (distance, edge) = sides.max(by: { $0.0 < $1.0 }), distance > 0 else {
            if frame.layer?.mask === pointerMask { frame.layer?.mask = nil }
            outlineStroke.removeFromSuperlayer()
            web.frame = surface.bounds
            return
        }
        // Recess the shoulder so there is room for a long, narrow pointer inside AppKit's window.
        let panel = body.divided(atDistance: Self.shoulderInset, from: edge).remainder
        web.frame = surface.convert(panel, from: frame)
        let path = Self.outline(for: panel, pointingTo: point, on: edge)
        frame.wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pointerMask.contentsScale = window.backingScaleFactor
        pointerMask.frame = bounds
        pointerMask.path = path
        frame.layer?.mask = pointerMask
        outlineStroke.frame = surface.convert(bounds, from: frame)
        outlineStroke.contentsScale = window.backingScaleFactor
        outlineStroke.fillColor = nil
        outlineStroke.strokeColor = NSColor.white.withAlphaComponent(0.40).cgColor
        outlineStroke.lineWidth = 2 / window.backingScaleFactor
        outlineStroke.path = path
        if outlineStroke.superlayer !== surface.layer { surface.layer?.addSublayer(outlineStroke) }
        CATransaction.commit()
        window.invalidateShadow()
    }

    private static func outline(for panel: CGRect, pointingTo point: CGPoint, on edge: CGRectEdge) -> CGPath {
        let radius: CGFloat = 13
        let halfWidth: CGFloat = 7
        let depth = shoulderInset + 9
        let normal: CGVector
        let base: CGPoint
        switch edge {
        case .maxYEdge:
            normal = CGVector(dx: 0, dy: 1)
            base = CGPoint(x: point.x, y: panel.maxY)
        case .minYEdge:
            normal = CGVector(dx: 0, dy: -1)
            base = CGPoint(x: point.x, y: panel.minY)
        case .maxXEdge:
            normal = CGVector(dx: 1, dy: 0)
            base = CGPoint(x: panel.maxX, y: point.y)
        case .minXEdge:
            normal = CGVector(dx: -1, dy: 0)
            base = CGPoint(x: panel.minX, y: point.y)
        }
        // In local coordinates the tip points up and the nearer corner lies to its left.
        var transform = CGAffineTransform(a: normal.dy, b: -normal.dx, c: normal.dx, d: normal.dy, tx: base.x, ty: base.y)
        if panel.applying(transform.inverted()).midX < 0 { transform = transform.scaledBy(x: -1, y: 1) }
        let rect = panel.applying(transform.inverted())
        let left = rect.minX, right = rect.maxX, bottom = rect.minY
        let x = min(max(0, left + halfWidth), right - halfWidth)
        let local = CGMutablePath()
        local.move(to: CGPoint(x: x, y: depth))
        local.addLine(to: CGPoint(x: x + halfWidth, y: 0))
        local.addArc(tangent1End: CGPoint(x: right, y: 0), tangent2End: CGPoint(x: right, y: bottom),
                     radius: min(radius, right - x - halfWidth))
        local.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: left, y: bottom), radius: radius)
        local.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: 0), radius: radius)
        let shoulder = CGPoint(x: x - halfWidth, y: 0)
        if shoulder.x - left <= 1.5 * radius {
            // Join the wall directly to the flank, tangent to both, without a ledge at the base.
            local.addLine(to: CGPoint(x: left, y: -radius))
            local.addCurve(to: CGPoint(x: x - halfWidth * 0.8, y: depth * 0.2),
                           control1: CGPoint(x: left, y: -radius / 3), control2: shoulder)
        } else {
            local.addArc(tangent1End: CGPoint(x: left, y: 0), tangent2End: shoulder, radius: radius)
            local.addLine(to: shoulder)
        }
        local.closeSubpath()
        let path = CGMutablePath()
        path.addPath(local, transform: transform)
        return path
    }

    func refreshIfOpen() {
        guard loaded, popover.isShown else { return }
        web.evaluateJavaScript("window.refreshPanel()")
    }

    private func selectTab() {
        web.callAsyncJavaScript("return window.showTab(tab)", arguments: ["tab":tab], in: nil, in: .page) { _ in }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loaded = false
        if popover.isShown { webView.reload() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        selectTab()
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.standardizedFileURL == Self.assets.appendingPathComponent("index.html").standardizedFileURL ? .allow : .cancel)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let bar, let args = message.body as? [String], let op = args.first else {
            replyHandler(nil, "Invalid panel request"); return
        }
        do {
            switch op {
            case "read":
                let names = ["snapshot":"snapshot.json","history":"inventory.json","checklists":"checklists.json"]
                if args.count == 2, let name = names[args[1]] {
                    let url = args[1] == "snapshot" ? bar.file : bar.file.deletingLastPathComponent().appendingPathComponent(name)
                    if args[1] != "snapshot", !FileManager.default.fileExists(atPath: url.path) { replyHandler([:],nil); return }
                    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
                    // The inventory also contains per-file indexing offsets, which the view never needs.
                    if args[1] == "history", let dict = json as? [String:Any] { replyHandler(dict["conversations"] ?? [],nil) }
                    else { replyHandler(json,nil) }
                } else if args == ["read","settings"] { replyHandler(bar.panelSettings(),nil) }
                else if args == ["read","cluster"], bar.clusterEnabled {
                    replyHandler(try JSONSerialization.jsonObject(with: Data(contentsOf: bar.clusterSource)),nil)
                } else { replyHandler(nil,"Data source unavailable") }
            case "barBackground", "previewBarBackground":
                guard args.count == 6, let background = BarBackground(["mode":args[1],"start":args[2],"end":args[3],
                                                                      "startOpacity":args[4],"endOpacity":args[5]]) else {
                    replyHandler(nil,"Invalid bar background"); return
                }
                if args[0] == "previewBarBackground" { bar.desktopRow?.setBackground(background) }
                else { bar.setBackground(background) }
                replyHandler(background.settings,nil)
            case "moveDesktopWidgets":
                guard args.count == 2, let enabled = Bool(args[1]) else { replyHandler(nil, "Invalid widget preference"); return }
                bar.setMoveDesktopWidgets(enabled)
                replyHandler(bar.panelSettings(), nil)
            case "position":
                guard args.count == 2, let position = BarPosition(rawValue: args[1]) else { replyHandler(nil,"Unknown placement"); return }
                popover.close()
                bar.setPosition(position)
                if let row = bar.desktopRow, row.isVisible, !row.usesMenuBar {
                    show("Settings", from: row.menuButton, edge: position)
                } else if let button = bar.main.button {
                    show("Settings", from: button, edge: .menu)
                }
                replyHandler(bar.panelSettings(),nil)
            case "quit":
                replyHandler(true,nil)
                NSApp.terminate(nil)
            case "fit": bar.togglePlacement(); replyHandler(bar.panelSettings(),nil)
            case "extension":
                guard args.count == 3, ["queues","cluster"].contains(args[1]), ["connect","remove"].contains(args[2]) else { replyHandler(nil,"Unknown extension"); return }
                try bar.configureExtension(args[1], connect: args[2] == "connect")
                replyHandler(bar.panelSettings(),nil)
            case "reviewEvents":
                let reasons = Array(args.dropFirst())
                guard Set(reasons).isSubset(of: Set(Chat.reviewReasons)) else { replyHandler(nil,"Unknown review event"); return }
                try bar.saveCollectorSettings(["quickReasons":reasons])
                bar.modified = nil
                bar.refresh()
                replyHandler(true,nil)
            case "setting":
                guard args.count == 3, ["git","pullRequests","messages","claudeUsage","costs","resumeCodex","resumeClaude"].contains(args[1]), ["true","false"].contains(args[2]) else { replyHandler(nil,"Unknown setting"); return }
                try bar.saveCollectorSettings([args[1]:args[2]=="true"]); replyHandler(true,nil)
            case "copy":
                guard args.count == 2 else { replyHandler(nil,"Nothing to copy");return }
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(args[1], forType: .string)
                replyHandler(true,nil)
            case "cli":
                let cmd = Array(args.dropFirst())
                let allowed = ["focus-window","focus","continue","ack","show-scm","clear-queues","info","usage","cost","inventory","search-history","resume","transcript","export","ticket","reset-limit","reset-all-limits","raise-limit","raise-all-limits","node","queue-dependencies"]
                guard let name = cmd.first, allowed.contains(name) else { replyHandler(nil,"Unknown action");return }
                if ["focus-window","focus","resume","show-scm","transcript"].contains(name) { popover.performClose(nil) }
                let python = bar.python
                let invocation = name == "node" ? cmd + ["--source",bar.clusterSource.deletingLastPathComponent().path] : cmd
                run(python, ["-m", "agent_bar"] + invocation, reply: replyHandler)
            case "scheduler":
                guard args.count >= 3, ["queues","cluster"].contains(args[1]),
                      args[1] == "queues" ? bar.queuesEnabled : bar.clusterEnabled else {
                    replyHandler(nil,"Connect the ROTA extension in Settings first"); return
                }
                let fm = FileManager.default
                let paths = [fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/rota").path, "/opt/homebrew/bin/rota", "/usr/local/bin/rota"] +
                    (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/rota" }
                guard let path = paths.first(where: { fm.isExecutableFile(atPath: $0) }) else {
                    replyHandler(nil,"Queue and host adjustments need the ROTA command on this Mac."); return
                }
                if args.count == 6 && args[1] == "queues" && args[2] == "kill" {
                    run(bar.python, ["-m", "agent_bar", "kill-queue", "--pool-id", args[3], "--queue-id", args[4],
                                 "--tag", args[5], "--confirm"], reply: replyHandler)
                } else if args.count == 3 && args[2] == "describe" {
                    let source = args[1] == "queues" ? bar.queueSource.deletingLastPathComponent().appendingPathComponent("cluster-status.json") : bar.clusterSource
                    run(URL(fileURLWithPath: path), ["control","describe","--snapshot",source.path], reply: replyHandler)
                } else if args.count == 4 && args[2] == "apply", args[3].utf8.count < 16_384 {
                    run(URL(fileURLWithPath: path), ["control","apply"], input: Data(args[3].utf8), reply: replyHandler)
                } else { replyHandler(nil,"Unknown scheduler command") }
            case "openLink":
                guard args.count == 2, let url = URL(string: args[1]), url.scheme == "https", url.host != nil else {
                    replyHandler(nil,"Invalid repository link"); return
                }
                replyHandler(NSWorkspace.shared.open(url),nil)
            case "newWindow":
                let code = URL(fileURLWithPath: "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code")
                let task = Process()
                task.executableURL = code
                task.arguments = ["--new-window"]
                try task.run()
                popover.performClose(nil)
                replyHandler(true,nil)
            case "watchGit":
                let marker = bar.file.deletingLastPathComponent().appendingPathComponent("git-watched")
                try Data().write(to: marker, options: .atomic)
                replyHandler(true,nil)
            default: replyHandler(nil,"Unknown panel request")
            }
        } catch { replyHandler(nil,error.localizedDescription) }
    }

    static func sendSchedulerInput(_ data: Data, to writer: FileHandle) throws {
        defer { try? writer.close() }
        // Scope EPIPE handling to this pipe. Other children retain their signal policy.
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try writer.write(contentsOf: data)
    }

    private func run(_ executable: URL, _ arguments: [String], input: Data? = nil, reply: @escaping (Any?, String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let process = Process(), output = Pipe(), stdin = Pipe()
                process.executableURL = executable
                process.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/Applications/Visual Studio Code.app/Contents/Resources/app/bin:/opt/homebrew/bin:/usr/local/bin"
                process.environment = env
                process.standardOutput = output
                if input != nil { process.standardInput = stdin }
                try process.run()
                if let input { try Self.sendSchedulerInput(input, to: stdin.fileHandleForWriting) }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard let json = try? JSONSerialization.jsonObject(with: data) else {
                    throw NSError(domain: "AgentBar", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "No response from " + executable.lastPathComponent])
                }
                let error = (json as? [String:Any])?["error"]
                let reason = error as? String ?? (error as? [String:Any])?["message"] as? String ?? "Command failed"
                DispatchQueue.main.async { reply(process.terminationStatus == 0 ? json : nil, process.terminationStatus == 0 ? nil : reason) }
            } catch { DispatchQueue.main.async { reply(nil,error.localizedDescription) } }
        }
    }
}
