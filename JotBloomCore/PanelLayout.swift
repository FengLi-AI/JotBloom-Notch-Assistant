import Foundation
import CoreGraphics

public extension ScreenMetrics {
    var unobstructedTop: CGFloat {
        min(visibleFrame.maxY, frame.maxY - max(safeTop, statusBarThickness,
            auxiliaryTopLeftArea?.height ?? 0, auxiliaryTopRightArea?.height ?? 0))
    }

    /// Keep this scoped to built-in PROLED XDR displays. A touchscreen or a
    /// nonzero safe area by itself does not identify a camera island.
    /// https://support.apple.com/en-us/108052
    static func systemIsland(model: String, builtIn: Bool) -> Bool {
        builtIn && ["Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13"].contains(model)
    }
}

/// A drop on the physical camera keeps the middle free for the sensor
/// and the system's drag image. A status item has no such space, so it
/// opens a bar inside the visible screen. Rectangles are local to frame.
public struct CaptureLanding: Equatable {
    public enum Target: Equatable { case store, append, assistant }

    public let frame: CGRect
    public let storage: CGRect
    public let assistant: CGRect?
    public let storeArea: CGRect
    public let appendArea: CGRect?
    public let cameraWidth: CGFloat
    public let attached: Bool

    public init(origin: CGRect, visible: CGRect, menu: Bool, append: Bool, handoff: Bool) {
        attached = !menu
        if !menu {
            cameraWidth = origin.width + 12
            let available = min(origin.midX - visible.minX, visible.maxX - origin.midX)
            let width = append && handoff ? 176.0 : 126.0
            let wing = max(0, min(width, available - cameraWidth / 2 - 4)).rounded(.down)
            let height = max(40, origin.height + 8)
            let full = wing * 2 + cameraWidth
            frame = CGRect(x: origin.midX - full / 2, y: origin.maxY - height,
                           width: full, height: height)
            storage = CGRect(origin: .zero, size: frame.size)
            storeArea = CGRect(x: 0, y: 0, width: wing, height: height)
            let canAppend = append && wing >= 40
            let canOffer = handoff && wing >= (canAppend ? 151 : 88)
            let secondary = canOffer ? (canAppend ? 74.0 : wing) : 0
            appendArea = canAppend ? CGRect(x: full - wing, y: 0, width: wing - secondary, height: height) : nil
            assistant = canOffer ? CGRect(x: full - secondary, y: 0, width: secondary, height: height) : nil
            return
        }

        cameraWidth = 0
        let height: CGFloat = 46
        let side: CGFloat = 104
        let margin: CGFloat = 6
        let width = min(max(1, visible.width - 2 * margin), append ? 222 : 204)
        // Aim the primary label straight below the menu icon, including
        // near the screen edge. The other labels open into the available side.
        let expandLeft = origin.midX > visible.midX
        let focus = append ? width * (expandLeft ? 0.75 : 0.25) : width / 2
        let baseX = max(visible.minX + margin, min(origin.midX - focus, visible.maxX - margin - width)).rounded()
        let top = min(origin.minY, visible.maxY) - 5
        let left = baseX - visible.minX - margin >= side
        let right = visible.maxX - margin - baseX - width >= side
        let available = handoff && (left || right)
        let leading = available && left && (expandLeft || !right)
        let extra = available ? side : 0
        frame = CGRect(x: leading ? baseX - extra : baseX, y: top - height,
                       width: width + extra, height: height)
        storage = CGRect(x: leading ? extra : 0, y: 0, width: width, height: height)
        assistant = available ? CGRect(x: leading ? 0 : width + 6, y: 1, width: side - 6, height: height - 2) : nil
        // At the screen edge keep the direct action under the menu item.
        let leadingAppend = append && origin.midX > baseX + width / 2
        let split = storage.divided(atDistance: width / 2, from: leadingAppend ? .maxXEdge : .minXEdge)
        storeArea = append ? split.slice : storage
        appendArea = append ? split.remainder : nil
    }

