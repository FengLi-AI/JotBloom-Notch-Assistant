import XCTest
@testable import JotBloomCore

final class PanelLayoutTests: XCTestCase {
    let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
    func metrics(island: Bool = false) -> ScreenMetrics {
        ScreenMetrics(frame: display, auxiliaryTopLeftArea: .init(x: 0,y: 924,width: 646,height: 32),
                      auxiliaryTopRightArea: .init(x: 824,y: 924,width: 646,height: 32),
                      statusBarThickness: 24, visibleFrame: .init(x: 0,y: 52,width: 1470,height: 872),
                      safeTop: 32, hasSystemIsland: island)
    }

    func testActivityWingsConsumeNeitherTheCameraNorAdjacentMenuItems() throws {
        let g = try XCTUnwrap(ActivityGeometry(metrics: metrics(), placement: .automatic))
        XCTAssertTrue(g.attached)
        XCTAssertEqual(g.compact.height, 37)
        XCTAssertEqual(g.compact.width, g.camera.width + 96)
        for open in [true,false] {
            for y in [g.camera.minY, g.camera.midY, g.camera.maxY] {
                for x in stride(from: g.camera.minX, to: g.camera.maxX, by: 0.5) {
                    XCTAssertEqual(g.zone(at: .init(x: x, y: y), open: open), .camera)
                }
                XCTAssertEqual(g.zone(at: .init(x:g.left.midX,y:y), open:open), .left)
                XCTAssertEqual(g.zone(at: .init(x:g.right.midX,y:y), open:open), .right)
                XCTAssertEqual(g.zone(at: .init(x:g.left.minX-1,y:y), open:open), .outside)
                XCTAssertEqual(g.zone(at: .init(x:g.right.maxX+1,y:y), open:open), .outside)
            }
            let action = CGPoint(x:g.expanded.midX, y:g.expanded.minY + 26)
            XCTAssertEqual(g.zone(at:action,open:open), open ? .body : .outside)
        }
    }

    func testUnusableCameraSlotFallsBackBelowSystemIslandAndFullScreenRequiresIntent() throws {
        let g = try XCTUnwrap(ActivityGeometry(metrics: metrics(island:true), placement:.automatic))
        XCTAssertFalse(g.attached)
        XCTAssertFalse(g.usesCamera)
        XCTAssertNil(PanelGeometry.hotZoneFrame(for: metrics(island: true)))
        XCTAssertTrue(g.systemIsland)
        XCTAssertLessThan(g.compact.maxY,metrics().visibleFrame.maxY)
        XCTAssertTrue(HotZoneAvailabilityPolicy.isEnabled(panelVisible:false,hasPhysicalNotch:true,fullScreenState:.fullScreen, manualEntryInFullScreen:true))
        XCTAssertFalse(HotZoneAvailabilityPolicy.isEnabled(panelVisible:false,hasPhysicalNotch:true,fullScreenState:.unknown, manualEntryInFullScreen:true))
        XCTAssertFalse(HotZoneAvailabilityPolicy.isEnabled(panelVisible:false,hasPhysicalNotch:false,fullScreenState:.fullScreen, manualEntryInFullScreen:true))
    }

    func testBuiltInCameraSlotTracksScaleAndReleasesSystemGestures() throws {
        for (width, height, band, gap) in [(1512, 993, 48, 59), (1736, 1133, 48, 59),
                                           (1440, 940, 40, 49), (2084, 1360, 58, 71)] {
            let screen = CGRect(x: -width, y: 170, width: width, height: height)
            let top = CGFloat(band)
            let clear = (screen.width - CGFloat(gap)) / 2
            let left = CGRect(x: screen.minX, y: screen.maxY - top, width: clear, height: top)
            let right = left.offsetBy(dx: screen.width - clear, dy: 0)
            let metrics = ScreenMetrics(frame: screen, auxiliaryTopLeftArea: left, auxiliaryTopRightArea: right,
                                        statusBarThickness: 24, visibleFrame: screen.insetBy(dx: 0, dy: top),
                                        safeTop: top, hasSystemIsland: true)
            let entry = try XCTUnwrap(PanelGeometry.hotZoneFrame(for: metrics))
            XCTAssertNil(PanelGeometry.physicalNotchFrame(for: metrics))
            XCTAssertFalse(entry.intersects(left) || entry.intersects(right))
            XCTAssertEqual(entry.midX, screen.midX)
            XCTAssertEqual(entry.midY, screen.maxY - top / 2)
            XCTAssertEqual(entry.integral, entry)
            if band == 48 {
                XCTAssertEqual(entry.size, CGSize(width: 58, height: 38))
                XCTAssertEqual(metrics.cameraIsland, CameraIsland.idleFrame(in: screen))
            }
            let layout = PanelLayout(metrics: metrics, placement: .automatic, scene: .collection, expanded: false)
            let signal = try XCTUnwrap(ActivityGeometry(metrics: metrics, placement: .automatic))
            XCTAssertEqual(signal.camera, entry)
            XCTAssertEqual(signal.compactSilhouette.height, entry.height - 7)
            XCTAssertEqual(signal.compact.width, entry.width + 64)
            XCTAssertEqual(layout.originSize, entry.size)
            XCTAssertTrue(layout.frame.contains(entry))
            XCTAssertFalse(signal.systemIsland)
            for option in [PanelPreferences(placement: .belowIsland), PanelPreferences(placement: .floating),
                           PanelPreferences(edition: .classic)] {
                XCTAssertNil(PanelGeometry.hotZoneFrame(for: metrics, preferences: option))
            }
            let reserved = try XCTUnwrap(ActivityGeometry(metrics: metrics, placement: .belowIsland))
            XCTAssertTrue(reserved.systemIsland)
            XCTAssertFalse(reserved.usesCamera)
            XCTAssertLessThan(reserved.compact.maxY, entry.minY)
            let below = PanelLayout(metrics: metrics, placement: .belowIsland, scene: .collection, expanded: false)
            XCTAssertLessThan(below.frame.maxY, entry.minY)
        }
    }

