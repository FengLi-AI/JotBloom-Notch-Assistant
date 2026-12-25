import AppKit
import JotBloomCore
import SwiftUI

/// The camera and the panel's title bar are two entry points to the same
/// operation. Neither the text nor a file name is ever shown over another app.
@MainActor
final class StudioDrop: ObservableObject {
    enum Kind { case text, draft, files }
    enum Entry { case camera, header, menu }
    enum Progress: Equatable {
        case hovering, writing, saved(Int64?), duplicate, failed
    }
    struct Notice: Equatable {
        let kind: Kind
        let progress: Progress
        var multiple = false
        var destination: String { kind == .draft ? "速记" : kind == .text ? "灵感库" : "中转站" }
        var canOpen: Bool {
            switch progress {
            case .saved, .duplicate: return true
            case .failed: return kind == .files
            default: return false
            }
        }
        var symbol: String {
            switch progress {
            case .hovering: return kind == .text ? "text.badge.plus" : "tray.and.arrow.down"
            case .writing: return "ellipsis"
            case .saved: return multiple ? "square.stack.3d.up.fill" : "checkmark.circle.fill"
            case .duplicate: return "checkmark.circle"
            case .failed: return "exclamationmark.circle"
            }
        }
        var title: String {
            switch progress {
            case .hovering: return kind == .text ? "松手存入" : "松手放入"
            case .writing: return "正在保存"
            case .saved: return kind == .draft ? "已追加" : "已存入"
            case .duplicate: return "已收录过"
            case .failed: return kind == .files ? "请检查文件" : kind == .draft ? "追加失败" : "保存失败"
            }
        }
    }

    @Published private(set) var inline: Notice?
    var modern: () -> Bool = { false }
    var signalVisible: () -> Bool = { false }
    var presented: () -> Bool = { false }
    var reduced: () -> Bool = { true }
    var attached: () -> Bool = { false }
    var coversCamera: (CGRect) -> Bool = { _ in false }
    let wake = StudioWake()
    var permitted: (Kind) -> Bool = { _ in false }
    var append: (String) -> Bool = { _ in false }
    var canAppend: () -> Bool = { false }
    var save: (String) async throws -> Int64 = { _ in throw SettingsError.maintenance }
    var collect: ([URL]) async -> Bool = { _ in false }
    var reveal: (Notice) -> Void = { _ in }
    var show: () -> Void = {}
    var entryPreferences: () -> PanelPreferences = { PanelPreferences() }
    private(set) var entry: PanelSlot?

    /// Resolve the initial page before the first frame. Showing the editor
    /// first and then changing tabs would both flash and capture the caret.
    func launch(_ slot: PanelSlot) {
        guard modern(), !presented(), !stopped, !hovering, !pending else { return }
        entry = slot
        defer { entry = nil }
        show()
    }
    func reserveEntry(_ value: Bool) {
        if !occupied { onOccupancy(value) }
    }
    var offerHandoff: () -> Bool = { false }
    var handoff: (String, [URL]) -> Void = { _, _ in }
    var endHover: () -> Void = {}
    var onOccupancy: (Bool) -> Void = { _ in }
    private var occupied = false {
        didSet { if occupied != oldValue { onOccupancy(occupied) } }
    }
    private var ingress: Entry = .header
    private var landingSequence: Int?
    private var landingVisit: Int?
    private var lastAlignment: CFTimeInterval = 0

