import Foundation

/// Screen coordinates are AppKit's bottom-up points. The camera and the
/// surrounding menu bar always pass through to their existing receivers.
public struct ActivityGeometry: Equatable, Sendable {
    public enum Zone: Equatable { case outside, camera, left, right, body }
    public let attached: Bool
    public let systemIsland: Bool
    public let compact: CGRect
    public let expanded: CGRect
    public let camera: CGRect
    public let canvas: CGRect
    public let left: CGRect
    public let right: CGRect
    public var topGap: CGFloat { canvas.maxY - compact.maxY }
    public var wingWidth: CGFloat { (compact.width - camera.width) / 2 }
    /// The buttons start at the top edge. Their midpoint and the silhouette's
    /// midpoint differ. Align the ink to the physical camera in SwiftUI's
    /// top-down coordinates, keeping the whole first screen row clickable.
    public var glyphOffsetY: CGFloat { left.midY - (attached ? camera.midY : compact.midY) }

    public init?(metrics: ScreenMetrics, placement: PanelPlacement) {
        let bounds = metrics.visibleFrame
        guard bounds.width >= 376, bounds.height >= 200 else { return nil }
        systemIsland = metrics.hasSystemIsland || placement == .belowIsland
        let origin = PanelAnchor.resolve(metrics, placement: placement) == .notch
            ? PanelGeometry.physicalNotchFrame(for: metrics) : nil
        let x = origin?.midX ?? bounds.midX
        let y = origin?.maxY ?? metrics.unobstructedTop - 8
        let limit = min(x - bounds.minX, bounds.maxX - x) * 2 - 16
        let w = (origin?.width ?? 12) + 96
        let h = min(55, max(34, (origin?.height ?? 33) + 5))
        guard w <= limit, limit >= 336 else { return nil }
        attached = origin != nil
        camera = origin ?? CGRect(x: x - 6, y: y - h, width: 12, height: h)
        compact = CGRect(x: x - w / 2, y: y - h, width: w, height: h)
        let width = min(max(352, w + 52), limit)
        expanded = CGRect(x: x - width / 2, y: y - h - 94, width: width, height: h + 94)
        canvas = expanded.insetBy(dx: -26, dy: -26)
        left = CGRect(x: compact.minX + 7, y: compact.minY + 2, width: 40, height: h - 2)
        right = CGRect(x: compact.maxX - 47, y: compact.minY + 2, width: 40, height: h - 2)
    }

    public func zone(at point: CGPoint, open: Bool) -> Zone {
        let p = CGPoint(x: point.x, y: point.y == compact.maxY ? point.y - 0.1 : point.y)
        if left.contains(p) { return .left }
        if right.contains(p) { return .right }
        if camera.contains(p) { return .camera }
        guard open, p.y <= compact.minY + 3,
              expanded.insetBy(dx: 10, dy: 4).contains(p) else { return .outside }
        return .body
    }
}