    func testMissingOrMismatchedIslandGeometryCannotBorrowMenuItems() {
        let left = CGRect(x: 0, y: display.maxY - 48, width: 705, height: 48)
        for (l, r, top) in [(nil as CGRect?, nil as CGRect?, 0.0), (left, nil, 48.0),
                            (left, left.offsetBy(dx: 778, dy: 0), 48.0),
                            (left, left.offsetBy(dx: 705, dy: 0), 48.0)] {
            let metrics = ScreenMetrics(frame: display, auxiliaryTopLeftArea: l, auxiliaryTopRightArea: r,
                                        statusBarThickness: 24, safeTop: top, hasSystemIsland: true)
            XCTAssertNil(PanelGeometry.hotZoneFrame(for: metrics))
        }
        let external = ScreenMetrics(frame: display, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil,
                                     statusBarThickness: 48, safeTop: 48,
                                     hasSystemIsland: ScreenMetrics.systemIsland(model: "Mac17,10", builtIn: false))
        XCTAssertNil(PanelGeometry.hotZoneFrame(for: external))
    }

    func testCameraIslandUsesOneCenterForHoverClickShortcutsAndNotices() throws {
        let pill = CameraIsland.idleFrame(in: display)
        let screen = ScreenMetrics(frame: display, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil,
                                   statusBarThickness: 48, visibleFrame: metrics().visibleFrame,
                                   safeTop: 48, hasSystemIsland: true)
        let entry = try XCTUnwrap(PanelGeometry.hotZoneFrame(for: screen))
        XCTAssertNil(PanelGeometry.physicalNotchFrame(for: screen))
        XCTAssertTrue(entry.contains(pill))
        let notice = try XCTUnwrap(ActivityGeometry(metrics: screen, placement: .automatic))
        XCTAssertTrue(notice.usesCamera)
        XCTAssertFalse(notice.attached)
        XCTAssertFalse(notice.systemIsland)
        XCTAssertEqual(notice.camera, entry)
        XCTAssertEqual(notice.compact.midY, pill.midY)
        XCTAssertEqual(notice.compactSilhouette.midY, pill.midY)
        XCTAssertEqual(notice.compactSilhouette.height, 31)
        XCTAssertEqual(notice.compactSilhouette.size, CGSize(width: 122, height: 31))
        XCTAssertEqual(notice.wingWidth, 32)
        XCTAssertEqual(notice.left.maxX, entry.minX)
        XCTAssertEqual(notice.right.minX, entry.maxX)
        XCTAssertEqual(notice.left.midY, pill.midY)
        XCTAssertEqual(notice.right.midY, pill.midY)
        XCTAssertEqual(notice.left.midX + notice.right.midX, 2 * pill.midX)
        for open in [false, true] {
            for x in stride(from: notice.compact.minX - 1, through: notice.compact.maxX + 1, by: 0.5) {
                let point = CGPoint(x: x, y: pill.midY)
                let expected: ActivityGeometry.Zone
                if !notice.compact.contains(point) { expected = .outside }
                else if entry.contains(point) { expected = .camera }
                else { expected = x < entry.minX ? .left : .right }
                XCTAssertEqual(notice.zone(at: point, open: open), expected)
            }
        }
        for scene in [PanelLayout.Scene.toolStrip, .capture(lines: 1), .settings] {
            let layout = PanelLayout(metrics: screen, placement: .automatic, scene: scene, expanded: false)
            XCTAssertTrue(layout.frame.contains(entry))
            XCTAssertEqual(layout.frame.maxY, notice.compact.maxY)
            XCTAssertEqual(layout.originSize, entry.size)
        }
        let middle = CGPoint(x: pill.midX, y: pill.midY)
        for x in [pill.minX + 1, pill.midX, pill.maxX - 1] {
            let point = CGPoint(x: x, y: pill.midY)
            var tap = PanelEntryPull(origin: entry, visible: display, start: point, primary: .inspiration, menu: false)
            XCTAssertEqual(tap.release(at: point), .inspiration)
            XCTAssertEqual(notice.zone(at: point, open: true), .camera)
        }
        for i in 0..<3 {
            var pull = PanelEntryPull(origin: entry, visible: display, start: middle, primary: .inspiration, menu: false)
            let cell = pull.cell(i)
            let target = CGPoint(x: cell.midX, y: cell.midY)
            pull.track(target)
            XCTAssertEqual(pull.selection, i)
            XCTAssertEqual(pull.release(at: target), [.fileShelf, .clipboard, .prompts][i])
        }
        let reserved = try XCTUnwrap(ActivityGeometry(metrics: screen, placement: .belowIsland))
        XCTAssertTrue(reserved.systemIsland)
        XCTAssertFalse(reserved.usesCamera)
        XCTAssertLessThan(reserved.compact.maxY, pill.minY)
    }

