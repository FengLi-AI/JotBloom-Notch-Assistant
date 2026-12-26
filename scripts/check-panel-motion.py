#!/usr/bin/env python3
"""Exercise the real private motion implementation with layers, without opening an app.

The shadow view is a compile-time stand-in: this checks layer/path state and
reversal continuity, not native window rendering or visual acceptance.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
source = (root / "JotBloom/Platform/PanelController.swift").read_text()
geometry = (root / "JotBloomCore/PanelLayout.swift").read_text()
springs = (root / "JotBloomCore/PanelSpring.swift").read_text()
contour = geometry[geometry.index("public enum PanelContour {"):]
clock = source.split("@MainActor\nfinal class PanelFrameClock", 1)[1].split("@MainActor\nfinal class PanelController", 1)[0]
motion = source.split("@MainActor\nfinal class PanelCameraHandoff", 1)[1].split("private final class JotBloomPanel", 1)[0]
outline = source.split("private enum PanelOutline", 1)[1].split("private final class PanelEdgeView", 1)[0]
probe = r'''
@main struct Probe {
    @MainActor static func main() {
        let motion = PanelSurfaceMotion(), surface = CALayer(), mask = CAShapeLayer(), content = CALayer()
        let size = CGSize(width: 640, height: 300)
        var failures = 0
        func check(_ name: String, _ passed: Bool) {
            print("\(name)=\(passed)")
            if !passed { failures += 1 }
        }
        func spin(_ seconds: TimeInterval) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.004)) }
        }
        surface.mask = mask
        motion.configure(surface: surface, contents: [content], edge: nil, color: NSColor.black.cgColor)
        motion.layout(on: mask, size: size)
        motion.prepare(from: nil)
        check("active_mask_matches", motion.debugSurfaceAndMaskAgree)
        let activePath = mask.path
        mask.path = CGPath(rect: .zero, transform: nil)
        check("active_corruption_detected", !motion.debugSurfaceAndMaskAgree)
        mask.path = activePath
        motion.finish()
        check("resting_mask_matches", motion.debugSurfaceAndMaskAgree)
        let restingPath = mask.path
        mask.path = CGPath(rect: .zero, transform: nil)
        check("resting_corruption_detected", !motion.debugSurfaceAndMaskAgree)
        mask.path = restingPath
        surface.mask = nil
        check("missing_mask_detected", !motion.debugSurfaceAndMaskAgree)
        surface.mask = mask
        motion.prepare(from: nil)
        motion.animate(opening: true, to: size)
        var throughout = true
        for _ in 0..<240 {
            spin(0.005)
            throughout = throughout && motion.debugSurfaceAndMaskAgree
        }
        check("mask_matches_through_open_and_finish", throughout && !motion.isAnimating)
        check("resting_content_has_native_scale", motion.debugTextHasOriginalScale)
        motion.prepare(from: nil)
        motion.animate(opening: true, to: size)
        spin(0.08)
        let interrupted = motion.snapshot()
        motion.prepare(from: interrupted)
        let resumed = motion.snapshot()
        check("reverse_preserves_position_and_velocity", interrupted.size == resumed.size && interrupted.velocity == resumed.velocity)
        motion.animate(opening: false, to: size)
        spin(0.04)
        let closing = motion.snapshot()
        motion.prepare(from: closing)
        motion.animate(opening: true, to: size)
        throughout = true
        for _ in 0..<240 {
            spin(0.005)
            throughout = throughout && motion.debugSurfaceAndMaskAgree
        }
        check("reverse_settles_with_matching_mask", throughout && !motion.isAnimating)
        let styles: [(PanelOutline.Style, CGSize, CGSize)] = [
            (.attached, .init(width: 178, height: 32), .init(width: 590, height: 176)),
            (.island, .init(width: 110, height: 12), .init(width: 610, height: 196)),
            (.floating, .init(width: 120, height: 32), .init(width: 590, height: 180))
        ]
        for (style, origin, target) in styles {
            motion.finish()
            motion.style = style
            motion.collapsedSize = origin
            motion.layout(on: mask, size: target)
            motion.prepare(from: nil)
            motion.animate(opening: true, to: target)
            var correct = motion.debugRenderedSize == origin
            for _ in 0..<14 {
                spin(0.005)
                correct = correct && motion.debugTextHasOriginalScale && motion.debugSurfaceAndMaskAgree
                    && motion.debugAnchorIsTopCenter
            }
            let current = motion.snapshot()
            motion.prepare(from: current)
            let reversed = motion.snapshot()
            correct = correct && reversed.velocity == current.velocity && reversed.size == current.size
            motion.animate(opening: false, to: target)
            spin(0.035)
            let retracting = motion.snapshot()
            motion.prepare(from: retracting)
            motion.animate(opening: true, to: target)
            for _ in 0..<210 {
                spin(0.005)
                correct = correct && motion.debugTextHasOriginalScale && motion.debugSurfaceAndMaskAgree
            }
            check("studio_\(style)_native_text_anchor_mask_reversal", correct && !motion.isAnimating)
        }
        // The app-owned island's 38 pt mouse target surrounds 31 pt of
        // visible ink. Taking over from hover must never paint the padding.
        motion.style = .island
        motion.wrapsIsland = true
        motion.collapsedSize = CGSize(width: 58, height: 38)
        motion.layout(on: mask, size: size)
        var islandAligned = true, islandGlyphsAligned = true
        let islandHost = CALayer(), islandWings = PanelCameraHandoff(mark: CALayer())
        var previousOpacity: Float = 0
        let compactWidth = motion.collapsedSize.width + 2 * CameraIsland.wingWidth
        for width in stride(from: motion.collapsedSize.width, through: compactWidth, by: 0.5) {
            let seed = CGSize(width: width, height: 38)
            motion.prepare(from: .init(size: seed, radius: 10, contentOpacity: 0, shoulder: 0, unfold: 0))
            let expected = CGRect(x: size.width / 2 - width / 2, y: size.height - 34.5, width: width, height: 31)
            islandAligned = islandAligned && motion.debugSurfaceAndMaskAgree && mask.path?.boundingBoxOfPath == expected
            let wing = (width - motion.collapsedSize.width) / 2
            islandWings.preview(on: islandHost, rect: expected.insetBy(dx: 0, dy: -3.5),
                                cameraSize: motion.collapsedSize, island: true)
            let mark = islandWings.mark, arrow = islandWings.arrow
            islandGlyphsAligned = islandGlyphsAligned &&
                mark.position == CGPoint(x: expected.minX + wing / 2, y: expected.midY) &&
                arrow.position == CGPoint(x: expected.maxX - wing / 2, y: expected.midY) &&
                mark.opacity == arrow.opacity && mark.opacity >= previousOpacity &&
                (wing > 0 || mark.opacity == 0)
            previousOpacity = mark.opacity
        }
        check("island_hover_never_paints_hit_padding", islandAligned)
        check("island_glyphs_centered_and_fully_revealed", islandGlyphsAligned && previousOpacity == 1)
        let landing = PanelSurfaceMotion.Snapshot(size: CGSize(width: compactWidth, height: 38), radius: 10,
                                                 contentOpacity: 0, shoulder: 0, unfold: 0, handoff: islandWings)
        motion.prepare(from: .init(size: size))
        motion.animate(opening: false, to: size, landing: landing)
        motion.prepare(from: landing)
        check("island_fold_keeps_both_glyphs_bright", islandWings.mark.opacity == 1 && islandWings.arrow.opacity == 1)
        motion.finish()
        motion.wrapsIsland = false
        // A light hover must keep the same shell and icon contrast when the
        // panel takes over, including on a quick reversal.
        motion.style = .attached
        motion.collapsedSize = CGSize(width: 185, height: 32)
        let paper = CGColor(srgbRed: 0.98, green: 0.985, blue: 1, alpha: 1)
        motion.configure(surface: surface, contents: [content], edge: nil, color: paper)
        motion.layout(on: mask, size: size)
        for (name, seed) in [("click", CGSize(width: 281, height: 37)),
                             ("pull", CGSize(width: 409, height: 107))] {
            let hover = CALayer(), mark = CALayer()
            mark.contentsScale = 2
            let wings = PanelCameraHandoff(mark: mark)
            let rect = CGRect(x: (size.width - seed.width) / 2, y: size.height - seed.height,
                              width: seed.width, height: seed.height)
            wings.preview(on: hover, rect: rect, cameraSize: motion.collapsedSize, light: true)
            let left = mark.position, right = wings.arrow.position
            check("camera_\(name)_wings_share_physical_row",
                  abs(left.y - (rect.maxY - motion.collapsedSize.height / 2)) < 0.01 &&
                  left.y == right.y && abs(left.x + right.x - rect.midX * 2) < 0.01 &&
                  abs(mark.affineTransform().a - 0.90) < 0.01)
            let initial = PanelSurfaceMotion.Snapshot(size: seed, contentOpacity: 0, unfold: 0, handoff: wings)
            motion.prepare(from: initial)
            func red() -> CGFloat {
                guard let host = surface.sublayers?.first as? CAShapeLayer, let color = host.fillColor,
                      let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return -1 }
                return rgb.redComponent
            }
            check("camera_\(name)_shares_layers_at_contact",
                  hover.sublayers?.isEmpty != false && mark.superlayer === surface &&
                  mark.superlayer === wings.arrow.superlayer &&
                  left == mark.position && right == wings.arrow.position &&
                  mark.opacity == 1 && wings.arrow.opacity == 1 && red() > 0.97)
            var coordinated = true
            let previous = red()
            for step in 1...20 {
                var sample = initial
                let p = CGFloat(step) / 20
                sample.size.width += (size.width - seed.width) * p
                sample.size.height += (size.height - seed.height) * p
                sample.unfold = p
                sample.contentOpacity = p * p
                motion.prepare(from: sample)
                let brightness = red()
                coordinated = coordinated && abs(brightness - previous) < 0.001
                    && mark.position.x < size.width / 2 - motion.collapsedSize.width / 2
                    && wings.arrow.position.x > size.width / 2 + motion.collapsedSize.width / 2
                    && motion.debugSurfaceAndMaskAgree && motion.debugTextHasOriginalScale
            }
            check("camera_\(name)_paper_and_wings", coordinated && red() > 0.97 && mark.opacity == 0 && content.opacity == 1)
            // Simulate late frames independent of the display rate. While
            // the controls overlap, both representations must coincide.
            var inside = true, aligned = true, revealed = false
            for gap in stride(from: 50, through: 0, by: -1) {
                let margin = CGFloat(gap)
                var sample = initial
                sample.size = CGSize(width: size.width - 2 * margin, height: size.height - 38)
                sample.unfold = 1
                sample.contentOpacity = 0.82
                motion.prepare(from: sample)
                inside = inside && mark.position.x >= margin + 26
                    && wings.arrow.position.x <= size.width - margin - 26
                    && (margin < 11 || content.opacity == 0)
                if content.opacity > 0.05 && mark.opacity > 0.05 {
                    revealed = true
                    aligned = aligned && mark.zPosition > content.zPosition && wings.arrow.zPosition > content.zPosition
                        && (content.opacity > 0.88 || (mark.opacity == 1 && wings.arrow.opacity == 1))
                        && abs(mark.position.x - 36.5) < 0.01
                        && abs(wings.arrow.position.x - (size.width - 35)) < 0.01
                        && abs(wings.arrow.position.y - (size.height - wings.headerHeight / 2)) < 0.01
                        && mark.position.y == wings.arrow.position.y && CATransform3DIsIdentity(content.transform)
                }
            }
            check("camera_\(name)_controls_clear_shoulder", inside)
            check("camera_\(name)_glyphs_land_once", aligned && revealed)
            let fringe = surface.sublayers?.first { $0 is CAGradientLayer }
            motion.finish()
            check("camera_\(name)_feather_released", fringe != nil && fringe?.superlayer == nil)
            motion.prepare(from: initial)
            motion.animate(opening: true, to: size)
            spin(0.037)
            let midway = motion.snapshot()
            motion.prepare(from: midway)
            let point = mark.position, brightness = red()
            motion.animate(opening: false, to: size)
            check("camera_\(name)_reverse_without_flash", motion.snapshot().unfoldVelocity.isFinite &&
                  abs(red() - brightness) < 0.001 && point == mark.position)
            motion.finish()
            if name == "click" {
                motion.prepare(from: .init(size: size))
                motion.animate(opening: false, to: size, landing: initial)
                spin(0.255)
                let landed = motion.snapshot()
                check("camera_closes_into_hover", abs(landed.size.width - seed.width) < 6 &&
                      wings.arrow.opacity > 0.97 && mark.opacity > 0.97 && motion.debugSurfaceAndMaskAgree)
                motion.animate(opening: false, to: size)
                spin(0.13)
                check("camera_leaving_during_close_retargets", motion.snapshot().size.width < seed.width - 57 &&
                      wings.arrow.opacity < 0.2)
                motion.finish()
            }
            check("camera_\(name)_clean_release", mark.superlayer == nil && wings.arrow.superlayer == nil &&
                  surface.backgroundColor == paper)
        }
        exit(failures == 0 ? 0 : 1)
    }
}
'''
with tempfile.TemporaryDirectory(prefix="jotbloom-motion-check-") as tmp:
    folder = Path(tmp)
    swift = folder / "Probe.swift"
    swift.write_text("import AppKit\nimport QuartzCore\nimport CoreImage\n"
                     "private final class PanelDropShadowView: NSView { var motionActive = false }\n"
                     "@MainActor\nfinal class PanelFrameClock" + clock
                     + "@MainActor\nfinal class PanelCameraHandoff" + motion
                     + "private enum PanelOutline" + outline + contour + springs + probe)
    executable = folder / "Probe"
    subprocess.run(["xcrun", "swiftc", "-D", "DEBUG", "-parse-as-library",
                    "-module-cache-path", str(folder / "module-cache"), str(swift),
                    "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
