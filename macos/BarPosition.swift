import AppKit

enum BarPosition: String, CaseIterable {
    case menu, top, left, right, bottom
    var label: String {
        switch self {
        case .menu: return "Native menu bar"
        case .top: return "Below the menu bar"
        case .bottom: return "Bottom"
        case .left: return "Left sidebar"
        case .right: return "Right sidebar"
        }
    }
    static let sidebarWidth: CGFloat = 52
    var vertical: Bool { self == .left || self == .right }

    /// AppKit coordinates. visibleFrame already excludes the system menu bar and Dock.
    func bar(in d: CGRect) -> CGRect {
        let side = min(Self.sidebarWidth, d.width / 4)
        switch self {
        case .left: return CGRect(x: d.minX, y: d.minY, width: side, height: d.height)
        case .right: return CGRect(x: d.maxX-side, y: d.minY, width: side, height: d.height)
        case .bottom: return CGRect(x: d.minX, y: d.minY, width: d.width, height: 28)
        case .top: return CGRect(x: d.minX, y: d.maxY-28, width: d.width, height: 28)
        case .menu: return .zero
        }
    }
    func remaining(_ d: CGRect) -> CGRect {
        let b = bar(in: d)
        switch self {
        case .left: return CGRect(x: b.maxX, y: d.minY, width: d.width-b.width, height: d.height)
        case .right: return CGRect(x: d.minX, y: d.minY, width: d.width-b.width, height: d.height)
        case .bottom: return CGRect(x: d.minX, y: b.maxY, width: d.width, height: d.height-b.height)
        case .top: return CGRect(x: d.minX, y: d.minY, width: d.width, height: d.height-b.height)
        case .menu: return d
        }
    }

    /// Pick the longest continuous part of the edge that leaves desktop widgets clickable.
    func clearStrip(in desktop: CGRect, widgets: [CGRect]) -> CGRect {
        let band = bar(in: desktop)
        let overlaps = widgets.map { $0.intersection(band) }.filter { !$0.isEmpty }
        guard !overlaps.isEmpty else { return band }
        func start(_ r: CGRect) -> CGFloat { vertical ? r.minY : r.minX }
        func end(_ r: CGRect) -> CGFloat { vertical ? r.maxY : r.maxX }
        var cursor = start(band), bestStart = cursor, bestLength: CGFloat = 0
        for r in overlaps.sorted(by: { start($0) < start($1) }) {
            let length = start(r) - cursor
            if length > bestLength { bestStart = cursor; bestLength = length }
            cursor = max(cursor, end(r))
        }
        if end(band) - cursor > bestLength { bestStart = cursor; bestLength = end(band) - cursor }
        return vertical
            ? CGRect(x: band.minX, y: bestStart, width: band.width, height: bestLength)
            : CGRect(x: bestStart, y: band.minY, width: bestLength, height: band.height)
    }
}