    func testIslandInkNeverBorrowsTheClickPaddingDuringHover() {
        let screen = CGRect(x: -1736, y: -127, width: 1736, height: 1133)
        let idle = CameraIsland.idleFrame(in: screen)
        XCTAssertEqual(idle.size, CGSize(width: 58, height: 31))
        XCTAssertEqual(screen.maxY - idle.maxY, 8.5)
        let receiver = idle.insetBy(dx: 0, dy: -CameraIsland.hitPadding)
        XCTAssertEqual(receiver.integral, receiver)
        XCTAssertEqual(receiver.height, 38)
        XCTAssertEqual(CameraIsland.silhouette(in: receiver), idle)
        for fps in [60, 120] {
            var spring: PanelSpring?
            for (time, open) in [(0.0, true), (0.064, false), (0.100, true), (0.54, false)] {
                let prior = spring?.sample(at: time)
                let next = PanelSpring.islandHover(open: open, from: 0, interrupting: spring, at: time)
                let first = next.sample(at: time)
                XCTAssertEqual(first.value, prior?.value ?? 0, accuracy: 0.00001)
                XCTAssertEqual(first.velocity, prior?.velocity ?? 0, accuracy: 0.00001)
                for tick in 0...fps {
                    let amount = next.sample(at: time + Double(tick) / Double(fps)).value
                    XCTAssertGreaterThan(amount, -0.001)
                    XCTAssertLessThan(amount, 1.02)
                    let area = receiver.insetBy(dx: -CameraIsland.wingWidth * max(0, amount), dy: 0)
                    let ink = CameraIsland.silhouette(in: area)
                    XCTAssertEqual(ink.minY, idle.minY)
                    XCTAssertEqual(ink.maxY, idle.maxY)
                    XCTAssertEqual(ink.midX, idle.midX, accuracy: 0.00001)
                }
                spring = next
            }
        }
        let row = CGRect(x: idle.midX - 175, y: receiver.maxY - 98, width: 350, height: 98)
        XCTAssertEqual(CameraIsland.silhouette(in: row), row)
    }

    func testFloatingNotificationMakesRoomForParkedStripBeforeClick() throws {
        let screen = metrics()
        let idle = try XCTUnwrap(ActivityGeometry(metrics: screen, placement: .floating))
        for top in [screen.visibleFrame.maxY - 20, idle.expanded.minY + 5, display.midY, display.minY + 104] {
            let strip = CGRect(x: display.midX - 126, y: top - 44, width: 252, height: 44)
            let notice = try XCTUnwrap(ActivityGeometry(metrics: screen, placement: .floating, avoiding: strip))
            XCTAssertTrue(notice.floating)
            XCTAssertFalse(notice.usesCamera)
            XCTAssertFalse(notice.expanded.intersects(strip))
            XCTAssertTrue(screen.visibleFrame.contains(notice.expanded))
            if !idle.expanded.insetBy(dx: -8, dy: -8).intersects(strip) {
                XCTAssertEqual(notice.compact, idle.compact)
            }
            let icon = CGPoint(x: notice.right.midX, y: notice.right.midY)
            XCTAssertEqual(notice.zone(at: icon, open: false), .right)
            XCTAssertEqual(notice.zone(at: icon, open: true), .right)
        }
    }

    func testCameraPullOnlyRoutesOnceOnRelease() throws {
        let origin = try XCTUnwrap(PanelGeometry.physicalNotchFrame(for: metrics()))
        let start = CGPoint(x: origin.midX, y: origin.midY)
        for primary in PanelSlot.allCases {
            var pull = PanelEntryPull(origin: origin, visible: display, start: start, primary: primary, menu: false)
            XCTAssertEqual(Set(pull.slots).count, 3)
            XCTAssertFalse(pull.slots.contains(primary))
            XCTAssertEqual(pull.release(at: start), primary)
            XCTAssertFalse(pull.engaged)
            for i in [0, 1, 2, 1] {
                let cell = pull.cell(i)
                XCTAssertTrue(display.contains(cell))
                XCTAssertFalse(origin.intersects(cell))
                let p = CGPoint(x: cell.midX, y: cell.midY)
                pull.track(p)
                XCTAssertEqual(pull.selection, i)
                XCTAssertEqual(pull.release(at: p), pull.slots[i])
            }
            XCTAssertNil(pull.release(at: start))
        }
    }

    func testPulledMenuLayoutsAvoidScreenEdgesAndKeepTheSameLeftToRightOrder() {
        for dx in [CGFloat(-1440), 0, 1920] {
            let screen = CGRect(x: dx, y: 66, width: 1440, height: 800)
            for offset in [CGFloat(14), 109, 520, 1260, 1371, 1426] {
                let item = CGRect(x: dx + offset - 13, y: screen.maxY + 2, width: 26, height: 21)
                let start = CGPoint(x: item.midX, y: item.midY)
                var pull = PanelEntryPull(origin: item, visible: screen, start: start, primary: .fileShelf, menu: true)
                XCTAssertTrue(screen.contains(pull.frame))
                XCTAssertLessThan(pull.frame.maxY, item.minY)
                XCTAssertEqual(pull.slots, [.inspiration, .clipboard, .prompts])
                XCTAssertEqual(pull.release(at: start), .fileShelf)
                let straight = pull.release(at: CGPoint(x: item.midX, y: pull.frame.midY))
                XCTAssertTrue(pull.slots.contains { $0 == straight })
                for i in pull.slots.indices {
                    let cell = pull.cell(i)
                    XCTAssertEqual(pull.release(at: CGPoint(x: cell.midX, y: cell.midY)), pull.slots[i])
                }
            }
        }
    }

