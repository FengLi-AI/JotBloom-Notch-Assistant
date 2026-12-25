import AppKit
import JotBloomCore

extension StudioActivityCenter {
    /// A completion means that a turn ended, not that the user's project succeeded.
    func codex(_ event: CodexCompletion, elapsed: TimeInterval) {
        guard enabled, !event.thread.isEmpty, event.thread.utf8.count <= 128 else { return }
        let candidates = event.host.bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .filter { !$0.isTerminated && $0.activationPolicy == .regular }
        let host = candidates.count == 1 ? candidates.first : nil
        let target = event.threadURL.flatMap { url -> URL? in
            guard let original = host?.bundleURL?.resolvingSymlinksInPath(),
                  NSWorkspace.shared.urlForApplication(toOpen: url)?.resolvingSymlinksInPath() == original
            else { return nil }
            return url
        }
        let suffix = UUID(uuidString: event.thread).map { " · " + $0.uuidString.suffix(5) } ?? ""
        let hostName = host?.localizedName ?? (event.host == .terminal ? "终端" : event.host == .vscode ? "编辑器" : "Codex")
        let title = "Codex 有新回复"
        let id = "codex.\(event.host.rawValue)." + event.thread
        let action = target != nil ? "查看回复" : host != nil ? "打开应用" : "知道了"
        let event = NotchNotice(id: id, kind: .reply, source: "Codex", title: title, primary: action,
                                detail: hostName + String(suffix))
        post(event, delay: NotchFeed.delaySinceLeaving(elapsed), sourceIDs: Set(candidates.compactMap(\.bundleIdentifier))) {
            [weak self] _ in
            guard let host else { return true }
            guard !host.isTerminated else { return false }
            self?.closeInbox()
            if let target, let appURL = host.bundleURL,
               NSWorkspace.shared.urlForApplication(toOpen: target)?.resolvingSymlinksInPath() == appURL.resolvingSymlinksInPath() {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.createsNewApplicationInstance = false
                if (try? await NSWorkspace.shared.open([target], withApplicationAt: appURL, configuration: config)) != nil {
                    return true
                }
            }
            return host.activate(options: [.activateIgnoringOtherApps])
        }
    }
}