    /// Optical centers for the native labels and the underlay lens. The
    /// primary hit area still includes the entire physical camera.
    public func highlight(for target: Target, files: Bool) -> CGRect? {
        let area: CGRect
        switch target {
        case .store: area = storeArea
        case .append:
            guard let appendArea else { return nil }
            area = appendArea
        case .assistant:
            guard let assistant else { return nil }
            area = assistant
        }
        let edge: CGFloat
        if attached {
            edge = area.minX == 0 ? 5 : area.maxX == frame.width ? -7 : -2
        } else {
            edge = area.minX == 0 ? 3 : area.maxX == frame.width ? -3 : 0
        }
        let ideal: CGFloat
        if area.width < 68 { ideal = 34 }
        else if target == .assistant && area.width < 82 { ideal = 61 }
        else if target == .store && files { ideal = 108 }
        else { ideal = 94 }
        let width = min(ideal, max(0, area.width - 2 * abs(edge)))
        let height: CGFloat = attached ? 28 : 34
        return CGRect(x: area.midX + edge - width / 2, y: area.midY - height / 2,
                      width: width, height: height)
    }

    public func target(at point: CGPoint) -> Target? {
        if attached {
            guard HotZoneClickPolicy.contains(point, in: storage) else { return nil }
            if let assistant, point.x >= assistant.minX {
                // A small neutral seam keeps a stray move from handing
                // material to the assistant. The very top row is usable.
                return point.x >= assistant.minX + 3 && point.x < assistant.maxX - 5 ? .assistant : nil
            }
            if let appendArea, point.x >= appendArea.minX {
                return point.x < appendArea.maxX - 2 ? .append : nil
            }
            return .store
        }
        if let assistant, assistant.insetBy(dx: 3, dy: 2).contains(point) { return .assistant }
        guard storage.insetBy(dx: 4, dy: 1).contains(point) else { return nil }
        if let appendArea, abs(point.x - storage.midX) > 2, appendArea.contains(point) { return .append }
        return .store
    }
}

public enum PanelAnchor: Equatable {
    case notch, island, floating

    public static func resolve(_ metrics: ScreenMetrics, placement: PanelPlacement) -> Self {
        switch placement {
        case .belowIsland: return .island
        case .floating: return .floating
        case .automatic:
            if metrics.hasSystemIsland { return .island }
            if PanelGeometry.physicalNotchFrame(for: metrics) != nil { return .notch }
            // In compatibility mode AppKit can expose a safe inset without
            // providing usable rectangles on either side of the camera.
            return metrics.safeTop > 0 ? .island : .floating
        }
    }
}

/// A drag belongs to its display, even after rearranging or rescaling screens.
/// The final rectangle is always clamped against the current Dock and menu bar.
public struct FloatingPanelPosition: Equatable {
    private let x: CGFloat
    private let y: CGFloat

    public init(panel: CGRect, display: CGRect) {
        x = (panel.midX - display.minX) / max(1, display.width)
        y = (display.maxY - panel.maxY) / max(1, display.height)
    }

    public func topCenter(in display: CGRect) -> CGPoint {
        CGPoint(x: display.minX + x * display.width, y: display.maxY - y * display.height)
    }
}

/// Press the camera or a menu item and pull into one of three shortcuts.
/// All coordinates are in AppKit screen space. Do not change the active
/// route until mouse-up. Backtracking into the menu bar cancels the pull.
public struct PanelEntryPull {
    public let origin: CGRect
    public let frame: CGRect
    public let menu: Bool
    public let slots: [PanelSlot]
    public let primary: PanelSlot
    public private(set) var selection: Int?
    public private(set) var engaged = false
    public private(set) var reveal: CGFloat = 0
    private let start: CGPoint

    public init(origin: CGRect, visible: CGRect, start: CGPoint, primary: PanelSlot, menu: Bool,
                customSlots: [PanelSlot]? = nil) {
        self.origin = origin
        self.start = start
        self.primary = primary
        self.menu = menu
        let available = max(1, visible.width - 16)
        let width = min(available, menu ? 346 : max(350, origin.width + 194))
        let x = min(max(visible.minX + 8, origin.midX - width / 2), visible.maxX - 8 - width)
        let bottom = (menu ? min(visible.maxY, origin.minY) : origin.minY) - 60
        self.frame = CGRect(x: x, y: bottom, width: width, height: menu ? 54 : origin.height + 60)
        // Keep visual order stable even when the menu is clamped to an edge.
        slots = PanelPreferences.shortcuts(excluding: primary, preferred: customSlots)
    }

