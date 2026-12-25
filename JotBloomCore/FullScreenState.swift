import CoreGraphics
import Foundation

public enum FrontmostFullScreenState: Equatable {
    case fullScreen
    case windowed
    case unknown
}

public enum FullScreenHeuristics {
    public static func evaluate(
        frontmostWindowBounds: [CGRect]?,
        screenFrames: [CGRect],
        tolerance: CGFloat = 2
    ) -> FrontmostFullScreenState {
        guard let frontmostWindowBounds else { return .unknown }

        let hasFullScreenWindow = frontmostWindowBounds.contains { window in
            screenFrames.contains { screen in
                abs(window.width - screen.width) <= tolerance
                    && abs(window.height - screen.height) <= tolerance
            }
        }

        return hasFullScreenWindow ? .fullScreen : .windowed
    }
}
public enum HotZoneAvailabilityPolicy {
    public static func isEnabled(
        panelVisible: Bool,
        hasPhysicalNotch: Bool,
        fullScreenState: FrontmostFullScreenState,
        manualEntryInFullScreen: Bool = false
    ) -> Bool {
        // A hidden panel must not create an invisible entry point on a non-notch display.
        // The physical notch remains clickable both before and after opening the panel.
        return hasPhysicalNotch && (fullScreenState == .windowed || (manualEntryInFullScreen && fullScreenState == .fullScreen))
    }
}