    fileprivate func aligned() {
        let now = CACurrentMediaTime()
        guard !reduced(), now - lastAlignment > 0.07 else { return }
        lastAlignment = now
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private var originKind: Kind = .text
    var receiptVisible: Bool { window?.isVisible == true }
    fileprivate func endCurrentVisit() {
        if let hover { leave(hover, fromLanding: true) }
    }
    private var window: StudioDropWindow?
    private var clear: Task<Void, Never>?
    private var inFlight: [Int: Task<Void, Never>] = [:]
    private var accepted: [(sequence: Int, accepted: Bool)] = []
    private struct Receipt {
        let sequence: Int
        let origin: CGRect
        let ingress: Entry
        var notice: Notice
    }
    private var hover: Int?
    private var hoverKind: Kind?
    private var receipt: Receipt?
    private var origin: NSRect = .zero
    private var stopped = false
    private var busy: Bool { inFlight.count >= 16 }
    var pending: Bool { !inFlight.isEmpty }
    var hovering: Bool { hover != nil }

    func accepts(_ kind: Kind) -> Bool {
        !stopped && !busy && modern() && permitted(kind) && (kind != .draft || canAppend())
    }

    func entered(_ kind: Kind, sequence: Int, at frame: NSRect, from source: Entry = .header) {
        guard hover != sequence || hoverKind != kind || ingress != source || origin != frame, !accepted.contains(where: { $0.sequence == sequence }) else { return }
        let firstEntry = hover != sequence
        if !firstEntry && source == .header && ingress == .header && hoverKind != kind { aligned() }
        hoverKind = kind
        // The workspace might be open on another display. Only a drop on
        // its actual header belongs inside it.
        ingress = source
        originKind = kind
        landingSequence = source == .header ? nil : sequence
        wake.hide(immediately: true)
        hover = sequence
        origin = frame
        if firstEntry { ApplicationExtensionHost.shared.module?.captureFeedback(.hovering(true)) }
        display(Notice(kind: kind, progress: .hovering))
    }

    func leave(_ sequence: Int, fromLanding: Bool = false) {
        // When the wings open over the camera, the exit from the original
        // view can arrive *after* the new destination has accepted the drag.
        guard hover == sequence, fromLanding || landingVisit != sequence else { return }
        landingVisit = nil
        hover = nil
        ApplicationExtensionHost.shared.module?.captureFeedback(.hovering(false))
        if landingSequence == sequence {
            // A status item has a gap below it. At the camera the views
            // overlap, so a much shorter exit grace period is sufficient.
            let delay: UInt64 = ingress == .menu ? 200_000_000 : 125_000_000
            clear?.cancel()
            clear = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                guard let self, hover == nil, landingSequence == sequence else { return }
                landingSequence = nil
                if !restoreReceipt() { dismiss(softly: true) }
            }
        } else if !restoreReceipt() { expire(after: 0.125) }
    }

    /// A hover is provisional. Cancelling it must not replace an accepted
    /// transaction or relocate a receipt to another screen.
    private func restoreReceipt() -> Bool {
        guard let receipt else { return false }
        origin = receipt.origin
        ingress = receipt.ingress
        display(receipt.notice)
        switch receipt.notice.progress {
        case .hovering, .writing: break
        case .failed: expire(after: 3.2)
        case .saved, .duplicate: expire(after: 2.1)
        }
        return true
    }

