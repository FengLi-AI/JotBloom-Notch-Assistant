import AppKit
import JotBloomCore
import QuartzCore

// Keep the island's upper shadow inside its transparent, click-through canvas.
private let wakeTopPadding: CGFloat = 18

/// A small non-activating preview belongs to the *camera*, never to a
/// desktop. It does not eat clicks on neighbouring status items. The live
/// panel inherits this exact size when the user clicks or pulls it open.
@MainActor
final class StudioWake {
    struct Geometry {
        let size: CGSize
        let radius: CGFloat
        let shoulder: CGFloat
        var handoff: PanelCameraHandoff?
    }

    var tone = PanelAppearance.dark {
        didSet {
            if tone != oldValue, window?.isVisible == true { render() }
        }
    }
    private var window: WakePanel?
    private var menuWindow: WakePanel?
    private var choices: PanelEntryPull?
    private var timer: PanelFrameClock?
    private var notch: CGRect = .zero
    private var island = false
    private var islandSpring: PanelSpring?
    private var amount: CGFloat = 0
    private var pull: CGFloat = 0
    private var active = false
    private var reduce = false
    // During retraction the workspace owns the only visible contour. The
    // live receiver can retarget its spring, including on a quick exit.
    private var folding: (frame: CGRect, aim: (Geometry?) -> Void)?
    private var folded = false

    func beginFold(from frame: CGRect, aim: @escaping (Geometry?) -> Void) {
        folding = (frame, aim)
    }

    func finishFold(reopening: Bool) {
        folding = nil
        guard folded else { return }
        folded = false
        if reopening { reset(); return }
        guard active else { return }
        render()
        window?.orderFrontRegardless()
    }

    private var geometry: Geometry {
        let spread = max(amount, pull)
        let wing = island ? CameraIsland.wingWidth : 48
        let rest = notch.width + 2 * wing * spread
        let full = choices?.frame.width ?? max(350, notch.width + 194)
        let height = island ? notch.height + 60 * pull : notch.height + 5 * spread + 55 * pull
        return Geometry(size: CGSize(width: rest + (full - rest) * pull, height: height),
                        radius: island ? 10 + 6 * pull : 9 + 4 * spread + 4 * pull,
                        shoulder: island ? 0 : 8 + 2 * spread + 3 * pull)
    }

    func start(at rect: CGRect, reduced: Bool, island: Bool, extended: Bool = false) {
        guard rect.width > 0, rect.height > 0, rect.height < 70 else { return }
        guard !active || notch != rect || self.island != island else { return }
        if rect != notch || self.island != island { hide(immediately: true) }
        notch = rect
        self.island = island
        reduce = reduced
        let width = max(402, rect.width + 260)
        let canvas = CGRect(x: rect.midX - width / 2, y: rect.maxY - 154,
                            width: width, height: 154 + wakeTopPadding)
        let w = window ?? WakePanel(canvas)
        window = w
        w.setFrame(canvas, display: false)
        active = true
        pull = 0
        if let folding, abs(folding.frame.midX - rect.midX) < 2, abs(folding.frame.maxY - rect.maxY) < 2 {
            timer?.invalidate()
            timer = nil
            amount = 1
            folded = true
            render()
            var target = geometry
            target.handoff = (w.contentView as? WakeSurface)?.takeWings()
            folding.aim(target)
            return
        }
        if extended { amount = 1; islandSpring = nil }
        if !w.isVisible { render(); w.orderFrontRegardless() }
        animate(to: 1)
    }

    func follow(_ entry: PanelEntryPull, reduced: Bool) {
        let progress = reduced ? (entry.selection != nil ? 1.0 : 0.0) : entry.reveal
        if entry.menu {
            if progress == 0 { menuWindow?.orderOut(nil); return }
            let canvas = entry.frame.insetBy(dx: -16, dy: -16)
            let w = menuWindow ?? WakePanel(canvas)
            menuWindow = w
            if w.frame != canvas { w.setFrame(canvas, display: false) }
            (w.contentView as? WakeSurface)?.showMenu(entry, progress: progress, reduced: reduced, light: tone == .light)
            if !w.isVisible { w.orderFrontRegardless() }
            return
        }
        guard active, entry.origin == notch else { return }
        if folded, entry.engaged {
            folded = false
            folding?.aim(nil)
            window?.orderFrontRegardless()
        }
        choices = entry
        pull = progress
        render()
    }

