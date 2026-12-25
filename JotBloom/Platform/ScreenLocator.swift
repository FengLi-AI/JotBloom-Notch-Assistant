import AppKit
import JotBloomCore

enum ScreenLocator {
    static func screenUnderMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { screen in
            NSMouseInRect(mouseLocation, screen.frame, false)
        } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private static let hardwareModel: String = {
        var length: size_t = 0
        guard sysctlbyname("hw.model", nil, &length, nil, 0) == 0, length > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: length)
        guard sysctlbyname("hw.model", &buffer, &length, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }()

    static func identifier(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Capture needs the physical target even when Classic's overlay is absent.
    static func physicalNotch() -> CGRect? {
        for screen in NSScreen.screens {
            if let frame = PanelGeometry.physicalNotchFrame(for: metrics(for: screen)) { return frame }
        }
        return nil
    }

    static func metrics(for screen: NSScreen) -> ScreenMetrics {
        let id = identifier(for: screen)
        let builtIn = id.map { CGDisplayIsBuiltin($0) != 0 } ?? false
        return ScreenMetrics(
            frame: screen.frame,
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
            statusBarThickness: NSStatusBar.system.thickness,
            visibleFrame: screen.visibleFrame,
            safeTop: screen.safeAreaInsets.top,
            hasSystemIsland: ScreenMetrics.systemIsland(model: hardwareModel, builtIn: builtIn)
        )
    }
}
