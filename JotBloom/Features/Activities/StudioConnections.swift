import AppKit
import JotBloomCore

/// Scope all preferences to this installation. The demo switch and live
/// connections are independent: demo events never enable external listeners.
@MainActor
final class StudioConnections: ObservableObject {
    static let shared = StudioConnections()
    enum Feature: String, CaseIterable { case media, colors, wireless, shield }

    @Published private(set) var flags: Set<Feature> = []
    @Published private(set) var allowed: Set<ActivityRelay> = []
    @Published private(set) var folder: URL?
    @Published private(set) var drive: URL?
    @Published private(set) var players: Set<String> = []
    @Published private(set) var mailDeadline: Date?
    @Published private(set) var folderError = false
    @Published private(set) var audioError = false
    @Published private(set) var selecting = false
    @Published var info: String?
    var systemDialog: (Bool) -> Void = { _ in }
    var write: (String) -> Bool = { _ in false }
    var openShelf: () -> Bool = { false }
    private var defaults: UserDefaults?
    private weak var center: StudioActivityCenter?
    private let exports = ExportMonitor()
    private let audio = MediaMonitor()
    private var driveID: String?
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var pending: [ActivityRelay] = []
    private var last: [ActivityRelay: Date] = [:]
    private var active = false
    private var key = "studio.connection."
    private var livePlayer: MediaIndicator?
    private var demoPlayer: MediaIndicator?

