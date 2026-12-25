import AppKit
import SwiftUI
import JotBloomCore

@MainActor
final class StudioUpdater: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = StudioUpdater()
    static let noticeID = "jotbloom.update"
    private enum Key {
        static let enabled = "updates.daily"
        static let last = "updates.lastAttempt"
        static let announced = "updates.announced"
    }
    private var prefs: UserDefaults?
    private weak var island: AssistantIslandController?
    private var timer: Timer?
    private var wake: NSObjectProtocol?
    private var checkTask: Task<Void, Never>?
    private var runningAutomatic = false
    private var transfer: Task<Void, Never>?
    private var window: NSPanel?
    private var generation = UUID()
    @Published private(set) var checking = false
    @Published private(set) var message = ""
    @Published private(set) var latest: AvailableRelease?
    @Published private(set) var daily = false
    @Published private(set) var progress: Double?
    @Published private(set) var example = false
    @Published private(set) var popupError: String?
    @Published private(set) var finished = false
    var didSimulate: () -> Void = {}
    let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    func start(_ defaults: UserDefaults, island: AssistantIslandController) {
        // Rebinding after a data move must not duplicate wake observers or
        // cancel a download the user has already confirmed.
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        self.island = island
        // Quiet/fullscreen sessions can receive an update in the background.
        // Don't permanently silence it until the user has had a chance to see it.
        island.activities?.onDisplayed = { [weak self] notice in
            guard notice.id == Self.noticeID, let self, let latest else { return }
            prefs?.set(latest.version.description, forKey: Key.announced)
        }
        prefs = defaults
        daily = defaults.object(forKey: Key.enabled) as? Bool ?? !BloomInstall.isPreview
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                  object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.schedule() }
        }
        schedule()
    }

    func setDaily(_ enabled: Bool) {
        daily = enabled
        prefs?.set(enabled, forKey: Key.enabled)
        if !daily, runningAutomatic {
            checkTask?.cancel()
        }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard daily, let prefs else { return }
        let wait = ReleaseSchedule.delay(since: prefs.object(forKey: Key.last) as? Date, now: Date())
        let timer = Timer(timeInterval: max(wait, 12), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.check(automatic: true) }
        }
        timer.tolerance = min(wait * 0.02, 90)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func check(automatic: Bool = false) {
        guard !checking, let prefs, let installed = ReleaseVersion(current) else { return }
        if automatic {
            guard daily else { return }
            if ReleaseSchedule.delay(since: prefs.object(forKey: Key.last) as? Date, now: Date()) > 0 {
                schedule()
                return
            }
        }
        checking = true
        runningAutomatic = automatic
        if !automatic { message = "正在检查新版本…" }
        prefs.set(Date(), forKey: Key.last)
        checkTask = Task { [weak self] in
            guard let self else { return }
            defer {
                checking = false
                runningAutomatic = false
                checkTask = nil
                schedule()
            }
            do {
                let candidate = try await ReleaseChecker().check()
                try Task.checkCancellation()
                guard let candidate else {
                    latest = nil
                    island?.activities?.withdraw(Self.noticeID)
                    message = "暂未找到 Mac 安装包。"
                    return
                }
                guard candidate.version > installed else {
                    latest = nil
                    island?.activities?.withdraw(Self.noticeID)
                    message = "当前已是最新版本。"
                    return
                }
                latest = candidate
                message = "有新版本 \(candidate.version.description) 可用。"
                if automatic {
                    if ReleaseSchedule.shouldAnnounce(candidate.version, current: installed,
                                                       announced: prefs.string(forKey: Key.announced)) {
                        announce(candidate)
                    }
                } else { present() }
            } catch {
                if !Task.isCancelled { message = "暂时无法连接 GitHub，可稍后再试。" }
            }
        }
    }

    private func announce(_ release: AvailableRelease) {
        guard let island else { return }
        let title = "萌生 \(release.version.description) 可更新"
        if let center = island.activities, center.enabled {
            island.gate.refresh()
            center.post(.init(id: Self.noticeID, kind: .update, source: "软件更新", title: title, primary: "查看更新")) {
                [weak self, weak center] _ in
                guard let self, latest != nil else { return false }
                center?.closeInbox()
                present()
                return true
            }
        } else {
            island.receive(.init(priority: .completed, tone: .blue, compactText: title, title: title,
                                 body: "查看这次的更新内容，决定是否下载。",
                                 actions: [.init("update", "查看更新")], policy: .completed))
            prefs?.set(release.version.description, forKey: Key.announced)
        }
    }

    func present(example: Bool = false) {
        guard example || latest != nil else { return }
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        self.example = example
        if !example, let latest {
            prefs?.set(latest.version.description, forKey: Key.announced)
            island?.activities?.withdraw(Self.noticeID)
        }
        popupError = nil
        progress = nil
        finished = false
        let window = NSPanel(contentRect: .init(x: 0, y: 0, width: 402, height: 300),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "萌生更新"
        let light = island?.activities?.tone() == .light
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.delegate = self
        window.contentView = NSHostingView(rootView: UpdateDialog(updater: self).environment(\.colorScheme, light ? .light : .dark))
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func download() {
        guard transfer == nil, example || latest?.installer != nil else { return }
        let asset = example ? nil : latest?.installer
        popupError = nil
        finished = false
        progress = 0
        let token = UUID()
        generation = token
        transfer = Task { [weak self] in
            guard let self else { return }
            defer { if generation == token { transfer = nil; progress = nil } }
            do {
                if let asset {
                    let url = try await asset.fetch { [weak self] value in
                        Task { @MainActor in
                            guard let self, self.generation == token, let old = self.progress else { return }
                            self.progress = max(value, old)
                        }
                    }
                    try Task.checkCancellation()
                    guard generation == token, window != nil else { return }
                    guard NSWorkspace.shared.open(url) else {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                        popupError = "安装包已校验，请在访达中双击打开。"
                        return
                    }
                } else {
                    for i in 1...42 {
                        try await Task.sleep(nanoseconds: 48_000_000)
                        guard generation == token else { return }
                        progress = Double(i) / 42
                    }
                    didSimulate()
                }
                finished = true
            } catch {
                if !Task.isCancelled, generation == token {
                    popupError = error is ReleaseInstaller.Issue
                        ? "安装包未通过校验，已停止打开。请重试或访问发布页。"
                        : "下载未完成，请检查网络和磁盘空间后重试。"
                }
            }
        }
    }

    func cancelDownload() {
        generation = UUID()
        transfer?.cancel()
        transfer = nil
        progress = nil
    }
    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) {
        cancelDownload()
        window = nil
    }
    func stop() {
        prefs = nil
        timer?.invalidate()
        checkTask?.cancel()
        cancelDownload()
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        wake = nil
        close()
    }
}

