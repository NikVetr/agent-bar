import AppKit

struct Chat: Decodable {
    let key, window, project, title, provider, state: String
    struct Target: Decodable { let kind: String }
    let target: Target?
    let unread_at: [String: Double]
    var canOpen: Bool { ["tab", "codex-editor", "codex-sidebar"].contains(target?.kind ?? "") }
    var label: String { "\(project) · \(title)" }
}

struct Snapshot: Decodable {
    let updated, cutoff: Double
    let rows: [Chat]
    struct Counts: Decodable { let working, waiting: Int? }
    let counts: Counts?
}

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
    var providerItems: [String: NSStatusItem] = [:]
    var providerMenus: [String: NSMenu] = [:]
    struct ReviewButton { let item: NSStatusItem; let slot: Int }
    var shortcuts: [String: ReviewButton] = [:]
    var desktopRow: DesktopRow?
    private let settings: UserDefaults
    var reason = "Waiting for Agent Bar"
    var opening = false

    init(python: URL, file: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/agent-bar/snapshot.json"), settings: UserDefaults = .standard) {
        self.settings = settings
        self.python = python
        self.file = file
        super.init()
        place(main, name: "AgentBar.Menu", position: 180)
        main.button?.title = "AB"
        main.button?.font = .systemFont(ofSize: 13, weight: .semibold)
        main.button?.setAccessibilityLabel("Agent Bar")
        main.button?.toolTip = "Agent Bar · Open chats"
        main.menu = menu
        menu.delegate = self
        for (provider, name) in providers {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            place(item, name: "AgentBar." + name, position: provider == "claude" ? 220 : 260)
            item.button?.identifier = NSUserInterfaceItemIdentifier(provider)
            item.button?.image = icons[provider]
            item.button?.imagePosition = .imageLeading
            let list = NSMenu(title: name)
            list.delegate = self
            providerItems[provider] = item
            providerMenus[provider] = list
        }
        settings.register(defaults: ["showDesktopRow": true])
        if settings.bool(forKey: "showDesktopRow") { createDesktopRow() }
        refresh()
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.4
    }

    // Keep the provider's color when AppKit draws the button on either menu-bar appearance.
    private static func providerIcon(_ symbol: String, color: NSColor) -> NSImage {
        let icon = NSImage(size: NSSize(width: 16, height: 18), flipped: false) { bounds in
            let glyph = NSAttributedString(string: symbol, attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: color,
                .strokeColor: color.shadow(withLevel: 0.55) ?? color, .strokeWidth: -3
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
        let row = DesktopRow()
        row.selected = { [weak self] id, button in
            guard let self else { return }
            if let selection = self.destinations[id] { self.open(selection) }
            else if let menu = id == "menu" ? self.menu : self.providerMenus[id] {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY), in: button)
            }
        }
        desktopRow = row
    }

    @objc func toggleDesktopRow() {
        if let row = desktopRow {
            row.orderOut(nil)
            desktopRow = nil
        } else {
            createDesktopRow()
            modified = nil
            refresh()
        }
        settings.set(desktopRow != nil, forKey: "showDesktopRow")
    }

    func refresh() {
        desktopRow?.placeOnDesktop()
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            let date = attrs[.modificationDate] as? Date
            let number = attrs[.systemFileNumber] as? NSNumber
            let sameFile = date == modified && number == fileNumber
            if sameFile, let previous = snapshot, Date().timeIntervalSince1970 - previous.updated <= 25 {
                return
            }
            if sameFile && snapshot == nil { return }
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
        let rows = snapshot?.rows ?? []
        var seen = Set<String>()
        let ready = rows.filter { $0.canOpen && !$0.unread_at.isEmpty }.sorted {
            ($0.unread_at.values.min()!, $0.key, $0.window) < ($1.unread_at.values.min()!, $1.key, $1.window)
        }.filter { seen.insert($0.key).inserted }
        for (provider, name) in providers {
            guard let item = providerItems[provider], let button = item.button else { continue }
            let open = Set(rows.filter { $0.provider == provider }.map(\.key)).count
            let pending = ready.filter { $0.provider == provider }
            let count = snapshot == nil ? "?" : "\(pending.count)/\(open)"
            button.title = count
            button.setAccessibilityLabel("\(name), \(pending.count) need review, \(open) open")
            if let chat = pending.first, let data = snapshot {
                item.menu = nil
                button.target = self
                button.action = #selector(openShortcut(_:))
                button.toolTip = "\(name) · Open oldest review · \(chat.label)"
                destinations[provider] = Selection(chat: chat, cutoff: data.cutoff)
            } else {
                destinations.removeValue(forKey: provider)
                button.toolTip = snapshot == nil ? reason : "\(name) · Show open chats"
                item.menu = providerMenus[provider]
            }
        }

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
                item.button?.identifier = NSUserInterfaceItemIdentifier(chat.key)
                item.button?.image = icons[chat.provider]
                item.button?.imagePosition = .imageLeading
                item.button?.target = self
                item.button?.action = #selector(openShortcut(_:))
            }
            ordinal[chat.project, default: 0] += 1
            let project = chat.project.count > 9 ? String(chat.project.prefix(8)) + "…" : chat.project
            let number = totals[chat.project] == 1 ? "" : " \(ordinal[chat.project]!)"
            let name = chat.provider == "claude" ? "Claude" : "Codex"
            item.button?.title = project + number
            item.button?.toolTip = "\(name) · \(chat.label)"
            item.button?.setAccessibilityLabel("Open \(name) chat: \(chat.label)")
            if let data = snapshot { destinations[chat.key] = Selection(chat: chat, cutoff: data.cutoff) }
        }
        if let row = desktopRow {
            let counters = providers.compactMap { provider, name -> DesktopRow.Control? in
                guard let b = providerItems[provider]?.button else { return nil }
                return DesktopRow.Control(id: provider, title: "\(name) \(b.title)", help: b.toolTip ?? name, provider: provider)
            }
            let reviews = ready.compactMap { chat -> DesktopRow.Control? in
                guard let b = shortcuts[chat.key]?.item.button else { return nil }
                return DesktopRow.Control(id: chat.key, title: b.title, help: b.toolTip ?? chat.label, provider: chat.provider)
            }
            let status = snapshot?.counts.map { "\($0.working ?? 0) working  ·  \($0.waiting ?? 0) waiting" }
            row.update(reviews: reviews, counters: counters, status: snapshot == nil ? reason : status ?? "", icons: icons)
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
        let toggle = menu.addItem(withTitle: desktopRow == nil ? "Show second row" : "Hide second row",
                                  action: #selector(toggleDesktopRow), keyEquivalent: "")
        toggle.target = self
        menu.addItem(withTitle: "Quit Agent Bar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    struct Selection { let chat: Chat; let cutoff: Double }
    var destinations: [String: Selection] = [:]

    @objc func openMenuChat(_ sender: NSMenuItem) {
        if let selection = sender.representedObject as? Selection { open(selection) }
    }

    @objc func openShortcut(_ sender: NSStatusBarButton) {
        if let id = sender.identifier?.rawValue, let selection = destinations[id] { open(selection) }
    }

    func open(_ selection: Selection) {
        guard !opening else { return }
        opening = true
        let task = Process(), output = Pipe()
        task.executableURL = python
        task.arguments = ["-m", "agent_bar", "focus", selection.chat.key, selection.chat.window, String(selection.cutoff)]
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
        alert.messageText = "Could not open chat"
        alert.informativeText = message
        alert.runModal()
    }
}
