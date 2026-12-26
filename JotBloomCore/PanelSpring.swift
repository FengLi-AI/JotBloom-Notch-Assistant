import Foundation
import CoreGraphics

/// Both the workspace and the drop surface use the same closed-form spring.
/// Reversals take the derivative at the turn, even between two display frames.
public struct PanelSpring {
    let start: CGFloat
    public let end: CGFloat
    let velocity: CGFloat
    let response: CGFloat
    let damping: CGFloat
    let began: TimeInterval

    public init(start: CGFloat, end: CGFloat, velocity: CGFloat, response: CGFloat,
                damping: CGFloat, began: TimeInterval) {
        self.start = start
        self.end = end
        self.velocity = velocity
        self.response = response
        self.damping = damping
        self.began = began
    }

    public func sample(at time: TimeInterval) -> (value: CGFloat, velocity: CGFloat) {
        let t = CGFloat(max(0, time - began)), w = 2 * CGFloat.pi / response
        let a = start - end, decay = damping * w, envelope = exp(-decay * t)
        if damping >= 0.9999 {
            let b = velocity + w * a
            return (end + (a + b * t) * envelope, (b - w * (a + b * t)) * envelope)
        }
        let frequency = w * sqrt(1 - damping * damping)
        let b = (velocity + decay * a) / frequency
        let wave = a * cos(frequency * t) + b * sin(frequency * t)
        let derivative = frequency * (-a * sin(frequency * t) + b * cos(frequency * t))
        return (end + envelope * wave, envelope * (derivative - decay * wave))
    }

    /// A reversal continues the moving edge, even between display callbacks.
    /// A slight overshoot on entry, a nearly critical landing on the camera.
    public static func islandHover(open: Bool, from resting: CGFloat, interrupting prior: Self?,
                                   at time: TimeInterval) -> Self {
        let here = prior?.sample(at: time)
        return Self(start: here?.value ?? resting, end: open ? 1 : 0,
                    velocity: here?.velocity ?? 0, response: open ? 0.266 : 0.213,
                    damping: open ? 0.82 : 0.98, began: time)
    }
}

private struct CaptureTrack {
    private let precision: CGFloat
    private var spring: PanelSpring
    var end: CGFloat { spring.end }

    init(resting value: CGFloat, precision: CGFloat = 0.045) {
        self.precision = precision
        spring = PanelSpring(start: value, end: value, velocity: 0, response: 1, damping: 1, began: 0)
    }

    mutating func aim(_ target: CGFloat, at time: TimeInterval, response: CGFloat, damping: CGFloat,
                      impulse: CGFloat = 0) {
        guard target != end || impulse != 0 else { return }
        // The last rendered frame snaps to the destination. Starting a
        // new track from a stale fractional remainder can cross a pixel.
        let here = position(at: time)
        spring = PanelSpring(start: here.value, end: target, velocity: here.velocity + impulse,
                             response: response, damping: damping, began: time)
    }

    func position(at time: TimeInterval) -> (value: CGFloat, velocity: CGFloat, settled: Bool) {
        let current = spring.sample(at: time)
        if abs(current.value - end) < precision && abs(current.velocity) < precision * 18 {
            return (end, 0, true)
        }
        return (current.value, current.velocity, false)
    }
}

/// A fixed input region sits over a live contour. Depth leads the two
/// shoulders, and the pointer can tension either side without moving a target.
public struct CaptureMotion {
    public struct Frame {
        public let bounds: CGRect
        public let radius: CGFloat
        public let shoulder: CGFloat
        public let reveal: CGFloat
        public let ink: CGFloat
        public let wingScale: CGFloat
        public let receipt: CGFloat
        public let isSettled: Bool
    }