    public func cell(_ i: Int) -> CGRect {
        let margin: CGFloat = menu ? 7 : 16
        let width = max(1, (frame.width - 2 * margin) / 3)
        return CGRect(x: frame.minX + margin + CGFloat(i) * width,
                      y: frame.minY + (menu ? 7 : 11), width: width, height: 40)
    }

    /// A small dead band keeps a parked pointer from buzzing at a seam.
    public mutating func track(_ at: CGPoint) {
        let below = frame.minY + 60 - at.y
        let travel = start.y - at.y
        let t = min(1, max(0, min(below, travel) / 24))
        reveal = 1 - pow(1 - t, 3)
        guard travel >= 8, below >= (engaged ? 9 : 13) else { selection = nil; return }
        engaged = true
        guard at.y >= frame.minY - 48, at.x >= frame.minX, at.x <= frame.maxX else {
            selection = nil
            return
        }
        if let selection, cell(selection).insetBy(dx: -4, dy: -60).contains(at) { return }
        let first = cell(0)
        selection = min(2, max(0, Int((at.x - first.minX) / first.width)))
    }

    public mutating func release(at point: CGPoint) -> PanelSlot? {
        track(point)
        if engaged { return selection.map { slots[$0] } }
        // Releasing in the unselected gap must not launch an unrelated
        // homepage. Apply the same jitter tolerance to open and close.
        return HotZoneClickPolicy.isCameraTap(from: start, to: point, in: origin) ? primary : nil
    }
}

/// A vertical pull is committed on release. Small movements belong to the
/// button, and a diagonal movement must never dismiss the current work.
public enum PanelPullAction: Equatable {
    case expand, collapse, park, restore

    public static func resolve(_ translation: CGSize, expanded: Bool, parked: Bool, canPark: Bool) -> Self? {
        let dy = translation.height
        guard abs(dy) >= 22, abs(dy) >= abs(translation.width) * 1.4 else { return nil }
        if parked { return dy > 0 ? .restore : nil }
        if dy > 0 { return expanded ? nil : .expand }
        if expanded { return .collapse }
        return canPark ? .park : nil
    }
}

/// Calculate final window rectangles in AppKit global coordinates. No global
/// screen, mouse or font state: every display can be exercised in unit tests.
public struct PanelLayout: Equatable {
    public enum Scene: Equatable {
        case capture(lines: Int), recent, collection, detail, conversation, search, settings, toolStrip, welcome
    }
    public let anchor: PanelAnchor
    public let frame: CGRect
    public let capHeight: CGFloat
    public let originSize: CGSize
    public let allowedFrame: CGRect

