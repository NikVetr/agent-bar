import AppKit

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: MenuBar /absolute/path/to/python3\n", stderr)
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let bar = MenuBar(python: URL(fileURLWithPath: CommandLine.arguments[1]))
app.run()
