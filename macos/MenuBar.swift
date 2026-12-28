import AppKit

struct Chat: Decodable {
    let key, window, project, title, provider, state: String
    struct Target: Decodable { let kind: String }
    let target: Target?
    let unread_at: [String: Double]
    struct Limit: Decodable {}
    let limited: Limit?
    let queue_counts: Snapshot.QueueCount?
    static let defaultReasons = ["Reply finished","Turn failed","Input needed","Approval needed","Queues finished"]
    static let reviewReasons = defaultReasons + ["Usage limit"]
    func reviewTimes(for reasons: Set<String>) -> [String: Double] {
        unread_at.filter { reasons.contains($0.key == "Turn failed" && limited != nil ? "Usage limit" : $0.key) }
    }
    var canOpen: Bool { ["tab", "codex-editor", "codex-sidebar"].contains(target?.kind ?? "") }
    var label: String { "\(project) · \(title)" }
}

struct Snapshot: Decodable {
    let updated, cutoff: Double
    @propertyWrapper struct ChatRows: Decodable {
        let wrappedValue: [Chat]
        let projectedValue: Int
        init(from decoder: Decoder) throws {
            var list = try decoder.unkeyedContainer(), valid = [Chat](), skipped = 0
            while !list.isAtEnd {
                let row = try list.superDecoder()
                if let chat = try? Chat(from: row) { valid.append(chat) } else { skipped += 1 }
            }
            wrappedValue = valid
            projectedValue = skipped
        }
    }
    @ChatRows var rows: [Chat]
    struct Counts: Decodable { let working, waiting, done, queues: Int? }
    let counts: Counts?
    let usage: [String: Quota]?
    let messages: Messages?
    let tickets: Tickets?
    let scheduler: String?
    let queue_counts: [String: QueueCount]?
    let queue_updated: Double?
}

// Finder launches don't inherit additions from an interactive shell.
let commandEnvironment: [String:String] = {
    var environment = ProcessInfo.processInfo.environment
    let local = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
    environment["PATH"] = [environment["PATH"] ?? "/usr/bin:/bin",
                           "/Applications/Visual Studio Code.app/Contents/Resources/app/bin",
                           "/opt/homebrew/bin", "/usr/local/bin", local].joined(separator: ":")
    return environment
}()

