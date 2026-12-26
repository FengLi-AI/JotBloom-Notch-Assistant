import AppKit
import JotBloomCore

/// The physical camera and the workspace accept the same clipboard formats.
/// The editor and the file grid keep first refusal on drops in their own bounds.
@MainActor
class NotchDropView: NSView {
    weak var studioDrop: StudioDrop?
    var wrapsIsland = false
    var isStatusItem: Bool { false }
    private var captureFrame: CGRect {
        if isStatusItem, let window { return window.convertToScreen(convert(bounds, to: nil)) }
        return window?.frame ?? .zero
    }
    var headerHeight: (() -> CGFloat)?
    var reservedCamera: () -> CGFloat = { 0 }
    private var headerTarget: StudioDrop.Kind = .text
    private var inHeader = false
    private var cachedFiles = [URL]()
    var activeStudio: StudioDrop? {
        guard let studioDrop, studioDrop.modern() else { return nil }
        return studioDrop
    }

    private func updateStudio(_ sender: NSDraggingInfo, _ drop: StudioDrop, preview: Bool) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        let top = isFlipped ? point.y : bounds.maxY - point.y
        let number = sender.draggingSequenceNumber
        guard HotZoneClickPolicy.contains(point, in: bounds), top <= (headerHeight?() ?? bounds.height),
              sender.draggingSourceOperationMask.contains(.copy) else {
            if inHeader { drop.leave(number); inHeader = false }
            return false
        }
        if sequence != number {
            sequence = number
            cachedFiles = FileShelfDragController.urls(sender.draggingPasteboard)
            cachedText = cachedFiles.isEmpty ? text(from: sender.draggingPasteboard) : nil
        }
        let right = point.x > bounds.midX + reservedCamera() / 2
        let append = headerHeight != nil && right && drop.presented() && drop.accepts(.draft)
        let kind: StudioDrop.Kind = cachedFiles.isEmpty ? (append ? .draft : .text) : .files
        // If composition or a save disabled the highlighted target during
        // release, do not silently redirect the text to a different store.
        if !preview && inHeader && headerTarget == .draft && !append && right { return false }
        headerTarget = kind
        guard cachedText != nil || !cachedFiles.isEmpty, drop.accepts(kind) else {
            drop.leave(number)
            return false
        }
        if preview {
            cancelHover()
            inHeader = true
            let source: StudioDrop.Entry = isStatusItem ? .menu : headerHeight == nil ? .camera : .header
            drop.entered(kind, sequence: number, at: captureFrame, from: source)
        }
        return true
    }

    private func clearStudio() {
        if let sequence, inHeader { studioDrop?.leave(sequence) }
        sequence = nil
        cachedText = nil
        cachedFiles = []
        inHeader = false
    }

    weak var capture: NotchCaptureController?
    weak var fileShelf: FileShelfDragController?
    weak var assistantDrop: AssistantDropCoordinator?
    var onActivate: (() -> Void)?
    private var sequence: Int?
    private var cachedText: String?
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .string, NSPasteboard.PasteboardType("public.utf8-plain-text")])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var hoverArea: NSTrackingArea?
    private var press: PanelEntryPull?
    private var lastAlignment: TimeInterval = 0
    private var wakeDelay: Task<Void, Never>?
    private var camera: StudioDrop? {
        guard !isStatusItem, headerHeight == nil, let drop = activeStudio, drop.attached(), !drop.presented(),
              !drop.pending, !drop.hovering, !drop.receiptVisible, !drop.signalVisible() else { return nil }
        return drop
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = nil
        guard !isStatusItem, headerHeight == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { reconcilePointer() }
    override func mouseMoved(with event: NSEvent) { reconcilePointer() }
    override func mouseExited(with event: NSEvent) { reconcilePointer() }

    private(set) var expectingHover = false

    func resumeAfterDismissal(at point: CGPoint) {
        guard let window, window.isVisible, press == nil,
              HotZoneClickPolicy.contains(point, in: window.frame) else { return }
        guard let camera, NSEvent.pressedMouseButtons == 0 else { return }
        wakeDelay?.cancel()
        wakeDelay = nil
        expectingHover = true
        camera.wake.start(at: window.frame, reduced: camera.reduced(), island: wrapsIsland)
    }

    /// Both tracking-area events and an edge landing from another app
    /// reconcile the actual pointer position. Never restart the dwell timer
    /// for every pixel of a slow horizontal movement.
    func reconcilePointer(at location: CGPoint? = nil) {
        let point = location ?? NSEvent.mouseLocation
        guard press == nil, let window, window.isVisible, !isStatusItem, headerHeight == nil else { return }
        let inCamera = HotZoneClickPolicy.contains(point, in: window.frame)
        let inside = inCamera && NSEvent.pressedMouseButtons == 0 && camera != nil
        if !inside {
            cancelHover()
            return
        }
        guard !expectingHover else { return }
        // The pill has its own inset. A dwell would let a reversing
        // spring run away from the pointer.
        if wrapsIsland {
            resumeAfterDismissal(at: point)
            return
        }
        expectingHover = true
        wakeDelay = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 36_000_000) } catch { return }
            guard let self else { return }
            wakeDelay = nil
            guard let camera, let current = self.window, current.isVisible, press == nil,
                  NSEvent.pressedMouseButtons == 0,
                  HotZoneClickPolicy.contains(NSEvent.mouseLocation, in: current.frame) else {
                expectingHover = false
                return
            }
            camera.wake.start(at: current.frame, reduced: camera.reduced(), island: wrapsIsland)
        }
    }

    func cancelHover() {
        wakeDelay?.cancel()
        wakeDelay = nil
        if expectingHover && press == nil { studioDrop?.wake.hide() }
        expectingHover = false
    }

    var trackingEntry: Bool { press != nil }

    /// A status item can use the same pull without overriding secondary
    /// clicks, Command-drag rearrangement, or the open panel's toggle.
    func beginEntry(_ event: NSEvent) -> Bool {
        guard let drop = activeStudio, headerHeight == nil, let window, let screen = window.screen,
              !drop.presented(), !drop.pending, !drop.hovering, !drop.receiptVisible,
              isStatusItem || drop.attached() else { return false }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        guard HotZoneClickPolicy.contains(point, in: captureFrame), screen.visibleFrame.width >= 350 else { return false }
        wakeDelay?.cancel()
        wakeDelay = nil
        expectingHover = false
        let preferences = drop.entryPreferences()
        press = PanelEntryPull(origin: captureFrame, visible: screen.visibleFrame, start: point,
                               primary: preferences.defaultSlot, menu: isStatusItem, customSlots: preferences.customPullSlots)
        if !isStatusItem {
            let hasSignal = drop.signalVisible()
            drop.reserveEntry(true)
            drop.wake.start(at: window.frame, reduced: drop.reduced(), island: wrapsIsland, extended: hasSignal)
        }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard press == nil, HotZoneClickPolicy.shouldActivate(buttonNumber: event.buttonNumber,
                                                              clickCount: event.clickCount) else { return }
        if !beginEntry(event) { onActivate?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var pull = press, let window, let drop = activeStudio else { return }
        let last = pull.selection
        let pointer = window.convertPoint(toScreen: event.locationInWindow)
        let engaged = pull.engaged
        pull.track(pointer)
        press = pull
        if isStatusItem && !engaged && pull.engaged { drop.reserveEntry(true) }
        if let last, let next = pull.selection, last != next, !drop.reduced(),
           event.timestamp - lastAlignment >= 0.054 {
            lastAlignment = event.timestamp
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        drop.wake.follow(pull, reduced: drop.reduced())
    }

    override func mouseUp(with event: NSEvent) {
        guard var pull = press else { return }
        press = nil
        var backAtCamera = false
        defer {
            if !isStatusItem || pull.engaged { studioDrop?.reserveEntry(false) }
            if backAtCamera, let camera {
                // Cancelling a pull leaves the cursor on the sensor. Collapse
                // only the row, without waiting for another mouseEntered.
                expectingHover = true
                camera.wake.follow(pull, reduced: camera.reduced())
            } else { studioDrop?.wake.hide() }
        }
        guard let window, let drop = activeStudio, !drop.presented() else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        guard let slot = pull.release(at: point) else {
            backAtCamera = !isStatusItem && HotZoneClickPolicy.contains(point, in: window.frame)
            return
        }
        drop.launch(slot)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelHover() }
        if newWindow == nil, let pull = press {
            press = nil
            if !isStatusItem || pull.engaged { studioDrop?.reserveEntry(false) }
            studioDrop?.wake.hide(immediately: true)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func text(from board: NSPasteboard) -> String? {
        let promisedTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        guard board.types?.contains(where: { $0 == .fileURL || promisedTypes.contains($0) || $0.rawValue == "NSFilenamesPboardType" }) != true,
              let text = board.string(forType: .string) ?? board.string(forType: .init("public.utf8-plain-text")),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
    private func accepts(_ sender: NSDraggingInfo) -> Bool {
        if sequence != sender.draggingSequenceNumber {
            sequence = sender.draggingSequenceNumber; cachedText = text(from: sender.draggingPasteboard)
        }
        return capture?.canReceive == true && bounds.contains(convert(sender.draggingLocation, from: nil)) && cachedText != nil
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let drop = activeStudio { return updateStudio(sender, drop, preview: true) ? .copy : [] }
        if headerHeight != nil { return [] }
        if sender.draggingPasteboard.types?.contains(.fileURL) == true {
            capture?.leave()
            guard sender.draggingSourceOperationMask.contains(.copy),
                  fileShelf?.enter(sender, notchFrame: window?.frame ?? .zero) == true else { return [] }
            assistantDrop?.enterNotch(sender, origin: self)
            return .copy
        }
        guard accepts(sender) else { capture?.leave(); return [] }
        capture?.hover(); assistantDrop?.enterNotch(sender, origin: self); return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        if activeStudio != nil || inHeader {
            if let sender, sequence != sender.draggingSequenceNumber { return }
            if assistantDrop?.active == true { assistantDrop?.leave() }
            clearStudio()
            return
        }
        if assistantDrop?.active == true { assistantDrop?.leave() }
        else { fileShelf?.leaveNotch(); capture?.leave() }
        sequence = nil; cachedText = nil
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let drop = activeStudio { return updateStudio(sender, drop, preview: false) }
        if headerHeight != nil { return false }
        return sender.draggingPasteboard.types?.contains(.fileURL) == true ? fileShelf?.canReceive == true : accepts(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let destination = assistantDrop?.session.destination(for: sender.draggingSequenceNumber) { return destination == .notch }
        if let drop = activeStudio {
            guard updateStudio(sender, drop, preview: false) else { clearStudio(); return false }
            let accepted = drop.accept(sequence: sender.draggingSequenceNumber, kind: headerTarget, text: cachedText,
                                       files: cachedFiles, at: captureFrame)
            if accepted && assistantDrop?.active == true { assistantDrop?.notchCommitted(sender.draggingSequenceNumber) }
            clearStudio()
            return accepted
        }
        guard headerHeight == nil else { return false }
        let accepted: Bool
        if sender.draggingPasteboard.types?.contains(.fileURL) == true {
            accepted = fileShelf?.accept(sender, before: nil, fromNotch: true) == true
        } else {
            guard accepts(sender), let text = cachedText else { return false }
            accepted = capture?.accept(text, sequence: sender.draggingSequenceNumber) == true
        }
        if accepted { assistantDrop?.notchCommitted(sender.draggingSequenceNumber) }
        return accepted
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if activeStudio != nil || inHeader {
            if let sender, sequence != sender.draggingSequenceNumber { return }
            clearStudio()
        }
        else { capture?.leave(); sequence = nil; cachedText = nil }
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        if activeStudio != nil || inHeader {
            guard sequence == sender.draggingSequenceNumber else { return }
            if assistantDrop?.active == true { assistantDrop?.end(sequence: sender.draggingSequenceNumber) }
            clearStudio()
            return
        }
        if assistantDrop?.active == true { assistantDrop?.end(sequence: sender.draggingSequenceNumber) }
        else { fileShelf?.cancel(); capture?.leave() }
        sequence = nil; cachedText = nil
    }
}

@MainActor
final class NotchCaptureController {
    let feedback = NotchFeedbackPanel()
    var enabled = true
    var presentationAllowed = true { didSet { if !presentationAllowed { conceal() } } }
    var reduced = false
    var canWrite: () -> Bool = { false }
    var save: (String) async throws -> Void = { _ in }
    var reserve: () -> Void = {}
    var release: () -> Void = {}
    var received: () -> Void = {}
    var hovering: (Bool) -> Void = { _ in }
    var statusChanged: (String?) -> Void = { _ in }
    var hoverLabel = "松手即可收录灵感"
    var successLabel = "已收录到灵感库"
    var failureLabel: ((Error) -> String)?
    private(set) var phase: NotchFeedbackPhase = .idle
    private(set) var pending = 0
    private var successes = 0
    private var failure: String?
    private var dismissed = false
    private var stopped = false
    private var sequences: [Int] = []
    private var timer: Timer?
    private var lastTime = 0.0
    private var elapsed = 0.0
    private var height = 0.0
    private var velocity = 0.0
    var canReceive: Bool { !stopped && enabled && presentationAllowed && canWrite() && pending < 16 }

    func locate(_ notch: CGRect) { feedback.locate(notch) }
    func hover() {
        guard canReceive else { return }
        hovering(true)
        if phase == .idle || phase == .cancel || phase == .failure { enter(.hover) }
    }
    func leave() {
        hovering(false)
        if phase == .hover { enter(.cancel) }
    }
    @discardableResult
    func accept(_ text: String, sequence: Int) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let write = save
        return acceptOperation(sequence: sequence) { try await write(text) }
    }
    @discardableResult
    func acceptOperation(sequence: Int, operation: @escaping () async throws -> Void) -> Bool {
        guard canReceive else { return false }
        if sequences.contains(sequence) { return true }
        sequences.append(sequence); if sequences.count > 64 { sequences.removeFirst() }
        if pending == 0 && [.idle, .hover, .cancel, .failure].contains(phase) { successes = 0; failure = nil }
        pending += 1; dismissed = false; hovering(false); reserve(); enter(.ack)
        Task { [weak self] in
            do { try await operation(); self?.saved(error: nil) }
            catch { self?.saved(error: error) }
        }
        return true
    }
    private func saved(error: Error?) {
        pending = max(0, pending - 1)
        if let error {
            failure = failureLabel?(error) ?? ((error as? PromptError) == .duplicateInspiration ? "这条灵感已收录" : "未能收录，请重试")
            statusChanged((error as? PromptError) == .duplicateInspiration ? "这条灵感已在库中，无需重复收录。" : "拖入收录失败：" + error.localizedDescription)
        } else { successes += 1; if failure == nil { statusChanged(successLabel) } }
        guard !stopped else { return }
        if !presentationAllowed || !enabled || dismissed { finish(notify: !dismissed) }
        else if pending == 0 { enter(.ack) }
    }
    func conceal() {
        hovering(false); timer?.invalidate(); timer = nil
        phase = .idle; height = 0; velocity = 0; feedback.orderOut(nil)
        finish(notify: true)
    }
    /// Dismiss visual acknowledgement without cancelling an accepted write.
    func dismiss() { dismissed = true; conceal(); release() }
    func stop() { stopped = true; dismissed = true; conceal(); feedback.close() }
    private func finish(notify: Bool) {
        guard pending == 0 else { return }
        release()
        if successes > 0 && notify && !stopped { successes = 0; received() }
        else { successes = 0 }
    }
    private func enter(_ next: NotchFeedbackPhase) {
        phase = next; elapsed = 0
        if next == .idle {
            timer?.invalidate(); timer = nil; feedback.orderOut(nil); return
        }
        guard presentationAllowed, enabled else { conceal(); return }
        if !feedback.isVisible { feedback.orderFrontRegardless() }
        paint()
        if timer == nil {
            lastTime = ProcessInfo.processInfo.systemUptime
            let next = Timer(timeInterval: reduced ? 1.0 / 30 : 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(next, forMode: .common); timer = next
        }
    }
    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime, dt = min(0.1, now - lastTime)
        lastTime = now; advance(dt)
    }
    func advance(_ dt: Double) {
        elapsed += dt
        let target = [.hover, .ack, .failure].contains(phase) ? 1.0 : 0.0
        if reduced { height = target; velocity = 0 }
        else {
            var remaining = dt
            while remaining > 0 {
                let step = min(remaining, 1.0 / 120)
                velocity += ((target - height) * 250 - velocity * 26) * step
                height += velocity * step; remaining -= step
            }
        }
        switch phase {
        case .ack where pending == 0 && elapsed >= 0.55: enter(failure == nil ? .absorb : .failure)
        case .absorb where elapsed >= (reduced ? 0.18 : 0.82): enter(.glow)
        case .glow where elapsed >= (reduced ? 0.28 : 0.92): enter(.flash)
        case .flash where elapsed >= (reduced ? 0.04 : 0.32): finish(notify: !dismissed); enter(.idle)
        case .failure where elapsed >= 2.4: finish(notify: !dismissed); enter(.cancel)
        case .cancel where elapsed >= 0.24: height = 0; enter(.idle)
        default: break
        }
        paint()
    }
    private func paint() {
        feedback.stage.phase = phase; feedback.stage.elapsed = elapsed
        feedback.stage.expansion = height; feedback.stage.reduced = reduced
        feedback.stage.label = phase == .failure ? (failure ?? "未能收录，请重试") : phase == .ack || phase == .absorb ? (pending == 0 && failure == nil ? successLabel : "收到，正在收录") : hoverLabel
        feedback.stage.needsDisplay = true
    }
}