    func testPullProgressFollowsThePointerAndNeverJumpsWhenAnItemActivates() throws {
        let origin = try XCTUnwrap(PanelGeometry.physicalNotchFrame(for: metrics()))
        var drag = PanelEntryPull(origin: origin, visible: display,
                                  start: CGPoint(x: origin.midX, y: origin.midY), primary: .inspiration, menu: false)
        var previous: CGFloat = 0
        for depth in 0...60 {
            drag.track(.init(x: origin.midX, y: origin.minY - CGFloat(depth) / 2))
            XCTAssertTrue((previous...1).contains(drag.reveal))
            XCTAssertLessThanOrEqual(drag.reveal - previous, 0.064)
            previous = drag.reveal
        }
        XCTAssertEqual(drag.reveal, 1)
        for depth in (0...60).reversed() {
            drag.track(.init(x: origin.midX, y: origin.minY - CGFloat(depth) / 2))
            XCTAssertLessThanOrEqual(previous - drag.reveal, 0.064)
            previous = drag.reveal
        }
        XCTAssertEqual(drag.reveal, 0)
        XCTAssertNil(drag.selection)
    }

    func testEntryCanBeCancelledAndDoesNotChatterAtSeams() throws {
        let origin = try XCTUnwrap(PanelGeometry.physicalNotchFrame(for: metrics()))
        let start = CGPoint(x: origin.midX, y: origin.midY)
        var pull = PanelEntryPull(origin: origin, visible: display, start: start, primary: .inspiration, menu: false)
        let seam = pull.cell(0).maxX, y = pull.cell(0).midY
        XCTAssertEqual(pull.slots, [.fileShelf, .clipboard, .prompts])
        pull.track(CGPoint(x: seam - 19, y: y))
        XCTAssertEqual(pull.selection, 0)
        pull.track(CGPoint(x: seam + 3, y: y))
        XCTAssertEqual(pull.selection, 0)
        pull.track(CGPoint(x: seam + 7, y: y))
        XCTAssertEqual(pull.selection, 1)
        XCTAssertNil(pull.release(at: CGPoint(x: pull.frame.maxX + 6, y: y)))
        XCTAssertNil(pull.release(at: CGPoint(x: seam, y: y - 110)))
        XCTAssertNil(pull.release(at: start))
    }

    func testResizeClockDoesNotSkipTheOpeningOrLeaveATransparentWindow() {
        for rate in [30, 60, 120] {
            let interval = 1 / Double(rate)
            var timeline = PanelResize.Timeline(duration: 0.29, refreshRate: rate)
            var now = 0.070
            var progress = timeline.progress(after: now)
            XCTAssertLessThanOrEqual(progress, 1.21 * interval / 0.29)
            XCTAssertGreaterThan(progress, 0)
            XCTAssertEqual(timeline.progress(after: now - 0.001), progress)
            for tick in 1...rate {
                now += tick == 3 ? 0.04 : interval
                let next = timeline.progress(after: now)
                XCTAssertGreaterThanOrEqual(next, progress)
                XCTAssertLessThanOrEqual(next, 1)
                if now < 0.43 { XCTAssertLessThanOrEqual(next - progress, max(0.017, 1.21 * interval) / 0.29) }
                progress = next
            }
            XCTAssertEqual(progress, 1)
        }
        var reconnected = PanelResize.Timeline(duration: 0.24, refreshRate: 0)
        XCTAssertEqual(reconnected.progress(after: 2), 1)
    }

    func testStripPreservesTopAndNeverCropsReadableControls() {
        for mode in PanelPlacement.allCases {
            for expanded in [false, true] {
                let m = metrics()
                let panel = PanelLayout(metrics: m, placement: mode, scene: .collection, expanded: expanded).frame
                let bar = PanelLayout(metrics: m, placement: mode, scene: .toolStrip, expanded: expanded).frame
                for step in 0...100 {
                    let progress = CGFloat(step) / 100
                    let frame = PanelResize.frame(from: bar, to: panel, progress: progress, strip: true)
                    let reverse = PanelResize.frame(from: panel, to: bar, progress: 1 - progress, strip: true)
                    XCTAssertEqual(frame.maxY, panel.maxY)
                    XCTAssertEqual(frame.width, reverse.width, accuracy: 1)
                    XCTAssertEqual(frame.height, reverse.height, accuracy: 1)
                    let visibility = PanelResize.Visibility(size: frame.size, workspace: panel.size, bar: bar.size)
                    XCTAssertEqual(visibility.header + visibility.strip, 1, accuracy: 0.0001)
                    XCTAssertTrue(visibility.strip == 0 || visibility.workspace == 0)
                    if visibility.workspace > 0.1 { XCTAssertGreaterThanOrEqual(frame.width, panel.width - 9) }
                    if step == 100 { XCTAssertEqual(visibility.workspace, 1) }
                    if step == 0 { XCTAssertEqual(visibility.strip, 1) }
                }
            }
        }
    }