final class MenuBar: NSObject, NSMenuDelegate {
    let main = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let python: URL
    let file: URL
    var snapshot: Snapshot?
    var modified: Date?
    var fileNumber: NSNumber?
    let providers = [("claude", "Claude"), ("codex", "Codex")]
    private let icons = [
        "claude": providerIcon("✳\u{FE0E}", color: NSColor(srgbRed: 230/255, green: 161/255, blue: 135/255, alpha: 1)),
        "codex": providerIcon("⌘", color: NSColor(srgbRed: 121/255, green: 207/255, blue: 191/255, alpha: 1))
    ]
    private(set) lazy var menuButton = PanelButton(target: self, action: #selector(showPanelButton(_:)))
    private let nativeControls = NSStackView()
    private(set) var providerButtons: [String: NSButton] = [:]
    var providerMenus: [String: NSMenu] = [:]
    struct ReviewButton { let item: NSStatusItem; let slot: Int }
    var shortcuts: [String: ReviewButton] = [:]
    var desktopRow: DesktopRow?
    private let settings: UserDefaults
    private var indicators: [BarIndicator] = []
    private var clusterFile: URL
    private struct ClusterSample {
        let modified: Date?
        let data: Data
        let reading: ClusterReading
    }
    private var clusterSample: ClusterSample?
    private var clusterLoading = false
    var clusterData: Data? { clusterSample?.data }
    private(set) var clusterError: String?
    private(set) var panel: Panel?

    @discardableResult
    private func preparePanel() -> Panel {
        if let panel { return panel }
        let dashboard = Panel(bar: self)
        panel = dashboard
        return dashboard
    }
    var clusterEnabled: Bool { settings.bool(forKey: "clusterExtension") }
    var queuesEnabled: Bool { settings.bool(forKey: "queuesExtension") }
    var clusterSource: URL { clusterFile }
    private var extraItems: [String: NSStatusItem] = [:]
    private var edge: BarPosition { BarPosition(rawValue: settings.string(forKey: "barPosition") ?? "") ?? (settings.bool(forKey: "showDesktopRow") ? .top : .menu) }
    var position: BarPosition { edge }
    private var nativeVisibility: Bool?
    var reason = "Waiting for Agent Bar"
    var opening = false

    init(python: URL, file: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/agent-bar/snapshot.json"), settings: UserDefaults = .standard,
        settingsFile: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/agent-bar/settings.json"),
        clusterFile: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/rota/cluster-status.json")) {
        self.clusterFile = settings.string(forKey: "clusterPath").map { URL(fileURLWithPath: $0) } ?? clusterFile
        self.settingsFile = settingsFile
        self.settings = settings
        self.python = python
        self.file = file
        super.init()
        place(main, name: "AgentBar.Menu", position: 180)
        menu.delegate = self
        menuButton.menu = menu
        nativeControls.spacing = 5
        nativeControls.addArrangedSubview(menuButton)
        for (provider, name) in providers {
            let button = NSButton(title: "?", target: self, action: #selector(selectProvider(_:)))
            button.isBordered = false
            button.font = .menuBarFont(ofSize: 0)
            button.identifier = NSUserInterfaceItemIdentifier(provider)
            button.image = icons[provider]
            button.imagePosition = .imageLeading
            nativeControls.addArrangedSubview(button)
            let list = NSMenu(title: name)
            list.delegate = self
            providerButtons[provider] = button
            providerMenus[provider] = list
        }
        if let host = main.button {
            host.title = ""
            host.setAccessibilityElement(false)
            host.addSubview(nativeControls)
            nativeControls.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                nativeControls.centerXAnchor.constraint(equalTo: host.centerXAnchor),
                nativeControls.centerYAnchor.constraint(equalTo: host.centerYAnchor)
            ])
        }
        settings.register(defaults: ["showDesktopRow": true, "fitWindowsBelowRow": true, "moveDesktopWidgets": true])
        if edge != .menu { createDesktopRow() }
        refresh()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.addObserver(self, selector: #selector(refreshPlacement(_:)), name: name, object: nil)
        }
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.4
        DispatchQueue.main.async { [weak self] in self?.preparePanel() }
    }