    private let attached: Bool
    private let seed: CGSize
    private var width: CaptureTrack
    private var depth: CaptureTrack
    private var reach = CaptureTrack(resting: 0, precision: 0.002)
    private var presence = CaptureTrack(resting: 0, precision: 0.002)
    private var compression = CaptureTrack(resting: 0)
    private var receipt = CaptureTrack(resting: 0, precision: 0.001)
    private var reduced = false

    public init(seed: CGSize, attached: Bool) {
        self.attached = attached
        self.seed = seed
        width = CaptureTrack(resting: seed.width)
        depth = CaptureTrack(resting: seed.height)
    }

    public mutating func present(size: CGSize, reduced: Bool, showingReceipt: Bool = false, at time: TimeInterval) {
        self.reduced = reduced
        if reduced || !showingReceipt {
            receipt = CaptureTrack(resting: showingReceipt ? 1 : 0, precision: 0.001)
        } else {
            receipt.aim(1, at: time, response: 0.29, damping: 0.86)
        }
        if reduced {
            width = CaptureTrack(resting: size.width)
            depth = CaptureTrack(resting: size.height)
            presence = CaptureTrack(resting: 1, precision: 0.002)
            reach = CaptureTrack(resting: 0, precision: 0.002)
            compression = CaptureTrack(resting: 0)
            return
        }
        width.aim(size.width, at: time, response: attached ? 0.37 : 0.32, damping: 0.79)
        depth.aim(size.height, at: time, response: 0.262, damping: 0.64)
        presence.aim(1, at: time, response: 0.31, damping: 0.81)
    }

    public mutating func follow(_ horizontal: CGFloat, at time: TimeInterval) {
        guard !reduced, presence.end == 1 else { return }
        reach.aim(max(-1, min(1, horizontal)), at: time, response: 0.207, damping: 0.80)
    }

    /// A press gives the surface a small upward impulse. On fast drops it
    /// coexists with the opening spring rather than finishing it early.
    public mutating func release(at time: TimeInterval) {
        guard !reduced, presence.end == 1 else { return }
        follow(0, at: time)
        compression.aim(0, at: time, response: 0.303, damping: 0.56, impulse: -115)
    }

    public mutating func retract(at time: TimeInterval) {
        if reduced { self = Self(seed: seed, attached: attached); return }
        reach.aim(0, at: time, response: 0.16, damping: 0.94)
        width.aim(seed.width, at: time, response: 0.248, damping: 0.91)
        depth.aim(seed.height, at: time, response: 0.278, damping: 0.88)
        presence.aim(0, at: time, response: 0.198, damping: 0.93)
    }

    public func frame(in canvas: CGRect, at time: TimeInterval) -> Frame {
        var settled = true
        func read(_ track: CaptureTrack) -> CGFloat {
            let sample = track.position(at: time)
            if !sample.settled { settled = false }
            return sample.value
        }
        let spread = read(width)
        let progress = max(0, min(1, read(presence)))
        let side = read(reach) * progress
        let press = read(compression)
        let exchange = min(1, max(0, read(receipt)))
        let edge = max(0, min(1, (spread - seed.width) / max(1, canvas.width - seed.width)))
        // Each wing is anchored at its own camera edge. Scale both axes
        // uniformly while entering, then hold labels at their native size.
        let fraction = min(1, max(0, (min(edge, progress) - 0.36) / 0.58))
        let ink = fraction * fraction * (3 - 2 * fraction)
        let drift = attached ? side * 2.8 : 0
        let arch = attached ? 11 * max(0, progress - edge) : 0
        let w = max(1, spread + abs(drift) - press * 2)
        let h = max(1, read(depth) + arch + press + abs(side) * 1.5)
        let rect = CGRect(x: canvas.midX + drift / 2 - w / 2, y: canvas.maxY - h, width: w, height: h)
        return Frame(bounds: rect, radius: attached ? 12 + 10 * progress : h / 2,
                     shoulder: attached ? 5 + 3 * progress : 0,
                     reveal: progress, ink: ink, wingScale: edge,
                     receipt: exchange, isSettled: settled)
    }
}
