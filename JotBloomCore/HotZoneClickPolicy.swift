import CoreGraphics

public enum HotZoneClickPolicy {
    /// AppKit may report an exact maxY after the pointer hits the screen
    /// edge. Standard CGRect containment excludes that last coordinate.
    /// Do not enlarge the target into either neighbouring menu item.
    public static func contains(_ point: CGPoint, in frame: CGRect) -> Bool {
        !frame.isEmpty && point.x >= frame.minX && point.x < frame.maxX &&
            point.y >= frame.minY && point.y <= frame.maxY
    }

    /// A release can arrive without any intermediate drag events. Keep the
    /// visible margin below the camera available for a pull, not a dismissal.
    public static func isCameraTap(from start: CGPoint, to end: CGPoint, in frame: CGRect) -> Bool {
        contains(start, in: frame) && contains(end, in: frame)
            && abs(end.x - start.x) + abs(end.y - start.y) <= 3
    }

    public static func shouldActivate(
        buttonNumber: Int,
        clickCount: Int,
        justDismissed: Bool = false
    ) -> Bool {
        // Protect only the remainder of the click sequence, never hover.
        buttonNumber == 0 && clickCount >= 1 && (!justDismissed || clickCount == 1)
    }
}
