import AppKit

/// A normal-level panel so the front document owns every pixel of its title bar.
final class DesktopRow: NSPanel {
    struct Control: Equatable {
        let id, title, help: String
        var provider: String?
    }

    let stack = NSStackView()
    private let spacer = NSView()
    private let activity = NSTextField(labelWithString: "")
    private var reviews: [Control] = []
    private var counters: [Control] = []
    private var icons: [String: NSImage] = [:]
    private var lastWidth: CGFloat = -1
    var selected: ((String, NSButton) -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .normal
        isFloatingPanel = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .ignoresCycle]
        let surface = NSView()
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.cornerRadius = 0
            glass.contentView = surface
            contentView = glass
        } else {
            installMenuMaterial(around: surface)
        }
        #else
        installMenuMaterial(around: surface)
        #endif
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        activity.font = .systemFont(ofSize: 12)
        activity.textColor = .secondaryLabelColor
        setAccessibilityLabel("Agent Bar controls")
    }

    private func installMenuMaterial(around surface: NSView) {
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        effect.material = .menu
        effect.state = .active
        surface.autoresizingMask = [.width, .height]
        surface.frame = effect.bounds
        effect.addSubview(surface)
        contentView = effect
    }

    func update(reviews: [Control], counters: [Control], status: String, icons: [String: NSImage]) {
        guard self.reviews != reviews || self.counters != counters || activity.stringValue != status else { return }
        self.reviews = reviews
        self.counters = counters
        self.icons = icons
        activity.stringValue = status
        layoutControls()
    }

    private func button(_ control: Control) -> NSButton {
        let button = NSButton(title: control.title, target: self, action: #selector(choose(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(control.id)
        button.isBordered = false
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.toolTip = control.help
        button.setAccessibilityLabel(control.help)
        if let provider = control.provider { button.image = icons[provider] }
        if control.id == "menu" { button.image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: nil) }
        button.imagePosition = button.image == nil ? .noImage : .imageLeading
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    private func layoutControls() {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let main = button(Control(id: "menu", title: "Agent Bar", help: "Show all chats"))
        let providers = counters.map(button)
        stack.addArrangedSubview(main)
        var remaining = frame.width - 24 - (providers + [main]).reduce(CGFloat.zero) { $0 + $1.fittingSize.width + stack.spacing }
        let showStatus = remaining > activity.fittingSize.width + 100 && !activity.stringValue.isEmpty
        if showStatus { remaining -= activity.fittingSize.width + stack.spacing }
        for review in reviews {
            let item = button(review)
            remaining -= item.fittingSize.width + stack.spacing
            if remaining < 0 { break } // Every review remains reachable from the main button.
            stack.addArrangedSubview(item)
        }
        stack.addArrangedSubview(spacer)
        if showStatus { stack.addArrangedSubview(activity) }
        for provider in providers { stack.addArrangedSubview(provider) }
        lastWidth = frame.width
    }

    @objc private func choose(_ sender: NSButton) {
        if let key = sender.identifier?.rawValue { selected?(key, sender) }
    }

    func placeOnDesktop() {
        guard let primary = NSScreen.screens.first else { orderOut(nil); return }
        let desktop = primary.visibleFrame
        let rect = NSRect(x: desktop.minX, y: desktop.maxY - 28, width: desktop.width, height: 28)
        if frame != rect { setFrame(rect, display: true) }
        if lastWidth != rect.width { layoutControls() }

        // WindowServer returns windows front to back, with Quartz coordinates measured
        // from the primary display's upper left. Only inspect public geometry and IDs.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { orderOut(nil); return }
        let screen = CGRect(origin: .zero, size: primary.frame.size)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var document: Int?
        var rowFirst = false
        for w in windows where w[kCGWindowLayer as String] as? Int == 0 {
            guard let number = w[kCGWindowNumber as String] as? Int else { continue }
            if number == windowNumber {
                if document != nil { return } // Already immediately below the front document.
                rowFirst = true
                continue
            }
            guard w[kCGWindowOwnerPID as String] as? Int32 != ownPID,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  !screen.intersection(frame).isEmpty, frame.width > 1, frame.height > 1 else { continue }
            if document != nil { break }
            if frame.contains(screen) {
                if isVisible { orderOut(nil) }
                return
            }
            document = number
            if rowFirst { break }
        }
        if let document {
            order(.below, relativeTo: document)
        } else if !rowFirst {
            orderFrontRegardless()
        }
    }
}
