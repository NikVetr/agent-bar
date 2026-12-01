import AppKit

struct Chat: Decodable {
    let key, window, project, title, provider, state: String
    let unread_at: [String: Double]
    var label: String { "\(project) · \(title)" }
}

struct Snapshot: Decodable {
    let updated, cutoff: Double
    let rows: [Chat]
}

final class MenuBar: NSObject, NSMenuDelegate {
    let main = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    let python: URL
    let file: URL
    var snapshot: Snapshot?
    var modified: Date?
    var fileNumber: NSNumber?
    var shortcuts: [String: NSStatusItem] = [:]
    var reason = "Waiting for Agent Bar"
    var opening = false

    init(python: URL, file: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/agent-bar/snapshot.json")) {
        self.python = python
        self.file = file
        super.init()
        main.button?.image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: "Agent Bar")
        main.button?.toolTip = "Agent Bar · Open chats"
        main.menu = menu
        menu.delegate = self
        refresh()
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.4
    }

    func refresh() {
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
        for (provider, symbol, name) in [("codex", "command", "Codex"), ("claude", "asterisk", "Claude")] {
            let rows = (snapshot?.rows ?? []).filter { $0.provider == provider && !$0.unread_at.isEmpty }
            guard let data = snapshot, let chat = rows.min(by: {
                ($0.unread_at.values.min()!, $0.key, $0.window) < ($1.unread_at.values.min()!, $1.key, $1.window)
            }) else {
                destinations.removeValue(forKey: provider)
                if let item = shortcuts.removeValue(forKey: provider) { NSStatusBar.system.removeStatusItem(item) }
                continue
            }
            destinations[provider] = Selection(chat: chat, cutoff: data.cutoff)
            if shortcuts[provider] == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                shortcuts[provider] = item
                guard let button = item.button else { continue }
                button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
                button.target = self
                button.action = #selector(openShortcut(_:))
                button.identifier = NSUserInterfaceItemIdentifier(provider)
            }
            shortcuts[provider]?.button?.toolTip = "\(name) · \(chat.label)"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let data = snapshot, !data.rows.isEmpty {
            for chat in data.rows.sorted(by: { ($0.project, $0.title, $0.key) < ($1.project, $1.title, $1.key) }) {
                let item = menu.addItem(withTitle: "\(chat.label) (\(chat.provider.capitalized))",
                                        action: #selector(openMenuChat(_:)), keyEquivalent: "")
                item.toolTip = chat.unread_at.isEmpty ? chat.state : chat.unread_at.keys.sorted().joined(separator: ", ")
                item.target = self
                item.representedObject = Selection(chat: chat, cutoff: data.cutoff)
            }
        } else {
            menu.addItem(withTitle: snapshot == nil ? reason : "No open VS Code chats", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Agent Bar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    struct Selection { let chat: Chat; let cutoff: Double }
    var destinations: [String: Selection] = [:]

    @objc func openMenuChat(_ sender: NSMenuItem) {
        if let selection = sender.representedObject as? Selection { open(selection) }
    }

    @objc func openShortcut(_ sender: NSStatusBarButton) {
        if let provider = sender.identifier?.rawValue, let selection = destinations[provider] { open(selection) }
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
