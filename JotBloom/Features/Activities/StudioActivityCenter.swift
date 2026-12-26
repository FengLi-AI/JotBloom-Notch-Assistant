import AppKit
import JotBloomCore

/// One owner for the two sides of the camera. All callbacks are local,
/// typed actions. Neither a notice's label nor its ID is executable.
@MainActor
final class StudioActivityCenter: ObservableObject {
    typealias Action = @MainActor (_ secondary: Bool) async -> Bool
    private struct Target {
        let token = UUID()
        let action: Action
        let file: URL?
        let identity: ExportWatch.File?
    }
    @Published private(set) var inbox: [NotchNotice] = []
    @Published private(set) var signal: NotchFeed.Signal?
    @Published private(set) var unread = false
    @Published private(set) var busy: String?
    @Published private(set) var problem: String?
    @Published private(set) var inboxOpen = false
    @Published var privateDisplay = false
    @Published var awaiting: Set<String> = []
    var onCameraChange: (Bool) -> Void = { _ in }
    var onPending: () -> Void = {}
    var refreshEnvironment: () -> Void = {}
    var editionChanged: (Bool) -> Void = { _ in }
    var openInbox: () -> Void = {}
    var tone: () -> PanelAppearance = { .dark }
    var simulatePlayer: (() -> Void)?
    var onDisplayed: (NotchNotice) -> Void = { _ in }
    private var targets: [String: Target] = [:]
    private var seen: Set<String> = []
    private var feed = NotchFeed()
    private var timer: Task<Void, Never>?
    private var playbackRefresh: Timer?
    private var due: TimeInterval?
    private var surface: ActivitySurface?
    private(set) var enabled = false
    private var stopped = false
    private var placement: PanelPlacement = .automatic
    private var strip: CGRect?
    private var currentGeometry: ActivityGeometry? {
        ActivityGeometry.current(placement: placement, avoiding: strip)
    }
    private var requested: NotchFeed.Mode = .hidden
    @Published private(set) var reduced = false
    private var retracting = false
    private var landingUnderPointer = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private(set) var cameraOccupied = false
    var mode: NotchFeed.Mode { feed.mode }
    private var userAtSignal = false

    func configure(conditions: IslandPresentationConditions, reserved: Bool, parked: CGRect?, quiet: Bool,
                   preferences: PanelPreferences, reduced: Bool) {
        guard !stopped else { return }
        let modern = preferences.edition == .modern
        if enabled != modern { enabled = modern; editionChanged(modern) }
        if self.reduced != reduced { self.reduced = reduced }
        placement = preferences.placement
        strip = parked
        let geometry = currentGeometry
        let time = now
        if !enabled || quiet || conditions.sleeping || conditions.screenSleeping || conditions.sessionInactive
            || conditions.fullScreenState != .windowed {
            requested = .suppressed
        } else if reserved { requested = .dragging }
        else if parked != nil { requested = geometry?.floating == true ? .hidden : .parked }
        else if conditions.panelVisible { requested = .editing }
        else { requested = .hidden }
        if !conditions.panelVisible || !enabled { closeInbox() }
        feed.setMode(retracting ? .editing : requested, at: time)
        feed.setFrontmost(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, at: time)
        feed.setMediaVisible(geometry?.systemIsland != true)
        sync(geometry: geometry)
    }

    func setRetracting(_ value: Bool, reopening: Bool = false) {
        retracting = value
        if value || reopening { requested = .editing }
        feed.setMode(value ? .editing : requested, at: now)
        if !value, !reopening, let geometry = currentGeometry, geometry.usesCamera {
            landingUnderPointer = geometry.zone(at: NSEvent.mouseLocation, open: false) == .camera
        }
        sync()
        landingUnderPointer = false
    }

    func post(_ notice: NotchNotice, delay: TimeInterval = 0, untilResolved: Bool = false, waiting: Bool = false,
              sourceIDs: Set<String> = [], file: URL? = nil,
              action: @escaping Action = { _ in true }) {
        guard !stopped else { return }
        refreshEnvironment()
        targets[notice.id] = Target(action: action, file: file, identity: file.flatMap(ExportMonitor.details))
        seen.remove(notice.id)
        feed.receive(notice, at: now, delay: delay, untilResolved: untilResolved, waiting: waiting, sourceIDs: sourceIDs)
        sync()
    }

    func withdraw(_ id: String) {
        guard targets[id] != nil else { return }
        feed.withdraw(id, at: now)
        sync()
    }

#if JOTBLOOM_LAB || (DEBUG && JOTBLOOM_LOCAL_DEVELOPMENT)
    func finishDemoCues() {
        guard targets.keys.contains(where: { $0.hasPrefix("demo.") }) else { return }
        feed.finishCues(prefix: "demo.", at: now)
        sync()
    }
#endif

    func clear(prefix: String) {
        for id in targets.keys where id.hasPrefix(prefix) { feed.withdraw(id, at: now) }
        sync()
    }

