import CoreGraphics
import Foundation

public struct ScreenMetrics: Equatable {
    public let frame: CGRect
    public let auxiliaryTopLeftArea: CGRect?
    public let auxiliaryTopRightArea: CGRect?
    public let statusBarThickness: CGFloat
    public let visibleFrame: CGRect
    public let safeTop: CGFloat
    public let hasSystemIsland: Bool
    /// The built-in camera's reserved area, before applying the user's placement.
    public let islandEntry: CGRect?
    public var cameraIsland: CGRect? { islandEntry?.insetBy(dx: 0, dy: CameraIsland.hitPadding) }

    public init(
        frame: CGRect,
        auxiliaryTopLeftArea: CGRect?,
        auxiliaryTopRightArea: CGRect?,
        statusBarThickness: CGFloat,
        visibleFrame: CGRect? = nil,
        safeTop: CGFloat = 0,
        hasSystemIsland: Bool = false
    ) {
        self.frame = frame
        self.auxiliaryTopLeftArea = auxiliaryTopLeftArea
        self.auxiliaryTopRightArea = auxiliaryTopRightArea
        self.statusBarThickness = statusBarThickness
        self.visibleFrame = visibleFrame ?? frame
        self.safeTop = safeTop
        self.hasSystemIsland = hasSystemIsland
        self.islandEntry = hasSystemIsland ? CameraIsland.receiver(in: frame, safeTop: safeTop,
            left: auxiliaryTopLeftArea, right: auxiliaryTopRightArea) : nil
    }
}
public enum PanelGeometry {
    public static let referenceScreenSize = CGSize(width: 1_470, height: 956)
    public static let referencePanelSize = CGSize(width: 640, height: 300)
    public static let referenceExpandedHeight: CGFloat = 700
    public static let fallbackNotchWidth: CGFloat = 175
    public static let referenceInspirationInputHeight: CGFloat = 183
    public static let inspirationContentVerticalPadding: CGFloat = 32
    public static let inspirationInputButtonSpacing: CGFloat = 12
    public static let inspirationButtonRowHeight: CGFloat = 36

    public static func notchHeight(for metrics: ScreenMetrics) -> CGFloat {
        physicalNotchFrame(for: metrics)?.height ?? metrics.statusBarThickness
    }

    public static func notchWidth(for metrics: ScreenMetrics) -> CGFloat {
        metrics.islandEntry?.width ?? physicalNotchFrame(for: metrics)?.width ?? fallbackNotchWidth
    }

    public static func physicalNotchFrame(for metrics: ScreenMetrics) -> CGRect? {
        // Keep the pill separate from the classic notch and desktop companions.
        guard !metrics.hasSystemIsland, let left = metrics.auxiliaryTopLeftArea,
              let right = metrics.auxiliaryTopRightArea else {
            return nil
        }

        let width = right.minX - left.maxX
        let height = max(left.height, right.height)
        guard width > 0,
              height > 0,
              height <= metrics.frame.height,
              left.maxX >= metrics.frame.minX,
              right.minX <= metrics.frame.maxX else {
            return nil
        }

        return CGRect(
            x: left.maxX,
            y: metrics.frame.maxY - height,
            width: width,
            height: height
        )
    }

    public static func scale(for metrics: ScreenMetrics) -> CGFloat {
        let rawScale = min(
            metrics.frame.width / referenceScreenSize.width,
            metrics.frame.height / referenceScreenSize.height
        )
        return min(1.2, max(0.85, rawScale))
    }

    public static func panelFrame(for metrics: ScreenMetrics, expanded: Bool = false) -> CGRect {
        let scale = scale(for: metrics)
        let width = referencePanelSize.width * scale
        let baseHeight = expanded ? referenceExpandedHeight : referencePanelSize.height
        let height = baseHeight * scale

        return CGRect(
            x: metrics.frame.midX - width / 2,
            y: (metrics.hasSystemIsland ? metrics.unobstructedTop - 8 : metrics.frame.maxY) - height,
            width: width,
            height: height
        )
    }

    public static func inspirationInputHeight(for metrics: ScreenMetrics) -> CGFloat {
        let panelScale = scale(for: metrics)
        guard panelScale < 1 else {
            return referenceInspirationInputHeight
        }

        let normalPanelHeight = referencePanelSize.height * panelScale
        let availableHeight = normalPanelHeight
            - notchHeight(for: metrics)
            - inspirationContentVerticalPadding
            - inspirationInputButtonSpacing
            - inspirationButtonRowHeight

        return max(44, min(referenceInspirationInputHeight, availableHeight))
    }

