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
}
