import AppKit

struct BarBackground: Equatable {
    enum Mode: String { case automatic, wallpaper, solid, gradient }
    let mode: Mode
    let start, end: String
    let startOpacity, endOpacity: Int
    var settings: [String:String] {
        ["mode":mode.rawValue, "start":start, "end":end, "startOpacity":String(startOpacity), "endOpacity":String(endOpacity)]
    }

    init() {
        mode = .automatic
        start = "#30343B"
        end = "#3F6570"
        startOpacity = 100
        endOpacity = 100
    }
    init?(_ settings: [String:String]) {
        guard let mode = Mode(rawValue: settings["mode"] ?? ""),
              let start = settings["start"], let end = settings["end"],
              Self.color(start) != nil, Self.color(end) != nil,
              let startOpacity = Int(settings["startOpacity"] ?? "100"), (0...100).contains(startOpacity),
              let endOpacity = Int(settings["endOpacity"] ?? "100"), (0...100).contains(endOpacity) else { return nil }
        self.mode = mode
        self.start = start
        self.end = end
        self.startOpacity = startOpacity
        self.endOpacity = endOpacity
    }
    static func color(_ hex: String) -> NSColor? {
        guard hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy({ $0.isHexDigit }),
              let rgb = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

/// Back a desktop edge with its wallpaper slice, a solid color or a lengthwise gradient.
final class RowBackground: NSView {
    private var image: NSImage?
    private var url: URL?
    private var screenFrame = NSRect.zero
    private var scaling = NSImageScaling.scaleProportionallyUpOrDown
    private var clip = true
    private var fill = NSColor.clear
    private var nextCheck = Date.distantPast

    var style = BarBackground() {
        didSet {
            guard style != oldValue else { return }
            color = BarBackground.color(style.start)?.withAlphaComponent(CGFloat(style.startOpacity) / 100)
            if style.mode == .gradient, let color, let end = BarBackground.color(style.end)?.withAlphaComponent(CGFloat(style.endOpacity) / 100) {
                gradient = NSGradient(starting: color, ending: end)
            } else { gradient = nil }
            needsDisplay = true
        }
    }
    var vertical = false
    private var color: NSColor?
    private var gradient: NSGradient?

    func ink(at point: NSPoint) -> NSColor? {
        guard style.mode == .solid || style.mode == .gradient else { return nil }
        let t = vertical ? 1 - point.y / max(1, bounds.height) : point.x / max(1, bounds.width)
        guard let rgb = (gradient?.interpolatedColor(atLocation: min(1, max(0, t))) ?? color)?.usingColorSpace(.sRGB),
              rgb.alphaComponent >= 0.5 else { return nil }
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.179 ? .black : .white
    }

    func update(screen: NSScreen) {
        guard style.mode == .automatic || style.mode == .wallpaper else { return }
        guard Date() >= nextCheck || screen.frame != screenFrame else { return }
        let previousFrame = screenFrame
        screenFrame = screen.frame
        nextCheck = Date().addingTimeInterval(5)
        let space = NSWorkspace.shared
        let current = space.desktopImageURL(for: screen)
        let newPicture = current != url
        if newPicture {
            image = current.flatMap { NSImage(contentsOf: $0) }
            url = current
        }
        let options = space.desktopImageOptions(for: screen)
        let mode = (options?[.imageScaling] as? UInt).flatMap(NSImageScaling.init(rawValue:)) ?? .scaleProportionallyUpOrDown
        let clipping = options?[.allowClipping] as? Bool ?? true
        let color = options?[.fillColor] as? NSColor ?? .clear
        guard newPicture || previousFrame != screenFrame || mode != scaling || clipping != clip || color != fill else { return }
        scaling = mode
        clip = clipping
        fill = color
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let gradient { gradient.draw(in: bounds, angle: vertical ? 270 : 0); return }
        if style.mode == .solid, let color { color.setFill(); dirtyRect.fill(); return }
        if style.mode == .wallpaper { NSColor.windowBackgroundColor.setFill(); dirtyRect.fill() }
        fill.setFill()
        dirtyRect.fill()
        guard let image, let window, image.size.width > 0, image.size.height > 0 else { return }
        let size = image.size, screen = screenFrame.size
        let sx = screen.width / size.width, sy = screen.height / size.height
        var scale = clip ? max(sx, sy) : min(sx, sy)
        if scaling == .scaleProportionallyDown { scale = min(1, scale) }
        if scaling == .scaleNone { scale = 1 }
        let target = scaling == .scaleAxesIndependently ? screen : NSSize(width: size.width * scale, height: size.height * scale)
        let dest = NSRect(x: screenFrame.midX - target.width / 2 - window.frame.minX,
                          y: screenFrame.midY - target.height / 2 - window.frame.minY,
                          width: target.width, height: target.height)
        // Draw only this strip, even for a large wallpaper.
        let slice = dest.intersection(dirtyRect)
        guard !slice.isEmpty else { return }
        let source = NSRect(x: (slice.minX - dest.minX) * size.width / dest.width,
                            y: (slice.minY - dest.minY) * size.height / dest.height,
                            width: slice.width * size.width / dest.width, height: slice.height * size.height / dest.height)
        image.draw(in: slice, from: source, operation: .sourceOver, fraction: 1)
    }
}