    @discardableResult
    func accept(sequence: Int, kind: Kind, text: String?, files: [URL], at frame: NSRect) -> Bool {
        if let previous = accepted.first(where: { $0.sequence == sequence }) { return previous.accepted }
        guard (!files.isEmpty) == (kind == .files), accepts(kind), kind == .files || !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        hover = nil
        landingSequence = nil
        landingVisit = nil
        origin = frame
        receipt = Receipt(sequence: sequence, origin: frame, ingress: ingress, notice: Notice(kind: kind, progress: .writing))
        accepted.append((sequence, true))
        if accepted.count > 64 { accepted.removeFirst() }
        ApplicationExtensionHost.shared.module?.captureFeedback(.hovering(false))
        if kind == .draft {
            let committed = append(text ?? "")
            if !committed { accepted[accepted.count - 1].accepted = false }
            receipt?.notice = Notice(kind: .draft, progress: committed ? .saved(nil) : .failed)
            if committed { ApplicationExtensionHost.shared.module?.captureFeedback(.received) }
            _ = restoreReceipt()
            return committed
        }
        if inFlight.isEmpty { ApplicationExtensionHost.shared.module?.captureFeedback(.reserve) }
        // Let the release land immediately, but avoid inserting a third
        // line of text for a local save that takes only a few milliseconds.
        if ingress != .header { window?.beginCommit() }
        clear?.cancel()
        clear = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 170_000_000) } catch { return }
            guard let self, receipt?.sequence == sequence, receipt?.notice.progress == .writing,
                  hover == nil, landingSequence == nil else { return }
            _ = restoreReceipt()
        }
        // A destination may receive conclude, draggingEnded and exit in any
        // order. Only the actual transaction can acknowledge this drop.
        inFlight[sequence] = Task { [self] in
            let result: Progress
            if kind == .files {
                result = await collect(files) ? .saved(nil) : .failed
            } else {
                do { result = .saved(try await save(text ?? "")) }
                catch PromptError.duplicateInspiration { result = .duplicate }
                catch { result = .failed }
            }
            inFlight[sequence] = nil
            guard !stopped else { return }
            if inFlight.isEmpty { ApplicationExtensionHost.shared.module?.captureFeedback(.release) }
            if case .saved = result { ApplicationExtensionHost.shared.module?.captureFeedback(.received) }
            guard receipt?.sequence == sequence else { return }
            receipt?.notice = Notice(kind: kind, progress: result, multiple: files.count > 1)
            if hover == nil && landingSequence == nil { _ = restoreReceipt() }
        }
        return true
    }

    private func display(_ notice: Notice) {
        clear?.cancel()
        guard modern(), !stopped else { return }
        occupied = true
        if ingress == .header {
            window?.hide(animated: false)
            inline = presented() ? notice : nil
        } else if origin.height > 0, origin.height <= 70 {
            inline = nil
            let badge = window ?? StudioDropWindow()
            window = badge
            badge.present(notice, owner: self, origin: origin, menu: ingress == .menu, reduced: reduced())
        }
    }

    /// Keep a short handoff across the gap from the menu bar to the choices.
    /// A delayed draggingEnded from the previous view must not commit twice.
    fileprivate func visit(_ target: CaptureLanding.Target?, sequence: Int) -> Bool {
        guard landingSequence == sequence, !stopped, modern() else { return false }
        landingVisit = sequence
        if hover != sequence {
            hover = sequence
            ApplicationExtensionHost.shared.module?.captureFeedback(.hovering(true))
        }
        clear?.cancel()
        switch target {
        case .store: return accepts(originKind)
        case .append: return originKind == .text && accepts(.draft)
        case .assistant: return offerHandoff()
        case nil: return false
        }
    }

    fileprivate func land(_ target: CaptureLanding.Target, sequence: Int, board: NSPasteboard) -> Bool {
        if let previous = accepted.first(where: { $0.sequence == sequence }) { return previous.accepted }
        guard visit(target, sequence: sequence) else { return false }
        let files = FileShelfDragController.urls(board)
        let text = files.isEmpty ? AssistantMenuDrop.text(board) : nil
        guard (!files.isEmpty) == (originKind == .files), !files.isEmpty || text != nil else { return false }
        if target == .assistant {
            accepted.append((sequence, true))
            if accepted.count > 64 { accepted.removeFirst() }
            dismiss(softly: true)
            handoff(text ?? "", files)
            return true
        }
        return accept(sequence: sequence, kind: target == .append ? .draft : originKind,
                      text: text, files: files, at: origin)
    }

    func open() {
        guard hover == nil, landingSequence == nil, let notice = receipt?.notice else { return }
        if notice.canOpen {
            dismiss()
            if !presented() { show() }
            if presented() { reveal(notice) }
        } else if notice.progress == .failed { dismiss() }
    }

    private func expire(after seconds: TimeInterval) {
        clear?.cancel()
        clear = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
            self?.dismiss(softly: true)
        }
    }

    func dismiss(softly: Bool = false) {
        clear?.cancel()
        clear = nil
        if hover != nil { ApplicationExtensionHost.shared.module?.captureFeedback(.hovering(false)) }
        landingSequence = nil
        landingVisit = nil
        hover = nil
        receipt = nil
        let hadDestination = occupied
        inline = nil
        window?.hide(animated: softly && !reduced())
        occupied = false
        if hadDestination && !stopped {
            DispatchQueue.main.async { [weak self] in self?.endHover() }
        }
        ingress = .header
    }

    func drain() async {
        for operation in inFlight.values { await operation.value }
    }

    func stop() {
        stopped = true
        wake.hide(immediately: true)
        dismiss()
        window?.close()
        window = nil
    }
}

/// Reserves the camera cutout even when the panel is only a strip.
struct StudioDropHeader: View {
    @ObservedObject var drop: StudioDrop
    let camera: CGFloat
    let reduced: Bool

