import CoreGraphics
import XCTest
@testable import JotBloomCore

final class PanelGeometryTests: XCTestCase {
    func testDefaultStudioShelfFitsFiveNamedFilesWithoutOverlapping() {
        let viewport = CGSize(width: 508, height: 148)
        let layout = LibraryLayoutMetrics(viewport: viewport, kind: .files)
        XCTAssertEqual(layout.columns, 5)
        XCTAssertGreaterThanOrEqual((layout.gridWidth - 4 * layout.gap) / 5, 94)
        XCTAssertLessThanOrEqual(layout.cardHeight, viewport.height)
    }

    func testAdaptiveLibrariesFitCompleteRowsAtEverySupportedScale() {
        for scale in [0.85, 1.0, 1.2] {
            for expanded in [false, true] {
                for kind: LibraryLayoutMetrics.ContentKind in [.clipboard, .prompts, .inspirations] {
                    let size = CGSize(width: 640 * scale - 24, height: (expanded ? 700 : 300) * scale - 32 - 16 - 24 - 6)
                    let layout = LibraryLayoutMetrics(size: size, expanded: expanded, kind: kind)
                    XCTAssertEqual(layout.showsSidebar, expanded)
                    XCTAssertGreaterThanOrEqual(layout.cardHeight, kind == .inspirations ? 40 : 65)
                    XCTAssertLessThanOrEqual(CGFloat(layout.rows) * layout.cardHeight + CGFloat(layout.rows - 1) * layout.gap, layout.gridHeight)
                    XCTAssertLessThanOrEqual(layout.gridWidth + (layout.showsSidebar ? layout.sidebarWidth + 16 : 0), size.width)
                    if !expanded { XCTAssertEqual(layout.rows, kind == .inspirations ? 3 : 2) }
                }
            }
        }
        let base = LibraryLayoutMetrics(size: .init(width: 616, height: 222), expanded: false, kind: .prompts)
        XCTAssertEqual(base.columns * base.rows, 4)
        XCTAssertLessThan(base.cardHeight, 100)
        let wide = LibraryLayoutMetrics(size: .init(width: 744, height: 282), expanded: false, kind: .clipboard)
        XCTAssertEqual(wide.columns, 4)
        let narrow = LibraryLayoutMetrics(size: .init(width: 520, height: 517), expanded: true, kind: .clipboard)
        XCTAssertEqual(narrow.columns, 2)
    }

    func testLibraryResizeInterpolatesContinuouslyAndCanReverseMidFlight() {
        for scale in [0.85, 1.0, 1.2] {
            let small = CGSize(width: 640 * scale - 24, height: 300 * scale - 78)
            let large = CGSize(width: small.width, height: 700 * scale - 78)
            var transition = LibraryLayoutTransition(fromSize: small, toSize: large, wasExpanded: false, expanded: true)
            for kind in LibraryLayoutMetrics.ContentKind.allCases {
                let start = LibraryLayoutMetrics(size: small, expanded: false, kind: kind)
                let end = LibraryLayoutMetrics(size: large, expanded: true, kind: kind)
                for step in 0...60 {
                    transition.progress = CGFloat(step) / 60
                    let frame = transition.layout(for: kind)
                    XCTAssertEqual(frame.cardHeight, start.cardHeight + (end.cardHeight - start.cardHeight) * transition.progress, accuracy: 0.001)
                    XCTAssertEqual(frame.gridWidth + frame.sidebarWidth + 16 * frame.sidebarReveal, small.width, accuracy: 0.001)
                    XCTAssertEqual(frame.gridHeight + 30 * (1 - frame.sidebarReveal), small.height + (large.height - small.height) * transition.progress, accuracy: 0.001)
                }
                transition.progress = 0.37
                let current = transition.layout(for: kind)
                var reverse = LibraryLayoutTransition(fromSize: large, toSize: small, wasExpanded: true, expanded: false, previous: transition)
                XCTAssertEqual(reverse.layout(for: kind), current)
                reverse.progress = 1
                XCTAssertEqual(reverse.layout(for: kind), start)
            }
        }
    }

    func testReferenceScreenProducesReferencePanelSizeAtTopCenter() {
        let metrics = makeMetrics(frame: CGRect(x: 0, y: 0, width: 1_470, height: 956))

        let frame = PanelGeometry.panelFrame(for: metrics)

        XCTAssertEqual(frame.width, 640, accuracy: 0.001)
        XCTAssertEqual(frame.height, 300, accuracy: 0.001)
        XCTAssertEqual(frame.midX, metrics.frame.midX, accuracy: 0.001)
        XCTAssertEqual(frame.maxY, metrics.frame.maxY, accuracy: 0.001)
    }

