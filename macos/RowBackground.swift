import AppKit

/// Paint the slice of the desktop picture directly below the menu bar, including its screen crop.
final class RowBackground: NSView {
    private var image: NSImage?
    private var url: URL?
    private var screenFrame = NSRect.zero
    private var scaling = NSImageScaling.scaleProportionallyUpOrDown
    private var clip = true
    private var fill = NSColor.clear
    private var nextCheck = Date.distantPast

    private var menuShade: NSGradient?

    func shadeForMenu(lightInk: Bool) {
        let color: NSColor = lightInk ? .black : .white
        menuShade = NSGradient(colorsAndLocations: (color.withAlphaComponent(0.12), 0),
                               (color.withAlphaComponent(0.02), 0.35),
                               (color.withAlphaComponent(0.02), 0.5),
                               (color.withAlphaComponent(0.22), 1))
        needsDisplay = true
    }

    func update(screen: NSScreen) {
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
        defer { menuShade?.draw(in: bounds, angle: 0) }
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