    var body: some View {
        ZStack {
            if let notice = drop.inline {
                StudioPalette.shell.allowsHitTesting(false)
                Group {
                    if notice.progress == .hovering {
                        StudioDropChoice(camera: camera, kind: notice.kind,
                                         canAppend: drop.accepts(.draft), reduced: reduced)
                            .allowsHitTesting(false)
                            .transition(reduced ? .identity : .offset(y: -31).combined(with: .opacity))
                    } else {
                        Button { drop.open() } label: {
                            StudioReceipt(notice: notice, camera: camera, actionable: notice.canOpen, reduced: reduced)
                                .padding(.horizontal, camera > 0 ? 9 : 0)
                                .contentShape(ReceiptWings(gap: camera), eoFill: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(notice.title + " " + notice.destination)
                        .accessibilityHint(notice.canOpen ? "点击查看" : notice.progress == .failed ? "关闭提示" : "")
                        .transition(reduced ? .identity : .offset(y: 31).combined(with: .opacity))
                    }
                }
                .animation(reduced ? nil : .interactiveSpring(response: 0.29, dampingFraction: 0.86),
                           value: notice.progress == .hovering)
            }
        }
        .clipped()
        .allowsHitTesting(drop.inline != nil)
    }

    // A receipt is actionable at both ends. The center still belongs to
    // the physical camera, including during the two seconds after a drop.
    private struct ReceiptWings: Shape {
        let gap: CGFloat
        func path(in rect: CGRect) -> Path {
            var result = Path(rect)
            if gap > 0 {
                result.addRect(CGRect(x: rect.midX - gap / 2, y: rect.minY, width: gap, height: rect.height))
            }
            return result
        }
    }
}

/// Crossing the camera changes only the intended destination. No copy of
/// the user's text or of a dragged filename appears on the menu bar.
private struct StudioDropChoice: View {
    let camera: CGFloat
    let kind: StudioDrop.Kind
    let canAppend: Bool
    let reduced: Bool

    var body: some View {
        HStack(spacing: 0) {
            target(kind == .files ? "中转站" : "存为灵感",
                   symbol: kind == .files ? "folder.badge.plus" : "tray.and.arrow.down",
                   active: kind != .draft)
                .padding(.leading, camera > 0 ? 11 : 0)
            Color.clear.frame(width: camera)
            Group {
                if canAppend, kind != .files {
                    target("追加速记", symbol: "plus", active: kind == .draft)
                } else {
                    Text(kind == .files ? "松手放入" : "松手存入")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(StudioPalette.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.trailing, camera > 0 ? 11 : 0)
        }
        .animation(reduced ? nil : .interactiveSpring(response: 0.255, dampingFraction: 0.8), value: kind)
    }

    private func target(_ label: String, symbol: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            StudioGlyph(symbol, 13, weight: .semibold)
                .scaleEffect(!reduced && active ? 1.08 : 1)
            Text(label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 7).frame(height: 27)
        .foregroundStyle(active ? .white : StudioPalette.secondary)
        .background {
            Capsule().fill(LinearGradient(colors: [Color(cgColor: LandingInk.upper), Color(cgColor: LandingInk.lower)],
                                          startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                .shadow(color: StudioPalette.solid.opacity(0.22), radius: 4, y: 1)
                .scaleEffect(active || reduced ? 1 : 0.72)
                .opacity(active ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct StudioReceipt: View {
    let notice: StudioDrop.Notice
    let camera: CGFloat
    let actionable: Bool
    let reduced: Bool

    private var color: Color {
        notice.progress == .failed ? StudioPalette.attention : StudioPalette.signal
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                StudioGlyph(notice.symbol, 15, weight: .semibold)
                    .foregroundStyle(color)
                    .id(notice.symbol)
                    .transition(reduced ? .identity : .scale(scale: 0.78).combined(with: .opacity))
                Text(notice.title)
            }
            .frame(maxWidth: camera > 0 ? .infinity : nil)
            Color.clear.frame(width: camera > 0 ? camera : 7)
            HStack(spacing: 6) {
                Text(notice.progress == .failed && notice.kind != .files ? "请重新拖入" : notice.destination)
                if actionable { StudioGlyph("chevron.right", 10, weight: .semibold) }
            }
            .foregroundStyle(color)
            .padding(.horizontal, 10).frame(height: 27)
            .background(color.opacity(actionable ? 0.14 : 0), in: Capsule())
            .frame(maxWidth: camera > 0 ? .infinity : nil)
        }
        .font(.system(size: 13, weight: .medium)).lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .animation(reduced ? nil : StudioPalette.motion, value: notice.progress)
    }
}

/// Keep the camera in the empty space between the targets. A receipt
/// uses exactly the same frame as the drag so it never jumps at mouse-up.
@MainActor
private final class StudioDropWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private let landing = StudioLandingView(frame: .zero)
    private var closing = false
    private var watchingRelease: Any?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "萌生收录"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 4)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        contentView = landing
        landing.wantsLayer = true
    }

    private var entryRect: CGRect?

    func present(_ notice: StudioDrop.Notice, owner: StudioDrop, origin: CGRect, menu: Bool, reduced: Bool) {
        closing = false
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: origin.midX, y: origin.midY)) }
        let visible = screen?.visibleFrame ?? origin.insetBy(dx: -350, dy: -260)
        let hover = notice.progress == .hovering
        var layout = CaptureLanding(origin: origin, visible: visible, menu: menu,
                                    append: hover && notice.kind == .text && owner.accepts(.draft),
                                    handoff: hover && owner.offerHandoff())
        let previous = landing.layoutState
        if !hover, entryRect == origin, let previous, previous.attached == layout.attached {
            layout = previous
        }
        entryRect = origin
        let arriving = !isVisible || previous == nil || previous?.attached != layout.attached ||
            previous?.frame.maxY != layout.frame.maxY ||
            (previous.map { abs($0.frame.midX - layout.frame.midX) > 8 } ?? true)
        if layout.frame != frame { setFrame(layout.frame, display: false) }
        let light = owner.wake.tone == .light
        appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        landing.surface.present(layout, from: origin, reset: arriving, light: light,
                                reduced: reduced, receipt: !hover)
        landing.configure(layout, notice: notice, owner: owner, reduced: reduced, arriving: arriving)
        ignoresMouseEvents = !hover && !notice.canOpen && notice.progress != .failed
        if hover && watchingRelease == nil {
            watchingRelease = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] _ in
                self?.landing.endVisit()
            }
        } else if !hover { stopWatching() }
        if !isVisible {
            orderFrontRegardless()
        }
    }

