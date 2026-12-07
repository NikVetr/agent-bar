import AppKit
import Darwin
import WebKit

/// The popover loads only bundled assets. User content reaches WebKit as JSON, never as JavaScript source.
final class Panel: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private static let preferredSize = NSSize(width: 690, height: 620)
    private let popover = NSPopover()
    let web: WKWebView
    private let assets: URL
    private weak var bar: MenuBar?
    private var tab = "Chats"
    private var loaded = false
    private weak var pointerAnchor: NSView?
    private weak var pointerWindow: NSWindow?
    private let pointerMask = CAShapeLayer()

    init(bar: MenuBar) {
        self.bar = bar
        let development = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Panel")
        assets = Bundle.main.url(forResource: "Panel", withExtension: nil) ?? development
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
        view.view = web
        popover.contentViewController = view
        popover.behavior = .transient
        popover.animates = false
        web.loadFileURL(assets.appendingPathComponent("index.html"), allowingReadAccessTo: assets)
    }

    func show(_ tab: String, from button: NSView, edge: BarPosition) {
        if popover.isShown { popover.close() }
        self.tab = tab
        attach(to: button, edge: edge)
        if loaded { selectTab() }
        else if !web.isLoading { web.loadFileURL(assets.appendingPathComponent("index.html"), allowingReadAccessTo: assets) }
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
        popover.contentSize = NSSize(width: min(Self.preferredSize.width, size.width-40), height: min(Self.preferredSize.height, size.height-60))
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

    // Trim the native chevron to a point. AppKit still positions, shades and dismisses the popover.
    @objc private func taperPointer() {
        guard let anchor = pointerAnchor, let source = anchor.window, let window = web.window,
              let frame = web.superview else { return }
        let body = frame.convert(web.bounds, from: web)
        let center = CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)
        let point = frame.convert(window.convertPoint(fromScreen: source.convertPoint(toScreen: anchor.convert(center, to: nil))), from: nil)
        let bounds = frame.bounds
        // AppKit can flip the requested edge when the button is near a screen corner.
        let sides: [(distance: CGFloat, base: CGPoint, normal: CGVector)] = [
            (point.y - body.maxY, CGPoint(x: point.x, y: body.maxY + 1), CGVector(dx: 0, dy: 1)),
            (body.minY - point.y, CGPoint(x: point.x, y: body.minY - 1), CGVector(dx: 0, dy: -1)),
            (point.x - body.maxX, CGPoint(x: body.maxX + 1, y: point.y), CGVector(dx: 1, dy: 0)),
            (body.minX - point.x, CGPoint(x: body.minX - 1, y: point.y), CGVector(dx: -1, dy: 0)),
        ]
        guard let side = sides.max(by: { $0.distance < $1.distance }), side.distance > 0 else {
            if frame.layer?.mask === pointerMask { frame.layer?.mask = nil }
            return
        }
        let base = side.base, normal = side.normal
        func tipPoint(across: CGFloat, out: CGFloat) -> CGPoint {
            CGPoint(x: base.x + across * normal.dy + out * normal.dx,
                    y: base.y - across * normal.dx + out * normal.dy)
        }
        // Clip only the small patch around the native arrow. Leave the body's rim and shadow intact.
        let path = CGMutablePath()
        path.addRect(bounds)
        for sign: CGFloat in [-1, 1] {
            path.move(to: tipPoint(across: 0, out: 9))
            path.addLine(to: tipPoint(across: sign * 11, out: 0))
            path.addLine(to: tipPoint(across: sign * 25, out: 0))
            path.addLine(to: tipPoint(across: sign * 25, out: 25))
            path.addLine(to: tipPoint(across: 0, out: 25))
            path.closeSubpath()
        }
        frame.wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pointerMask.contentsScale = window.backingScaleFactor
        pointerMask.frame = bounds
        pointerMask.fillRule = .evenOdd
        pointerMask.path = path
        frame.layer?.mask = pointerMask
        CATransaction.commit()
        window.invalidateShadow()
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
        decisionHandler(action.request.url?.standardizedFileURL == assets.appendingPathComponent("index.html").standardizedFileURL ? .allow : .cancel)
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
            case "barBackground":
                guard args.count == 4, let background = BarBackground(["mode":args[1],"start":args[2],"end":args[3]]) else {
                    replyHandler(nil,"Invalid bar background"); return
                }
                bar.setBackground(background)
                replyHandler(background.settings,nil)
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
                let allowed = ["focus-window","focus","continue","ack","show-scm","clear-queues","info","usage","cost","inventory","search-history","resume","transcript","export","ticket","reset-limit","reset-all-limits","raise-limit","node","queue-dependencies"]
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
                if args.count == 3 && args[2] == "describe" {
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
