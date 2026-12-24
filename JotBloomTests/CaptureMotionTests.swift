import XCTest
@testable import JotBloomCore

final class CaptureMotionTests: XCTestCase {
    private let sensor = CGSize(width: 180, height: 32)
    private let panel = CGRect(x: 17, y: 32, width: 544, height: 40)

    func testDepthPrecedesShouldersAndTopNeverDrifts() {
        var motion = CaptureMotion(seed: sensor, attached: true)
        motion.present(size: panel.size, reduced: false, at: 1)
        let zero = motion.frame(in: panel, at: 1)
        XCTAssertEqual(zero.bounds.size, sensor)
        XCTAssertEqual(zero.ink, 0)
        let first = motion.frame(in: panel, at: 1.060)
        XCTAssertGreaterThan((first.bounds.height - 32) / 8, (first.bounds.width - 180) / 364)
        let frames = (0...150).map { motion.frame(in: panel, at: 1 + Double($0) / 120) }
        XCTAssertTrue(frames.allSatisfy { abs($0.bounds.maxY - panel.maxY) < 0.01 })
        XCTAssertTrue(frames.allSatisfy { $0.bounds.width <= panel.width + 10 && $0.bounds.height <= panel.height + 5 })
        XCTAssertTrue(frames.contains { $0.bounds.width > panel.width + 1 })
        XCTAssertTrue(frames.contains { $0.bounds.height > panel.height + 1 })
        XCTAssertEqual(frames.last?.bounds, panel)
        XCTAssertEqual(frames.last?.ink, 1)
        XCTAssertEqual(frames.last?.isSettled, true)
    }

    func testSlideAndReleaseRetainAnchorAndSettle() {
        var motion = CaptureMotion(seed: sensor, attached: true)
        motion.present(size: panel.size, reduced: false, at: 1)
        motion.follow(2, at: 2)
        let right = motion.frame(in: panel, at: 2.7)
        XCTAssertGreaterThan(right.bounds.maxX, panel.maxX)
        XCTAssertEqual(right.bounds.minX, panel.minX, accuracy: 0.01)
        motion.follow(-1, at: 3)
        let left = motion.frame(in: panel, at: 3.6)
        XCTAssertLessThan(left.bounds.minX, panel.minX)
        XCTAssertEqual(left.bounds.maxX, panel.maxX, accuracy: 0.01)
        motion.release(at: 3.6)
        XCTAssertEqual(left.bounds, motion.frame(in: panel, at: 3.6).bounds)
        XCTAssertLessThan(motion.frame(in: panel, at: 3.667).bounds.height, left.bounds.height)
        XCTAssertEqual(motion.frame(in: panel, at: 4.4).bounds, panel)
    }

    func testQuickReleaseDoesNotRestartTheUnfoldOrRepeatForTheReceipt() {
        var motion = CaptureMotion(seed: sensor, attached: true)
        motion.present(size: panel.size, reduced: false, at: 0)
        motion.release(at: 0.012)
        let turning = motion.frame(in: panel, at: 0.03)
        motion.present(size: panel.size, reduced: false, showingReceipt: true, at: 0.03)
        XCTAssertEqual(motion.frame(in: panel, at: 0.03).bounds, turning.bounds)
        let progress = motion.frame(in: panel, at: 0.095).receipt
        XCTAssertGreaterThan(progress, 0)
        XCTAssertLessThan(progress, 1)
        motion.present(size: panel.size, reduced: false, showingReceipt: true, at: 0.095)
        XCTAssertEqual(motion.frame(in: panel, at: 0.095).receipt, progress)
        let end = motion.frame(in: panel, at: 0.72)
        XCTAssertTrue(end.isSettled)
        XCTAssertEqual(end.receipt, 1)
        XCTAssertEqual(end.bounds, panel)
    }

