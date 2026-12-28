import AppKit
import OSLog

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let python: URL
var collector: Process?
if CommandLine.arguments.count == 2 {
    python = URL(fileURLWithPath: CommandLine.arguments[1])
} else if CommandLine.arguments.count == 1,
          let path = Bundle.main.object(forInfoDictionaryKey: "AgentBarPython") as? String {
    python = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    // A native bundle executable gives Accessibility a single identifiable application.
    let status = Process()
    status.executableURL = python
    status.environment = commandEnvironment
    status.arguments = ["-m", "agent_bar", "status"]
    status.standardOutput = FileHandle.nullDevice
    do {
        try status.run()
        status.waitUntilExit()
        if status.terminationStatus != 0 {
            let server = Process()
            server.executableURL = python
            server.environment = commandEnvironment
            server.arguments = ["-u", "-m", "agent_bar", "serve"]
            let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/AgentBar")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let log = logs.appendingPathComponent("collector.log")
            if !FileManager.default.fileExists(atPath: log.path) {
                try Data().write(to: log, options: .withoutOverwriting)
            }
            let output = try FileHandle(forWritingTo: log)
            try output.seekToEnd()
            server.standardOutput = output
            server.standardError = output
            try server.run()
            collector = server
        }
    } catch {
        NSAlert(error: error).runModal()
        exit(1)
    }
} else {
    fputs("Usage: MenuBar /absolute/path/to/python3\n", stderr)
    exit(2)
}
let stop = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: app, queue: .main) { _ in
    if let collector, collector.isRunning { collector.terminate() }
}
let bar = MenuBar(python: python)
let layoutLog = Logger(subsystem: "dev.vetr.agent-bar.prototype", category: "placement")
layoutLog.notice("Placement \(bar.position.rawValue, privacy: .public), fit windows \(bar.desktopRow?.placement.enabled == true), Accessibility \(AXIsProcessTrusted())")
app.run()
