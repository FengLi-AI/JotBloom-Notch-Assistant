import XCTest
@testable import JotBloomCore

final class NotchPolishTests: XCTestCase {
    func testAutoShortcutsAvoidEveryHomeAndIncludeTheTwoCommonLayouts() {
        var prefs = PanelPreferences()
        XCTAssertEqual(prefs.defaultSlot, .inspiration)
        XCTAssertEqual(prefs.pullSlots, [.fileShelf, .clipboard, .prompts])
        prefs.defaultSlot = .clipboard
        XCTAssertEqual(prefs.pullSlots, [.fileShelf, .inspiration, .prompts])
        for home in PanelSlot.allCases {
            prefs.defaultSlot = home
            XCTAssertEqual(Set(prefs.pullSlots).count, 3)
            XCTAssertFalse(prefs.pullSlots.contains(home))
        }
    }

    func testCustomOrderSwapsSurvivesHomeChangesAndPersists() throws {
        let name = "com.jotbloom.tests.shortcuts.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PanelPreferencesStore(defaults: defaults)
        var prefs = store.load()
        prefs.setPullSlot(.prompts, at: 0)
        XCTAssertEqual(prefs.pullSlots, [.prompts, .clipboard, .fileShelf])
        prefs.setPullSlot(.chat, at: 2)
        prefs.setPullSlot(.inspiration, at: 1)
        prefs.setPullSlot(.globalSearch, at: 4)
        XCTAssertEqual(prefs.pullSlots, [.prompts, .clipboard, .chat])
        prefs.defaultSlot = .clipboard
        XCTAssertEqual(prefs.pullSlots, [.prompts, .fileShelf, .chat])
        store.save(prefs)
        var restored = store.load()
        XCTAssertEqual(restored, prefs)
        restored.defaultSlot = .inspiration
        XCTAssertEqual(restored.pullSlots, [.prompts, .clipboard, .chat])
        restored.resetPullSlots()
        store.save(restored)
        XCTAssertEqual(store.load(), PanelPreferences())
    }

    func testEveryCustomArrangementIsDistinctAndResolvesIdenticallyInMenuAndNotch() {
        let rect = CGRect(x: 620, y: 920, width: 180, height: 32)
        let viewport = CGRect(x: 0, y: 0, width: 1440, height: 920)
        let p = CGPoint(x: rect.midX, y: rect.midY)
        for a in PanelSlot.allCases {
            for b in PanelSlot.allCases where b != a {
                for c in PanelSlot.allCases where c != a && c != b {
                    for home in PanelSlot.allCases {
                        let prefs = PanelPreferences(defaultSlot: home, customPullSlots: [a,b,c])
                        let slots = prefs.pullSlots
                        XCTAssertEqual(slots.count, 3)
                        XCTAssertEqual(Set(slots).count, 3)
                        XCTAssertFalse(slots.contains(home))
                        for index in 0..<3 where [a,b,c][index] != home {
                            XCTAssertEqual(slots[index], [a,b,c][index])
                        }
                        for menu in [true,false] {
                            var drag = PanelEntryPull(origin: rect, visible: viewport, start: p, primary: home,
                                                      menu: menu, customSlots: prefs.customPullSlots)
                            XCTAssertEqual(drag.slots, slots)
                            for i in 0..<3 {
                                let cell = drag.cell(i)
                                XCTAssertEqual(drag.release(at: CGPoint(x: cell.midX, y: cell.midY)), slots[i])
                            }
                            XCTAssertNil(drag.release(at: p))
                        }
                    }
                }
            }
        }
    }

    func testInvalidCustomSlotsRevertToAuto() {
        for slots: [PanelSlot] in [[], [.chat], [.chat,.chat,.inspiration], [.fileShelf,.chat,.clipboard,.prompts]] {
            let p = PanelPreferences(customPullSlots: slots)
            XCTAssertNil(p.customPullSlots)
            XCTAssertEqual(p.pullSlots, [.fileShelf, .clipboard, .prompts])
        }
    }

    func testActivityWingsAlignWithCameraAndLeaveCenterClickable() throws {
        for h: CGFloat in [30, 32, 33, 37, 40] {
            let metrics = ScreenMetrics(frame: .init(x: 0, y: 0, width: 1512, height: 982),
                auxiliaryTopLeftArea: .init(x: 0, y: 982-h, width: 666, height: h),
                auxiliaryTopRightArea: .init(x: 846, y: 982-h, width: 666, height: h),
                statusBarThickness: h, visibleFrame: .init(x: 0, y: 72, width: 1512, height: 910-h), safeTop: h)
            let g = try XCTUnwrap(ActivityGeometry(metrics: metrics, placement: .automatic))
            XCTAssertTrue(g.attached)
            XCTAssertEqual(g.left.midY - g.glyphOffsetY, g.camera.midY)
            XCTAssertEqual(g.right.midY - g.glyphOffsetY, g.camera.midY)
            XCTAssertEqual(g.right.maxY, g.compact.maxY)
            XCTAssertEqual(g.left.maxY, g.compact.maxY)
            XCTAssertEqual(g.camera.minX - g.left.midX, g.right.midX - g.camera.maxX)
            XCTAssertEqual(g.zone(at: CGPoint(x: g.camera.midX, y: 982), open: true), .camera)
            XCTAssertEqual(g.zone(at: CGPoint(x: g.right.midX, y: 982), open: false), .right)
            let f = try XCTUnwrap(ActivityGeometry(metrics: metrics, placement: .floating))
            XCTAssertFalse(f.attached)
            XCTAssertEqual(f.right.midY - f.glyphOffsetY, f.compact.midY)
        }
    }

