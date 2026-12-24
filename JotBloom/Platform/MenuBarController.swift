import AppKit

@MainActor
final class MenuBarController: NSObject {
    var onDevelopmentControls: (() -> Void)?
    var onLauncher: (() -> Void)?
    private var studio = false
    private var productTitle: String {
        guard BloomInstall.isPreview else { return "萌生" }
        return BloomInstall.workspace == .polish ? "萌生 2.0 精修版" : "萌生 2.0 体验版"
    }
    private var showsCompanion = false
    var isVisible: Bool { statusItem.isVisible }

    private lazy var studioIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            for left in [true, false] {
                context.addPath(StudioMark.BloomVane.path(left: left, in: .init(x: 0, y: 0, width: 18, height: 18)))
                context.fillPath()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "萌生"
        return image
    }()

    func setStudio(_ value: Bool) {
        guard studio != value else { return }
        studio = value
        assistantDrop?.panel.destination.studio = value
        showsCompanion = false
        restoreIcon()
    }

    private func restoreIcon() {
        let image = studio ? studioIcon : NSImage(systemSymbolName: "lightbulb", accessibilityDescription: "萌生")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    /// Reuse the status button, including all of its native mouse/drop handling.
    func setCompanion(_ image: CGImage?) {
        guard studio, statusItem.isVisible, let image else {
            if showsCompanion { showsCompanion = false; restoreIcon() }
            return
        }
        showsCompanion = true
        statusItem.button?.image = NSImage(cgImage: image, size: .init(width: 21, height: 16.8))
    }
    let dropView = AssistantStatusDropView(frame: .zero)
    var assistantDrop: AssistantMenuDrop? { didSet { dropView.coordinator = assistantDrop } }
    private let statusItem: NSStatusItem
    private let onToggle: () -> Void
    private let onShow: () -> Void
    private let onSettings: () -> Void
    private let onQuit: () -> Void

    init(
        onToggle: @escaping () -> Void,
        onShow: @escaping () -> Void,
        onSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.onToggle = onToggle
        self.onShow = onShow
        self.onSettings = onSettings
        self.onQuit = onQuit
        super.init()

        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: "lightbulb", accessibilityDescription: "萌生")
        image?.isTemplate = true
        button.image = image
        button.toolTip = productTitle
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        dropView.button = button; dropView.frame = button.bounds; dropView.autoresizingMask = [.width, .height]
        button.addSubview(dropView)
    }

    func invalidate() {
        assistantDrop?.cancel()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    func setVisible(_ visible: Bool) {
        if !visible { assistantDrop?.cancel(); setCompanion(nil) }
        statusItem.isVisible = visible
        ApplicationExtensionHost.shared.module?.screenLayoutDidChange()
    }
    func setPending(_ pending: Bool) {
        dropView.pending = pending
        statusItem.button?.toolTip = productTitle + (pending ? " · 有待处理事项" : " · 拖入文字或文件")
        statusItem.button?.setAccessibilityLabel(productTitle + (pending ? "，有待处理事项" : ""))
    }

    @objc
    private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu(relativeTo: sender)
        } else {
            onToggle()
        }
    }

    private func showContextMenu(relativeTo button: NSStatusBarButton) {
        let menu = NSMenu()

        let showItem = NSMenuItem(title: "唤起" + productTitle, action: #selector(showPanel), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)
        if studio && onLauncher != nil {
            let search = NSMenuItem(title: "搜索与跳转…", action: #selector(openLauncher), keyEquivalent: "k")
            search.target = self
            menu.addItem(search)
        }
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        if onDevelopmentControls != nil {
            let item = NSMenuItem(title: "开发与验收…", action: #selector(showDevelopmentControls), keyEquivalent: "")
            item.target = self; menu.addItem(item)
        }
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出" + productTitle, action: #selector(quitApplication), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)

        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.minY - 4),
            in: button
        )
    }

    @objc private func openLauncher() { onLauncher?() }
    @objc private func showDevelopmentControls() { onDevelopmentControls?() }

    @objc
    private func showPanel() {
        onShow()
    }

    @objc
    private func showSettings() { onSettings() }

    @objc
    private func quitApplication() {
        onQuit()
    }
}