    func beginCommit() {
        stopWatching()
        ignoresMouseEvents = true
        landing.surface.receive()
    }

    private func stopWatching() {
        if let watchingRelease { NSEvent.removeMonitor(watchingRelease) }
        watchingRelease = nil
    }

    func hide(animated: Bool) {
        stopWatching()
        ignoresMouseEvents = true
        guard animated && isVisible else { finishHiding(); return }
        guard !closing else { return }
        closing = true
        landing.surface.retract { [weak self] in self?.finishHiding() }
    }

    private func finishHiding() {
        closing = false
        landing.reset()
        landing.surface.clear()
        orderOut(nil)
    }

    override func close() {
        stopWatching()
        landing.surface.dispose()
        super.close()
    }
}

@MainActor
private final class StudioLandingView: NSView {
    private(set) var layoutState: CaptureLanding?
    private weak var owner: StudioDrop?
    private var notice: StudioDrop.Notice?
    private var reduced = false
    private var target: CaptureLanding.Target?
    private var sequence: Int?
    private var left: NSHostingView<StudioLanding>?
    private var right: NSHostingView<StudioLanding>?
    private var result: NSHostingView<StudioLandingResult>?
    private let contents = NSView()
    let surface = StudioLandingSurface()
    private var lastValid: CaptureLanding.Target?

    override init(frame: NSRect) {
        super.init(frame: frame)
        contents.frame = bounds
        contents.autoresizingMask = [.width, .height]
        addSubview(contents)
        surface.install(on: self, contents: contents)
        registerForDraggedTypes([.fileURL, .string, .init("public.utf8-plain-text")])
    }
    required init?(coder: NSCoder) { nil }

    func configure(_ next: CaptureLanding, notice: StudioDrop.Notice, owner: StudioDrop, reduced: Bool, arriving: Bool) {
        self.owner = owner
        self.notice = notice
        layoutState = next
        self.reduced = reduced
        sequence = nil
        target = notice.progress == .hovering ? .store : nil
        lastValid = target
        if let target {
            surface.select(target, in: next, files: notice.kind == .files, immediate: arriving)
        } else {
            surface.receive()
        }
        render()
    }

    private func render() {
        guard let layoutState, let notice else { return }
        let light = owner?.wake.tone == .light
        if notice.progress == .hovering {
            let options = StudioLanding(layout: layoutState, files: notice.kind == .files, selected: target,
                                        reduced: reduced, light: light)
            Self.host(options, in: surface.left, view: &left)
            surface.right.isHidden = !layoutState.attached
            if layoutState.attached {
                var secondary = options
                secondary.trailing = true
                Self.host(secondary, in: surface.right, view: &right)
            }
        } else {
            let receipt = StudioLandingResult(layout: layoutState, notice: notice, reduced: reduced,
                                              light: light, open: { [weak self] in self?.owner?.open() })
            Self.host(receipt, in: surface.result, view: &result)
        }
    }

    private static func host<V: View>(_ content: V, in parent: NSView, view: inout NSHostingView<V>?) {
        if let view { view.rootView = content; return }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = parent.bounds
        parent.addSubview(host)
        view = host
    }

