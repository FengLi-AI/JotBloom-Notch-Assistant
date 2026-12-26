import AppKit
import JotBloomCore
import QuartzCore

enum LandingInk {
    static let upper = CGColor(srgbRed: 0.08, green: 0.48, blue: 1, alpha: 1)
    static let lower = CGColor(srgbRed: 0.07, green: 0.36, blue: 0.97, alpha: 1)
}

/// The drop receiver never resizes under the drag. Only the drawn surface
/// moves. The non-interactive child casts light outside the input rectangle.
@MainActor
final class StudioLandingSurface {
    private let paper = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let clip = CAShapeLayer()
    private let shade = CAShapeLayer()
    private let contact = CAShapeLayer()
    private let pad: CGFloat = 56
    private var backing: PanelShadowWindow?
    private var timer: PanelFrameClock?
    private var motion: CaptureMotion?
    private var closing: (() -> Void)?
    private var attached = true
    private var shoulders = true
    private var reduced = false
    private var released = false
    private weak var stage: NSView?
    private weak var contents: NSView?
    private var selected: CaptureLanding.Target?
    private var pointer: CGPoint?
    private var gap: CGFloat = 0
    let left = NSView()
    let right = NSView()
    let result = NSView()
    private let primary = LandingHighlight()
    private let alternate = LandingHighlight()

    func install(on view: NSView, contents: NSView) {
        self.stage = view
        self.contents = contents
        view.wantsLayer = true
        contents.wantsLayer = true
        paper.fillColor = NSColor.black.cgColor
        outline.fillColor = nil
        outline.lineWidth = 0.65
        clip.fillColor = NSColor.black.cgColor
        view.layer?.insertSublayer(paper, at: 0)
        view.layer?.addSublayer(outline)
        contents.layer?.mask = clip
        for wing in [left, right, result] {
            wing.frame = contents.bounds
            wing.autoresizingMask = [.width, .height]
            wing.wantsLayer = true
            contents.addSubview(wing)
        }
        left.layer?.addSublayer(primary.layer)
        right.layer?.addSublayer(alternate.layer)
    }

    private func installShadow(behind panel: NSWindow) {
        if backing == nil {
            let shadow = PanelShadowWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            shadow.backgroundColor = .clear
            shadow.isOpaque = false
            shadow.hasShadow = false
            shadow.isReleasedWhenClosed = false
            shadow.ignoresMouseEvents = true
            shadow.isExcludedFromWindowsMenu = true
            shadow.animationBehavior = .none
            shadow.collectionBehavior = panel.collectionBehavior
            shadow.level = panel.level
            let canvas = NSView()
            canvas.wantsLayer = true
            canvas.setAccessibilityHidden(true)
            shadow.contentView = canvas
            for layer in [shade, contact] {
                layer.shadowColor = NSColor.black.cgColor
                canvas.layer?.addSublayer(layer)
            }
            shade.shadowRadius = 13
            shade.shadowOffset = CGSize(width: 0, height: -6)
            contact.shadowRadius = 3.5
            contact.shadowOffset = CGSize(width: 0, height: -1.5)
            backing = shadow
        }
        guard let backing else { return }
        if backing.parent !== panel { panel.addChildWindow(backing, ordered: .below) }
        let target = panel.frame.insetBy(dx: -pad, dy: -pad)
        if backing.frame != target { backing.setFrame(target, display: false) }
    }

    func present(_ layout: CaptureLanding, from origin: CGRect, reset: Bool, light: Bool, reduced: Bool, receipt: Bool) {
        guard let panel = stage?.window else { return }
        closing = nil
        let now = CACurrentMediaTime()
        if reset || motion == nil || layout.attached != attached {
            let seed = layout.attached ? origin.size : CGSize(width: 62, height: 22)
            motion = CaptureMotion(seed: seed, attached: layout.attached)
            selected = nil
            primary.hide(immediate: true)
            alternate.hide(immediate: true)
            released = false
        }
        attached = layout.attached
        // Only a notch is flush with the screen edge. An island keeps its
        // rounded upper corners when a drag replaces the compact surface.
        shoulders = attached && panel.screen.flatMap { ScreenLocator.metrics(for: $0).islandEntry } == nil
        gap = layout.cameraWidth
        self.reduced = reduced
        pointer = nil
        result.isHidden = !receipt
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        installShadow(behind: panel)
        let scale = panel.backingScaleFactor
        for layer in [paper, clip, outline, shade, contact] { layer.contentsScale = scale }
        let fill = light ? CGColor(srgbRed: 250/255, green: 251/255, blue: 1, alpha: 1) : NSColor.black.cgColor
        for layer in [paper, shade, contact] { layer.fillColor = fill }
        outline.strokeColor = CGColor(gray: light ? 0 : 1, alpha: light ? 0.13 : 0.17)
        motion?.present(size: layout.frame.size, reduced: reduced, showingReceipt: receipt, at: now)
        CATransaction.commit()
        animate()
    }