    func testScaleIsClampedAtBothEnds() {
        let small = makeMetrics(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let large = makeMetrics(frame: CGRect(x: 0, y: 0, width: 4_000, height: 3_000))

        XCTAssertEqual(PanelGeometry.scale(for: small), 0.85, accuracy: 0.001)
        XCTAssertEqual(PanelGeometry.scale(for: large), 1.2, accuracy: 0.001)
    }

    func testNotchMetricsDriveHotZoneFrame() throws {
        let screen = CGRect(x: 100, y: 50, width: 1_470, height: 956)
        let metrics = ScreenMetrics(
            frame: screen,
            auxiliaryTopLeftArea: CGRect(x: 100, y: 969, width: 647.5, height: 37),
            auxiliaryTopRightArea: CGRect(x: 922.5, y: 969, width: 647.5, height: 37),
            statusBarThickness: 24
        )

        let frame = try XCTUnwrap(PanelGeometry.physicalNotchFrame(for: metrics))
        let target = try XCTUnwrap(PanelGeometry.hotZoneFrame(for: metrics))
        XCTAssertEqual(target, CGRect(x: 748, y: 969, width: 174, height: 37))
        XCTAssertEqual(target.midX, frame.midX)
        XCTAssertTrue(frame.contains(target))

        XCTAssertEqual(PanelGeometry.notchWidth(for: metrics), 175, accuracy: 0.001)
        XCTAssertEqual(frame.minX, 747.5, accuracy: 0.001)
        XCTAssertEqual(frame.minY, 969, accuracy: 0.001)
        XCTAssertEqual(frame.width, 175, accuracy: 0.001)
        XCTAssertEqual(frame.height, 37, accuracy: 0.001)
        XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.001)
        XCTAssertEqual(frame.maxY, screen.maxY, accuracy: 0.001)
    }

    func testFractionalNotchReceiverNeverStealsMenuBarPixelsOnEitherDisplay() throws {
        for offset: CGFloat in [0, -1512, 1512] {
            let camera = CGRect(x: offset + 663.5, y: 950, width: 185, height: 32)
            let target = try XCTUnwrap(PanelGeometry.notchWindowFrame(inside: camera))
            XCTAssertEqual(target, CGRect(x: offset + 664, y: 950, width: 184, height: 32))
            XCTAssertEqual(target.midX, camera.midX)
            XCTAssertEqual(target.maxY, camera.maxY)
            XCTAssertTrue(camera.contains(target))
            XCTAssertEqual(PanelGeometry.notchWindowFrame(inside: target), target)
            XCTAssertTrue(HotZoneClickPolicy.contains(.init(x: target.minX, y: camera.maxY), in: target))
            XCTAssertTrue(HotZoneClickPolicy.contains(.init(x: target.maxX - 0.5, y: camera.minY), in: target))
            XCTAssertFalse(HotZoneClickPolicy.contains(.init(x: camera.minX - 0.5, y: camera.maxY), in: target))
            XCTAssertFalse(HotZoneClickPolicy.contains(.init(x: camera.maxX, y: camera.maxY), in: target))
        }
        XCTAssertNil(PanelGeometry.notchWindowFrame(inside: .zero))
        XCTAssertNil(PanelGeometry.notchWindowFrame(inside: CGRect(x: 1.1, y: 0, width: 0.7, height: 20)))
    }

