import AppKit
import JotBloomCore
import OSLog

@MainActor
final class HotZoneWindowController {
    private let logger = Logger(subsystem: "com.jotbloom.mengsheng", category: "hot-zone")
    private let fullScreenDetector = FullScreenDetector()
    private let onActivate: () -> Void
    private var observerTokens: [NSObjectProtocol] = []
    private var windows: [HotZonePanel] = []
    private var edgeMonitor: Any?
    private var localEdgeMonitor: Any?
    private var panelVisible = false
    private var started = false
    var fileShelf: FileShelfDragController?
    var assistantDrop: AssistantDropCoordinator?
    weak var studioDrop: StudioDrop?

#if DEBUG
    var debugWindowCount: Int { windows.count }
    var debugWindowFrames: [CGRect] { windows.map(\.frame) }

    func debugActivate() {
        onActivate()
    }
#endif

    init(onActivate: @escaping () -> Void) {
        self.onActivate = onActivate
    }

    func start() {
        guard !started else { return }
        started = true

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        observerTokens.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.scheduleRefresh() }
            }
        )
        observerTokens.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.scheduleRefresh() }
            }
        )
        observerTokens.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.scheduleRefresh() }
            }
        )

        refresh()
    }

    func stop() {
        guard started else { return }
        started = false
        fileShelf?.stop()

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for token in observerTokens {
            workspaceCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        closeWindows()
    }

    func setPanelVisible(_ isVisible: Bool) {
        let closing = panelVisible && !isVisible
        panelVisible = isVisible
        // Keep the original destination window alive until the mouse is released.
        if isVisible { assistantDrop?.cancel() }
        if fileShelf?.active != true { refresh() }
        // No mouseEntered event is guaranteed when the receiver appears
        // under a stationary pointer. Fold directly into its resting hover.
        if closing, studioDrop?.modern() == true, studioDrop?.attached() == true {
            let point = NSEvent.mouseLocation
            for window in windows where HotZoneClickPolicy.contains(point, in: window.frame) {
                (window.contentView as? NotchDropView)?.resumeAfterDismissal(at: point)
            }
        }
    }

    private func scheduleRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.refresh()
        }
    }

    func refresh() {
        guard started else { return }

        if fileShelf?.active == true || assistantDrop?.active == true || studioDrop?.hovering == true { return }
        // Replacing a receiver in the middle of a press breaks mouse-up
        // delivery. App activations can arrive as late as 200 ms after down.
        guard !windows.contains(where: { ($0.contentView as? NotchDropView)?.trackingEntry == true }) else { return }
        let fullScreenState = fullScreenDetector.currentState()
        let preferences = studioDrop?.entryPreferences() ?? PanelPreferences()
        let available = HotZoneAvailabilityPolicy.isEnabled(
            panelVisible: panelVisible, hasPhysicalNotch: true, fullScreenState: fullScreenState,
            manualEntryInFullScreen: studioDrop?.modern() == true && studioDrop?.attached() == true)
        let targets = available ? NSScreen.screens.compactMap { screen -> Target? in
            let metrics = ScreenLocator.metrics(for: screen)
            guard let frame = PanelGeometry.hotZoneFrame(for: metrics, preferences: preferences),
                  studioDrop?.coversCamera(frame) != true else { return nil }
            return Target(frame: frame, island: metrics.islandEntry != nil)
        } : []
        // The open panel is its own drop destination. A second invisible
        // window above it would steal the centre of its header and its pull.
        // Compare requested rectangles, never a frame adjusted by the window
        // server during an app or display switch.
        if targets != windows.map(\.target) {
            closeWindows()
            windows = targets.map { target in
                let window = HotZonePanel(target: target, fileShelf: fileShelf, assistantDrop: assistantDrop)
                if let receiver = window.contentView as? NotchDropView {
                    receiver.studioDrop = studioDrop
                    receiver.wrapsIsland = target.island
                }
                window.onActivate = onActivate
                window.orderFrontRegardless()
                return window
            }
        }
        updateEdgeTracking()
        logger.debug(
            "Hot zones refreshed for \(self.windows.count, privacy: .public) screen(s); panel visible: \(self.panelVisible, privacy: .public)"
        )
    }

    private func updateEdgeTracking() {
        guard !panelVisible, !windows.isEmpty, studioDrop?.modern() == true, studioDrop?.attached() == true else {
            stopEdgeTracking()
            return
        }
        // WindowServer can coalesce the entire journey to the top row.
        // A small mouse-move-only backstop also handles that final event
        // being delivered to a neighbouring application's menu. No polling.
        if edgeMonitor == nil {
            edgeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                self?.reconcilePointer()
            }
        }
        if localEdgeMonitor == nil {
            localEdgeMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.reconcilePointer()
                return event
            }
        }
        reconcilePointer()
    }

    func activityChanged() { reconcilePointer() }

    private func reconcilePointer() {
        let point = NSEvent.mouseLocation
        for window in windows {
            guard let receiver = window.contentView as? NotchDropView else { continue }
            // Outside the top edge, only an outstanding exit needs work.
            guard receiver.expectingHover || HotZoneClickPolicy.contains(point, in: window.frame) else { continue }
            receiver.reconcilePointer(at: point)
        }
    }

    private func stopEdgeTracking() {
        if let edgeMonitor { NSEvent.removeMonitor(edgeMonitor); self.edgeMonitor = nil }
        if let localEdgeMonitor { NSEvent.removeMonitor(localEdgeMonitor); self.localEdgeMonitor = nil }
        for window in windows { (window.contentView as? NotchDropView)?.cancelHover() }
    }

    private func closeWindows() {
        stopEdgeTracking()
        studioDrop?.wake.hide(immediately: true)
        windows.forEach { $0.close() }
        windows.removeAll()
    }
}

private struct Target: Equatable {
    let frame: CGRect
    let island: Bool
}

private final class HotZonePanel: NSPanel {
    let target: Target
    var onActivate: (() -> Void)? {
        didSet { clickView.onActivate = onActivate }
    }

    private let clickView = HotZoneClickView(frame: .zero)

    init(target: Target, fileShelf: FileShelfDragController?, assistantDrop: AssistantDropCoordinator?) {
        self.target = target
        super.init(
            contentRect: target.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary]
        isReleasedWhenClosed = false
        contentView = clickView
        if let customView = ApplicationExtensionHost.shared.module?.makeHotZoneView(onActivate: { [weak self] in self?.onActivate?() }) {
            contentView = customView
        }
        if let drop = contentView as? NotchDropView { drop.fileShelf = fileShelf; drop.assistantDrop = assistantDrop }
        else {
            let drop = NotchDropView(frame: .zero)
            drop.fileShelf = fileShelf; drop.assistantDrop = assistantDrop; drop.onActivate = { [weak self] in self?.onActivate?() }
            contentView = drop
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class HotZoneClickView: NSView {
    var onActivate: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard HotZoneClickPolicy.shouldActivate(
            buttonNumber: event.buttonNumber,
            clickCount: event.clickCount
        ) else {
            return
        }

        let action = onActivate
        DispatchQueue.main.async {
            action?()
        }
    }
}
