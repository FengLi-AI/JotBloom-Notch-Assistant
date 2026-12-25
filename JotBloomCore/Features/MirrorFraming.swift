import CoreGraphics

/// The lens keeps the camera's full field of view in both panel sizes. When
/// the side margins shrink, the controls acquire contrast over the picture
/// without a discontinuous change of layout during a resize.
public struct MirrorFraming: Equatable, Sendable {
    public static let bottomInset: CGFloat = 20

    /// Keep the compact side controls intact. As they move onto the lens,
    /// match the *visible* side and bottom insets and put the spare height
    /// above the 16:9 stage. Reserving a stable stage also keeps permission
    /// prompts and history in place while the camera starts.
    public static func margins(content: CGSize, attached: Bool) -> (side: CGFloat, top: CGFloat) {
        let height = max(1, content.height - bottomInset)
        let width = max(1, content.width)
        let wall = attached ? PanelContour.wallInset(shoulder: PanelContour.studioShoulder()).rounded() : 0
        let rail = (width - height * 16 / 9) / 2
        let t = min(1, max(0, (80 - rail) / 68))
        let side = min(width / 4, 8 + (wall + bottomInset - 8) * t * t * (3 - 2 * t))
        let top = max(0, height - (width - 2 * side) * 9 / 16)
        return (side, top)
    }

    public let picture: CGRect
    public let controlInset: CGFloat
    public let overlap: CGFloat
    /// Fade the caption before the ink crosses into the picture. It remains
    /// part of the click target while the controls sit on the rails.
    public var captionVisibility: CGFloat { max(0, 1 - 4 * overlap) }

    public init(viewport: CGSize, aspect: CGFloat) {
        let w = max(1, viewport.width), h = max(1, viewport.height)
        let ratio = aspect.isFinite && aspect > 0 ? aspect : 16.0 / 9
        let width = min(w, h * ratio)
        let height = min(h, w / ratio)
        let rail = max(0, (w - width) / 2)
        picture = CGRect(x: rail, y: max(0, (h - height) / 2), width: width, height: height)
        controlInset = min(w / 4, max(36, rail / 2))
        let t = min(1, max(0, (66 - rail) / 56))
        overlap = t * t * (3 - 2 * t)
    }
}
