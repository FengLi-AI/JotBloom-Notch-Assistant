import AppKit
import JotBloomCore

enum ScreenLocator {
#if JOTBLOOM_LAB
    // One simulated display, shared by the workspace, the drop receiver
    // and the activity surface. Never claim the installed app's real notch.
    static var labScreen: LabScreen = .notch
#endif
    static func screenUnderMouse() -> NSScreen? {
#if JOTBLOOM_LAB
        return NSScreen.screens.first
#else
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { screen in
            NSMouseInRect(mouseLocation, screen.frame, false)
        } ?? NSScreen.main ?? NSScreen.screens.first
#endif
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
        let physical = ScreenMetrics(
            frame: screen.frame,
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
            statusBarThickness: NSStatusBar.system.thickness,
            visibleFrame: screen.visibleFrame,
            safeTop: screen.safeAreaInsets.top,
            hasSystemIsland: ScreenMetrics.systemIsland(model: hardwareModel, builtIn: builtIn)
        )
#if JOTBLOOM_LAB
        return (screen == NSScreen.screens.first ? labScreen : .plain).metrics(on: physical)
#else
        return physical
#endif
    }
}

#if JOTBLOOM_LAB
enum LabScreen: String, CaseIterable {
    case notch = "刘海屏", island = "灵动岛屏", plain = "无刘海屏"

    func metrics(on physical: ScreenMetrics) -> ScreenMetrics {
        if self == .plain {
            return ScreenMetrics(frame: physical.frame, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil,
                                 statusBarThickness: physical.statusBarThickness, visibleFrame: physical.visibleFrame)
        }
        // Put the simulated top edge below the menu bar, including in
        // auto-hide mode. Preserve the actual Dock and side insets.
        let top = floor(physical.unobstructedTop) - 6
        let height: CGFloat = self == .island ? 48 : max(30, PanelGeometry.physicalNotchFrame(for: physical)?.height ?? 32)
        let frame = CGRect(x: physical.frame.minX, y: physical.frame.minY,
                           width: physical.frame.width, height: top - physical.frame.minY)
        let visible = physical.visibleFrame.intersection(CGRect(x: frame.minX, y: frame.minY,
                                                                width: frame.width, height: frame.height - height))
        let wing = floor((frame.width - PanelGeometry.notchWidth(for: physical)) / 2)
        let left = CGRect(x: frame.minX, y: top - height, width: wing, height: height)
        let right = CGRect(x: frame.maxX - wing, y: top - height, width: wing, height: height)
        return ScreenMetrics(frame: frame, auxiliaryTopLeftArea: self == .notch ? left : nil,
                             auxiliaryTopRightArea: self == .notch ? right : nil,
                             statusBarThickness: height, visibleFrame: visible, safeTop: height,
                             hasSystemIsland: self == .island)
    }

    func cutout(in metrics: ScreenMetrics) -> CGRect? {
        switch self {
        case .notch: return PanelGeometry.physicalNotchFrame(for: metrics)
        case .island: return metrics.cameraIsland
        case .plain: return nil
        }
    }
}
#endif