    /// The window server accepts a whole-point origin even on Retina displays.
    /// Rounding the origin down would borrow a pixel from the left menu item.
    /// Inscribe both edges so a fractional notch stays centered. Visual layout
    /// continues to use the exact auxiliary bounds from physicalNotchFrame.
    public static func notchWindowFrame(inside notch: CGRect) -> CGRect? {
        let x = ceil(notch.minX), y = ceil(notch.minY)
        let width = floor(notch.maxX) - x, height = floor(notch.maxY) - y
        guard width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    public static func hotZoneFrame(for metrics: ScreenMetrics, preferences: PanelPreferences = .init()) -> CGRect? {
        guard !preferences.reservesSystemIsland else { return nil }
        if metrics.hasSystemIsland {
            guard preferences.edition == .modern, preferences.placement == .automatic else { return nil }
            return metrics.islandEntry
        }
        return physicalNotchFrame(for: metrics).flatMap { notchWindowFrame(inside: $0) }
    }
}

/// Uses the actual content proposal, not the screen scale, so rows remain complete.
public struct LibraryLayoutMetrics: Equatable {
    public enum ContentKind: CaseIterable, Hashable { case clipboard, prompts, inspirations, files }
    public let showsSidebar: Bool
    public let sidebarReveal: CGFloat
    public let sidebarWidth: CGFloat
    public let gridWidth: CGFloat
    public let gridHeight: CGFloat
    public let columns: Int
    public let rows: Int
    public let cardHeight: CGFloat
    public let gap: CGFloat = 8

    /// The collection switcher and filter share one row outside the viewport.
    /// Round down to whole points to avoid partial lines at the bottom.
    public init(viewport: CGSize, kind: ContentKind) {
        showsSidebar = false
        sidebarReveal = 0
        sidebarWidth = 0
        let w = max(1, viewport.width)
        let h = max(1, viewport.height)
        gridWidth = w
        gridHeight = h
        let preferred: CGFloat
        let minimum: CGFloat
        switch kind {
        case .inspirations:
            columns = 1
            preferred = 51
            minimum = 45
        case .clipboard:
            columns = max(1, min(4, Int((w + 8) / 221)))
            preferred = 83
            minimum = 72
        case .prompts:
            columns = w >= 720 ? 3 : w >= 406 ? 2 : 1
            preferred = 82
            minimum = 73
        case .files:
            columns = max(1, Int((w + 8) / 102))
            preferred = 105
            minimum = 88
        }
        let count = max(1, min(Int(((h + 8) / (preferred + 8)).rounded()), Int((h + 8) / (minimum + 8))))
        rows = count
        cardHeight = min(preferred + 18, max(minimum, floor((h + 8) / CGFloat(count)) - 8))
    }

    public init(size: CGSize, expanded: Bool, kind: ContentKind) {
        showsSidebar = expanded && size.height > 340 && size.width >= 460
        sidebarReveal = showsSidebar ? 1 : 0
        sidebarWidth = showsSidebar ? min(112, max(96, size.width * 0.18)) : 0
        gridWidth = max(1, size.width - (showsSidebar ? sidebarWidth + 16 : 0))
        gridHeight = max(1, size.height - (showsSidebar ? 0 : 30))
        switch kind {
        case .clipboard:
            columns = max(1, min(4, Int((gridWidth + 8) / 164)))
        case .prompts:
            columns = gridWidth >= 680 ? 3 : gridWidth >= 360 ? 2 : 1
        case .inspirations:
            columns = 1
        case .files:
            columns = max(1, Int((gridWidth + 8) / 110))
        }
        if kind == .files {
            cardHeight = min(112, max(48, floor((gridHeight - 8) / 2)))
            rows = max(1, Int((gridHeight + 8) / (cardHeight + 8)))
            return
        }
        if showsSidebar {
            let preferred: CGFloat = kind == .clipboard ? 144 : kind == .prompts ? 124 : 76
            let nearest = max(1, Int(((gridHeight + 8) / (preferred + 8)).rounded()))
            let proposedHeight = (gridHeight - CGFloat(nearest - 1) * 8) / CGFloat(nearest)
            rows = proposedHeight > preferred * 1.08 ? nearest + 1 : nearest
        } else {
            rows = kind == .inspirations ? 3 : 2
        }
        cardHeight = max(1, floor((gridHeight - CGFloat(rows - 1) * 8) / CGFloat(rows)))
    }
    /// Interpolate endpoint sizes rather than reselecting a row count on every animation frame.
    public init(from: Self, to: Self, progress: CGFloat) {
        let p = min(1, max(0, progress))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        sidebarReveal = mix(from.sidebarReveal, to.sidebarReveal)
        showsSidebar = sidebarReveal >= 0.5
        sidebarWidth = mix(from.sidebarWidth, to.sidebarWidth)
        gridWidth = mix(from.gridWidth, to.gridWidth)
        gridHeight = mix(from.gridHeight, to.gridHeight)
        cardHeight = mix(from.cardHeight, to.cardHeight)
        columns = p < 0.5 ? from.columns : to.columns
        rows = p < 0.5 ? from.rows : to.rows
    }

}


/// An interrupted resize starts at the currently rendered metrics, never at an old endpoint.
public struct LibraryLayoutTransition: Equatable {
    private let start: [LibraryLayoutMetrics.ContentKind: LibraryLayoutMetrics]
    private let end: [LibraryLayoutMetrics.ContentKind: LibraryLayoutMetrics]
    public var progress: CGFloat = 0