    func testCurrentMacBookAirMetricsProduceExactPhysicalNotchFrame() {
        let metrics = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1_470, height: 956),
            auxiliaryTopLeftArea: CGRect(x: 0, y: 924, width: 646, height: 32),
            auxiliaryTopRightArea: CGRect(x: 825, y: 924, width: 645, height: 32),
            statusBarThickness: 24
        )

        let frame = PanelGeometry.hotZoneFrame(for: metrics)

        XCTAssertEqual(frame, CGRect(x: 646, y: 924, width: 179, height: 32))
    }

    func testPhysicalNotchUsesGlobalAuxiliaryBoundsOnOffsetScreen() {
        let metrics = ScreenMetrics(
            frame: CGRect(x: -1_920, y: -200, width: 1_920, height: 1_080),
            auxiliaryTopLeftArea: CGRect(x: -1_920, y: 848, width: 840, height: 32),
            auxiliaryTopRightArea: CGRect(x: -900, y: 848, width: 900, height: 32),
            statusBarThickness: 24
        )

        let frame = PanelGeometry.hotZoneFrame(for: metrics)

        XCTAssertEqual(frame, CGRect(x: -1_080, y: 848, width: 180, height: 32))
    }

    func testReferenceScreenKeepsReferenceInspirationInputHeight() {
        let metrics = makeMetrics(frame: CGRect(x: 0, y: 0, width: 1_470, height: 956))

        XCTAssertEqual(
            PanelGeometry.inspirationInputHeight(for: metrics),
            183,
            accuracy: 0.001
        )
    }

    func testScaledNotchScreenCompressesOnlyInspirationInputHeight() {
        let frame = CGRect(x: 0, y: 0, width: 1_280, height: 832)
        let metrics = ScreenMetrics(
            frame: frame,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 795, width: 552.5, height: 37),
            auxiliaryTopRightArea: CGRect(x: 727.5, y: 795, width: 552.5, height: 37),
            statusBarThickness: 24
        )

        let expected = 300 * PanelGeometry.scale(for: metrics) - 37 - 32 - 12 - 36
        XCTAssertEqual(
            PanelGeometry.inspirationInputHeight(for: metrics),
            expected,
            accuracy: 0.001
        )
        XCTAssertLessThan(expected, PanelGeometry.referenceInspirationInputHeight)
    }

    func testNonNotchScreenHasNoHotZoneButRetainsPanelLayoutDimensions() {
        let metrics = makeMetrics(
            frame: CGRect(x: -1_920, y: 0, width: 1_920, height: 1_080),
            statusBarThickness: 24
        )

        let frame = PanelGeometry.hotZoneFrame(for: metrics)

        XCTAssertEqual(PanelGeometry.notchWidth(for: metrics), 175, accuracy: 0.001)
        XCTAssertEqual(PanelGeometry.notchHeight(for: metrics), 24, accuracy: 0.001)
        XCTAssertNil(frame)
    }

    func testInvalidAuxiliaryAreasDoNotCreateHotZone() {
        let screen = CGRect(x: 100, y: 50, width: 1_470, height: 956)
        let metrics = ScreenMetrics(
            frame: screen,
            auxiliaryTopLeftArea: CGRect(x: 100, y: 1_006, width: 800, height: 0),
            auxiliaryTopRightArea: CGRect(x: 850, y: 1_006, width: 720, height: 0),
            statusBarThickness: 24
        )

        let frame = PanelGeometry.hotZoneFrame(for: metrics)

        XCTAssertNil(PanelGeometry.physicalNotchFrame(for: metrics))
        XCTAssertEqual(PanelGeometry.notchWidth(for: metrics), 175, accuracy: 0.001)
        XCTAssertEqual(PanelGeometry.notchHeight(for: metrics), 24, accuracy: 0.001)
        XCTAssertNil(frame)
    }

    func testExternalPrimaryScreenDoesNotStealOrDuplicateNotchHotZone() {
        let external = makeMetrics(frame: CGRect(x: 0, y: 0, width: 2_560, height: 1_440))
        // The MacBook is offset when the external display owns the menu bar.
        let builtIn = ScreenMetrics(
            frame: CGRect(x: -1_470, y: -300, width: 1_470, height: 956),
            auxiliaryTopLeftArea: CGRect(x: -1_470, y: 624, width: 646, height: 32),
            auxiliaryTopRightArea: CGRect(x: -645, y: 624, width: 645, height: 32),
            statusBarThickness: 24
        )
        let expected = CGRect(x: -824, y: 624, width: 179, height: 32)

        for screens in [[external, builtIn], [builtIn, external], [builtIn]] {
            XCTAssertEqual(screens.compactMap { PanelGeometry.hotZoneFrame(for: $0) }, [expected])
        }
        // Clamshell mode or a desktop Mac has no physical notch target.
        XCTAssertTrue([external].compactMap { PanelGeometry.hotZoneFrame(for: $0) }.isEmpty)
    }

    private func makeMetrics(
        frame: CGRect,
        statusBarThickness: CGFloat = 24
    ) -> ScreenMetrics {
        ScreenMetrics(
            frame: frame,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil,
            statusBarThickness: statusBarThickness
        )
    }
}