    func testDirectPullTracksPointerAndCanRetraceItWithoutLosingTopEdge() {
        for placement in PanelPlacement.allCases {
            for expanded in [false, true] {
                let m = metrics()
                let end = PanelLayout(metrics: m, placement: placement, scene: .collection, expanded: expanded).frame
                let bar = PanelLayout(metrics: m, placement: placement, scene: .toolStrip, expanded: expanded).frame
                let distance = end.height - bar.height
                for i in stride(from: CGFloat(-5), through: distance + 5, by: 1) {
                    let down = PanelResize.drag(from: bar, to: end, delta: i, strip: true)
                    let up = PanelResize.drag(from: end, to: bar, delta: i - distance, strip: true)
                    XCTAssertEqual(down.height, min(end.height, max(bar.height, bar.height + i)))
                    XCTAssertEqual(down.height, up.height)
                    XCTAssertEqual(down.width, up.width, accuracy: 1)
                    XCTAssertEqual(down.maxY, bar.maxY)
                    let visibility = PanelResize.Visibility(size: down.size, workspace: end.size, bar: bar.size)
                    XCTAssertEqual(visibility.header + visibility.strip, 1, accuracy: 0.0001)
                    XCTAssertFalse(visibility.strip > 0 && visibility.workspace > 0)
                    if visibility.workspace > 0 { XCTAssertEqual(down.width, end.width) }
                }
            }
        }
    }

    func testContoursFitTheBackingEvenAtIntermediateSizes() {
        for attached in [true, false] {
            for size in [CGSize(width: 3, height: 5), CGSize(width: 182, height: 34),
                         CGSize(width: 304, height: 45), CGSize(width: 556, height: 286)] {
                let rect = CGRect(origin: .init(x: -20, y: 108), size: size)
                let path = PanelContour.path(in: rect, attached: attached, radius: 41, shoulder: 12)
                XCTAssertEqual(path.boundingBoxOfPath, rect)
                XCTAssertTrue(path.contains(CGPoint(x: rect.midX, y: rect.midY)))
                XCTAssertFalse(path.contains(CGPoint(x: rect.minX + 0.1, y: rect.minY + 0.1)))
                if attached, size.height > 20 {
                    XCTAssertFalse(path.contains(CGPoint(x: rect.minX + 3, y: rect.maxY - 13)))
                    XCTAssertTrue(path.contains(CGPoint(x: rect.minX + 3, y: rect.maxY - 0.1)))
                }
            }
        }
    }

    func testLiftedCardOpensOneGapAndCancelsOutsideTheList() throws {
        let order: [Int64] = [11, 12, 13, 14]
        let viewport = CGRect(x: 18, y: 10, width: 310, height: 196)
        let slots = Dictionary(uniqueKeysWithValues: order.enumerated().map { index, id in
            (id, CGRect(x: 18 + 160 * (index % 2), y: 10 + 100 * (index / 2), width: 150, height: 96))
        })
        func projection(_ id: Int64, _ x: CGFloat, _ y: CGFloat) -> LibraryDropPosition? {
            LibraryDropPosition(source: id, order: order, slots: slots, viewport: viewport,
                                pointer: .init(x: x, y: y), grip: .init(width: -60, height: 30))
        }
        let down = try XCTUnwrap(projection(11, 195, 184))
        XCTAssertEqual(down.target, 14)
        XCTAssertTrue(down.after)
        XCTAssertEqual(down.shifts[12], CGSize(width: -160, height: 0))
        XCTAssertEqual(down.shifts[13], CGSize(width: 160, height: -100))
        XCTAssertEqual(down.shifts[14], CGSize(width: -160, height: 0))
        XCTAssertEqual(down.landing, CGSize(width: 160, height: 100))
        let up = try XCTUnwrap(projection(14, 33, 83))
        XCTAssertFalse(up.after)
        XCTAssertEqual(up.target, 11)
        XCTAssertNil(projection(14, 195, 184))
        XCTAssertNil(projection(11, 195, 250))
        XCTAssertNil(projection(11, 0, 184))
        XCTAssertNil(projection(99, 195, 184))
    }

    func testLauncherSeparatesNavigationFromPreferenceChanges() {
        XCTAssertEqual(PanelDestination.matching("  剪贴板  ").first?.target, .tool(.clipboard))
        XCTAssertEqual(PanelDestination.matching("剪贴板 监听").first?.target, .settings("clipboard"))
        XCTAssertEqual(PanelDestination.matching("提醒").first?.target, .tasks)
        XCTAssertEqual(PanelDestination.matching("Codex 完成提醒").first?.target, .settings("extensions"))
        XCTAssertEqual(PanelDestination.matching("AI接口").first?.target, .settings("ai"))
        XCTAssertEqual(PanelDestination.matching("深色").first?.target, .settings("general"))
        XCTAssertEqual(PanelDestination.matching("任务").first?.target, .tasks)
        XCTAssertEqual(PanelDestination.matching("系统提示词").first?.target, .settings("systemPrompt"))
        XCTAssertTrue(PanelDestination.matching("和应用无关的短语").isEmpty)
        let home = PanelDestination.matching(" ")
        XCTAssertEqual(Set(home.map(\.id)).count, home.count)
        XCTAssertEqual(home.prefix(6).map(\.target), PanelSlot.navigationSlots.map(PanelDestination.Target.tool))
        let reordered = PanelSlot.navigationSlots.reversed()
        XCTAssertEqual(PanelDestination.matching("", order: Array(reordered)).prefix(6).map(\.target),
                       reordered.map(PanelDestination.Target.tool))
        XCTAssertEqual(home.first { $0.target == .settings("extensions") }?.title, "提醒与联动")
        for query in ["提醒与联动", "拖入收录", "Codex 提醒", "Codex 后台完成提醒"] {
            XCTAssertEqual(PanelDestination.matching(query).first?.target, .settings("extensions"), query)
        }
        for query in ["小伙伴", "桌宠", "角色", "桌面宠物", "pet"] {
            XCTAssertTrue(PanelDestination.matching(query).isEmpty, query)
        }
        for slot in PanelSlot.navigationSlots {
            XCTAssertTrue(PanelDestination.matching(slot == .inspiration ? "速记" : slot.title).contains { $0.target == .tool(slot) })
        }
    }