private struct UpdateDialog: View {
    @ObservedObject var updater: StudioUpdater
    private var release: AvailableRelease? { updater.example ? nil : updater.latest }
    private var size: String {
        guard let asset = release?.installer else { return "" }
        return " · " + ByteCountFormatter.string(fromByteCount: Int64(asset.bytes), countStyle: .file)
    }
    private var note: String {
        if updater.example { return "试试从刘海收到更新、查看内容，再下载打开的过程。这次只演示进度，不会下载或修改任何应用。" }
        if release?.installer == nil { return "未找到可校验的安装包。请前往萌生的 GitHub 发布页查看详情。" }
        return release.flatMap { $0.summary.isEmpty ? nil : $0.summary } ?? "更新来自萌生的 GitHub 发布页。下载完成后会校验并打开磁盘映像。"
    }
    var body: some View {
        VStack(spacing: 13) {
            StudioMark(side: 44)
            VStack(spacing: 5) {
                Text(updater.example ? "萌生有新版本" : "萌生 \(release?.version.description ?? "") 已发布")
                    .font(.system(size: 20, weight: .semibold))
                Text(updater.example ? "联动体验 · 模拟更新" : "当前版本 \(updater.current)" + size)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Text(verbatim: note).font(.system(size: 13)).multilineTextAlignment(.center)
                .lineLimit(3).lineSpacing(3).frame(height: 60)
            if let progress = updater.progress {
                HStack(spacing: 13) {
                    ProgressView(value: progress)
                    Text(progress < 1 ? "\(Int(progress * 100))%" : "校验中").font(.system(size: 12)).monospacedDigit()
                    Button("取消", action: updater.cancelDownload)
                }.frame(height: 32)
                Text(updater.example ? "仅在体验台中模拟" : "校验通过后自动打开安装包").font(.caption).foregroundStyle(.secondary)
            } else if updater.finished {
                Button("完成", action: updater.close).controlSize(.large).buttonStyle(.borderedProminent)
                Text(updater.example ? "演示结束。正式更新会在这一步打开安装包。" : "请退出萌生，把新版本拖入「应用程序」。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    Button("稍后", action: updater.close)
                    if updater.example || release?.installer != nil {
                        Button(updater.example ? "模拟下载并打开" : "下载并打开", action: updater.download).buttonStyle(.borderedProminent)
                    }
                    if let release { Link("发布页 ↗", destination: release.pageURL) }
                }.controlSize(.large)
                Text(updater.popupError ?? (updater.example ? "此次体验不联网" : "打开后，需你确认替换应用。"))
                    .font(.caption).foregroundStyle(updater.popupError == nil ? Color.secondary : .orange)
            }
        }
        .padding(.horizontal, 30)
        .frame(width: 402, height: 300)
    }
}
