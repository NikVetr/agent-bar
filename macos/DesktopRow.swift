import AppKit

/// An edge of the ordinary desktop, shared across its Spaces.
final class DesktopRow: NSPanel {
    struct Control: Equatable {
        let id, title, help: String
        var provider: String?
        var symbol: String?
        var queueOnly = false
    }

    let stack = NSStackView()
    private let spacer = NSView()
    let placement = WindowPlacement()
    var onScreenWindows = {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String:Any]] ?? []
    }
    private let backdrop = RowBackground()
    private let activity = NSTextField(labelWithString: "")
    private var reviews: [Control] = []
    private var counters: [Control] = []
    private var icons: [String: NSImage] = [:]
    private var lightInk: Bool?
    private var lastLength: CGFloat = -1
    var selected: ((String, NSButton, Bool) -> Void)?
    private(set) lazy var menuButton = PanelButton(target: self, action: #selector(choose(_:)))
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Leave room for a side-facing popover pointer below its rounded top corner or above its bottom corner.
    private static let sidebarEndInset: CGFloat = 30
    let edge: BarPosition

    init(edge: BarPosition = .top) {
        self.edge = edge
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // Keep app palettes below the bar and system menus and the Dock above it.
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .ignoresCycle]
        let surface = NSView()
        contentView = surface
        backdrop.frame = surface.bounds
        backdrop.autoresizingMask = [.width, .height]
        backdrop.vertical = edge.vertical
        surface.addSubview(backdrop)
        stack.orientation = edge.vertical ? .vertical : .horizontal
        stack.alignment = edge.vertical ? .centerX : .centerY
        stack.spacing = edge.vertical ? 6 : 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: edge.vertical ? 3 : 12),
            edge.vertical ? stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: Self.sidebarEndInset) : stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            edge.vertical ? stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -Self.sidebarEndInset) : stack.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])
        if edge.vertical {
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -3).isActive = true
        }
        spacer.setContentHuggingPriority(.defaultLow, for: edge.vertical ? .vertical : .horizontal)
        if edge.vertical {
            activity.widthAnchor.constraint(lessThanOrEqualToConstant: BarPosition.sidebarWidth - 6).isActive = true
        }
        activity.lineBreakMode = .byTruncatingTail
        activity.font = .systemFont(ofSize: 12)
        activity.textColor = .secondaryLabelColor
        setAccessibilityLabel("Agent Bar controls")
    }

    func setBackground(_ style: BarBackground) {
        guard style != backdrop.style else { return }
        backdrop.style = style
        restyleControls()
    }

    func matchMenuAppearance(_ appearance: NSAppearance) {
        let light = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard light != lightInk else { return }
        lightInk = light
        restyleControls()
    }

    private func restyleControls() {
        contentView?.layoutSubtreeIfNeeded()
        func ink(_ view: NSView) -> NSColor? {
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: backdrop)
            return backdrop.ink(at: point) ?? lightInk.map { $0 ? .white : .black }
        }
        if activity.superview != nil { activity.textColor = ink(activity) ?? .secondaryLabelColor }
        for case let button as NSButton in stack.arrangedSubviews {
            styleMenuButton(button, ink: ink(button))
        }
    }

    private func styleMenuButton(_ button: NSButton, ink: NSColor?) {
        if let logo = button as? PanelButton {
            logo.barTint = ink
            return
        }
        button.contentTintColor = ink
        guard !button.title.isEmpty else { return }
        guard let ink else {
            button.attributedTitle = NSAttributedString(string: button.title)
            return
        }
        button.attributedTitle = NSAttributedString(string: button.title, attributes: [
            .foregroundColor: ink, .font: button.font ?? NSFont.menuBarFont(ofSize: 0)
        ])
    }

    var usesMenuBar: Bool { alphaValue == 0 }

    private func useMenuBar(_ use: Bool) {
        guard usesMenuBar != use else { return }
        ignoresMouseEvents = use
        alphaValue = use ? 0 : 1
    }

    func retire() {
        placement.watch(nil)
        placement.reset()
        orderOut(nil)
    }

    func update(reviews: [Control], counters: [Control], status: String, icons: [String: NSImage]) {
        guard self.reviews != reviews || self.counters != counters || activity.stringValue != status else { return }
        self.reviews = reviews
        self.counters = counters
        self.icons = icons
        activity.stringValue = status
        activity.toolTip = status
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
        button.font = .systemFont(ofSize: edge.vertical ? 11 : 13, weight: .medium)
        button.toolTip = control.help
        button.setAccessibilityLabel(control.help)
        if let provider = control.provider { button.image = icons[provider] }
        if let symbol = control.symbol { button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        if button.image != nil {
            button.imagePosition = control.title.isEmpty ? .imageOnly : (edge.vertical ? .imageAbove : .imageLeading)
        }
        button.setContentHuggingPriority(.required, for: .horizontal)
        if edge.vertical {
            button.lineBreakMode = .byTruncatingTail
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.widthAnchor.constraint(lessThanOrEqualToConstant: BarPosition.sidebarWidth - 6).isActive = true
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
        let available = edge.vertical ? frame.height - 2 * Self.sidebarEndInset : frame.width - 24
        var remaining = available - (providers + [main]).reduce(CGFloat.zero) { $0 + (edge.vertical ? $1.fittingSize.height : $1.fittingSize.width) + stack.spacing }
        let statusLength = edge.vertical ? activity.fittingSize.height : activity.fittingSize.width
        let showStatus = remaining > statusLength + 100 && !activity.stringValue.isEmpty
        if showStatus { remaining -= statusLength + stack.spacing }
        for review in reviews {
            let item = button(review)
            remaining -= (edge.vertical ? item.fittingSize.height : item.fittingSize.width) + stack.spacing
            if remaining < 0 { break } // Every review remains reachable from the main button.
            stack.addArrangedSubview(item)
        }
        stack.addArrangedSubview(spacer)
        if showStatus {
            stack.addArrangedSubview(activity)
        }
        for provider in providers { stack.addArrangedSubview(provider) }
        lastLength = edge.vertical ? frame.height : frame.width
        restyleControls()
    }

    @objc private func choose(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseUp || (event?.type == .otherMouseUp && event?.buttonNumber == 2) || event?.modifierFlags.contains(.control) == true
        selected?(key, sender, secondary)
    }

    func placeOnDesktop() {
        guard let primary = NSScreen.screens.first else { retire(); return }
        let desktop = primary.visibleFrame
        let rect = edge.bar(in: desktop)
        if frame != rect { setFrame(rect, display: true) }
        // Fitting exposes the real desktop under the top row. A pinned row still needs
        // a backing so window content cannot show through its controls.
        backdrop.isHidden = backdrop.style.mode == .automatic && edge == .top && placement.enabled
        if !backdrop.isHidden { backdrop.update(screen: primary) }
        if lastLength != (edge.vertical ? rect.height : rect.width) { layoutControls() }

        if !isVisible { orderFrontRegardless() }
        // AppKit keeps the bar on ordinary Spaces when another app enters native full screen.
        // Keep the panel in its Space while transparent so we can detect returning to the desktop.
        guard isOnActiveSpace, placement.enabled else {
            placement.watch(nil)
            placement.reset()
            useMenuBar(false)
            return
        }
        func quartz(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX, y: primary.frame.maxY-r.maxY, width: r.width, height: r.height)
        }
        let band = quartz(rect)
        let screenFrame = quartz(primary.frame)
        let available = quartz(edge.remaining(desktop))
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let trusted = AXIsProcessTrusted()
        let activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        placement.watch(trusted && activePID != ownPID ? activePID : nil)
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        var firstDocument = true
        var overlapsEdge = false
        var candidates: [WindowPlacement.Observation] = []
        for window in onScreenWindows() {
            guard let layer = window[kCGWindowLayer as String] as? Int, (0..<dockLevel).contains(layer),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let id = window[kCGWindowNumber as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 1, frame.height > 1 else { continue }
            guard frame.intersects(screenFrame) else { continue }
            let overlap = frame.intersection(band)
            if !overlap.isEmpty {
                overlapsEdge = true
                if layer == 0, screenFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    candidates.append(.init(pid: pid, id: id, frame: frame, area: available,
                                            point: CGPoint(x: overlap.midX, y: overlap.midY), frontDocument: firstDocument))
                }
            }
            if layer == 0 { firstDocument = false }
        }
        useMenuBar(overlapsEdge)
        if !candidates.isEmpty, trusted { placement.observe(candidates) }
        else { placement.reset() }
    }
}