    public init(metrics: ScreenMetrics, placement: PanelPlacement, scene: Scene,
                expanded: Bool, floatingTopCenter: CGPoint? = nil, showsCaptureNotice: Bool = false) {
        let resolved = PanelAnchor.resolve(metrics, placement: placement)
        anchor = resolved
        let camera = PanelGeometry.physicalNotchFrame(for: metrics)
        let island = placement == .automatic ? metrics.islandEntry : nil
        let top: CGFloat
        let visible = metrics.visibleFrame.intersection(metrics.frame)
        let work = visible.isNull || visible.isEmpty ? metrics.frame : visible
        let margins: CGFloat = min(14, work.width / 30)
        let bottom = work.minY + 12
        let area: CGRect
        switch resolved {
        case .notch:
            top = metrics.frame.maxY
            capHeight = max(51, (camera?.height ?? 32) + 14)
            originSize = camera?.size ?? CGSize(width: 170, height: 32)
            area = metrics.frame
        case .island:
            top = island?.maxY ?? metrics.unobstructedTop - 9
            capHeight = island.map { max(50, $0.height + 12) } ?? 55
            originSize = island?.size ?? CGSize(width: 110, height: 12)
            area = island == nil ? work : metrics.frame
        case .floating:
            top = metrics.unobstructedTop - 14
            capHeight = 52
            originSize = CGSize(width: 120, height: 32)
            area = work
        }
        let bounds = CGRect(x: area.minX + margins, y: bottom,
                            width: max(1, area.width - margins * 2), height: max(1, top - bottom))
        allowedFrame = bounds
        let width: CGFloat
        let content: CGFloat
        switch scene {
        case .toolStrip:
            // Keep absolute launch targets out of the physical camera. Detached
            // strips can reclaim the centre for tools or a drag handle.
            switch resolved {
            case .notch: width = originSize.width + 206
            case .island: width = 264
            case .floating: width = 252
            }
            content = 0
        default:
            // Moving between tools must never move the chrome, even when a
            // draft grows, an editor opens or a background operation finishes.
            // The user alone controls the second reading size.
            width = expanded ? 738 : 556
            content = expanded ? 426 : 235
        }
        let spacious = resolved == .island && scene != .toolStrip
        let w = min(bounds.width, width + (spacious ? 20 : 0))
        let openHeight = capHeight + content + (spacious ? 12 : 0)
        let restHeight = island?.height ?? (resolved == .notch ? max(38, originSize.height + 5) : (resolved == .island ? 48 : 44))
        let h = min(bounds.height, scene == .toolStrip ? restHeight : openHeight)
        let preferred = resolved == .floating ? floatingTopCenter : nil
        let x = preferred?.x ?? island?.midX ?? (resolved == .notch ? camera?.midX : nil) ?? area.midX
        let inset = resolved == .floating ? min(120, bounds.height * 0.135) : 0
        let y = preferred?.y ?? (top - inset)
        frame = Self.clamped(size: CGSize(width: w, height: h), topCenter: CGPoint(x: x, y: y), in: bounds)
    }

    /// Leave a visible strip clickable while an assistant action is pending.
    /// The notification canvas includes six points of transparent top padding.
    public static func notificationFrame(size: CGSize, strip: CGRect, metrics: ScreenMetrics) -> CGRect {
        let work = metrics.visibleFrame
        let x = max(work.minX, min((strip.midX - size.width / 2).rounded(), work.maxX - size.width))
        let below = strip.minY - 2 - size.height
        let above = strip.maxY + 8
        let ceiling = metrics.unobstructedTop - 3 - size.height
        // Prefer the space below the grip. For a low floating strip, flip the
        // entire card above it so opening the details never covers the grip.
        if below >= work.minY { return CGRect(origin: CGPoint(x: x, y: min(ceiling, below)), size: size) }
        if above <= ceiling { return CGRect(origin: CGPoint(x: x, y: above), size: size) }
        // When both vertical gaps are too short, use a free side first.
        let side = strip.maxX + size.width + 8 <= work.maxX ? strip.maxX + 8 :
            strip.minX - size.width - 8 >= work.minX ? strip.minX - size.width - 8 : x
        return CGRect(origin: CGPoint(x: side, y: max(work.minY, ceiling)), size: size)
    }

    public static func clamped(size: CGSize, topCenter: CGPoint, in bounds: CGRect) -> CGRect {
        let w = min(bounds.width, size.width)
        let h = min(bounds.height, size.height)
        return CGRect(x: max(bounds.minX, min((topCenter.x - w / 2).rounded(), bounds.maxX - w)),
                      y: max(bounds.minY, min((topCenter.y - h).rounded(), bounds.maxY - h)),
                      width: w, height: h)
    }
}

/// The window supplies the clock. Only change width while the note is tucked
/// away, so a drag or reversal can never crop a readable line on either side.
public enum PanelResize {
    /// Window allocation and TextKit focus sometimes postpone the first
    /// display callback. Do not count that entire wait as visible movement.
    /// Sampling is time-based, with a bounded step over a missed refresh.
    public struct Timeline {
        private let duration: TimeInterval
        private let interval: TimeInterval
        private var previous: TimeInterval?
        private var elapsed: TimeInterval = 0

        public init(duration: TimeInterval, refreshRate: Int) {
            self.duration = max(duration, 0.001)
            interval = 1 / Double(max(30, min(120, refreshRate)))
        }

        public mutating func progress(after time: TimeInterval) -> Double {
            let step = max(0, time - (previous ?? 0))
            let limit = previous == nil ? interval * 1.2 : max(1.0 / 60, interval * 1.2)
            previous = max(previous ?? 0, time)
            elapsed += min(step, limit)
            // Settle immediately after a long stall or a display reconnect.
            if time >= duration + 0.14 { elapsed = duration }
            return min(1, elapsed / duration)
        }
    }