    func file(for notice: NotchNotice) -> URL? {
        guard !privateDisplay, let target = targets[notice.id], let url = target.file, target.identity != nil else { return nil }
        return url
    }
    func draggable(_ id: String) -> URL? {
        guard !privateDisplay, let target = targets[id], let file = target.file, let identity = target.identity,
              ExportMonitor.details(file) == identity else { return nil }
        return file
    }

    func setPlayer(_ player: MediaIndicator?) {
        guard !stopped else { return }
        playbackRefresh?.invalidate()
        playbackRefresh = nil
        if player != nil {
            // Entering video fullscreen in the current Space doesn't always
            // post a workspace notification. Only watch during actual output.
            refreshEnvironment()
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshEnvironment() }
            }
            timer.tolerance = 0.3
            RunLoop.main.add(timer, forMode: .common)
            playbackRefresh = timer
        }
        feed.setPlayer(player, at: now)
        sync()
    }

    func openPlayer(_ player: MediaIndicator) {
        guard signal?.playing == player else { return }
        if player.identifier == "local.demo.player" { simulatePlayer?(); return }
        guard let app = NSRunningApplication(processIdentifier: player.pid),
              app.bundleIdentifier == player.identifier, !app.isTerminated else { setPlayer(nil); return }
        if app.activate(options: [.activateIgnoringOtherApps]) {
            feed.setFrontmost(player.identifier, at: now)
            sync()
        }
    }

    func shelve() {
        if let item = signal?.item { feed.shelve(item.id, at: now) }
        else { feed.hidePlayer() }
        sync()
    }

    func hover(_ value: Bool) {
        guard value != userAtSignal else { return }
        userAtSignal = value
        feed.hover(value, at: now)
        sync()
    }

    func showInbox() {
        problem = nil
        inbox.forEach(onDisplayed)
        seen.formUnion(inbox.map(\.id))
        setUnread(false)
        inboxOpen = true
    }

    func closeInbox() {
        if inboxOpen { inboxOpen = false }
        if problem != nil { problem = nil }
    }

    func clearSeen() {
        for item in inbox where item.kind != .reminder && item.kind != .decision && item.kind != .update {
            feed.withdraw(item.id, at: now)
        }
        sync()
    }

    func perform(_ item: NotchNotice, secondary: Bool = false) {
        guard busy == nil, let target = targets[item.id], inbox.contains(item) else { return }
        busy = item.id
        problem = nil
        Task { [weak self] in
            let ok = await target.action(secondary)
            guard let self, !stopped else { return }
            busy = nil
            guard targets[item.id]?.token == target.token else { return }
            if ok {
                withdraw(item.id)
                if inbox.isEmpty { closeInbox() }
            } else {
                problem = "暂时无法打开或处理，可稍后重试。"
                if signal?.item?.id == item.id { surface?.expand() }
            }
        }
    }

    private func setUnread(_ value: Bool) {
        if unread != value { unread = value; onPending() }
    }

    private func sync(geometry: ActivityGeometry? = nil) {
        guard !stopped else { return }
        let retained = feed.retainedIDs
        targets = targets.filter { retained.contains($0.key) }
        seen.formIntersection(retained)
        let list = feed.inbox
        if inbox != list { inbox = list }
        if inboxOpen {
            for entry in list where !seen.contains(entry.id) { onDisplayed(entry) }
            seen.formUnion(list.map(\.id))
        }
        setUnread(enabled && list.contains { $0.kind.priority > 1 && !seen.contains($0.id) })
        let next = enabled ? feed.signal : nil
        if signal != next {
            let old = signal
            if next?.item != old?.item, problem != nil { problem = nil }
            signal = next
            if let item = next?.item, item != old?.item { onDisplayed(item) }
        }
        let geometry = geometry ?? currentGeometry
        let occupied = next != nil && geometry?.usesCamera == true
        if cameraOccupied != occupied {
            cameraOccupied = occupied
            onCameraChange(occupied)
        }
        if let next, let geometry {
            if surface == nil { surface = ActivitySurface(center: self) }
            surface?.show(next, geometry: geometry, reduced: reduced, light: tone() == .light, landing: landingUnderPointer)
        } else {
            surface?.hide(immediate: feed.mode != .hidden)
            if userAtSignal { userAtSignal = false; feed.hover(false, at: now) }
        }
        reschedule()
    }

    private func reschedule() {
        let deadline = feed.nextTick
        guard deadline != due else { return }
        due = deadline
        timer?.cancel()
        timer = nil
        guard let deadline else { return }
        let wait = max(0.005, deadline - now)
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) } catch { return }
            guard let self, !stopped else { return }
            due = nil
            feed.advance(to: now)
            sync()
        }
    }

    func stop() {
        stopped = true
        playbackRefresh?.invalidate()
        timer?.cancel()
        targets = [:]
        surface?.stop()
        surface = nil
    }
}
