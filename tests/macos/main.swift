// Exercise AppKit's actual menu and button actions without opening personal chats.
import AppKit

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
    let bytes = try JSONSerialization.data(withJSONObject: ["updated": updated, "cutoff": now, "rows": rows])
    try bytes.write(to: file, options: .atomic)
}
try writeSnapshot(now, false)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let preferences = UserDefaults(suiteName: UUID().uuidString)!
let bar = MenuBar(python: command, file: file, settings: preferences)
precondition(bar.shortcuts.count == 3 && bar.providerItems.count == 2)
precondition(bar.main.button?.title == "AB")
precondition(bar.providerItems["codex"]?.button?.title == "2/2")
for (provider, item) in bar.providerItems {
    let icon = item.button!.image!
    precondition(!icon.isTemplate && item.button!.imagePosition == .imageLeading)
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
precondition(bar.menu.items.count == 6)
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
bar.providerItems["codex"]!.button!.performClick(nil)
try expectClick("older")
bar.providerItems["claude"]!.button!.performClick(nil)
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
precondition(controls.map { $0.identifier!.rawValue } == ["menu", "older", "other", "first", "claude", "codex"])
controls.first { $0.identifier?.rawValue == "codex" }!.performClick(nil)
try expectClick("older")
controls.first { $0.identifier?.rawValue == "first" }!.performClick(nil)
try expectClick("first")
bar.toggleDesktopRow()
precondition(bar.desktopRow == nil && !preferences.bool(forKey: "showDesktopRow"))
bar.toggleDesktopRow()
precondition(bar.desktopRow != nil && preferences.bool(forKey: "showDesktopRow"))
bar.menu.performActionForItem(at: 0)
try expectClick("first")
try writeSnapshot(now, true)
bar.refresh()
precondition(bar.shortcuts.isEmpty)
let codexMenu = bar.providerItems["codex"]!.menu!
bar.menuNeedsUpdate(codexMenu)
precondition(codexMenu.items.count == 2)
codexMenu.performActionForItem(at: 1)
try expectClick("older")
try writeSnapshot(now, false, empty: true)
bar.refresh()
precondition(bar.providerItems["codex"]?.button?.title == "0/0")
precondition(bar.providerItems["codex"]?.button?.image != nil)
bar.menuNeedsUpdate(codexMenu)
precondition(codexMenu.items.first?.title == "No open Codex chats in VS Code")
try writeSnapshot(now - 60, false)
bar.refresh()
precondition(bar.shortcuts.isEmpty && bar.snapshot == nil)
precondition(bar.providerItems["codex"]?.button?.title == "?")
try writeSnapshot(now, false)
bar.refresh()
precondition(bar.providerItems["codex"]?.menu == nil)
bar.providerItems["codex"]!.button!.performClick(nil)
try expectClick("older")
print("Persistent provider counters, per-chat clicks, idle menus, and stale status passed")