    func testLatestSampleDoesNotObscureOrWithdrawRealNotices() {
        var feed = NotchFeed()
        func add(_ id: String, _ kind: NotchNotice.Kind, at: TimeInterval, delay: TimeInterval = 0) {
            feed.receive(.init(id: id, kind: kind, source: "test", title: "", primary: ""),
                         at: at, delay: delay, untilResolved: kind == .decision)
        }
        add("demo.mail", .mail, at: 0)
        add("demo.chat", .reply, at: 0.1, delay: 2)
        add("demo.decision", .decision, at: 0.2)
        feed.finishCues(prefix: "demo.", at: 0.3)
        add("demo.drive", .drive, at: 0.3)
        XCTAssertEqual(feed.signal?.item?.kind, .drive)
        XCTAssertEqual(feed.signal?.count, 1)
        XCTAssertFalse(feed.retainedIDs.contains("demo.chat"))
        XCTAssertTrue(feed.retainedIDs.contains("demo.mail"))
        add("real", .reminder, at: 1)
        feed.finishCues(prefix: "demo.", at: 1.1)
        XCTAssertEqual(feed.signal?.item?.id, "real")
        XCTAssertEqual(feed.nextTick, 7)
        feed.advance(to: 7)
        XCTAssertEqual(feed.signal?.item?.id, "demo.decision")
        XCTAssertEqual(feed.signal?.steady, true)
        XCTAssertEqual(ActivityRelay.comfy.kind, .artwork)
        XCTAssertEqual(ActivityRelay.runninghub.kind, .artwork)
    }

    private func mirrorViewport(_ content: CGSize, attached: Bool = true) -> CGSize {
        let margin = MirrorFraming.margins(content: content, attached: attached)
        return CGSize(width: content.width - 2 * margin.side,
                      height: content.height - margin.top - MirrorFraming.bottomInset)
    }

    func testExpandedMirrorAlignsToVisibleShellWithNoCrop() {
        for (attached, size) in [(true, CGSize(width: 738, height: 426)),
                                 (false, CGSize(width: 738, height: 426)),
                                 (false, CGSize(width: 758, height: 438))] {
            let margin = MirrorFraming.margins(content: size, attached: attached)
            let viewport = mirrorViewport(size, attached: attached)
            let frame = MirrorFraming(viewport: viewport, aspect: 16.0/9)
            let picture = frame.picture.offsetBy(dx: margin.side, dy: margin.top)
            let shell = PanelContour.path(in: CGRect(origin: .zero, size: size), attached: attached,
                                          radius: 41, shoulder: PanelContour.studioShoulder())
            // Sample the actual outline, not the NSWindow rectangle.
            let wall = (0...60).map { CGFloat($0) / 2 }.first {
                shell.contains(CGPoint(x: $0, y: size.height / 2))
            }!
            let bottom = size.height - picture.maxY
            XCTAssertEqual(bottom, 20, accuracy: 0.01)
            XCTAssertEqual(picture.minX - wall, bottom, accuracy: 0.5)
            XCTAssertEqual(size.width - wall - picture.maxX, bottom, accuracy: 0.5)
            XCTAssertEqual(picture.width / picture.height, 16.0/9, accuracy: 0.0001)
            XCTAssertEqual(frame.overlap, 1)
        }
        XCTAssertEqual(mirrorViewport(.init(width: 556, height: 235)), CGSize(width: 540, height: 215))
        XCTAssertEqual(mirrorViewport(.init(width: 576, height: 247), attached: false), CGSize(width: 560, height: 227))
    }

    func testFullCameraFrameAndContinuousControlPositionsThroughoutResize() {
        for aspect: CGFloat in [16.0/9, 4.0/3, 1, 9.0/16, 2.39] {
            var last: MirrorFraming?
            for i in 0...200 {
                let t = CGFloat(i)/200
                let viewport = mirrorViewport(CGSize(width: 556 + 182*t, height: 235 + 191*t))
                let frame = MirrorFraming(viewport: viewport, aspect: aspect)
                XCTAssertEqual(frame.picture.width / frame.picture.height, aspect, accuracy: 0.001)
                XCTAssertEqual(frame.picture.midX, viewport.width / 2, accuracy: 0.001)
                XCTAssertEqual(frame.picture.midY, viewport.height / 2, accuracy: 0.001)
                XCTAssertTrue(frame.picture.width <= viewport.width + 0.01)
                XCTAssertTrue(frame.picture.height <= viewport.height + 0.01)
                XCTAssertTrue((0...1).contains(frame.overlap))
                XCTAssertTrue((0...1).contains(frame.captionVisibility))
                if frame.captionVisibility > 0 {
                    XCTAssertGreaterThan(frame.picture.minX - frame.controlInset, 10)
                }
                XCTAssertGreaterThanOrEqual(frame.controlInset, 30)
                if let last {
                    XCTAssertLessThan(abs(frame.controlInset - last.controlInset), 1.1)
                    XCTAssertLessThan(abs(frame.overlap - last.overlap), 0.04)
                }
                last = frame
            }
        }
        let small = MirrorFraming(viewport: mirrorViewport(.init(width: 556, height: 235)), aspect: 16.0/9)
        XCTAssertGreaterThan(small.picture.minX - small.controlInset, 26)
        XCTAssertEqual(small.overlap, 0)
        let large = MirrorFraming(viewport: mirrorViewport(.init(width: 738, height: 426)), aspect: 16.0/9)
        XCTAssertLessThan(large.picture.minX, 0.5)
        XCTAssertLessThan(large.picture.minY, 0.5)
        XCTAssertEqual(small.captionVisibility, 1)
        XCTAssertEqual(large.captionVisibility, 0)
        XCTAssertEqual(large.overlap, 1)
    }
}