    func testUpgradeAndRoundTripPreserveExistingChoices() throws {
        let suite = "JotBloom.LayoutTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PanelPreferencesStore(defaults: defaults)
        let order = Array(PanelSlot.navigationSlots.reversed())
        defaults.set(["order": order.map(\.rawValue), "appearance": "light", "default": "prompts",
                      "reduceMotion": true], forKey: "jotbloom.panel.preferences.v1")
        var p = store.load()
        XCTAssertEqual(p.edition, .modern)
        XCTAssertEqual(p.placement, .automatic)
        XCTAssertEqual(p.order, order)
        XCTAssertEqual(p.defaultSlot, .prompts)
        XCTAssertTrue(p.reduceMotion)
        XCTAssertEqual(p.appearance, .light)
        p.edition = .classic
        p.placement = .floating
        store.save(p)
        XCTAssertEqual(store.load(), p)
        p.edition = .modern
        store.save(p)
        XCTAssertEqual(store.load(), p)
    }

    func testCameraAndInteractiveIslandDoNotShareAHitRegion() {
        let m = metrics()
        let n = PanelLayout(metrics: m, placement: .automatic, scene: .capture(lines: 1), expanded: false)
        XCTAssertEqual(n.anchor, .notch)
        XCTAssertEqual(n.frame.maxY, 956)
        XCTAssertEqual(n.originSize, CGSize(width: 178, height: 32))
        XCTAssertEqual(n.frame.midX, PanelGeometry.hotZoneFrame(for: m)?.midX)
        XCTAssertEqual(PanelGeometry.panelFrame(for: m).size, CGSize(width: 640, height: 300))
        XCTAssertLessThan(n.frame.width * n.frame.height, display.width * display.height * 0.23)
        let i = metrics(island: true)
        XCTAssertNil(PanelGeometry.hotZoneFrame(for: i))
        XCTAssertNil(PanelGeometry.physicalNotchFrame(for: i))
        XCTAssertLessThan(PanelGeometry.panelFrame(for: i).maxY, i.unobstructedTop)
        let island = PanelLayout(metrics: i, placement: .automatic, scene: .recent, expanded: true)
        XCTAssertEqual(island.anchor, .island)
        XCTAssertLessThan(island.frame.maxY, i.unobstructedTop)
        for model in ["Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13"] {
            XCTAssertTrue(ScreenMetrics.systemIsland(model: model, builtIn: true))
            XCTAssertFalse(ScreenMetrics.systemIsland(model: model, builtIn: false))
        }
        XCTAssertFalse(ScreenMetrics.systemIsland(model: "Mac17,7", builtIn: true))
    }

    func testDetachedScreensFitDockAndMenuBarAtAnyOrigin() {
        for frame in [CGRect(x: -1280,y: -260,width: 1280,height: 720), CGRect(x: 1470,y: 400,width: 1024,height: 680),
                      CGRect(x: -600,y: 0,width: 600,height: 520)] {
            let v = frame.insetBy(dx: 32, dy: 48)
            let metrics = ScreenMetrics(frame: frame, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil,
                                        statusBarThickness: 24, visibleFrame: v)
            XCTAssertNil(PanelGeometry.hotZoneFrame(for: metrics))
            for scene: PanelLayout.Scene in [.capture(lines: 1), .capture(lines: 100), .recent, .settings,
                                              .collection, .detail, .conversation, .search, .toolStrip, .welcome] {
                for expanded in [true,false] {
                    for target: CGPoint? in [nil, .zero, CGPoint(x: -9000, y: -9000), CGPoint(x: 9000, y: 9000)] {
                        let layout = PanelLayout(metrics: metrics, placement: .automatic, scene: scene, expanded: expanded,
                                                 floatingTopCenter: target)
                        XCTAssertEqual(layout.anchor, .floating)
                        XCTAssertTrue(v.contains(layout.frame))
                        XCTAssertTrue(layout.allowedFrame.contains(layout.frame))
                    }
                }
            }
        }
    }

    func testStudioViewportHasNoSecondSidebarAndFitsItsRows() {
        for kind in LibraryLayoutMetrics.ContentKind.allCases {
            for width in [280, 540, 619, 694, 820] {
                for height in [152, 158, 171, 212, 253, 472, 506] {
                    let viewport = CGSize(width: width, height: height)
                    let grid = LibraryLayoutMetrics(viewport: viewport, kind: kind)
                    XCTAssertFalse(grid.showsSidebar)
                    XCTAssertEqual(grid.gridWidth, viewport.width)
                    XCTAssertGreaterThanOrEqual(grid.columns, 1)
                    XCTAssertGreaterThanOrEqual(grid.rows, 1)
                    let occupied = CGFloat(grid.rows) * (grid.cardHeight + grid.gap) - grid.gap
                    XCTAssertLessThanOrEqual(occupied, viewport.height)
                }
            }
        }
    }

