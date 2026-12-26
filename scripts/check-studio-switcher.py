#!/usr/bin/env python3
"""Run after xcodebuild. Pass the directory containing JotBloomCore.framework.

The panel never appears on screen. No accessibility permission, physical
pointer movement, database, camera or installed copy of the app is needed.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parent.parent
products = Path(sys.argv[1]).resolve(strict=True)
panel = root / "JotBloom/Panel"


def declaration(filename, marker):
    text = (panel / filename).read_text()
    start = text.index(marker)
    return text[start:text.index("\n}", start) + 2] + "\n"


# Reuse the actual routes and symbols. Only the decorative tint is a stand-in.
source = """import AppKit
import SwiftUI
import JotBloomCore
enum StudioPalette { static let secondary = Color.gray }
"""
source += declaration("PanelViewState.swift", "enum PanelTab:")
source += declaration("StudioNavigation.swift", "extension PanelSlot {")
source += r'''
final class Host: NSPanel, StudioToolMenuHost {
    weak var toolMenu: StudioToolMenu?
    var menuSurface: NSView? { contentView }
}

@main struct Verify {
    @MainActor static func main() {
        _ = NSApplication.shared
        let screen = ScreenMetrics(frame: CGRect(x: -1440, y: 90, width: 1440, height: 900),
            auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil, statusBarThickness: 24,
            visibleFrame: CGRect(x: -1440, y: 140, width: 1440, height: 818), safeTop: 32)
        for display in LabScreen.allCases {
            let metrics = display.metrics(on: screen)
            let camera = PanelGeometry.hotZoneFrame(for: metrics)
            let cutout = display.cutout(in: metrics)
            let layout = PanelLayout(metrics: metrics, placement: .automatic, scene: .capture(lines: 2),
                                     expanded: false)
            let signal = ActivityGeometry(metrics: metrics, placement: .automatic)!
            precondition(screen.visibleFrame.contains(layout.frame))
            switch display {
            case .notch:
                precondition(layout.anchor == .notch && camera == cutout && signal.attached)
                precondition(camera!.maxY < screen.unobstructedTop && layout.frame.maxY == camera!.maxY)
            case .island:
                precondition(layout.anchor == .island && signal.usesCamera && !signal.attached && !signal.systemIsland)
                precondition(cutout!.size == CGSize(width: 58, height: 31) && camera!.contains(cutout!))
                precondition(metrics.frame.maxY - cutout!.maxY == 8.5)
                precondition(camera!.height == 38 && signal.compactSilhouette.height == 31)
                precondition(signal.compact.width == 122 && signal.left.width == 32 && signal.right.width == 32)
                precondition(signal.left.maxX == camera!.minX && signal.right.minX == camera!.maxX)
                precondition(signal.compactSilhouette.midY == cutout!.midY)
                precondition(signal.camera == camera && signal.compact.midY == cutout!.midY)
                precondition(layout.frame.maxY == camera!.maxY && layout.frame.midX == camera!.midX)
            case .plain:
                precondition(layout.anchor == .floating && camera == nil && cutout == nil && !signal.attached)
            }

            let host = Host(contentRect: CGRect(origin: .zero, size: layout.frame.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let surface = host.contentView!
            let button = StudioToolButton(frame: CGRect(x: 17, y: surface.bounds.height - 43, width: 94, height: 34))
            surface.addSubview(button)
            button.order = [.clipboard, .chat, .inspiration, .prompts, .inspirationLibrary, .fileShelf]
            var selections: [PanelTab] = []
            var tasks = 0
            button.select = { selections.append($0) }
            button.tasks = { tasks += 1 }
            func mouse(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: host.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            func open() -> StudioToolMenu {
                button.mouseDown(with: mouse(.leftMouseDown, button.frame.origin))
                let menu = host.toolMenu!
                precondition(surface.bounds.contains(menu.frame) && menu.layer?.backgroundColor != nil)
                return menu
            }
            let menu = open()
            let rows = menu.subviews.filter { $0.accessibilityRole() == .menuItem }
            precondition(rows.map { $0.accessibilityLabel() ?? "" } ==
                ["剪贴板", "助手", "镜子", "速记", "提示词", "灵感库", "中转站", "任务与提醒"])
            let points = rows.map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
            for j in 0..<2048 {
                let index = j % 16 < 8 ? j % 8 : 7 - j % 8
                precondition(menu.handle(mouse(.mouseMoved, points[index])) && menu.highlighted == index)
            }
            // A correct selection index alone would miss a one-frame trail.
            // Sample the clear space on the left of every row after each jump.
            for index in [0, 5, 2, 7, 1, 4, 6, 3] {
                _ = menu.handle(mouse(.mouseMoved, points[index]))
                let bitmap = menu.bitmapImageRepForCachingDisplay(in: menu.bounds)!
                menu.cacheDisplay(in: menu.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsHigh) / menu.bounds.height
                let lit = rows.indices.filter { i in
                    let color = bitmap.colorAt(x: Int(12 * scale), y: Int(rows[i].frame.midY * scale))!
                        .usingColorSpace(.sRGB)!
                    return color.blueComponent > 0.88 && color.redComponent < 0.25
                }
                precondition(lit == [index])
            }
            precondition(selections.isEmpty && tasks == 0)
            _ = menu.handle(mouse(.mouseMoved, .zero))
            precondition(menu.highlighted == nil)
            _ = menu.handle(mouse(.leftMouseDragged, points[6]))
            _ = menu.handle(mouse(.leftMouseUp, points[2]))
            precondition(selections == [.mirror] && host.toolMenu == nil && menu.superview == nil)
            let other = open()
            _ = other.handle(mouse(.leftMouseDown, points[7]))
            _ = other.handle(mouse(.leftMouseUp, points[7]))
            precondition(tasks == 1 && host.toolMenu == nil)
            precondition(open().handle(mouse(.leftMouseDown, .zero)) && host.toolMenu == nil)
            _ = open()
            button.removeFromSuperview()
            precondition(host.toolMenu == nil)
        }
        print("Studio tool menu and three display profiles passed.")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="studio-switcher-") as tmp:
    folder = Path(tmp)
    probe = folder / "Verify.swift"
    probe.write_text(source)
    subprocess.run([
        "xcrun", "swiftc", "-parse-as-library", "-D", "JOTBLOOM_LAB",
        "-module-cache-path", str(folder / "cache"), "-F", str(products),
        "-framework", "JotBloomCore", "-Xlinker", "-rpath", "-Xlinker", str(products),
        str(root / "JotBloom/Platform/ScreenLocator.swift"), str(panel / "StudioToolSwitcher.swift"),
        str(probe), "-o", str(folder / "verify")
    ], check=True)
    subprocess.run([str(folder / "verify")], check=True)