    func testUnevenFrameTimesAndDifferentRefreshRatesReachTheSameShape() {
        for rate in [30, 60, 90, 120] {
            var motion = CaptureMotion(seed: sensor, attached: true)
            motion.present(size: panel.size, reduced: false, at: 0)
            for tick in 0...rate {
                let sample = motion.frame(in: panel, at: Double(tick) / Double(rate))
                XCTAssertTrue((0...1).contains(sample.ink))
                XCTAssertTrue((0...1).contains(sample.wingScale))
                XCTAssertGreaterThanOrEqual(sample.bounds.width, sensor.width)
                XCTAssertEqual(sample.bounds.midX, panel.midX, accuracy: 0.0001)
            }
            motion.retract(at: 1)
            let afterSleep = motion.frame(in: panel, at: 600)
            XCTAssertTrue(afterSleep.isSettled)
            XCTAssertEqual(afterSleep.bounds.size, sensor)
        }
    }

    func testCancelledArrivalAndReentryKeepPositionAndMomentum() {
        for tick in [0.025, 0.075, 0.12, 0.24, 0.37] {
            var motion = CaptureMotion(seed: sensor, attached: true)
            motion.present(size: panel.size, reduced: false, at: 0)
            let before = motion.frame(in: panel, at: tick)
            motion.retract(at: tick)
            let after = motion.frame(in: panel, at: tick)
            XCTAssertEqual(before.bounds.width, after.bounds.width, accuracy: 0.001)
            XCTAssertEqual(before.bounds.height, after.bounds.height, accuracy: 0.001)
            XCTAssertEqual(before.ink, after.ink, accuracy: 0.001)
            let reverse = tick + 0.065
            let turning = motion.frame(in: panel, at: reverse)
            motion.present(size: panel.size, reduced: false, at: reverse)
            XCTAssertEqual(motion.frame(in: panel, at: reverse).bounds.width, turning.bounds.width, accuracy: 0.001)
            XCTAssertLessThan(motion.frame(in: panel, at: reverse + 0.001).bounds.width, turning.bounds.width)
            XCTAssertEqual(motion.frame(in: panel, at: reverse + 1).bounds, panel)
            motion.retract(at: 2)
            let end = motion.frame(in: panel, at: 3)
            XCTAssertTrue(end.isSettled)
            XCTAssertEqual(end.bounds.size, sensor)
            XCTAssertEqual(end.ink, 0)
        }
    }

    func testReducedMotionIsStaticIncludingSelectionAndRelease() {
        var surface = CaptureMotion(seed: sensor, attached: true)
        surface.present(size: panel.size, reduced: true, at: 1)
        surface.follow(1, at: 1)
        surface.release(at: 1)
        for t in [1.0, 1.05, 1.15] {
            let frozen = surface.frame(in: panel, at: t)
            XCTAssertTrue(frozen.isSettled)
            XCTAssertEqual(frozen.bounds, panel)
            XCTAssertEqual(frozen.ink, 1)
        }
        surface.retract(at: 1.2)
        XCTAssertEqual(surface.frame(in: panel, at: 1.2).bounds.size, sensor)
    }

    func testLabelsAgreeWithLandingZonesOnBothSidesOfCamera() throws {
        for sensorWidth: CGFloat in [140, 179.5, 185, 206] {
            for append in [true, false] {
                for assistant in [true, false] {
                    let origin = CGRect(x: -800, y: -35, width: sensorWidth, height: 35)
                    let layout = CaptureLanding(origin: origin,
                        visible: CGRect(x: -1512, y: -982, width: 1512, height: 947),
                        menu: false, append: append, handoff: assistant)
                    for target in [CaptureLanding.Target.store, .append, .assistant] {
                        let button = layout.highlight(for: target, files: !append)
                        guard let button else {
                            XCTAssertTrue((target == .assistant && !assistant) || (target == .append && !append))
                            continue
                        }
                        XCTAssertFalse(button.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY).intersects(origin))
                        XCTAssertEqual(layout.target(at: .init(x: button.midX, y: button.midY)), target)
                        XCTAssertTrue(layout.storage.contains(button))
                    }
                }
            }
        }
    }
}