    func testRemindersLeaveRoomForTheStripAndSwitchSidesNearTheDock() {
        let size = CGSize(width: 520, height: 270)
        for placement in [PanelPlacement.automatic, .belowIsland, .floating] {
            let m = metrics(island: placement == .belowIsland)
            let strip = PanelLayout(metrics: m, placement: placement, scene: .toolStrip, expanded: false)
            let card = PanelLayout.notificationFrame(size: size, strip: strip.frame, metrics: m)
            XCTAssertLessThan(card.maxY, strip.frame.minY)
            XCTAssertTrue(m.visibleFrame.contains(card))
        }
        let m = metrics()
        let strip = PanelLayout(metrics: m, placement: .floating, scene: .toolStrip, expanded: false,
                                floatingTopCenter: CGPoint(x: 1440, y: 110))
        let card = PanelLayout.notificationFrame(size: size, strip: strip.frame, metrics: m)
        XCTAssertGreaterThan(card.minY, strip.frame.maxY)
        XCTAssertTrue(m.visibleFrame.contains(card))
        let low = ScreenMetrics(frame: CGRect(x: -1440, y: 0, width: 1440, height: 520),
                                auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil, statusBarThickness: 24)
        let centre = CGRect(x: -894, y: 230, width: 348, height: 48)
        let side = PanelLayout.notificationFrame(size: size, strip: centre, metrics: low)
        XCTAssertFalse(side.intersects(centre))
        XCTAssertTrue(low.visibleFrame.contains(side))
    }

    func testFloatingPositionIsLocalToDisplayAfterRearrangementAndScaling() {
        let original = CGRect(x: -1600, y: 450, width: 1600, height: 1000)
        let panel = CGRect(x: -700, y: 1070, width: 600, height: 180)
        let position = FloatingPanelPosition(panel: panel, display: original)
        XCTAssertEqual(position.topCenter(in: original), CGPoint(x: panel.midX, y: panel.maxY))
        let moved = CGRect(x: 1920, y: -900, width: 1200, height: 900)
        XCTAssertEqual(position.topCenter(in: moved), CGPoint(x: 2820, y: -180))
        let metrics = ScreenMetrics(frame: moved, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil,
                                    statusBarThickness: 24, visibleFrame: moved.insetBy(dx: 14, dy: 30))
        let layout = PanelLayout(metrics: metrics, placement: .automatic, scene: .conversation,
                                 expanded: true, floatingTopCenter: position.topCenter(in: moved))
        XCTAssertTrue(metrics.visibleFrame.contains(layout.frame))
    }

    func testVerticalPullCommitsOnlyOneValidStepAndIgnoresDiagonals() {
        func action(_ y: CGFloat, x: CGFloat = 0, expanded: Bool = false,
                    parked: Bool = false, canPark: Bool = true) -> PanelPullAction? {
            PanelPullAction.resolve(.init(width: x, height: y), expanded: expanded, parked: parked, canPark: canPark)
        }
        XCTAssertNil(action(8))
        XCTAssertNil(action(-21))
        XCTAssertNil(action(-32, x: 28))
        XCTAssertEqual(action(22, x: 9), .expand)
        XCTAssertNil(action(32, expanded: true))
        XCTAssertEqual(action(-180, expanded: true), .collapse)
        XCTAssertEqual(action(-30), .park)
        XCTAssertNil(action(-30, canPark: false))
        XCTAssertEqual(action(40, parked: true), .restore)
        XCTAssertEqual(action(40, expanded: true, parked: true), .restore)
        XCTAssertNil(action(-25, parked: true))
    }

    func testToolStripFitsCameraShouldersOrDetachesWithSafeClearance() {
        for placement in [PanelPlacement.automatic, .floating, .belowIsland] {
            let strip = PanelLayout(metrics: metrics(), placement: placement, scene: .toolStrip, expanded: false)
            XCTAssertLessThanOrEqual(strip.frame.height, 54)
            if strip.anchor == .notch {
                XCTAssertGreaterThanOrEqual((strip.frame.width - strip.originSize.width) / 2, 32 + 3 + 31 + 2 * 17)
            } else {
                XCTAssertTrue(metrics().visibleFrame.contains(strip.frame))
            }
        }
        var preferences = PanelPreferences(placement: .belowIsland)
        XCTAssertTrue(preferences.reservesSystemIsland)
        preferences.edition = .classic
        XCTAssertFalse(preferences.reservesSystemIsland)
        XCTAssertEqual(preferences.effectivePlacement, .automatic)
    }

    func testChangingToolsAndEditingNeverChangeTheWorkspace() {
        let routes: [PanelLayout.Scene] = [.capture(lines: 1), .capture(lines: 80), .collection, .search,
            .conversation, .settings, .welcome, .detail, .recent]
        for placement in [PanelPlacement.automatic, .belowIsland, .floating] {
            for expanded in [false, true] {
                let initial = PanelLayout(metrics: metrics(), placement: placement, scene: .collection, expanded: expanded)
                for route in routes {
                    let layout = PanelLayout(metrics: metrics(), placement: placement, scene: route,
                                             expanded: expanded, showsCaptureNotice: true)
                    XCTAssertEqual(layout, initial)
                }
                let strip = PanelLayout(metrics: metrics(), placement: placement, scene: .toolStrip, expanded: expanded)
                XCTAssertLessThan(strip.frame.height, initial.frame.height)
                XCTAssertEqual(strip.frame.midX, initial.frame.midX)
                XCTAssertEqual(strip.frame.maxY, initial.frame.maxY)
            }
        }
    }