    func select(_ target: CaptureLanding.Target?, in layout: CaptureLanding, files: Bool,
                pointer: CGPoint? = nil, immediate: Bool = false) {
        if !immediate, target == selected, let pointer, pointer == self.pointer { return }
        self.pointer = pointer
        released = false
        let shift = pointer.map { ($0.x - layout.frame.width / 2) / (layout.frame.width / 2) } ?? 0
        if !reduced { motion?.follow(shift, at: CACurrentMediaTime()) }
        let same = selected == target
        selected = target
        let snap = immediate || reduced
        let right = attached && target != .store
        let active = right ? alternate : primary
        let other = right ? primary : alternate
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        other.hide(immediate: snap)
        if let target, let pill = layout.highlight(for: target, files: files) {
            active.move(to: pill, pointer: reduced ? nil : pointer,
                        snap: snap, tracking: same, scale: stage?.window?.backingScaleFactor ?? 2)
        } else {
            active.hide(immediate: snap)
        }
        CATransaction.commit()
        if !reduced, timer == nil { animate() }
    }

    func receive() {
        guard !released else { return }
        released = true
        selected = nil
        motion?.release(at: CACurrentMediaTime())
        animate()
    }

    func retract(then finish: @escaping () -> Void) {
        guard motion != nil, !reduced else { finish(); return }
        closing = finish
        motion?.retract(at: CACurrentMediaTime())
        animate()
    }

    func clear() {
        timer?.invalidate()
        timer = nil
        closing = nil
        motion = nil
        backing?.orderOut(nil)
    }

    func dispose() {
        clear()
        if let backing {
            backing.parent?.removeChildWindow(backing)
            backing.close()
        }
        backing = nil
    }

    private func animate() {
        guard !draw(), timer == nil else { return }
        timer = PanelFrameClock(screen: stage?.window?.screen, classicRate: 120) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if self.draw() {
                timer.invalidate()
                self.timer = nil
            }
        }
    }

    private func draw() -> Bool {
        guard let stage, let contents, let motion else { return true }
        let rect = stage.bounds
        let frame = motion.frame(in: rect, at: CACurrentMediaTime())
        let path = PanelContour.path(in: frame.bounds, attached: shoulders, radius: frame.radius, shoulder: frame.shoulder)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Same path, same pixel origin, same transaction. The shadow is
        // never clipped to the receiver, even at maximum spring extension.
        for layer in [paper, outline, clip] {
            layer.frame = rect
            layer.path = path
        }
        for layer in [shade, contact] {
            layer.frame = rect.offsetBy(dx: pad, dy: pad)
            layer.path = path
            layer.shadowPath = path
        }
        shade.shadowOpacity = Float(0.29 * frame.reveal)
        contact.shadowOpacity = Float(0.16 * frame.reveal)
        let visibility: Float = attached ? 1 : Float(frame.reveal)
        for layer in [shade, contact, paper, outline] { layer.opacity = visibility }
        let progress = frame.receipt
        let showChoices = min(1, max(0, (0.62 - progress) / 0.55))
        let showReceipt = min(1, max(0, (progress - 0.39) / 0.57))
        // Pull all of a target, including its label and selection, out
        // together. Nothing is revealed by cutting through a word.
        let scale = max(0.01, frame.wingScale)
        for wing in [left, right] {
            guard let layer = wing.layer else { continue }
            let pivot = rect.midX + (wing === left ? -gap : gap) / 2
            let dx = (pivot - layer.anchorPoint.x * rect.width) * (1 - scale)
            let dy = (rect.midY - layer.anchorPoint.y * rect.height) * (1 - scale)
            layer.setAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                        tx: dx, ty: dy + 23 * progress))
            layer.opacity = Float(showChoices)
        }
        result.layer?.opacity = Float(showReceipt)
        result.layer?.setAffineTransform(.init(translationX: 0, y: -21 * (1 - progress)))
        contents.layer?.opacity = Float(frame.ink)
        CATransaction.commit()
        if frame.isSettled, let finish = closing {
            closing = nil
            finish()
        }
        return frame.isSettled
    }
}