    func hide(immediately: Bool = false) {
        menuWindow?.orderOut(nil)
        guard active || immediately else { return }
        active = false
        if folded {
            folded = false
            folding?.aim(nil)
            reset()
            return
        }
        if immediately || reduce { reset() }
        else { animate(to: 0) }
    }

    func take(at frame: CGRect) -> Geometry? {
        defer { reset() }
        guard window?.isVisible == true, abs(notch.midX - frame.midX) < 2,
              abs(notch.maxY - frame.maxY) < 2, amount > 0.08 else { return nil }
        var result = geometry
        result.handoff = (window?.contentView as? WakeSurface)?.takeWings()
        return result
    }

    private func reset() {
        active = false
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
        menuWindow?.orderOut(nil)
        choices = nil
        islandSpring = nil
        amount = 0
        pull = 0
    }

    private func animate(to goal: CGFloat) {
        timer?.invalidate()
        if reduce { islandSpring = nil; amount = goal; render(); return }
        if island { animateIsland(open: goal == 1); return }
        let begin = CACurrentMediaTime(), from = amount, origin = pull
        let duration = goal > 0 ? 0.33 : 0.19
        let timer = PanelFrameClock(screen: window?.screen, classicRate: 120) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = min(1, (CACurrentMediaTime() - begin) / duration)
            let fraction = goal > 0 ? 1 - exp(-6.9 * t) * (cos(7 * t) + 0.98 * sin(7 * t)) : 1 - pow(1 - t, 3)
            self.amount = from + (goal - from) * fraction
            if goal == 0 { self.pull = origin * (1 - fraction) }
            self.render()
            if t >= 1 {
                timer.invalidate()
                self.timer = nil
                self.amount = goal
                if goal == 0 { self.reset() }
                else { self.render() }
            }
        }
        self.timer = timer
    }

    private func animateIsland(open: Bool) {
        let now = CACurrentMediaTime()
        let spring = PanelSpring.islandHover(open: open, from: amount, interrupting: islandSpring, at: now)
        islandSpring = spring
        let row = !open && pull > 0
            ? PanelSpring(start: pull, end: 0, velocity: 0, response: 0.19, damping: 1, began: now) : nil
        timer = PanelFrameClock(screen: window?.screen, classicRate: 120) { [weak self] clock in
            guard let self else { clock.invalidate(); return }
            let time = CACurrentMediaTime()
            let sample = spring.sample(at: time)
            amount = max(0, sample.value)
            if let row { pull = row.sample(at: time).value }
            let settled = abs(sample.value - spring.end) < 0.0004 && abs(sample.velocity) < 0.008
            if settled && (open || pull < 0.0002) {
                clock.invalidate()
                timer = nil
                islandSpring = nil
                amount = spring.end
                if !open { reset(); return }
            }
            render()
        }
    }

    private func render() {
        guard let view = window?.contentView as? WakeSurface else { return }
        view.show(geometry, cameraSize: notch.size, island: island, choices: choices, progress: pull,
                  reduced: reduce, light: tone == .light)
    }
}

private final class WakePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(_ canvas: CGRect) {
        super.init(contentRect: canvas, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "萌生"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        contentView = WakeSurface(frame: CGRect(origin: .zero, size: canvas.size))
    }
}

/// A pressed pointer scrubs the highlight. Only the selected destination
/// will be built. The labels are rendered once per display scale and set of
/// tools, so no hosting view or extra text responder enters mouse tracking.
@MainActor
private final class EntryRibbon {
    private var row = CALayer()
    private var lens = CALayer()
    private var labels: [CALayer] = []
    private var tools: [PanelSlot] = []
    private var picked: Int?
    private var scale: CGFloat = 0