    private static func smooth(_ low: CGFloat, _ high: CGFloat, _ x: CGFloat) -> CGFloat {
        let value = min(1, max(0, (x - low) / max(high - low, 0.001)))
        return value * value * (3 - 2 * value)
    }

    public static func frame(from start: CGRect, to end: CGRect, progress: CGFloat, strip: Bool) -> CGRect {
        guard progress > 0 else { return start }
        guard progress < 1 else { return end }
        let x: CGFloat, y: CGFloat
        if strip {
            let closing = end.height < start.height
            let t = closing ? 1 - progress : progress
            let span = smooth(0, 0.456, t)
            let depth = smooth(0.15, 1, t)
            x = closing ? 1 - span : span
            y = closing ? 1 - depth : depth
        } else {
            x = progress
            y = progress
        }
        let width = (start.width + (end.width - start.width) * x).rounded()
        let height = (start.height + (end.height - start.height) * y).rounded()
        let top = (start.maxY + (end.maxY - start.maxY) * y).rounded()
        let center = start.midX + (end.midX - start.midX) * x
        return CGRect(x: (center - width / 2).rounded(), y: top - height, width: width, height: height)
    }

    /// Live resize follows the pointer one point at a time. Widen the
    /// shoulders first when leaving the strip so labels never get crushed.
    public static func drag(from start: CGRect, to end: CGRect, delta: CGFloat, strip: Bool) -> CGRect {
        let travel = end.height - start.height
        guard travel != 0 else { return start }
        let y = max(0, min(1, delta / travel))
        guard y > 0 else { return start }
        guard y < 1 else { return end }
        let x: CGFloat
        if strip {
            x = travel > 0 ? smooth(0, 0.16, y) : 1 - smooth(0, 0.16, 1 - y)
        } else {
            x = y
        }
        let width = (start.width + (end.width - start.width) * x).rounded()
        let height = (start.height + travel * y).rounded()
        let top = (start.maxY + (end.maxY - start.maxY) * y).rounded()
        let center = start.midX + (end.midX - start.midX) * x
        return CGRect(x: (center - width / 2).rounded(), y: top - height, width: width, height: height)
    }

    public struct Visibility {
        public let workspace: CGFloat
        public let header: CGFloat
        public let strip: CGFloat

        public init(size: CGSize, workspace: CGSize, bar: CGSize) {
            let h = (size.height - bar.height) / max(1, workspace.height - bar.height)
            // A width-first spring and a direct drag reach the same depth
            // at different widths. Hand the two wings over as one motion in
            // both cases. Never pass through an empty, completely black shell.
            let travel = workspace.width - bar.width
            let span = travel > 1 ? (size.width - bar.width) / travel : 1
            header = min(smooth(0.68, 0.96, span), smooth(0.09, 0.21, h))
            strip = 1 - header
            let width = smooth(workspace.width - 10, workspace.width - 1, size.width)
            self.workspace = width * smooth(0.22, 0.68, h)
        }
    }
}



/// One silhouette for the interactive preview, opaque material, clipping
/// path and shadow. Attached shoulders are carved *inside* the window, so
/// there is no cropped or mismatched portion on either side of the screen.
public enum PanelContour {
    // AppKit's shoulder is measured from the window edge. Content aligns to
    // the vertical wall of the shell below the curve, never the window edge.
    public static func studioShoulder(_ raw: CGFloat = 15) -> CGFloat { raw * 0.83 }
    public static func wallInset(shoulder: CGFloat) -> CGFloat { shoulder * 0.72 }

