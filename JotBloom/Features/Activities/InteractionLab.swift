#if JOTBLOOM_LAB || (DEBUG && JOTBLOOM_LOCAL_DEVELOPMENT)
import AppKit
import Combine
import SwiftUI
import JotBloomCore

/// Local preview transport only. Use the production rendering, timing and
/// hit regions without connecting accounts, posting system notifications,
/// modifying reminder records, or changing any system clock.
@MainActor
final class InteractionLab: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = InteractionLab()
    enum Page: String, CaseIterable { case daily = "日常", replies = "等回复", links = "联动" }
    @Published var page = Page.daily
    @Published private(set) var reduced = false
#if JOTBLOOM_LAB
    static let size = NSSize(width: 480, height: 294)
    @Published private(set) var screen = ScreenLocator.labScreen
    @Published private(set) var status = "菜单栏下方是模拟刘海，点击或按住下滑试试。"
    private var cutout: LabPanel?
    var displayChanged: (Bool) -> Void = { _ in }
#else
    static let size = NSSize(width: 480, height: 242)
    @Published private(set) var status = "点场景看顶部反馈，拖动标题可移动体验台。"
#endif
    @Published private(set) var pinned = BloomInstall.defaults.bool(forKey: "lab.pinned")
    @Published private(set) var player = false
    @Published private(set) var waiting = false
    @Published private(set) var requested = false
    @Published private(set) var later = false
    @Published private(set) var pending = false
    private weak var center: StudioActivityCenter?
    private var window: LabPanel?
    private var turn: Task<Void, Never>?
    var select: (PanelTab, Bool) -> Void = { _,_ in }
    var hideWorkspace: () -> Void = {}
    var allowed: () -> Bool = { false }

    func attach(to center: StudioActivityCenter) {
        self.center = center
        center.$reduced.removeDuplicates().assign(to: &$reduced)
        center.simulatePlayer = { [weak self] in
            self?.setPlayer(false)
            self?.status = "已回到模拟播放器，音波收起。"
        }
        StudioUpdater.shared.didSimulate = { [weak self] in self?.status = "演示结束。没有下载或替换任何应用。" }
    }

    func togglePin() {
        pinned.toggle()
        BloomInstall.defaults.set(pinned, forKey: "lab.pinned")
        applyPin()
    }

    private func applyPin() {
        window?.isFloatingPanel = pinned
        window?.level = pinned ? .floating : .normal
    }

    func windowDidMove(_ notification: Notification) {
        guard let window, window.isVisible else { return }
        BloomInstall.defaults.set(NSStringFromPoint(window.frame.origin), forKey: "lab.origin")
    }

    @objc private func screensChanged(_ note: Notification) {
        fitToScreens()
#if JOTBLOOM_LAB
        updateCutout()
#endif
    }

#if JOTBLOOM_LAB
    func switchScreen(_ next: LabScreen) {
        guard allowed() else { status = "请先完成当前操作。"; return }
        guard center?.enabled == true else { status = "请在设置里切回新版界面。"; return }
        let showingSignal = center?.signal != nil || player
        ScreenLocator.labScreen = next
        screen = next
        updateCutout()
        displayChanged(showingSignal)
        switch next {
        case .notch: status = "菜单栏下方是模拟刘海，点击或按住下滑试试。"
        case .island: status = "移入模拟胶囊查看两翼，点按开合，按住下拉选择快捷入口。"
        case .plain: status = "点外面收为悬浮条，拖动横条可移动，点 × 隐藏。"
        }
    }

    func openNote() {
        guard allowed() else { status = "请先完成当前操作。"; return }
        select(.inspiration, false)
        status = "点左上角「萌生」切换工具，也可以按住拖选。"
    }

    // Paint only. The same receiver owns hover, press and drag for both shapes.
    private func updateCutout() {
        guard let primary = NSScreen.screens.first,
              let rect = screen.cutout(in: ScreenLocator.metrics(for: primary)) else {
            cutout?.orderOut(nil)
            return
        }
        // WindowServer rounds window origins to whole points. Place the
        // half-point edges inside a transparent canvas so Retina keeps 62 px.
        let canvas = screen == .island ? rect.integral : rect
        let marker = cutout ?? LabPanel(contentRect: canvas, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        marker.isReleasedWhenClosed = false
        marker.isOpaque = false
        marker.hasShadow = false
        marker.backgroundColor = .clear
        marker.ignoresMouseEvents = true
        marker.hidesOnDeactivate = false
        marker.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 5)
        marker.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        marker.setFrame(canvas, display: false)
        let sensor = NSView(frame: CGRect(origin: .zero, size: canvas.size))
        sensor.wantsLayer = true
        if screen == .island {
            let pill = CAShapeLayer()
            pill.contentsScale = primary.backingScaleFactor
            pill.frame = sensor.bounds
            let ink = rect.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
            pill.path = PanelContour.path(in: ink, attached: false, radius: ink.height / 2, shoulder: 0)
            pill.fillColor = NSColor.black.cgColor
            sensor.layer?.addSublayer(pill)
        } else {
            sensor.layer?.backgroundColor = NSColor.black.cgColor
            sensor.layer?.cornerRadius = 10
            sensor.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        }
        marker.contentView = sensor
        marker.orderFrontRegardless()
        cutout = marker
    }
