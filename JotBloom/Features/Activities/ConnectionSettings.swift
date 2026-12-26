import AppKit
import SwiftUI
import JotBloomCore

struct ConnectionSettings: View {
    @ObservedObject var model: StudioConnections
    @State private var event = ActivityRelay.mail
    @State private var copied: ActivityRelay?
    @State private var showDevices = false
    @State private var showExternal = false
    @State private var available: [(String, String)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("刘海联动").font(.system(size: 15, weight: .semibold)).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                if #available(macOS 14.2, *) {
                    setting(.media, "waveform", "后台播放", "显示音波，轻点返回播放器。只看输出状态，不采集声音。")
                    if model.flags.contains(.media) { playerMenu }
                } else {
                    line("waveform", "后台播放", "需要 macOS 14.2 或更高版本。") { EmptyView() }
                }
                Divider()
                setting(.colors, "drop", "复制颜色", "剪贴板记录开启时，复制 # 色值后点水滴复制 RGB。")
                Divider()
                disclosure("display", "设备与文件", open: $showDevices)
                if showDevices {
                    setting(.wireless, "headphones", "蓝牙音频", "输出切换到蓝牙耳机或音箱时，短暂显示设备。")
                    setting(.shield, "eye.slash", "接屏时隐藏动态内容", "接入外接屏或镜像显示时，隐藏标题、色值和文件名。")
                    directory(false)
                    directory(true)
                    if let info = model.info { note(info).foregroundStyle(StudioPalette.attention) }
                }
                Divider()
                disclosure("bolt.horizontal", "来自其他应用", open: $showExternal)
                if showExternal { external }
            }
            .padding(.horizontal, 16)
            .background(StudioPalette.well, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }.foregroundStyle(StudioPalette.text)
    }

    private var playerMenu: some View {
        VStack(alignment: .leading, spacing: 7) {
            Menu {
                ForEach(available, id: \.0) { id, name in
                    Button {
                        model.addPlayer(id, enabled: !model.players.contains(id))
                    } label: {
                        if model.players.contains(id) { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                }
                if available.isEmpty { Text("没有其他可选的应用") }
            } label: {
                Label(model.players.isEmpty ? "添加其他播放器" : "其他播放器 · \(model.players.count)", systemImage: "plus.circle")
            }.fixedSize()
            Text(model.audioError ? "暂时无法读取输出状态。" : "已包含常见播放器和浏览器。网页暂停后可能仍有输出，点按只会回到浏览器。选择「灵动岛下方」时不显示音波。")
                .font(.system(size: 11.5)).foregroundStyle(StudioPalette.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.leading, 33).padding(.bottom, 13)
            .onAppear(perform: refreshPlayers)
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshPlayers() }
    }

    private func refreshPlayers() {
        var choices: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, app.activationPolicy == .regular, id != Bundle.main.bundleIdentifier,
                  !MediaPresence.eligible(id, additional: []) else { continue }
            choices[id] = app.localizedName ?? id
        }
        for id in model.players where choices[id] == nil { choices[id] = id }
        available = choices.map { ($0.key,$0.value) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    private var external: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    ForEach(ActivityRelay.allCases, id: \.self) { value in
                        Button { event = value; copied = nil } label: {
                            if model.allowed.contains(value) { Label(value.title, systemImage: "checkmark") }
                            else { Text(value.title) }
                        }
                    }
                } label: {
                    Text(event.title)
                }.fixedSize()
                Spacer(minLength: 4)
                Toggle("接收这个事件", isOn: Binding(get: { model.allowed.contains(event) },
                                              set: { model.set(event, allowed: $0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Text(explanation).font(.system(size: 12)).foregroundStyle(StudioPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if event == .mail {
                Button(model.mailDeadline == nil ? "今天只等一封" : "正在等一封 · 点此取消") {
                    let wait = model.mailDeadline == nil
                    model.set(.mail, allowed: wait, once: wait)
                }.buttonStyle(.plain).foregroundStyle(StudioPalette.signal)
            }
            Button(copied == event ? "已复制" : "复制本机触发命令") {
                guard let bundle = Bundle.main.bundleIdentifier else { return }
                let command = "/usr/bin/open -g -b " + bundle + " '" + event.address(bundle: bundle) + "'"
                if model.write(command) { copied = event }
            }.buttonStyle(.plain).foregroundStyle(StudioPalette.signal).disabled(!model.allowed.contains(event))
            Text("需另设快捷指令或工具回调。萌生只接收选中的事件类型，不验证发件方，不读取消息正文。")
                .font(.system(size: 11)).foregroundStyle(StudioPalette.tertiary).fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 12.5, weight: .medium)).padding(.bottom, 15).padding(.leading, 33)
    }

    private var explanation: String {
        switch event {
        case .mail: return "将 QQ 邮箱等账户接入系统「邮件」。在 macOS 26 的快捷指令自动化中选发件人，添加「在萌生提示一次」，选择「收到关注的来信」。"
        case .claude: return "在 Claude Code 的 Stop 回调中运行下方命令。只表示本轮回复结束。"
        case .claudeInput: return "将命令用于 Claude Code 的输入等待通知。回原工具处理，萌生不会替你批准。"
        case .gemini: return "可从 Gemini CLI 的 AfterAgent 事件运行命令。"
        case .cursor: return "由 Cursor 的 stop 回调在正常结束时触发。"
        case .comfy, .runninghub, .failed: return "由本机发起任务的工具在确认生成结果后执行命令。萌生不连接生成平台。"
        default: return "由你配置的本机快捷指令或脚本触发。萌生不连接账号，也不轮询网站。"
        }
    }

    private func directory(_ removable: Bool) -> some View {
        let current = removable ? model.drive : model.folder
        let help = removable ? "指定硬盘接入后，可直接打开素材目录。" : "仅查看本层媒体、设计稿和文档的变化。可从右侧图标拖走新文件。"
        let detail = !removable && model.folderError ? "暂时无法观察，请选择可访问且不超过 4096 项的目录。" :
            current.map { $0.lastPathComponent } ?? help
        return line(removable ? "externaldrive" : "folder", removable ? "连接外置盘" : "导出文件夹", detail) {
            Button(current == nil ? "选择…" : "更换…") { model.chooseFolder(removable: removable) }
                .buttonStyle(.plain).foregroundStyle(StudioPalette.signal)
            if current != nil {
                StudioTool(title: "停止关注", symbol: "xmark", size: 25) { model.removeFolder(removable: removable) }
            }
        }
    }

    private func disclosure(_ icon: String, _ title: String, open: Binding<Bool>) -> some View {
        Button { open.wrappedValue.toggle() } label: {
            HStack(spacing: 13) {
                StudioGlyph(icon, 16).frame(width: 20).foregroundStyle(StudioPalette.signal)
                Text(title).font(.system(size: 13.5, weight: .medium))
                Spacer()
                StudioGlyph(open.wrappedValue ? "chevron.up" : "chevron.down", 11).foregroundStyle(StudioPalette.secondary)
            }.padding(.vertical, 15).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
    }

    private func setting(_ key: StudioConnections.Feature, _ icon: String, _ label: String, _ detail: String) -> some View {
        line(icon, label, detail) {
            Toggle(label, isOn: Binding(get: { model.flags.contains(key) }, set: { model.set(key, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private func line<T: View>(_ icon: String, _ title: String, _ text: String, @ViewBuilder trailing: () -> T) -> some View {
        HStack(spacing: 13) {
            StudioGlyph(icon, 16).frame(width: 20).foregroundStyle(StudioPalette.signal)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .medium))
                note(text).foregroundStyle(StudioPalette.secondary)
            }
            Spacer(minLength: 0)
            trailing()
        }.padding(.vertical, 13)
    }
}
