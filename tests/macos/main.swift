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
func writeSnapshot(_ updated: Double, _ reviewed: Bool) throws {
    let rows = [("codex", "first", 20), ("codex", "older", 10), ("claude", "other", 15)].map {
        (provider, key, at) -> [String: Any] in
        ["key": key, "window": "window-" + key, "project": "Shared name", "title": key,
         "state": "finished", "provider": provider, "unread_at": reviewed ? [:] : ["Reply finished": at]]
    }
    let bytes = try JSONSerialization.data(withJSONObject: ["updated": updated, "cutoff": now, "rows": rows])
    try bytes.write(to: file, options: .atomic)
}
try writeSnapshot(now, false)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let bar = MenuBar(python: command, file: file)
precondition(bar.shortcuts.count == 2)
bar.menuNeedsUpdate(bar.menu)
precondition(bar.menu.items.count == 5)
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
bar.shortcuts["codex"]!.button!.performClick(nil)
try expectClick("older")
bar.shortcuts["claude"]!.button!.performClick(nil)
try expectClick("other")
bar.menu.performActionForItem(at: 0)
try expectClick("first")
try writeSnapshot(now, true)
bar.refresh()
precondition(bar.shortcuts.isEmpty)
try writeSnapshot(now - 60, false)
bar.refresh()
precondition(bar.shortcuts.isEmpty && bar.snapshot == nil)
print("AppKit menu, both direct-click shortcuts, review clearing, and stale status passed")
