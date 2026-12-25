import XCTest
@testable import JotBloomCore

final class HotZoneClickPolicyTests: XCTestCase {
    func testOpenCameraTapExcludesTheHeaderMarginAndCoalescedDrags() {
        let rect = CGRect(x: -481.5, y: -32, width: 181, height: 32)
        let top = CGPoint(x: rect.midX, y: rect.maxY)
        for x in [rect.minX, rect.midX, rect.maxX - 0.5] {
            let p = CGPoint(x: x, y: rect.maxY)
            XCTAssertTrue(HotZoneClickPolicy.isCameraTap(from: p, to: p, in: rect))
        }
        XCTAssertTrue(HotZoneClickPolicy.isCameraTap(from: top, to: .init(x: top.x + 2, y: -1), in: rect))
        XCTAssertFalse(HotZoneClickPolicy.isCameraTap(from: top, to: .init(x: top.x, y: -4), in: rect))
        for p in [CGPoint(x: rect.midX, y: rect.minY - 1), CGPoint(x: rect.maxX, y: -4)] {
            XCTAssertFalse(HotZoneClickPolicy.isCameraTap(from: p, to: p, in: rect))
        }
    }

    func testTopRowAndHorizontalEntryBelongToCameraOnly() {
        for rect in [CGRect(x: 600, y: 950, width: 185, height: 32),
                     CGRect(x: -970.5, y: -32, width: 185.5, height: 32)] {
            XCTAssertTrue(HotZoneClickPolicy.contains(CGPoint(x: rect.midX, y: rect.maxY), in: rect))
            for x in stride(from: rect.minX - 12, through: rect.maxX + 12, by: 0.5) {
                let point = CGPoint(x: x, y: rect.maxY)
                XCTAssertEqual(HotZoneClickPolicy.contains(point, in: rect), x >= rect.minX && x < rect.maxX)
            }
            XCTAssertFalse(HotZoneClickPolicy.contains(CGPoint(x: rect.midX, y: rect.maxY + 0.5), in: rect))
            var pull = PanelEntryPull(origin: rect, visible: rect.insetBy(dx: -600, dy: -400),
                                      start: CGPoint(x: rect.midX, y: rect.maxY), primary: .inspiration, menu: false)
            XCTAssertEqual(pull.release(at: CGPoint(x: rect.midX, y: rect.maxY)), .inspiration)
        }
    }

    func testEveryStationaryLeftMouseDownActivatesRegardlessOfClickCount() {
        for clickCount in 1...4 {
            XCTAssertTrue(
                HotZoneClickPolicy.shouldActivate(
                    buttonNumber: 0,
                    clickCount: clickCount
                )
            )
        }
    }

    func testFastReversalsAcceptIndependentTapsAndIgnoreReleasesInThePullGap() {
        let rect = CGRect(x: 615, y: 949, width: 185, height: 33)
        let start = CGPoint(x: rect.midX, y: rect.midY)
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 949)
        for clickCount in 1...8 {
            XCTAssertTrue(HotZoneClickPolicy.shouldActivate(buttonNumber: 0, clickCount: clickCount))
            XCTAssertFalse(HotZoneClickPolicy.shouldActivate(buttonNumber: 1, clickCount: clickCount))
            var pull = PanelEntryPull(origin: rect, visible: screen, start: start, primary: .inspiration, menu: false)
            XCTAssertEqual(pull.release(at: .init(x: start.x + 2, y: start.y - 1)), .inspiration)
            XCTAssertNil(pull.release(at: .init(x: start.x + 20, y: start.y)))
            XCTAssertNil(pull.release(at: .init(x: start.x, y: rect.minY - 10)))
        }
    }

    func testNonLeftMouseButtonsDoNotActivate() {
        XCTAssertFalse(
            HotZoneClickPolicy.shouldActivate(
                buttonNumber: 1,
                clickCount: 1
            )
        )
        XCTAssertFalse(
            HotZoneClickPolicy.shouldActivate(
                buttonNumber: 2,
                clickCount: 1
            )
        )
    }

    func testInvalidClickCountDoesNotActivate() {
        XCTAssertFalse(
            HotZoneClickPolicy.shouldActivate(
                buttonNumber: 0,
                clickCount: 0
            )
        )
    }
}