    func testOverrideMovesOffNotch() {
        for placement in [PanelPlacement.belowIsland, .floating] {
            let flow = PanelLayout(metrics: metrics(), placement: placement, scene: .conversation, expanded: true)
            XCTAssertLessThan(flow.frame.maxY, metrics().unobstructedTop)
        }
    }

    func testPhysicalDropsReserveCameraAndKeepTopRowInteractive() throws {
        for x: CGFloat in [-1512, 0, 1920] {
            for width: CGFloat in [155, 180, 185, 210] {
                let visible = CGRect(x: x, y: -72, width: 1512, height: 932)
                let origin = CGRect(x: visible.midX - width / 2, y: visible.maxY, width: width, height: 32)
                for append in [true, false] {
                    for assistant in [true, false] {
                        let layout = CaptureLanding(origin: origin, visible: visible, menu: false,
                                                    append: append, handoff: assistant)
                        XCTAssertTrue(layout.attached)
                        XCTAssertEqual(layout.frame.maxY, origin.maxY)
                        XCTAssertEqual(layout.frame.midX, origin.midX)
                        XCTAssertLessThanOrEqual(layout.frame.height - origin.height, 8)
                        XCTAssertNil(layout.target(at: CGPoint(x: 5, y: -0.5)))
                        XCTAssertEqual(layout.appendArea != nil, append)
                        XCTAssertEqual(layout.assistant != nil, assistant)
                        for y in [0.0, 10, layout.frame.height] {
                            for x in [origin.minX, origin.midX, origin.maxX] {
                                XCTAssertEqual(layout.target(at: CGPoint(x: x - layout.frame.minX, y: y)), .store)
                            }
                            for (area, target): (CGRect?, CaptureLanding.Target) in [
                                (layout.storeArea, .store), (layout.appendArea, .append), (layout.assistant, .assistant)
                            ] {
                                guard let area else { continue }
                                XCTAssertFalse(area.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY).intersects(origin))
                                XCTAssertEqual(layout.target(at: CGPoint(x: area.midX, y: y)), target)
                            }
                            if let zone = layout.assistant {
                                XCTAssertNil(layout.target(at: CGPoint(x: zone.minX + 1, y: y)))
                            }
                        }
                    }
                }
            }
        }
    }

    func testMenuDropAnchorFollowsThePrimaryActionAcrossDisplays() throws {
        for offset in [-1920, 0, 1512] {
            let screen = CGRect(x: offset, y: -40, width: 1440, height: 940)
            for x in stride(from: 10, to: 1410, by: 10) {
                let item = CGRect(x: x + offset, y: 900, width: 20, height: 24)
                let layout = CaptureLanding(origin: item, visible: screen, menu: true, append: true, handoff: true)
                let underPointer = CGPoint(x: item.midX - layout.frame.minX, y: layout.frame.height / 2)
                XCTAssertEqual(layout.target(at: underPointer), .store)
                XCTAssertTrue(screen.contains(layout.frame))
                XCTAssertFalse(try XCTUnwrap(layout.assistant).intersects(layout.storeArea))
                if x > 100 && x < 1320 {
                    XCTAssertEqual(underPointer.x, layout.storeArea.midX, accuracy: 1)
                }
            }
        }
    }

    func testCaptureLandingAlwaysStoresStraightDownAndRequiresAnExplicitHandoff() throws {
        for x in [-1910, -1468, -860, -180, -32] {
            let visible = CGRect(x: -1920, y: -80, width: 1920, height: 1000)
            let item = CGRect(x: x, y: 920, width: 22, height: 24)
            let layout = CaptureLanding(origin: item, visible: visible, menu: true, append: true, handoff: true)
            XCTAssertTrue(visible.contains(layout.frame))
            let target = try XCTUnwrap(layout.assistant)
            XCTAssertEqual(layout.target(at: CGPoint(x: target.midX, y: 24)), .assistant)
            XCTAssertEqual(layout.target(at: CGPoint(x: layout.storage.midX, y: 24)), .store)
            let appendX = try XCTUnwrap(layout.appendArea).midX
            XCTAssertEqual(layout.target(at: CGPoint(x: appendX, y: 24)), .append)
            XCTAssertNil(layout.target(at: CGPoint(x: target.midX, y: 0)))
            XCTAssertEqual(layout.target(at: CGPoint(x: item.midX - layout.frame.minX, y: 24)), .store)
        }
        let narrow = CGRect(x: 0, y: 0, width: 285, height: 180)
        let layout = CaptureLanding(origin: CGRect(x: 50, y: 180, width: 185, height: 32),
                                    visible: narrow, menu: false, append: false, handoff: true)
        XCTAssertEqual(layout.frame.maxY, narrow.maxY + 32)
        XCTAssertNil(layout.assistant)
        XCTAssertEqual(layout.target(at: CGPoint(x: layout.storage.maxX - 8, y: 20)), .store)
    }

}