#endif

    private func fitToScreens() {
        guard let window else { return }
        let rect = window.frame
        let screens = NSScreen.screens.map(\.visibleFrame)
        guard !screens.contains(where: { $0.contains(rect) }) else { return }
        func area(_ display: CGRect) -> CGFloat {
            let overlap = display.intersection(rect)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        guard let closest = screens.max(by: { area($0) < area($1) }) else { return }
        let bounds = area(closest) > 0 ? closest : NSScreen.main?.visibleFrame ?? closest
        let point = CGPoint(x: max(bounds.minX, min(rect.minX, bounds.maxX - rect.width)),
                            y: max(bounds.minY, min(rect.minY, bounds.maxY - rect.height)))
        window.setFrameOrigin(point)
    }

    func show() {
#if JOTBLOOM_LAB
        updateCutout()
#endif
        if let window { fitToScreens(); window.orderFrontRegardless(); return }
        let size = Self.size
        let screen = NSScreen.screens.first(where: {
            PanelGeometry.physicalNotchFrame(for: ScreenLocator.metrics(for: $0)) != nil
        }) ?? ScreenLocator.screenUnderMouse()
        guard let frame = screen?.visibleFrame else { return }
        var rect = CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + 22,
                          width: size.width, height: size.height)
        if let text = BloomInstall.defaults.string(forKey: "lab.origin") {
            let point = NSPointFromString(text)
            if point.x.isFinite, point.y.isFinite { rect.origin = point }
        }
        let window = LabPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "萌生联动体验台"
        window.setAccessibilityLabel("萌生联动体验台")
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.hidesOnDeactivate = false
        window.backgroundColor = .clear
        window.isMovable = true
        window.isMovableByWindowBackground = false
        window.delegate = self
        window.collectionBehavior = [.moveToActiveSpace, .ignoresCycle]
        window.hasShadow = true
        let host = IslandHostingView(rootView: LabView(lab: self).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        window.contentView = host
        self.window = window
        applyPin()
        fitToScreens()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        window.orderFrontRegardless()
    }

    func hide() { window?.orderOut(nil) }
    func stop() {
        turn?.cancel()
#if JOTBLOOM_LAB
        cutout?.close()
        cutout = nil
#endif
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        window = nil
    }

    func reset() {
        turn?.cancel()
        turn = nil
        later = false
        pending = false
        requested = false
        waiting = false
        center?.clear(prefix: "demo.")
        if StudioUpdater.shared.example { StudioUpdater.shared.close() }
        setPlayer(false)
        center?.closeInbox()
        status = "已清除模拟事件。你的内容保持原样。"
    }

    private func begin(_ hint: String, keepPanel: Bool = false) -> Bool {
        guard center?.enabled == true else { status = "请在设置里切回新版界面。"; return false }
        guard allowed() else { status = "请先完成当前操作。"; return false }
        // Each tile auditions its own cue. Only explicit group scenes
        // should count several demo events as simultaneous.
        turn?.cancel()
        turn = nil
        pending = false
        center?.finishDemoCues()
        if !keepPanel { hideWorkspace() }
        status = center?.mode == .suppressed ? "全屏或静默时只保留动态记录。" : hint
        return true
    }

    func ring(repeating: Bool = false) {
        guard begin("点顶部铃铛，试试完成或稍后再提醒。") else { return }
        sendReminder(repeating: repeating)
    }

    private func sendReminder(repeating: Bool) {
        let key = repeating ? "demo.series" : "demo.reminder"
        if !repeating { later = false }
        let notice = NotchNotice(id: key, kind: .reminder, source: repeating ? "每天" : "定时提醒",
                                 title: repeating ? "给阳台的植物浇水" : "给工作室回邮件",
                                 primary: repeating ? "完成本次" : "完成", secondary: repeating ? "查看任务" : "10 分钟后")
        center?.post(notice) { [weak self] secondary in
            guard let self else { return true }
            if repeating {
                status = secondary ? "模拟任务 · 每天浇水，明天仍会提醒。" : "已完成本次。明天继续提醒。"
            } else {
                later = secondary
                status = secondary ? "已延后。点「快进到下次」立即重现。" : "这次提醒已完成。"
            }
            return true
        }
    }

    func togglePlayer() {
        guard begin(player ? "已停止模拟播放。" : "左边隐藏音波，右边回播放器。仅模拟状态，不播放声音。") else { return }
        setPlayer(!player)
    }

    private func setPlayer(_ on: Bool) {
        player = on
        StudioConnections.shared.showDemoPlayer(on ? .init(identifier: "local.demo.player", name: "模拟播放器", pid: 0) : nil)
    }

    func reply(two: Bool = false, keepPanel: Bool = false) {
        guard begin(two ? "点数字展开动态，再点「逐条查看」。" : "点 Codex 图标展开，再点「查看回复」。", keepPanel: keepPanel) else { return }
        sendReply("A", wait: waiting)
        if two { sendReply("B", wait: waiting) }
        waiting = false
    }

    private func sendReply(_ id: String, wait: Bool, delay: TimeInterval = 0) {
        let title = id == "A" ? "镜子 · 回放体验" : "速记 · 布局细节"
        center?.post(.init(id: "demo.chat." + id, kind: .reply, source: "Codex", title: title,
                           primary: "查看回复", detail: "模拟会话 " + id), delay: delay, waiting: wait) { [weak self] _ in
            guard let self else { return true }
            status = "已回到模拟对话 \(id)「\(title)」。"
            return true
        }
    }

    func quick() {
        if pending {
            turn?.cancel()
            center?.withdraw("demo.chat.A")
            pending = false
            status = "已经切回，取消这次提醒。"
            return
        }
        guard begin("切走满 2 秒才提示。现在点「立刻切回」可以取消。") else { return }
        center?.withdraw("demo.chat.A")
        pending = true
        sendReply("A", wait: waiting, delay: NotchFeed.delaySinceLeaving(0))
        waiting = false
        turn = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            guard let self else { return }
            pending = false
            if center?.signal?.item?.id == "demo.chat.A" { status = "切走已满 2 秒，显示本次回复。" }
        }
    }

    func waitNext() {
        waiting.toggle()
        status = waiting ? "已选「只等这次」。下一条模拟回复会停留 5 秒。" : "普通回复停留 3 秒。"
    }

    func decision(park: Bool = false) {
        if requested {
            center?.withdraw("demo.question")
            requested = false
            status = "来源已撤回请求，顶部标记同步消失。"
            return
        }
        guard begin("点右侧图标展开确认请求，也可以在这里撤回。", keepPanel: park) else { return }
        if park { select(.inspiration, true) }
        sendDecision()
    }

    private func sendDecision() {
        requested = true
        center?.post(.init(id: "demo.question", kind: .decision, source: "Claude Code",
                           title: "有一项操作等你确认", primary: "返回查看"), untilResolved: true) { [weak self] _ in
            self?.requested = false
            self?.status = "已回到模拟来源。萌生不会替你批准操作。"
            return true
        }
    }

    func mail(writing: Bool = false) {
        guard begin(writing ? "写速记时来信。点右上角「…」→「最近动态」。" : "点信封展开，再选择是否打开模拟邮箱。", keepPanel: writing) else { return }
        if writing { select(.inspiration, false) }
        center?.post(.init(id: "demo.mail", kind: .mail, source: "QQ 邮箱", title: "收到工作室的来信", primary: "打开邮件"),
                     delay: writing ? 0.75 : 0) { [weak self] _ in
            self?.status = "已回到模拟邮箱。没有读取任何邮件。"
            return true
        }
    }

    func collision() {
        guard begin("三件事同时到达。先处理提醒，再看其他回复。") else { return }
        reset()
        setPlayer(true)
        sendReminder(repeating: false)
        sendDecision()
        sendReply("A", wait: false)
        status = "先处理提醒和确认，再看回复，最后恢复音波。"
    }

    func moment(_ kind: NotchNotice.Kind, _ title: String, _ action: String, _ result: String) {
        guard begin("点右侧图标展开详情，再点按钮执行。") else { return }
        center?.post(.init(id: "demo." + kind.rawValue, kind: kind, source: "联动体验", title: title, primary: action,
                           color: kind == .color ? 0x28adec : nil)) { [weak self] _ in
            self?.status = result
            if kind == .update { StudioUpdater.shared.present(example: true) }
            if kind == .stack { self?.select(.fileShelf, false) }
            return true
        }
    }

    func mirror() {
        guard begin("镜子使用真实摄像头。首次打开会先说明用途。", keepPanel: true) else { return }
        select(.mirror, false)
    }
}

private final class LabPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
#endif