    func display(on host: CALayer, frame: CGRect, choices: PanelEntryPull?, progress: CGFloat,
                 reduced: Bool, light: Bool, scale: CGFloat) {
        guard let choices, progress > 0.60 else {
            row.removeFromSuperlayer()
            picked = nil
            return
        }
        if row.superlayer !== host { host.addSublayer(row); picked = nil }
        let w = choices.cell(0).width
        row.bounds = CGRect(x: 0, y: 0, width: 3 * w, height: 40)
        row.position = CGPoint(x: frame.midX, y: frame.minY + (choices.menu ? 27 : 31 * progress))
        row.opacity = Float((progress - 0.60) / 0.40)
        let growth = reduced ? 1 : 0.82 + progress * 0.18
        row.setAffineTransform(.init(scaleX: growth, y: growth))
        if tools != choices.slots || self.scale != scale {
            tools = choices.slots
            self.scale = scale
            labels.forEach { $0.removeFromSuperlayer() }
            labels = tools.map { tool in
                let layer = CALayer()
                layer.bounds = CGRect(x: 0, y: 0, width: 92, height: 32)
                layer.contentsScale = scale
                let ink = CALayer()
                ink.frame = layer.bounds
                ink.contentsScale = scale
                ink.contents = Self.label(tool, scale: scale)
                layer.mask = ink
                row.addSublayer(layer)
                return layer
            }
            lens.backgroundColor = CGColor(srgbRed: 0.085, green: 0.413, blue: 0.98, alpha: 1)
            lens.cornerRadius = 20
            lens.cornerCurve = .continuous
            row.insertSublayer(lens, at: 0)
        }
        for (i, label) in labels.enumerated() {
            label.position = CGPoint(x: w * (CGFloat(i) + 0.5), y: 20)
            let active = choices.selection == i
            label.backgroundColor = light && !active ? CGColor(gray: 0.06, alpha: 1) : CGColor(gray: 1, alpha: 1)
            label.opacity = active ? 1 : 0.76
        }
        lens.bounds = CGRect(x: 0, y: 0, width: w - 4, height: 40)
        lens.isHidden = choices.selection == nil
        defer { picked = choices.selection }
        guard let index = choices.selection else { lens.removeAllAnimations(); return }
        let x = labels[index].position.x
        if picked != nil, index != picked, !reduced {
            let spring = CASpringAnimation(keyPath: "position.x")
            spring.fromValue = (lens.presentation() ?? lens).position.x
            spring.toValue = x
            spring.mass = 1
            spring.stiffness = 1200
            spring.damping = 61
            spring.duration = min(0.30, spring.settlingDuration)
            lens.add(spring, forKey: "slide")
        } else if picked == nil || reduced { lens.removeAllAnimations() }
        lens.position = CGPoint(x: x, y: 20)
    }

    func take() -> CALayer? {
        guard row.superlayer != nil, picked != nil else { return nil }
        let result = row
        lens.removeAllAnimations()
        result.removeFromSuperlayer()
        row = CALayer()
        lens = CALayer()
        labels = []
        tools = []
        picked = nil
        return result
    }