    public init(fromSize: CGSize, toSize: CGSize, wasExpanded: Bool, expanded: Bool, previous: Self? = nil) {
        start = Dictionary(uniqueKeysWithValues: LibraryLayoutMetrics.ContentKind.allCases.map {
            ($0, previous?.layout(for: $0) ?? LibraryLayoutMetrics(size: fromSize, expanded: wasExpanded, kind: $0))
        })
        end = Dictionary(uniqueKeysWithValues: LibraryLayoutMetrics.ContentKind.allCases.map {
            ($0, LibraryLayoutMetrics(size: toSize, expanded: expanded, kind: $0))
        })
    }
    public func layout(for kind: LibraryLayoutMetrics.ContentKind) -> LibraryLayoutMetrics {
        .init(from: start[kind]!, to: end[kind]!, progress: progress)
    }
    public func changesColumns(for kind: LibraryLayoutMetrics.ContentKind) -> Bool {
        start[kind]!.columns != end[kind]!.columns
    }
    public func destination(for kind: LibraryLayoutMetrics.ContentKind) -> LibraryLayoutMetrics {
        end[kind]!
    }
}

/// The handle is off-centre. Project the centre of the lifted card, not
/// the cursor, onto the grid. Measured slots are independent of animations.
public struct LibraryDropPosition: Equatable, Sendable {
    public let source: Int64
    public let target: Int64
    public let after: Bool
    public let shifts: [Int64: CGSize]
    public let landing: CGSize

    public init?(source: Int64, order: [Int64], slots: [Int64: CGRect],
                 viewport: CGRect, pointer: CGPoint, grip: CGSize) {
        guard viewport.insetBy(dx: -10, dy: -8).contains(pointer),
              let from = order.firstIndex(of: source) else { return nil }
        let center = CGPoint(x: pointer.x - grip.width, y: pointer.y - grip.height)
        let candidates = slots.filter { $0.value.intersection(viewport).height > 4 }
        func distance(_ r: CGRect) -> CGFloat {
            let dx = (center.x - r.midX) / max(1, r.width)
            let dy = (center.y - r.midY) / max(1, r.height)
            return dx * dx + dy * dy
        }
        guard let match = candidates.min(by: {
            let a = distance($0.value), b = distance($1.value)
            return a == b ? $0.key < $1.key : a < b
        }), let to = order.firstIndex(of: match.key), from != to else { return nil }
        self.source = source
        target = match.key
        after = to > from
        var offsets: [Int64: CGSize] = [:]
        let step = to > from ? 1 : -1
        for i in stride(from: from + step, through: to, by: step) {
            guard let slot = slots[order[i]], let previous = slots[order[i - step]] else { continue }
            offsets[order[i]] = CGSize(width: previous.midX - slot.midX, height: previous.midY - slot.midY)
        }
        shifts = offsets
        if let start = slots[source] {
            landing = CGSize(width: match.value.midX - start.midX, height: match.value.midY - start.midY)
        } else { landing = .zero }
    }
}
