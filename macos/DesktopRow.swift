import AppKit

/// A normal-level panel so the front document owns every pixel of its title bar.
final class DesktopRow: NSPanel {
    struct Control: Equatable {
        let id, title, help: String
        var provider: String?
        var symbol: String?
        var queueOnly = false
    }

    let stack = NSStackView()
    private let spacer = NSView()
    private var handle: NSPanel?
    private var canReveal = false
    let placement = WindowPlacement()
    private let backdrop = RowBackground()
    private(set) var covered = true
    private let activity = NSTextField(labelWithString: "")
    private var reviews: [Control] = []
    private var counters: [Control] = []
    private var icons: [String: NSImage] = [:]
    private var lastLength: CGFloat = -1
    var selected: ((String, NSButton, Bool) -> Void)?
    private(set) var presenting = false
    private(set) lazy var menuButton = button(Control(id: "menu", title: "AB", help: "Agent Bar · Show all chats"))
    func presentControls(_ visible: Bool) {
        presenting = visible
        level = visible ? .floating : .normal
        if visible { orderFrontRegardless() }
        placeOnDesktop()
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    let edge: BarPosition

    init(edge: BarPosition = .top) {
        self.edge = edge
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .normal
        isFloatingPanel = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .ignoresCycle]
        let surface = backdrop
        contentView = surface
        stack.orientation = edge.vertical ? .vertical : .horizontal
        stack.alignment = edge.vertical ? .leading : .centerY
        stack.spacing = edge.vertical ? 6 : 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: edge.vertical ? 6 : 12),
            edge.vertical ? stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 8) : stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            edge.vertical ? stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -8) : stack.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])
        if edge.vertical { stack.widthAnchor.constraint(equalTo: surface.widthAnchor, constant: -12).isActive = true }
        spacer.setContentHuggingPriority(.defaultLow, for: edge.vertical ? .vertical : .horizontal)
        activity.lineBreakMode = .byTruncatingTail
        activity.font = .systemFont(ofSize: 12)
        activity.textColor = .secondaryLabelColor
        setAccessibilityLabel("Agent Bar controls")
    }

    /// Only the small handle floats over an obstructing document while the dropdown is closed.
    private func updateHandle() {
        guard covered, canReveal, !presenting, isVisible else { handle?.orderOut(nil); return }
        if handle == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenNone,.ignoresCycle]
            let grip = NSButton(title: "", target: self, action: #selector(reveal))
            grip.isBordered = false
            grip.wantsLayer = true
            grip.layer?.cornerRadius = 3
            grip.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            grip.layer?.borderColor = NSColor.windowBackgroundColor.cgColor
            grip.layer?.borderWidth = 1
            grip.toolTip = "Show Agent Bar"
            grip.setAccessibilityLabel("Show Agent Bar")
            panel.contentView = grip
            handle = panel
        }
        var rect = NSRect(x: frame.midX-22, y: frame.maxY-6, width: 44, height: 6)
        switch edge {
        case .bottom: rect.origin.y = frame.minY
        case .left, .right:
            rect = NSRect(x: edge == .left ? frame.minX : frame.maxX-6, y: frame.midY-22, width: 6, height: 44)
        default: break
        }
        if handle?.frame != rect { handle?.setFrame(rect, display: true) }
        if handle?.isVisible != true { handle?.orderFrontRegardless() }
    }

    @objc private func reveal() { selected?("menu", menuButton, false) }

    func retire() {
        placement.reset()
        handle?.orderOut(nil)
        orderOut(nil)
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
        if reviews.contains(where: { $0.id == control.id }) {
            button.sendAction(on: [.leftMouseUp,.rightMouseUp,.otherMouseUp])
        }
        if control.queueOnly {
            button.wantsLayer = true
            button.layer?.borderColor = NSColor.secondaryLabelColor.cgColor
            button.layer?.borderWidth = 1
            button.layer?.cornerRadius = 5
        }
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.toolTip = control.help
        button.setAccessibilityLabel(control.help)
        if let provider = control.provider { button.image = icons[provider] }
        if let symbol = control.symbol { button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        button.imagePosition = button.image == nil ? .noImage : .imageLeading
        button.setContentHuggingPriority(.required, for: .horizontal)
        if edge.vertical {
            button.lineBreakMode = .byTruncatingTail
            button.widthAnchor.constraint(lessThanOrEqualToConstant: max(40, frame.width - 12)).isActive = true
        }
        return button
    }

    private func layoutControls() {
        for view in stack.arrangedSubviews where view !== menuButton {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let main = menuButton
        let providers = counters.map(button)
        if main.superview == nil { stack.addArrangedSubview(main) }
        var remaining = (edge.vertical ? frame.height : frame.width) - 24 - (providers + [main]).reduce(CGFloat.zero) { $0 + (edge.vertical ? $1.fittingSize.height : $1.fittingSize.width) + stack.spacing }
        let showStatus = remaining > activity.fittingSize.width + 100 && !activity.stringValue.isEmpty
        if showStatus { remaining -= activity.fittingSize.width + stack.spacing }
        for review in reviews {
            let item = button(review)
            remaining -= (edge.vertical ? item.fittingSize.height : item.fittingSize.width) + stack.spacing
            if remaining < 0 { break } // Every review remains reachable from the main button.
            stack.addArrangedSubview(item)
        }
        stack.addArrangedSubview(spacer)
        if showStatus { stack.addArrangedSubview(activity) }
        for provider in providers { stack.addArrangedSubview(provider) }
        lastLength = edge.vertical ? frame.height : frame.width
    }

    @objc private func choose(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseUp || (event?.type == .otherMouseUp && event?.buttonNumber == 2) || event?.modifierFlags.contains(.control) == true
        selected?(key, sender, secondary)
    }

    func placeOnDesktop() {
        canReveal = false
        defer { updateHandle() }
        covered = true
        guard let primary = NSScreen.screens.first else { orderOut(nil); return }
        let desktop = primary.visibleFrame
        let rect = edge.bar(in: desktop)
        if frame != rect { setFrame(rect, display: true) }
        backdrop.update(screen: primary)
        if lastLength != (edge.vertical ? rect.height : rect.width) { layoutControls() }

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
            let space = edge.remaining(desktop)
            let area = CGRect(x: space.minX, y: primary.frame.maxY - space.maxY, width: space.width, height: space.height)
            let band = CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
            covered = !frame.intersection(band).isEmpty
            if frame.contains(screen) {
                placement.reset()
                if isVisible { orderOut(nil) }
                return
            }
            canReveal = true
            if screen.contains(CGPoint(x: frame.midX, y: frame.midY)), let pid = w[kCGWindowOwnerPID as String] as? Int32 {
                let workspace = CGRect(x: desktop.minX, y: primary.frame.maxY - desktop.maxY, width: desktop.width, height: desktop.height)
                placement.observe(pid: pid, id: number, frame: frame, available: area, workspace: workspace, covered: covered)
            } else { placement.reset() }
            document = number
            if rowFirst { break }
        }
        if document == nil { covered = false; placement.reset() }
        if presenting {
            if !isVisible { orderFrontRegardless() }
            return
        }
        if let document {
            order(.below, relativeTo: document)
        } else if !rowFirst {
            orderFrontRegardless()
        }
    }
}
