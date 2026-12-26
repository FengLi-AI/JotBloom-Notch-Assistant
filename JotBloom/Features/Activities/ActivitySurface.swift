import AppKit
import SwiftUI
import JotBloomCore

extension ActivityGeometry {
    @MainActor
    static func current(placement: PanelPlacement, avoiding strip: CGRect? = nil) -> Self? {
        let screens = NSScreen.screens.map(ScreenLocator.metrics(for:))
        guard let screen = screens.first(where: {
            PanelGeometry.physicalNotchFrame(for: $0) != nil || $0.hasSystemIsland
        }) ?? screens.first else { return nil }
        return Self(metrics: screen, placement: placement, avoiding: strip)
    }
}

@MainActor
final class ActivitySurface: ObservableObject {
    typealias Zone = ActivityGeometry.Zone
    private let panel = AssistantIslandPanel()
    private weak var center: StudioActivityCenter?
    @Published private(set) var signal: NotchFeed.Signal?
    @Published private(set) var geometry: ActivityGeometry?
    @Published private(set) var revealed = false
    @Published private(set) var expanded = false
    @Published private(set) var zone: Zone = .outside
    @Published private(set) var reduced = false
    @Published private(set) var light = false
    private var monitors: [Any] = []
    private var departure: Task<Void, Never>?
    private var collapse: Task<Void, Never>?
    private var lastPress: NotchFeed.Signal?

    init(center: StudioActivityCenter) {
        self.center = center
        panel.title = "萌生 · 动态"
        panel.setAccessibilityLabel("萌生动态")
        panel.acceptsMouseMovedEvents = true
        let host = IslandHostingView(rootView: ActivityView(surface: self, center: center))
        host.sizingOptions = []
        panel.contentView = host
    }

    func show(_ value: NotchFeed.Signal, geometry next: ActivityGeometry, reduced: Bool, light: Bool, landing: Bool = false) {
        let start = !panel.isVisible
        let resuming = departure != nil
        let moved = geometry != next
        let replaced = signal?.item != value.item || signal?.playing != value.playing
        if self.reduced != reduced { self.reduced = reduced }
        if self.light != light || start {
            self.light = light
            panel.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        }
        if moved || start {
            geometry = next
            panel.setFrame(next.canvas, display: false)
        }
        departure?.cancel()
        departure = nil
        if replaced || moved {
            cancelIntent()
            expanded = false
        }
        if signal != value { signal = value }
        if start {
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.orderFrontRegardless()
            observe()
            if !reduced && !landing {
                DispatchQueue.main.async { [weak self] in
                    guard let self, departure == nil, panel.isVisible else { return }
                    revealed = true
                }
            } else { revealed = true }
        } else if !revealed { revealed = true }
        // A replacement can move the card away from a stationary pointer.
        // Reconcile hit-testing and the suspended lifetime together, including
        // a replay of the same cue while its predecessor is folding away.
        if replaced || moved || start || resuming { track(NSEvent.mouseLocation, refresh: true) }
    }

    func hide(immediate: Bool) {
        guard panel.isVisible, departure == nil || immediate else { return }
        departure?.cancel()
        panel.ignoresMouseEvents = true
        cancelIntent()
        revealed = false
        expanded = false
        zone = .outside
        if immediate || reduced { retire(); return }
        departure = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            self?.retire()
        }
    }

    private func retire() {
        panel.orderOut(nil)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        signal = nil
        departure = nil
        lastPress = nil
    }

    func stop() {
        departure?.cancel()
        cancelIntent()
        retire()
        panel.contentView = nil
        panel.close()
    }

    private func observe() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown]
        if let token = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in
            self?.mouse($0)
        }) { monitors.append(token) }
        if let token = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.mouse(event)
            return event
        }) { monitors.append(token) }
    }

    private func mouse(_ event: NSEvent) {
        guard departure == nil else { return }
        if event.type == .leftMouseDown { lastPress = event.window === panel ? signal : nil }
        if event.type == .leftMouseDragged, event.window !== panel {
            panel.ignoresMouseEvents = true
            if expanded { contract() }
            return
        }
        track(NSEvent.mouseLocation)
        if event.type == .leftMouseDown, zone == .outside, expanded { contract() }
    }

    private func track(_ point: CGPoint, refresh: Bool = false) {
        guard let geometry, panel.isVisible else { return }
        let target = geometry.zone(at: point, open: expanded)
        let accepts = target == .left || target == .right || target == .body
        if panel.ignoresMouseEvents == accepts { panel.ignoresMouseEvents = !accepts }
        guard refresh || zone != target else { return }
        if zone != target { zone = target }
        cancelIntent()
        if expanded && target == .outside {
            collapse = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                self?.contract()
            }
        }
        center?.hover(target != .outside || expanded)
    }

    private func cancelIntent() {
        collapse?.cancel()
        collapse = nil
    }

    func expand() {
        if !expanded { expanded = true }
        track(NSEvent.mouseLocation, refresh: true)
    }

    func contract() {
        cancelIntent()
        expanded = false
        track(NSEvent.mouseLocation, refresh: true)
    }

    func tap(right: Bool) {
        guard let signal, let center, signal == center.signal else { return }
        // Never route a mouse-up to a result which replaced the pressed one.
        if let lastPress, lastPress.item != signal.item || lastPress.playing != signal.playing || lastPress.count != signal.count { return }
        if !right { center.shelve(); return }
        if let player = signal.playing { center.openPlayer(player); return }
        // A notification's icon only reveals its details. Even repeated taps
        // must never open another app or mark an item handled.
        if signal.item != nil { expand() }
    }
}