    func start(defaults: UserDefaults, center: StudioActivityCenter) {
        // Moving the data folder rebuilds the panel without relaunching the app.
        if self.defaults != nil { stop() }
        self.defaults = defaults
        self.center = center
        flags = Set((defaults.stringArray(forKey: key + "flags") ?? []).compactMap(Feature.init(rawValue:)))
        allowed = Set((defaults.stringArray(forKey: key + "events") ?? []).compactMap(ActivityRelay.init(rawValue:)))
        players = Set(defaults.stringArray(forKey: key + "extra") ?? [])
        folder = defaults.url(forKey: key + "folder")
        drive = defaults.url(forKey: key + "drive")
        driveID = defaults.string(forKey: key + "volume")
        mailDeadline = defaults.object(forKey: key + "mail") as? Date
        if let mailDeadline, mailDeadline <= Date() { set(.mail, allowed: false) }
        audio.changed = { [weak self] in
            guard let self else { return }
            livePlayer = $0
            self.center?.setPlayer(demoPlayer ?? livePlayer)
        }
        audio.warning = { [weak self] in if self?.audioError != $0 { self?.audioError = $0 } }
        audio.connected = { [weak self] name in
            self?.center?.post(.init(id: "device.audio", kind: .device, source: "声音输出",
                                     title: "已切换到 " + name, primary: "知道了"))
        }
        exports.ready = { [weak self] in self?.exported($0, count: $1) }
        exports.unavailable = { [weak self] value in if self?.folderError != value { self?.folderError = value } }
        let ws = NSWorkspace.shared.notificationCenter
        observations.append((ws, ws.addObserver(forName: NSWorkspace.didMountNotification,
                                                  object: nil, queue: .main) { [weak self] notification in
            guard let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in self?.mounted(url) }
        }))
        observations.append((.default, NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshPrivacy() }
        }))
        edition(center.enabled)
        let events = pending
        pending.removeAll()
        events.forEach { receive($0) }
    }

    func edition(_ modern: Bool) {
        guard active != modern, defaults != nil else { return }
        active = modern
        refreshAudio()
        refreshFolder()
        refreshPrivacy()
    }

    func set(_ feature: Feature, enabled: Bool) {
        if enabled { flags.insert(feature) } else { flags.remove(feature) }
        defaults?.set(flags.map(\.rawValue), forKey: key + "flags")
        switch feature {
        case .media, .wireless: refreshAudio()
        case .shield: refreshPrivacy()
        case .colors: if !enabled { center?.withdraw("color") }
        }
    }

    func set(_ event: ActivityRelay, allowed enabled: Bool, once: Bool = false) {
        if enabled { allowed.insert(event) } else {
            allowed.remove(event)
            if !once { center?.withdraw(event.key) }
        }
        if event == .mail {
            mailDeadline = enabled && once ? Calendar.current.dateInterval(of: .day, for: Date())?.end : nil
            defaults?.set(mailDeadline, forKey: key + "mail")
        }
        defaults?.set(allowed.map(\.rawValue), forKey: key + "events")
    }

    func addPlayer(_ identifier: String, enabled: Bool) {
        if enabled { players.insert(identifier) } else { players.remove(identifier) }
        defaults?.set(Array(players), forKey: key + "extra")
        refreshAudio()
    }

    func showDemoPlayer(_ player: MediaIndicator?) {
        demoPlayer = player
        center?.setPlayer(player ?? livePlayer)
    }

    private func refreshAudio() {
        if active && !flags.isDisjoint(with: [.media,.wireless]) {
            audio.start(media: flags.contains(.media), wireless: flags.contains(.wireless), extra: players)
        } else { audio.stop() }
    }

    private func refreshPrivacy() {
        let protect = active && flags.contains(.shield) && NSScreen.screens.contains {
            guard let id = ScreenLocator.identifier(for: $0) else { return false }
            return CGDisplayIsBuiltin(id) == 0 || CGDisplayIsInMirrorSet(id) != 0
        }
        if center?.privateDisplay != protect {
            if protect { center?.withdraw("color") }
            center?.privateDisplay = protect
        }
    }

    func color(_ value: UInt32) {
        guard active, flags.contains(.colors), center?.privateDisplay == false else { return }
        let rgb = ClipboardColor.rgb(value)
        center?.post(.init(id: "color", kind: .color, source: "剪贴板", title: rgb, primary: "复制 RGB", color: value)) {
            [weak self] _ in self?.write(rgb) == true
        }
    }

    func collected(_ count: Int) {
        guard active, count > 1, center?.mode != .dragging else { return }
        center?.post(.init(id: "stack", kind: .stack, source: "中转站", title: "已加入 \(count) 个文件",
                           primary: "打开中转站")) { [weak self] _ in self?.openShelf() == true }
    }

    func chooseFolder(removable: Bool) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.message = removable ? "选择外置盘上常用的素材目录" : "只观察这个本地文件夹，不读取文件内容或子目录。"
        selecting = true
        systemDialog(true)
        defer { selecting = false; systemDialog(false) }
        guard picker.runModal() == .OK, let location = picker.url?.resolvingSymlinksInPath() else { return }
        guard let values = try? location.resourceValues(forKeys: [.volumeIsLocalKey,.volumeUUIDStringKey,.volumeIsInternalKey]),
              values.volumeIsLocal == true else { info = "请选择本机或外接盘上的文件夹。"; return }
        if removable {
            guard values.volumeIsInternal == false, let id = values.volumeUUIDString else {
                info = "请选择外置盘上的目录。"; return
            }
            drive = location
            driveID = id
            defaults?.set(location, forKey: key + "drive")
            defaults?.set(id, forKey: key + "volume")
        } else {
            folder = location
            defaults?.set(location, forKey: key + "folder")
            refreshFolder()
        }
        info = nil
    }

    func removeFolder(removable: Bool) {
        if removable {
            drive = nil; driveID = nil
            defaults?.removeObject(forKey: key + "drive")
            defaults?.removeObject(forKey: key + "volume")
            center?.withdraw("drive")
        } else {
            folder = nil
            defaults?.removeObject(forKey: key + "folder")
            refreshFolder()
            center?.withdraw("export")
        }
        info = nil
    }

    private func refreshFolder() {
        exports.stop()
        folderError = false
        if active, let folder { exports.start(folder) }
    }

    private func exported(_ file: URL, count: Int) {
        guard active, let identity = ExportMonitor.details(file), identity.bytes > 0 else { return }
        let title = count == 1 ? file.lastPathComponent : "有 \(count) 个新文件"
        center?.post(.init(id: "export", kind: .document, source: "导出文件夹", title: title,
                           primary: "在访达中显示", detail: count == 1 ? "按住右侧图标可拖走" : "显示最近一份"),
                     file: count == 1 ? file : nil) { _ in
            guard ExportMonitor.details(file) == identity else { return false }
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return true
        }
    }

    private func mounted(_ volume: URL) {
        if let folder, folder.path.hasPrefix(volume.path + "/") { refreshFolder() }
        guard active, let driveID, let drive,
              (try? volume.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == driveID,
              Self.sameDrive(drive, id: driveID) else { return }
        center?.post(.init(id: "drive", kind: .drive, source: "外置盘", title: "已连接 · " + drive.lastPathComponent,
                           primary: "打开目录")) { _ in Self.sameDrive(drive, id: driveID) && NSWorkspace.shared.open(drive) }
    }

    private static func sameDrive(_ url: URL, id: String) -> Bool {
        guard let properties = try? url.resourceValues(forKeys: [.volumeUUIDStringKey,.isDirectoryKey]) else { return false }
        return properties.volumeUUIDString == id && properties.isDirectory == true && url.resolvingSymlinksInPath() == url
    }

    @discardableResult
    func receive(_ event: ActivityRelay) -> Bool {
        if defaults == nil {
            if pending.count < 12 { pending.append(event) }
            return false
        }
        guard active, let center, allowed.contains(event) else { return false }
        let now = Date()
        if let time = last[event], now.timeIntervalSince(time) < 2 { return false }
        if event == .mail, let mailDeadline {
            set(.mail, allowed: false, once: true)
            if now >= mailDeadline { return false }
        }
        last[event] = now
        let target = Self.destination(event)
        let action = target == nil ? "知道了" : event == .mail ? "打开邮件" : "打开应用"
        center.post(.init(id: event.key, kind: event.kind, source: event.source, title: event.title, primary: action,
                          detail: "外部事件 · 仅作提示")) { _ in
            guard let target else { return true }
            return NSWorkspace.shared.open(target)
        }
        return true
    }

    private static func destination(_ event: ActivityRelay) -> URL? {
        let id: String
        switch event {
        case .mail: id = "com.apple.mail"
        case .cursor: id = "com.todesktop.230313mzl4w4u92"
        case .feishu: id = "com.electron.lark"
        case .figma: id = "com.figma.Desktop"
        case .review, .build: return URL(string: "https://github.com/notifications")
        case .runninghub: return URL(string: "https://www.runninghub.cn/")
        case .claude, .claudeInput, .gemini:
            let apps = NSWorkspace.shared.runningApplications.filter { app in
                app.bundleIdentifier.map(CodexHost.terminal.bundleIDs.contains) == true && app.activationPolicy == .regular
            }
            return apps.count == 1 ? apps[0].bundleURL : nil
        default: return nil
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }

    func stop() {
        active = false
        audio.stop()
        exports.stop()
        observations.forEach { $0.0.removeObserver($0.1) }
        observations = []
        defaults = nil
        center = nil
    }
}