    func reset() {
        sequence = nil
        notice = nil
        layoutState = nil
        owner = nil
    }
    func endVisit() {
        if let sequence { owner?.leave(sequence, fromLanding: true) } else { owner?.endCurrentVisit() }
        sequence = nil
    }
    private func visit(_ drag: NSDraggingInfo) -> Bool {
        guard let layoutState, notice?.progress == .hovering, let owner,
              drag.draggingSourceOperationMask.contains(.copy) else { return false }
        let pointer = convert(drag.draggingLocation, from: nil)
        let proposed = layoutState.target(at: pointer)
        let valid = owner.visit(proposed, sequence: drag.draggingSequenceNumber)
        sequence = drag.draggingSequenceNumber
        let next = valid ? proposed : nil
        surface.select(next, in: layoutState, files: notice?.kind == .files, pointer: pointer)
        if target != next {
            target = next
            if let next {
                if let lastValid, lastValid != next { owner.aligned() }
                lastValid = next
            }
            render()
        }
        return valid
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { visit(sender) ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let sender, sequence != sender.draggingSequenceNumber { return }
        endVisit()
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { visit(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard visit(sender), let target, let owner else { return false }
        return owner.land(target, sequence: sender.draggingSequenceNumber, board: sender.draggingPasteboard)
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        if sequence == sender.draggingSequenceNumber { endVisit() }
    }
}

private struct StudioLandingResult: View {
    let layout: CaptureLanding
    let notice: StudioDrop.Notice
    let reduced: Bool
    let light: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            StudioReceipt(notice: notice, camera: layout.cameraWidth,
                          actionable: notice.canOpen, reduced: reduced)
                .padding(.horizontal, layout.attached ? 7 : 5)
        }
        .buttonStyle(.plain)
        .frame(width: layout.frame.width, height: layout.frame.height)
        .foregroundStyle(StudioPalette.text)
        .environment(\.colorScheme, light ? .light : .dark)
        .accessibilityLabel(notice.title + " " + notice.destination)
        .accessibilityHint(notice.canOpen ? "点击查看" : "")
    }
}

private struct StudioLanding: View {
    let layout: CaptureLanding
    let files: Bool
    let selected: CaptureLanding.Target?
    let reduced: Bool
    let light: Bool
    var trailing = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            let card = CGRect(origin: .zero, size: layout.frame.size)
            if !trailing {
                target(.store, area: layout.storeArea,
                       title: files ? "加入中转站" : "存为灵感",
                       symbol: files ? "folder.badge.plus" : "tray.and.arrow.down")
            }
            if trailing || !layout.attached {
                if let area = layout.appendArea {
                    target(.append, area: area, title: "追加速记", symbol: "plus")
                }
                if let area = layout.assistant {
                    if !layout.attached {
                        Capsule().fill(StudioPalette.text.opacity(0.15))
                            .frame(width: 1, height: 17)
                            .offset(x: area.minX == 0 ? area.maxX + 2 : area.minX - 3, y: card.midY - 8.5)
                    }
                    target(.assistant, area: area, title: area.width < 82 ? "助手" : "交给助手", symbol: "sparkles")
                } else if layout.attached, layout.appendArea == nil {
                    Text("松手存入").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(StudioPalette.secondary)
                        .frame(width: layout.storeArea.width, height: card.height)
                        .offset(x: card.maxX - layout.storeArea.width - 3)
                }
            }
        }
        .frame(width: layout.frame.width, height: layout.frame.height, alignment: .topLeading)
        .foregroundStyle(StudioPalette.text)
        .environment(\.colorScheme, light ? .light : .dark)
    }

    @ViewBuilder
    private func target(_ choice: CaptureLanding.Target, area: CGRect, title: String, symbol: String) -> some View {
        if let cell = layout.highlight(for: choice, files: files) {
            let active = selected == choice
            HStack(spacing: 5) {
                StudioGlyph(symbol, 13, weight: .semibold)
                    .scaleEffect(active && !reduced ? 1.10 : 1)
                    .offset(y: active && !reduced ? -0.5 : 0)
                if area.width >= 68 { Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1) }
            }
            .foregroundStyle(active ? .white : StudioPalette.secondary)
            .frame(width: cell.width, height: cell.height)
            .offset(x: cell.minX, y: cell.minY)
            .animation(reduced ? nil : .interactiveSpring(response: 0.24, dampingFraction: 0.78), value: active)
            .transition(reduced ? .identity : .opacity.combined(with: .offset(y: -5)))
        }
    }
}