/// One lens per side. The right lens slides between adjacent choices,
/// but never sweeps through the opaque hardware on a cross-camera change.
@MainActor
private final class LandingHighlight {
    let layer = CAGradientLayer()
    private var visible = false

    init() {
        layer.colors = [LandingInk.upper, LandingInk.lower]
        layer.startPoint = CGPoint(x: 0.5, y: 1)
        layer.endPoint = CGPoint(x: 0.5, y: 0)
        layer.borderColor = CGColor(gray: 1, alpha: 0.22)
        layer.borderWidth = 0.5
        layer.shadowOffset = CGSize(width: 0, height: -1)
        layer.shadowColor = CGColor(srgbRed: 0.05, green: 0.36, blue: 1, alpha: 1)
        layer.shadowOpacity = 0.23
        layer.shadowRadius = 4
        layer.opacity = 0
    }

    func move(to cell: CGRect, pointer: CGPoint?, snap: Bool, tracking: Bool, scale: CGFloat) {
        let dx = pointer.map { max(-1, min(1, ($0.x - cell.midX) / cell.width * 2)) } ?? 0
        let dy = pointer.map { max(-1, min(1, ($0.y - cell.midY) / cell.height * 2)) } ?? 0
        let x = cell.midX + dx * 2
        let y = cell.midY + dy * 0.85
        let next = CGPoint(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale)
        if visible && tracking && !snap && layer.position == next && layer.bounds.size == cell.size { return }
        let prior = layer.presentation() ?? layer
        let startPoint = prior.position
        let startWidth = prior.bounds.width
        let startOpacity = prior.opacity
        let startScale = prior.transform.m11
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if snap { layer.removeAllAnimations() }
        layer.position = next
        layer.bounds = CGRect(origin: .zero, size: cell.size)
        layer.contentsScale = scale
        layer.cornerRadius = cell.height / 2
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
        if !snap {
            if visible || startOpacity > 0.025 {
                // A brief crossing of the neutral seam must not reset the
                // lens to a new position or restart its travel every pixel.
                if !visible {
                    fade(startOpacity, to: 1)
                    spring("transform.scale", from: startScale, to: 1)
                }
                if !tracking || layer.animation(forKey: "travel") == nil {
                    spring("position", from: startPoint, to: next, tracking: tracking)
                }
                if abs(startWidth - cell.width) > 0.2 && !tracking {
                    spring("bounds.size.width", from: startWidth, to: cell.width)
                }
            } else {
                layer.removeAllAnimations()
                spring("transform.scale", from: max(0.72, min(1, startScale)), to: 1)
                fade(startOpacity, to: 1)
            }
        }
        CATransaction.commit()
        visible = true
    }

    func hide(immediate: Bool) {
        guard visible || immediate else { return }
        let prior = layer.presentation() ?? layer
        let startOpacity = prior.opacity
        let startScale = prior.transform.m11
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if immediate { layer.removeAllAnimations() }
        layer.opacity = 0
        layer.setAffineTransform(.init(scaleX: 0.72, y: 0.72))
        if !immediate {
            spring("transform.scale", from: startScale, to: 0.72, tracking: true)
            fade(startOpacity, to: 0)
        }
        CATransaction.commit()
        visible = false
    }

    private func fade(_ current: Float, to goal: Float) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = current
        fade.toValue = goal
        fade.duration = 0.105
        layer.add(fade, forKey: "opacity")
    }

    private func spring(_ key: String, from start: Any, to goal: Any, tracking: Bool = false) {
        let spring = CASpringAnimation(keyPath: key)
        spring.mass = 1
        spring.stiffness = tracking ? 2300 : 1100
        spring.damping = tracking ? 88 : 51
        spring.fromValue = start
        spring.toValue = goal
        spring.duration = min(0.38, spring.settlingDuration)
        let travel = key == "position" && !tracking
        if travel { layer.removeAnimation(forKey: "position") }
        layer.add(spring, forKey: travel ? "travel" : key)
    }
}