    public static func path(in rect: CGRect, attached: Bool, radius: CGFloat, shoulder: CGFloat) -> CGPath {
        let depth = attached ? min(max(0, shoulder), rect.height * 0.32, rect.width * 0.12) : 0
        let inset = wallInset(shoulder: depth)
        let left = rect.minX + inset, right = rect.maxX - inset
        let top = rect.maxY, bottom = rect.minY
        let r = max(0, min(radius, (right - left) * 0.5, attached ? rect.height - depth : rect.height / 2))
        let k = r * (r * 2 >= rect.height && !attached ? 0.55228475 : 0.63)
        let p = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        if attached {
            p.move(to: point(rect.minX, top))
            p.addLine(to: point(rect.maxX, top))
            p.addCurve(to: point(right, top - depth), control1: point(right + inset * 0.25, top),
                       control2: point(right, top - depth * 0.34))
        } else {
            p.move(to: point(left + r, top))
            p.addLine(to: point(right - r, top))
            p.addCurve(to: point(right, top - r), control1: point(right - r + k, top),
                       control2: point(right, top - r + k))
        }
        p.addLine(to: point(right, bottom + r))
        p.addCurve(to: point(right - r, bottom), control1: point(right, bottom + r - k),
                   control2: point(right - r + k, bottom))
        p.addLine(to: point(left + r, bottom))
        p.addCurve(to: point(left, bottom + r), control1: point(left + r - k, bottom),
                   control2: point(left, bottom + r - k))
        if attached {
            p.addLine(to: point(left, top - depth))
            p.addCurve(to: point(rect.minX, top), control1: point(left, top - depth * 0.34),
                       control2: point(left - inset * 0.25, top))
        } else {
            p.addLine(to: point(left, top - r))
            p.addCurve(to: point(left + r, top), control1: point(left, top - r + k),
                       control2: point(left + r - k, top))
        }
        p.closeSubpath()
        return p
    }
}

/// 16-inch PROLED XDR, default 2x scaling. These are the bounds of the
/// resting macOS graphic, not sensor dimensions or the 59 pt menu bar slot.
/// https://getdroppy.app/blog/droppy-camera-island-macbook-pro
public enum CameraIsland {
    public static let size = CGSize(width: 58, height: 31)
    public static let topInset: CGFloat = 8.5
    public static let hitPadding: CGFloat = 3.5
    /// One near-square end cap per glyph, shared by hover and activities.
    /// Keep these outside the system graphic and its central click target.
    public static let wingWidth: CGFloat = 32

    public static func idleFrame(in screen: CGRect) -> CGRect {
        CGRect(x: floor(screen.midX) - size.width / 2, y: screen.maxY - topInset - size.height,
               width: size.width, height: size.height)
    }

    /// Only called for an identified built-in island. AppKit reports the
    /// clear areas in global points, including on scaled or offset screens.
    /// Inscribe the receiver so it cannot take a neighbouring menu item's pixels.
    static func receiver(in screen: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?) -> CGRect? {
        let band = max(safeTop, left?.height ?? 0, right?.height ?? 0)
        guard (36...76).contains(band), screen.width > 0, screen.height > band else { return nil }
        let scale = band / (2 * topInset + size.height)
        let halfHeight = ((size.height / 2 + hitPadding) * scale).rounded()
        let centerY = (screen.maxY - band / 2).rounded()
        let centerX = floor(screen.midX)
        var halfWidth = (size.width * scale / 2).rounded()
        switch (left, right) {
        case let (l?, r?):
            let gap = r.minX - l.maxX
            guard !l.isEmpty, !r.isEmpty, gap > 0, gap < screen.width * 0.07,
                  abs((r.minX + l.maxX) / 2 - screen.midX) <= 2,
                  abs(l.maxY - screen.maxY) <= 1, abs(r.maxY - screen.maxY) <= 1 else { return nil }
            halfWidth = floor(min(centerX - l.maxX, r.minX - centerX))
        case (nil, nil):
            // Some display modes expose just a safe top inset.
            break
        default:
            return nil
        }
        guard (18...52).contains(halfWidth) else { return nil }
        return CGRect(x: centerX - halfWidth, y: centerY - halfHeight,
                      width: 2 * halfWidth, height: 2 * halfHeight)
    }

    /// Keep both visible edges stationary during hover. Only a pull or
    /// an opening workspace needs vertical room.
    public static func silhouette(in envelope: CGRect, receiverHeight: CGFloat = size.height + 2 * hitPadding) -> CGRect {
        let depth = max(0, envelope.height - receiverHeight)
        let t = min(1, depth / 60)
        let pad = hitPadding * (1 - t * t * (3 - 2 * t))
        return envelope.insetBy(dx: 0, dy: pad)
    }
}