    // Keep the provider's color when AppKit draws the button on either menu-bar appearance.
    private static func providerIcon(_ symbol: String, color: NSColor) -> NSImage {
        let icon = NSImage(size: NSSize(width: 16, height: 18), flipped: false) { bounds in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let ink = dark ? color.blended(withFraction: 0.18, of: .white) ?? color : color
            let glyph = NSAttributedString(string: symbol, attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: ink,
                .strokeColor: dark ? ink : color.shadow(withLevel: 0.55) ?? color, .strokeWidth: -3
            ])
            let size = glyph.size()
            glyph.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
            return true
        }
        icon.isTemplate = false
        return icon
    }

    // A new item ordinarily starts at the far left of the status area, which can fall behind
    // the camera housing. Seed only our items' initial positions. A user's drag takes precedence.
    private func place(_ item: NSStatusItem, name: String, position: Int) {
        UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position " + name: position])
        item.autosaveName = name
    }

    private func createDesktopRow() {
        let row = DesktopRow(edge: edge)
        row.moveWidgetsOnPlacement = settings.bool(forKey: "moveDesktopWidgets")
        row.setBackground(barBackground)
        row.placement.enabled = settings.bool(forKey: "fitWindowsBelowRow")
        row.placement.needsLayout = { [weak self] in self?.refreshPlacement() }
        row.selected = { [weak self] id, button, secondary in
            guard let self else { return }
            if let selection = self.destinations[id] { self.open(selection, markReviewed: secondary && self.shortcuts[id] != nil) }
            else if id == "menu" || self.indicators.contains(where: { $0.control.id == id }) {
                self.showPanel(id, anchor: button)
            } else if let menu = self.menuForControl(id) {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY), in: button)
            }
        }
        desktopRow = row
        // Let launch or the placement picker finish before presenting a modal alert.
        DispatchQueue.main.async { [weak self] in self?.offerWindowAccessSetup() }
    }

    func offerWindowAccessSetup(trusted: Bool = AXIsProcessTrusted()) {
        let key = "didOfferWindowAccessSetup"
        guard desktopRow?.placement.enabled == true, !settings.bool(forKey: key) else { return }
        settings.set(true, forKey: key)
        guard !trusted else { return }

        let alert = NSAlert()
        alert.messageText = "Keep windows beside Agent Bar"
        let path = (Bundle.main.bundlePath as NSString).abbreviatingWithTildeInPath
        alert.informativeText = "Allow Agent Bar to move and resize windows so both the bar and your window controls stay visible. In Privacy & Security → Accessibility, turn on Agent Bar.\n\nIf Agent Bar is missing, click + and select \(path)."
        alert.addButton(withTitle: "Open Accessibility Settings")
        alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { WindowPlacement.openAccessibilitySettings() }
    }

    private func showPanel(_ id: String, anchor: NSView) {
        let tabs = ["windows":"Windows", "mail":"Messages", "tickets":"Tickets", "queues":"Queues", "cluster":"Cluster"]
        let tab = id.hasPrefix("quota.") ? "Quota" : tabs[id] ?? (["working","waiting"].contains(id) ? id : "Chats")
        preparePanel().show(tab, from: anchor, edge: anchor is NSStatusBarButton || anchor === menuButton ? .menu : edge)
    }

    @objc private func showPanelButton(_ sender: NSButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
            return
        }
        showPanel(sender.identifier?.rawValue ?? "menu", anchor: sender)
    }

    private let settingsFile: URL
    private var collectorSettings: [String:Any] {
        (try? Data(contentsOf: settingsFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String:Any] } ?? [:]
    }

    var queueSource: URL {
        if let path = collectorSettings["queueSnapshot"] as? String { return URL(fileURLWithPath: path) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/rota/queue-progress.tsv")
    }

    private var barBackground: BarBackground {
        (settings.dictionary(forKey: "barBackground") as? [String:String]).flatMap(BarBackground.init) ?? BarBackground()
    }

    func setBackground(_ background: BarBackground) {
        settings.set(background.settings, forKey: "barBackground")
        desktopRow?.setBackground(background)
        refreshPlacement()
    }

    func panelSettings() -> [String:Any] {
        let collector = collectorSettings
        let reasons = collector["quickReasons"] as? [String]
        return ["moveDesktopWidgets":settings.bool(forKey: "moveDesktopWidgets"), "position":edge.rawValue, "barBackground":barBackground.settings, "fit":desktopRow?.placement.enabled ?? false, "trusted":AXIsProcessTrusted(),
                "queues":queuesEnabled, "cluster":clusterEnabled, "collector":collector,
                "reviewEvents":Chat.reviewReasons, "quickReasons":reasons ?? Chat.defaultReasons,
                "display":desktopRow?.screen?.localizedName ?? NSScreen.screens.first?.localizedName ?? "Main display",
                "skippedChats":snapshot?.$rows ?? 0]
    }

    func saveCollectorSettings(_ update: [String:Any]) throws {
        var saved: [String:Any] = [:]
        if FileManager.default.fileExists(atPath: settingsFile.path) {
            guard let current = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsFile)) as? [String:Any] else { throw CocoaError(.fileReadCorruptFile) }
            saved = current
        }
        saved.merge(update) { _, new in new }
        try FileManager.default.createDirectory(at: settingsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: saved, options: [.prettyPrinted,.sortedKeys]).write(to: settingsFile, options: .atomic)
    }

    func configureExtension(_ name: String, connect: Bool) throws {
        if connect {
            let filename = name == "queues" ? "queue-progress.tsv" : "cluster-status.json"
            let picker = NSOpenPanel()
            picker.message = "Choose the ROTA collector folder containing " + filename
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/rota")
            guard picker.runModal() == .OK, let folder = picker.url else { return }
            let source = folder.appendingPathComponent(filename)
            guard FileManager.default.isReadableFile(atPath: source.path) else { throw NSError(domain: "AgentBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "The selected folder does not contain " + filename]) }
            if name == "queues" { try saveCollectorSettings(["scheduler":true, "queueSnapshot":source.path]) }
            else {
                _ = try JSONDecoder().decode(ClusterReading.self, from: Data(contentsOf: source))
                clusterFile = source
                settings.set(source.path, forKey: "clusterPath")
            }
        } else if name == "queues" { try saveCollectorSettings(["scheduler":false]) }
        if name == "cluster" {
            clusterSample = nil
            clusterError = nil
        }
        settings.set(connect, forKey: name + "Extension")
        modified = nil
        refresh()
    }

    func menuForControl(_ id: String) -> NSMenu? {
        if id == "menu" { return menu }
        if let provider = providerMenus[id] { return provider }
        guard let info = indicators.first(where: { $0.control.id == id }) else { return nil }
        let menu = NSMenu(title: info.control.help)
        menu.addItem(withTitle: info.control.help, action: nil, keyEquivalent: "")
        if !info.lines.isEmpty || !info.chats.isEmpty { menu.addItem(.separator()) }
        for line in info.lines { menu.addItem(withTitle: line, action: nil, keyEquivalent: "") }
        if let cutoff = snapshot?.cutoff {
            for chat in info.chats {
                let item = menu.addItem(withTitle: chat.label, action: chat.canOpen ? #selector(openMenuChat(_:)) : nil, keyEquivalent: "")
                item.target = self
                item.representedObject = Selection(chat: chat, cutoff: cutoff)
            }
        }
        return menu
    }

    private var usesMenuBar: Bool { desktopRow?.usesMenuBar ?? true }

    private func updateNativeVisibility() {
        let visible = usesMenuBar
        guard nativeVisibility != visible else { return }
        if !visible, nativeVisibility == true, let row = desktopRow { panel?.followSidebar(row) }
        main.isVisible = visible
        for shortcut in shortcuts.values { shortcut.item.isVisible = visible }
        nativeVisibility = visible
        updateNativeIndicators()
    }

    @objc func togglePlacement() {
        guard let row = desktopRow else { return }
        if AXIsProcessTrusted() {
            row.placement.enabled.toggle()
        } else {
            row.placement.enabled = true
            WindowPlacement.openAccessibilitySettings()
        }
        row.placement.reset()
        settings.set(row.placement.enabled, forKey: "fitWindowsBelowRow")
        refresh()
    }

    @objc func toggleDesktopRow() {
        setPosition(desktopRow == nil ? .top : .menu)
    }

    func setPosition(_ position: BarPosition) {
        desktopRow?.retire()
        desktopRow = nil
        settings.set(position.rawValue, forKey: "barPosition")
        settings.set(position != .menu, forKey: "showDesktopRow")
        if position != .menu { createDesktopRow() }
        nativeVisibility = nil
        modified = nil
        refresh()
    }

    func setMoveDesktopWidgets(_ enabled: Bool) {
        settings.set(enabled, forKey: "moveDesktopWidgets")
        desktopRow?.moveWidgetsOnPlacement = enabled
        refreshPlacement()
    }

    @objc func choosePosition(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String, let position = BarPosition(rawValue: id) { setPosition(position) }
    }

    @objc private func refreshPlacement(_ notification: Notification? = nil) {
        if let row = desktopRow {
            if row.edge == .top { row.matchMenuAppearance(main.button?.effectiveAppearance ?? NSApp.effectiveAppearance) }
            row.placeOnDesktop()
        }
        updateNativeVisibility()
    }

    func refresh() {
        refreshPlacement()
        refreshCluster()
        refreshStatus()
    }

    // A mounted folder can block even a metadata lookup. Never queue up
    // additional reads or replace the last good sample on a transient failure.
    private func refreshCluster() {
        guard clusterEnabled, !clusterLoading else { return }
        clusterLoading = true
        let source = clusterFile
        let last = clusterError == nil ? clusterSample?.modified : nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result<ClusterSample?, Error> {
                let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
                let stamp = attrs[.modificationDate] as? Date
                if let stamp, stamp == last { return nil }
                let data = try Data(contentsOf: source)
                let reading = try JSONDecoder().decode(ClusterReading.self, from: data)
                return ClusterSample(modified: stamp, data: data, reading: reading)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.clusterLoading = false
                guard self.clusterEnabled, source == self.clusterFile else { return }
                switch result {
                case .success(let sample):
                    guard let sample else { return }
                    self.clusterSample = sample
                    self.clusterError = nil
                case .failure(let error):
                    guard self.clusterError != error.localizedDescription else { return }
                    self.clusterError = error.localizedDescription
                }
                self.refreshStatus(clusterChanged: true)
            }
        }
    }

    private func refreshStatus(clusterChanged: Bool = false) {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            let date = attrs[.modificationDate] as? Date
            let number = attrs[.systemFileNumber] as? NSNumber
            let sameFile = date == modified && number == fileNumber
            if sameFile, !clusterChanged, let previous = snapshot, Date().timeIntervalSince1970 - previous.updated <= 25 {
                return
            }
            if sameFile && !clusterChanged && snapshot == nil { return }
            snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
            modified = date
            fileNumber = number
            if let data = snapshot, Date().timeIntervalSince1970 - data.updated > 25 {
                snapshot = nil
                reason = "Agent Bar has stopped updating"
            }
        } catch {
            snapshot = nil
            modified = nil
            fileNumber = nil
            reason = FileManager.default.fileExists(atPath: file.path) ? "Cannot read Agent Bar status" : "Waiting for Agent Bar"
        }
        panel?.refreshIfOpen()
        let rows = snapshot?.rows ?? []
        var seen = Set<String>()
        let savedReasons = collectorSettings["quickReasons"] as? [String]
        var enabledReasons = Set(savedReasons ?? Chat.defaultReasons)
        if !queuesEnabled { enabledReasons.remove("Queues finished") }
        let eligible = rows.compactMap { chat -> (chat: Chat, since: Double, onlyQueues: Bool)? in
            guard chat.canOpen else { return nil }
            let events = chat.reviewTimes(for: enabledReasons)
            guard let oldest = events.values.min() else { return nil }
            return (chat, oldest, events.count == 1 && events["Queues finished"] != nil)
        }.sorted { ($0.since, $0.chat.key, $0.chat.window) < ($1.since, $1.chat.key, $1.chat.window) }
        let reviews = eligible.filter { seen.insert($0.chat.key).inserted }
        let onlyQueues = Set(reviews.filter { $0.onlyQueues }.map { $0.chat.key })
        let ready = reviews.map { $0.chat }
        for (provider, name) in providers {
            guard let button = providerButtons[provider] else { continue }
            let open = Set(rows.filter { $0.provider == provider }.map(\.key)).count
            let pending = ready.filter { $0.provider == provider }
            let count = snapshot == nil ? "?" : "\(pending.count)/\(open)"
            button.title = count
            button.setAccessibilityLabel("\(name), \(pending.count) need review, \(open) open")
            if let chat = pending.first, let data = snapshot {
                button.toolTip = "\(name) · Open oldest review · \(chat.label)"
                destinations[provider] = Selection(chat: chat, cutoff: data.cutoff)
            } else {
                destinations.removeValue(forKey: provider)
                button.toolTip = snapshot == nil ? reason : "\(name) · Show open chats"
            }
        }

        main.length = ceil(nativeControls.fittingSize.width) + 8

        for key in Set(shortcuts.keys).subtracting(seen) {
            if let shortcut = shortcuts.removeValue(forKey: key) { NSStatusBar.system.removeStatusItem(shortcut.item) }
            destinations.removeValue(forKey: key)
        }
        let totals = Dictionary(grouping: ready, by: \.project).mapValues(\.count)
        var ordinal: [String: Int] = [:]
        var usedSlots = Set(shortcuts.values.map(\.slot))
        for chat in ready {
            let item: NSStatusItem
            if let existing = shortcuts[chat.key] {
                item = existing.item
            } else {
                item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                var slot = 0
                while usedSlots.contains(slot) { slot += 1 }
                usedSlots.insert(slot)
                place(item, name: "AgentBar.Review.\(slot)", position: 310 + 55 * slot)
                shortcuts[chat.key] = ReviewButton(item: item, slot: slot)
                item.isVisible = usesMenuBar
                item.button?.identifier = NSUserInterfaceItemIdentifier(chat.key)
                item.button?.image = icons[chat.provider]
                item.button?.imagePosition = .imageLeading
                item.button?.target = self
                item.button?.action = #selector(openShortcut(_:))
                item.button?.sendAction(on: [.leftMouseUp,.rightMouseUp,.otherMouseUp])
            }
            ordinal[chat.project, default: 0] += 1
            let project = chat.project.count > 9 ? String(chat.project.prefix(8)) + "…" : chat.project
            let number = totals[chat.project] == 1 ? "" : " \(ordinal[chat.project]!)"
            let name = chat.provider == "claude" ? "Claude" : "Codex"
            let queueOnly = onlyQueues.contains(chat.key)
            let counts = chat.queue_counts ?? snapshot?.queue_counts?[chat.project]
            let suffix = queueOnly ? counts.map { " Q \($0.done)/\($0.total)" } ?? " Q" : ""
            item.button?.title = project + number + suffix
            item.button?.wantsLayer = true
            item.button?.layer?.borderWidth = queueOnly ? 1 : 0
            item.button?.layer?.borderColor = NSColor.secondaryLabelColor.cgColor
            item.button?.layer?.cornerRadius = 5
            item.button?.toolTip = "\(name) · \(chat.label)" + (queueOnly ? " · Queues finished" : "") + " · Right-click to mark reviewed"
            item.button?.setAccessibilityLabel("Open \(name) chat: \(chat.label)")
            if let data = snapshot { destinations[chat.key] = Selection(chat: chat, cutoff: data.cutoff) }
        }
        let now = Date().timeIntervalSince1970
        indicators = snapshot?.indicators(now: now) ?? []
        if !queuesEnabled { indicators.removeAll { $0.control.id == "queues" } }
        if clusterEnabled, let sample = clusterSample { indicators.append(sample.reading.indicator(now: now)) }
        updateNativeIndicators()
        if let row = desktopRow {
            let counters = providers.compactMap { provider, name -> DesktopRow.Control? in
                guard let b = providerButtons[provider] else { return nil }
                return DesktopRow.Control(id: provider, title: b.title, help: b.toolTip ?? name, provider: provider)
            }
            let reviews = ready.compactMap { chat -> DesktopRow.Control? in
                guard let b = shortcuts[chat.key]?.item.button else { return nil }
                return DesktopRow.Control(id: chat.key, title: b.title, help: b.toolTip ?? chat.label, provider: chat.provider, queueOnly: onlyQueues.contains(chat.key))
            }
            row.update(reviews: reviews, counters: counters + indicators.map(\.control), status: snapshot == nil ? reason : "", icons: icons)
        }
    }

    private func updateNativeIndicators() {
        let wanted = usesMenuBar ? Set(indicators.map { $0.control.id }) : []
        for id in Set(extraItems.keys).subtracting(wanted) {
            if let item = extraItems.removeValue(forKey: id) { NSStatusBar.system.removeStatusItem(item) }
        }
        for info in indicators where wanted.contains(info.control.id) {
            let key = info.control.id
            let item = extraItems[key] ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            extraItems[key] = item
            item.button?.title = info.control.title
            item.button?.toolTip = info.control.help
            item.button?.image = info.control.provider.flatMap { icons[$0] } ?? info.control.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            item.button?.imagePosition = .imageLeading
            item.button?.identifier = NSUserInterfaceItemIdentifier(key)
            item.button?.target = self
            item.button?.action = #selector(showPanelButton(_:))
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let provider = providerMenus.first { $0.value === menu }?.key
        let rows = snapshot?.rows.filter { provider == nil || $0.provider == provider } ?? []
        if let data = snapshot, !rows.isEmpty {
            for chat in rows.sorted(by: { ($0.project, $0.title, $0.key) < ($1.project, $1.title, $1.key) }) {
                let item = menu.addItem(withTitle: "\(chat.label) (\(chat.provider.capitalized))",
                                        action: chat.canOpen ? #selector(openMenuChat(_:)) : nil, keyEquivalent: "")
                item.toolTip = chat.unread_at.isEmpty ? chat.state : chat.unread_at.keys.sorted().joined(separator: ", ")
                item.target = self
                item.representedObject = Selection(chat: chat, cutoff: data.cutoff)
            }
        } else {
            let empty = provider.map { "No open " + $0.capitalized + " chats in VS Code" } ?? "No open VS Code chats"
            menu.addItem(withTitle: snapshot == nil ? reason : empty, action: nil, keyEquivalent: "")
        }
        guard menu === self.menu else { return }
        menu.addItem(.separator())
        let choices = NSMenu()
        for position in BarPosition.allCases {
            let pick = choices.addItem(withTitle: position.label, action: #selector(choosePosition(_:)), keyEquivalent: "")
            pick.representedObject = position.rawValue
            pick.target = self
            pick.state = edge == position ? .on : .off
        }
        menu.addItem(withTitle: "Placement", action: nil, keyEquivalent: "").submenu = choices
        if let row = desktopRow {
            let title = AXIsProcessTrusted() ? "Keep space for Agent Bar" : "Allow Agent Bar to make room…"
            let fit = menu.addItem(withTitle: title, action: #selector(togglePlacement), keyEquivalent: "")
            fit.target = self
            fit.state = row.placement.enabled && AXIsProcessTrusted() ? .on : .off
            if !indicators.isEmpty {
                let summary = NSMenu()
                for info in indicators {
                    let entry = summary.addItem(withTitle: info.control.help, action: nil, keyEquivalent: "")
                    entry.submenu = menuForControl(info.control.id)
                }
                menu.addItem(withTitle: "Status", action: nil, keyEquivalent: "").submenu = summary
            }
        }
        menu.addItem(withTitle: "Quit Agent Bar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    struct Selection { let chat: Chat; let cutoff: Double }
    var destinations: [String: Selection] = [:]

    @objc func openMenuChat(_ sender: NSMenuItem) {
        if let selection = sender.representedObject as? Selection { open(selection) }
    }

    @objc private func selectProvider(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        if let selection = destinations[id] { open(selection) }
        else { providerMenus[id]?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender) }
    }

    @objc func openShortcut(_ sender: NSStatusBarButton) {
        if let id = sender.identifier?.rawValue, let selection = destinations[id] {
            let event = NSApp.currentEvent
            let secondary = event?.type == .rightMouseUp || (event?.type == .otherMouseUp && event?.buttonNumber == 2) || event?.modifierFlags.contains(.control) == true
            open(selection, markReviewed: secondary && shortcuts[id] != nil)
        }
    }

    func open(_ selection: Selection, markReviewed: Bool = false) {
        guard !opening else { return }
        opening = true
        let task = Process(), output = Pipe()
        task.executableURL = python
        task.environment = commandEnvironment
        let action = markReviewed ? ["ack",selection.chat.key] : ["focus",selection.chat.key,selection.chat.window]
        task.arguments = ["-m","agent_bar"] + action + [String(selection.cutoff)]
        task.standardOutput = output
        task.terminationHandler = { process in
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async {
                self.opening = false
                if process.terminationStatus != 0 {
                    struct Failure: Decodable { let error: String }
                    let reply = try? JSONDecoder().decode(Failure.self, from: bytes)
                    self.showError(reply?.error ?? "Could not open the conversation.")
                }
                self.refresh()
            }
        }
        do { try task.run() } catch { opening = false; showError(error.localizedDescription) }
    }

    func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Chat action failed"
        alert.informativeText = message
        alert.runModal()
    }
}
