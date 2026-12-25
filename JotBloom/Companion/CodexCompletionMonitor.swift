import AppKit
import JotBloomCore

@MainActor
final class CodexCompletionMonitor {
    var onCompletion: (CodexCompletion) -> Void = { _ in }
    var onReturnToHost: (String) -> Void = { _ in }
    var onForeground: (Bool) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }
    var onDecision: (CodexCompletion, Bool) -> Void = { _, _ in }
    private var timer: Timer?
    private var session: ReaderSession?
    private var readTask: Task<Void, Never>?
    private var generation = UUID()
    private var foreground = CodexForegroundHistory()
    private var notifyingHost: CodexHost?

    func start(root: URL) {
        stop()
        foreground = CodexForegroundHistory()
        foreground.record(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        session = ReaderSession(root: root)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.2; RunLoop.main.add(timer, forMode: .common); self.timer = timer
        poll()
    }
    func stop() {
        timer?.invalidate(); timer = nil; generation = UUID()
        readTask?.cancel(); readTask = nil; session = nil
        notifyingHost = nil; onForeground(true)
    }
    func timeAway(from host: CodexHost) -> TimeInterval { foreground.timeAway(from: host) }

    func appChanged() {
        let current = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        foreground.record(current)
        if session != nil, let current { onReturnToHost(current) }
        if let notifyingHost { onForeground(current.map { notifyingHost.bundleIDs.contains($0) } ?? true) }
    }
    private func poll() {
        guard readTask == nil, let session else { return }
        let token = generation
        readTask = Task(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let (events, status) = await session.read()
            guard let self, !Task.isCancelled, generation == token else { return }
            readTask = nil
            onStatus(status)
            for event in events {
                guard generation == token, !AssistantOwnedThreads.ids.contains(event.thread) else { continue }
                let shouldNotify = foreground.shouldNotify(event)
                onDecision(event, shouldNotify)
                guard shouldNotify, generation == token else { continue }
                notifyingHost = event.host
                onForeground(false)
                onCompletion(event)
            }
        }
    }

    /// Cursors and the timestamp parser belong to a single background
    /// session. A directory change cannot race it or deliver an old result.
    private actor ReaderSession {
        private let reader: CodexCompletionReader

        init(root: URL) {
            reader = CodexCompletionReader(root: root)
        }

        func read() -> ([CodexCompletion], String) {
            let events = reader.poll()
            let status: String
            if reader.failed { status = "暂时无法读取 Codex 完成事件，请检查目录权限。" }
            else if !reader.available { status = "未找到 Codex 会话目录，可在下方重新选择。" }
            else if reader.hasSessions { status = "已连接本机 Codex，等待下一轮完成。" }
            else { status = "已连接目录，等待 Codex 创建会话。" }
            return (events, status)
        }
    }
}