    private static func label(_ slot: PanelSlot, scale: CGFloat) -> CGImage? {
        guard let cg = CGContext(data: nil, width: Int(92 * scale), height: Int(32 * scale),
                                 bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
        cg.scaleBy(x: scale, y: scale)
        let text = NSAttributedString(string: slot.studioTitle,
            attributes: [.font: NSFont.systemFont(ofSize: 13.5, weight: .semibold), .foregroundColor: NSColor.white])
        let symbol = NSImage(systemSymbolName: slot.studioSymbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        let title = text.size()
        let gap = symbol == nil ? 0 : (symbol?.size.width ?? 0) + 6
        let x = ((92 - gap - title.width) / 2 * scale).rounded() / scale
        if let symbol {
            symbol.draw(at: CGPoint(x: x, y: ((32 - symbol.size.height) / 2).rounded()),
                        from: .zero, operation: .sourceOver, fraction: 1)
        }
        text.draw(at: CGPoint(x: x + gap, y: ((32 - title.height) / 2).rounded()))
        cg.setBlendMode(.sourceIn)
        cg.setFillColor(CGColor(gray: 1, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: 92, height: 32))
        return cg.makeImage()
    }
}

private final class WakeSurface: NSView {
    private let shell = CAShapeLayer()
    private var wings: PanelCameraHandoff?

    private let ribbon = EntryRibbon()

    private func style(light: Bool) {
        shell.fillColor = light ? CGColor(srgbRed: 250/255, green: 251/255, blue: 1, alpha: 1) : NSColor.black.cgColor
        shell.strokeColor = CGColor(gray: light ? 0 : 1, alpha: light ? 0.15 : 0.18)
        shell.lineWidth = 0.6
    }

    func showMenu(_ entry: PanelEntryPull, progress: CGFloat, reduced: Bool, light: Bool) {
        if !wantsLayer { wantsLayer = true }
        guard let layer else { return }
        let box = bounds.insetBy(dx: 16, dy: 16)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        style(light: light)
        if shell.superlayer !== layer {
            shell.shadowOpacity = 0.29
            shell.shadowRadius = 8
            shell.shadowOffset = .init(width: 0, height: -2)
            layer.addSublayer(shell)
        }
        shell.frame = bounds
        shell.path = CGPath(roundedRect: box, cornerWidth: 27, cornerHeight: 27, transform: nil)
        shell.shadowPath = shell.path
        shell.opacity = Float(progress)
        ribbon.display(on: shell, frame: box, choices: entry, progress: 1, reduced: reduced,
                       light: light, scale: window?.backingScaleFactor ?? 2)
        CATransaction.commit()
    }

    func show(_ preview: StudioWake.Geometry, cameraSize: CGSize, island: Bool, choices: PanelEntryPull?,
              progress: CGFloat, reduced: Bool, light: Bool) {
        if !wantsLayer { wantsLayer = true }
        guard let layer else { return }
        let rect = CGRect(x: bounds.midX - preview.size.width / 2, y: bounds.maxY - wakeTopPadding - preview.size.height,
                          width: preview.size.width, height: preview.size.height)
        let ink = island ? CameraIsland.silhouette(in: rect, receiverHeight: cameraSize.height) : rect
        let path = PanelContour.path(in: ink, attached: !island, radius: preview.radius * (island ? 2.23 : 2.04),
                                     shoulder: preview.shoulder * 0.83)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        style(light: light)
        if shell.superlayer !== layer {
            shell.shadowColor = NSColor.black.cgColor
            shell.shadowOffset = CGSize(width: 0, height: -2)
            shell.shadowOpacity = 0.23
            shell.shadowRadius = 8
            layer.addSublayer(shell)
        }
        shell.frame = bounds
        shell.path = path
        shell.shadowPath = path
        // At rest only the physical marker is visible. Bring in the shadow
        // and hairline with the wings, without flashing a second outline.
        let exposure = min(1, max(0, (rect.width - cameraSize.width) / 16))
        shell.opacity = island ? Float(exposure * exposure * (3 - 2 * exposure)) : 1
        let scale = window?.backingScaleFactor ?? 2
        if wings?.mark.contentsScale != scale {
            wings?.detach()
            wings = PanelCameraHandoff(mark: Self.mark(scale: scale))
        }
        // Pull open a second row below the camera. The two wings stay
        // clear of both the sensor and the cursor throughout the gesture.
        let reveal = (island ? 60 : 55) * progress
        let cap = CGRect(x: rect.minX, y: rect.minY + reveal,
                         width: rect.width, height: rect.height - reveal)
        wings?.preview(on: shell, rect: cap, cameraSize: cameraSize, light: light, island: island)
        ribbon.display(on: shell, frame: rect, choices: choices, progress: progress,
                       reduced: reduced, light: light, scale: scale)
        CATransaction.commit()
    }

    func takeWings() -> PanelCameraHandoff? {
        let result = wings
        result?.adopt(ribbon.take(), top: bounds.maxY - wakeTopPadding)
        // Relinquish both wings. A subsequent hover owns a new pair, even
        // if it begins during the previous opening animation.
        wings = nil
        result?.detach()
        return result
    }

    private static func mark(scale: CGFloat) -> CALayer {
        let mark = CALayer()
        mark.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        mark.contentsScale = scale
        for left in [true, false] {
            let blade = CAGradientLayer()
            blade.frame = mark.bounds
            let mask = CAShapeLayer()
            mask.frame = mark.bounds
            mask.contentsScale = scale
            var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: mark.bounds.height)
            mask.path = StudioMark.BloomVane.path(left: left, in: mark.bounds).copy(using: &flip)
            blade.mask = mask
            blade.colors = StudioMark.colors(left: left).map { NSColor($0).cgColor }
            blade.startPoint = CGPoint(x: left ? 0 : 1, y: 1)
            blade.endPoint = CGPoint(x: left ? 0.5 : 0, y: 0)
            mark.addSublayer(blade)
        }
        return mark
    }
}
