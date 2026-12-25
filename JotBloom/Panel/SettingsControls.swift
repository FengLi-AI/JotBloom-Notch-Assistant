import AppKit
import JotBloomCore
import SwiftUI

struct SettingsControls: View {
    @Environment(\.isStudio) private var studio
    @ObservedObject var model: SettingsViewModel
    let section: String
    var readPaste: () -> String? = { nil }
    @State private var removingKey: ModelSlot?
    @State private var confirmingKeyRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch section {
            case "general": general
            case "clipboard": clipboard
            case "storage": storage
            case "ai": ai
            default: EmptyView()
            }
        }
        .font(BloomTypography.font(12, role: .label))
        .buttonStyle(BloomButtonStyle())
        .disabled(model.busy)
        .task(id: section) {
            if section == "clipboard" || section == "storage" { await model.refreshUsage() }
        }
        .alert("清空剪贴板历史？", isPresented: $model.confirmingClear) {
            Button("取消", role: .cancel) {}
            Button("清空历史", role: .destructive) { model.clearHistory() }
        } message: { Text(model.clearConfirmationMessage) }
        .alert("移除已保存的密钥？", isPresented: $confirmingKeyRemoval) {
            Button("取消", role: .cancel) {}
            Button("移除密钥", role: .destructive) { if let slot = removingKey { model.removeKey(slot) } }
        } message: { Text("移除后，该凭证不再用于连接测试。本地记录不受影响。") }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.showingOnboarding {
                card { Text("欢迎使用萌生").font(BloomTypography.font(12, role: .label)); onboarding }
            } else {
            card {
                Text("全局唤起快捷键").font(BloomTypography.font(12, role: .label))
                HStack {
                    Text(model.recordingShortcut ? (model.shortcutPreview.isEmpty ? "请按下组合键…" : model.shortcutPreview) : model.value.shortcut.label)
                        .font(BloomTypography.font(15))
                    Spacer()
                    Button(model.recordingShortcut ? "取消录制（Esc）" : "录制快捷键") { model.toggleShortcutRecording() }
                    Button("恢复默认") { model.restoreDefaultShortcut() }
                        .help("恢复为 Option + Space，并立即保存")
                }
                note("请使用 Control、Option 或 Command 加一个按键，例如 ⌃⌥K；不支持仅 Shift 或 Z＋空格这样的两个普通键。")
                note("⌘Space 通常用于 Spotlight，⌃Space 通常用于切换输入法，系统可能先接收它们。录制时如无完整反馈，请换一组；注册失败会保留旧快捷键。")
            }
            card {
                Toggle("文件拖入中转站", isOn: Binding(get: { model.value.fileShelfEnabled }, set: model.setFileShelfEnabled))
                note(studio ? "把文件拖到中转站或菜单栏图标下的存放区。只保存引用，原文件位置不变。" : "将本地文件拖到刘海或中转站，只保存引用，不复制原文件。")
                Toggle("菜单栏显示图标", isOn: Binding(get: { model.value.showMenuBarIcon }, set: model.setMenuVisible))
                note(studio ? "按 \(model.value.shortcut.label) 唤起，⌘, 打开设置，⌘Q 退出。" : "图标太多看不到时，用 \(model.value.shortcut.label) 呼出，再用齿轮进入设置；⌘Q 可退出。")
            }
            card {
                if BloomInstall.isPreview {
                    Text("独立体验版").font(.system(size: 13, weight: .medium))
                    note("资料与正式版分开保存。不开机自启，接口密钥仅在本次运行中有效。")
                } else {
                    Toggle("开机自动启动", isOn: Binding(get: { model.loginEnabled }, set: model.setLogin))
                    note(model.loginStatus)
                    Button("打开系统登录项设置") { SMLoginSettings.open() }
                    note("测试构建放在临时目录时不能开启，请先将 App 放到稳定位置。")
                }
            }
            card {
                Text("使用说明").font(BloomTypography.font(12, role: .label))
                Button(studio ? "查看使用指南" : "重新查看首次引导") { model.reopenOnboarding() }
            }
            }
        }.toggleStyle(BloomToggleStyle())
    }

    private var onboarding: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(model.onboardingStep + 1) / 3").foregroundStyle(BloomTheme.blue)
            Text(["用 \(model.value.shortcut.label) 或点击黑色刘海呼出萌生。再次操作可收起。",
                  "在灵感页随手记录，保存后在灵感库继续编辑。剪贴板历史可点击复制，也可本地搜索。",
                  "AI 是可选增强。可生成提示词标题、讨论想法；不填 Key 也能记录。主动发送对话时会发送消息及必要上下文，默认不会开机启动。 "][model.onboardingStep])
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("以后再说") { model.finishOnboarding() }
                Spacer()
                Button(model.onboardingStep == 2 ? "开始使用" : "下一步") {
                    if model.onboardingStep == 2 { model.finishOnboarding() } else { model.onboardingStep += 1 }
                }
            }
        }
    }

    private var clipboard: some View {
        VStack(alignment: .leading, spacing: 16) {
            card {
                Toggle("剪贴板监听", isOn: Binding(get: { model.value.monitoringEnabled }, set: model.setMonitoring))
                    .toggleStyle(BloomToggleStyle())
                note("关闭后停止新增记录，已有历史保留。重新开启不会补录暂停期间复制的内容。")
            }
            card {
                Text("采集与保留").font(BloomTypography.font(12, role: .label))
                Picker("保留条数", selection: Binding(get: { model.value.maximumCount }, set: { model.setRetention(count: $0) })) {
                    ForEach(AppSettings.countOptions, id: \.self) { Text($0 == 0 ? "不限" : "\($0) 条").tag($0) }
                }
                Picker("保留时长", selection: Binding(get: { model.value.maximumDays }, set: { model.setRetention(days: $0) })) {
                    ForEach(AppSettings.dayOptions, id: \.self) { Text($0 == 0 ? "永久" : $0 == 365 ? "1 年（365 天）" : "\($0) 天").tag($0) }
                }
                Picker("容量上限", selection: Binding(get: { model.value.maximumBytes }, set: { model.setRetention(bytes: $0) })) {
                    ForEach(AppSettings.byteOptions, id: \.self) { Text($0 == 0 ? "不限" : Self.bytes($0)).tag($0) }
                }
                note("修改立即清理超限旧历史，无法撤销。容量超限会清至上限一半。敏感内容过滤始终开启。")
                Button("重新按当前规则清理") { model.setRetention() }
            }
            card {
                Text("当前用量").font(BloomTypography.font(12, role: .label))
                if let usage = model.usage {
                    Text("\(usage.count) 条历史 · 内容用量 \(Self.bytes(usage.contentBytes))")
                    note("数据库与图片磁盘占用 \(Self.bytes(usage.diskBytes))；数据库也包含灵感，不等于剪贴板容量计数。")
                } else { note("正在读取用量…") }
                HStack {
                    Button("刷新") { Task { await model.refreshUsage() } }
                    Button("清空历史记录") { model.prepareClearHistory() }
                }
                Button("重试残留图片清理") { model.retryCleanup() }
            }
        }
    }

    private var storage: some View {
        card {
            if BloomInstall.isPreview {
                Text("独立体验空间").font(.system(size: 13, weight: .medium))
                note("体验数据保存在本机专用目录。为保护正式版资料，体验版不提供迁移或重新定位。")
            } else {
            Text("更改保存位置").font(BloomTypography.font(12, role: .label))
            note("在所选文件夹下创建独立的 JotBloom 目录，复制并校验已有记录和图片后切换。旧目录保留迁移前副本，新内容只写入新位置。")
            if let usage = model.usage { note("当前数据库与图片约 \(Self.bytes(usage.diskBytes))，另含已有升级备份。迁移前会再次检查目标空间。") }
            Button("选择新位置并迁移…") { selectDirectory() }
            note("不合并已有库，不支持网络卷或云同步。迁移期间暂停写入，完成后自动恢复。")
            note("镜子录像单独保存在这台 Mac 上，不随资料库迁移。可在「镜子 → 历史」中查看或导出。")
            }
        }
    }

    private var ai: some View {
        VStack(alignment: .leading, spacing: 16) {
            modelCard(.main)
            if BloomInstall.isPreview {
                note("体验版只在本次运行中使用你填写的密钥，不读取正式版密钥。")
            }
            card {
                Toggle("辅助模型复用主模型地址与密钥", isOn: Binding(get: { model.value.auxiliaryUsesMain }, set: model.setAuxiliaryUsesMain)).toggleStyle(BloomToggleStyle())
                note("辅助模型用于提示词标题、灵感标题与分类；模型名留空时，整套使用主模型。对话与对话整理使用主模型。")
            }
            modelCard(.auxiliary)
            card {
                Text("哪些内容会发送给模型").font(BloomTypography.font(12, role: .label))
                note("测试连接：仅固定测试短句，不发送你的记录。")
                note("提示词标题：新保存的提示词会发送正文前 2000 字符；失败保留本地标题，后台不弹授权框。")
                note("灵感 AI 整理：默认关闭。开启后，仅处理之后新保存的灵感，发送原文前 2000 字符；不会自动扫描上传历史。详情中的“AI 整理”是你主动对该条重试。")
                note("助手：主动发送时传递消息与必要上下文。整理成灵感：仅发送当前会话选取的已完成轮次，生成预览，确认后才保存。")
                note("不填 Key 也能使用本地记录、提示词、剪贴板和搜索。以上 AI 请求可能按服务商规则计费。")
            }
            if !BloomInstall.isPreview {
                note("打开本页不读取密钥。测试、对话和后台任务不自动弹系统密码框；访问异常时请查看对应模型的密钥访问帮助。辅助模型独立配置时，请也测试辅助模型。更改主模型配置或密钥会停止当前回复并保留已收到的内容。")
                note("密钥仅在系统钥匙串持久保存；会话内存副本不写入文件，退出后不保留。连接测试和助手能力自检使用内置样例，按所选模型服务的规则计费。")
            }
        }
    }
    private func modelCard(_ slot: ModelSlot) -> some View {
        card {
            let hasKey = slot == .main || !model.value.auxiliaryUsesMain
            HStack {
                Text(slot == .main ? "主模型" : "辅助模型").font(BloomTypography.font(14, role: .label))
                if studio {
                    Spacer(minLength: 8)
                    StudioGlyph("lock.fill", 10).foregroundStyle(BloomTheme.muted)
                    note(BloomInstall.isPreview ? "体验版密钥仅本次有效 · 切出后可续填 10 分钟" : "已暂停剪贴板记录 · 切出后可续填 10 分钟")
                }
            }
            if studio {
                StudioModelFields(model: model, slot: slot, hasKey: hasKey, readPaste: readPaste)
            } else {
                if hasKey {
                    field("接口地址（包含服务所需的 /v1 前缀）", text: slot == .main ? $model.mainURL : $model.auxiliaryURL)
                }
                field("模型名称", text: slot == .main ? $model.mainModel : $model.auxiliaryModel)
                if hasKey {
                    HStack { Text("API Key"); Spacer(); note(model.keyDisplayStatus(slot)) }
                    SecureField("输入新密钥以替换，留空保留原密钥", text: keyBinding(slot))
                        .textFieldStyle(.plain).padding(10).background(BloomTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                        .onSubmit { model.saveKey(slot) }.accessibilityLabel("\(slot == .main ? "主" : "辅助")模型新 API Key")
                }
            }
            if hasKey {
                if let server = model.changedServer(slot) {
                    VStack(alignment: .leading, spacing: 6) {
                        note("即将切换到 \(server)。保存新密钥后生效，原密钥不会自动发送。")
                        HStack {
                            Button("还原配置") { model.restoreProvider(slot) }
                            if !model.pendingKeys.contains(slot) {
                                Button("沿用原密钥") { model.reuseKey(slot, for: server) }
                            }
                        }.disabled(model.readingCredential || !model.testing.isEmpty)
                    }
                }
                HStack {
                    if studio {
                        note(model.keyDisplayStatus(slot))
                        Spacer(minLength: 8)
                    }
                    Button("保存密钥") { model.saveKey(slot) }.disabled((model.keyInputs[slot] ?? "").isEmpty || model.readingCredential || !model.testing.isEmpty)
                    Button("移除密钥") { removingKey = slot; confirmingKeyRemoval = true }.disabled(model.readingCredential || !model.testing.isEmpty)
                }
            }
            let effective = model.previewConfiguration(for: slot)
            if !BloomInstall.isPreview { credentialRecoveryHelp(slot, credentialSlot: effective.credentialSlot) }
            note("测试目标：\(effective.configuration.baseURL.isEmpty ? "尚未配置" : effective.configuration.baseURL)\n凭证来源：\(effective.credentialSlot == .main ? "主模型" : "辅助模型")")
            HStack {
                Button(model.pendingKeys.contains(effective.credentialSlot) ? "测试新密钥" : "测试连接") { model.testConnection(slot) }.disabled(model.readingCredential || !model.testing.isEmpty)
                Button("检查助手能力") { model.testConnection(slot, checkCapability: true) }
                    .disabled(model.readingCredential || !model.testing.isEmpty)
                if model.testing.contains(slot) { Button("取消") { model.cancelTests() } }
            }
            note("能力自检会向此模型发送 10 个固定样例，可能产生少量模型费用。")
            if let result = model.connectionStatus[slot] { note(result) }
            if model.credentialHelp.contains(slot), !BloomInstall.isPreview {
                note("本次未能读取密钥，没有发送测试请求。未配置时请填写 API Key；已有旧密钥时请展开“密钥访问帮助”，原密钥不会自动删除。")
            }
        }
    }
    private func keyBinding(_ slot: ModelSlot) -> Binding<String> {
        Binding(get: { model.keyInputs[slot] ?? "" }, set: { model.keyInputs[slot] = $0; model.configurationEdited() })
    }
    private func credentialRecoveryHelp(_ slot: ModelSlot, credentialSlot: ModelSlot) -> some View {
            DisclosureGroup("密钥访问帮助（\(credentialSlot == .main ? "主模型" : "辅助模型")）") {
                VStack(alignment: .leading, spacing: 10) {
                    note("旧开发版条目可能需要重新授权。下面的按钮仅修复密钥访问，可能出现系统密码框；不会测试接口或自动重发消息。系统钥匙串被锁定时，请先在系统中解锁。")
                    Button("重新授权旧密钥…") { model.recoverKeyAccess(slot) }
                        .disabled(model.readingCredential || !model.testing.isEmpty)
                        .help("仅用户主动点击才申请旧钥匙串授权；不修改 Key，不发送模型请求")
                    note("更新后系统可能要求重新授权。请不要为消除提示而删除正在使用的密钥。")
                }.padding(.top, 8)
            }
    }
    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).foregroundStyle(BloomTheme.muted)
            TextField(title, text: Binding(get: { text.wrappedValue }, set: { text.wrappedValue = $0; model.configurationEdited() }), onEditingChanged: { editing in if !editing { model.commitOnBlur() } })
                .onSubmit { _ = model.commitModelEdits() }
                .textFieldStyle(.plain).padding(10).background(studio ? StudioPalette.page : BloomTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel(title)
        }
    }
    static func makeDirectoryPicker() -> NSOpenPanel {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false; picker.canChooseDirectories = true; picker.allowsMultipleSelection = false
        picker.canCreateDirectories = true
        picker.prompt = "选择位置"; picker.message = "将在此创建 JotBloom 子目录并迁移数据，现有非空目标不会被覆盖。"
        picker.level = .modalPanel
        return picker
    }
    private func selectDirectory() {
        guard model.beginDirectorySelection() else { return }
        let picker = Self.makeDirectoryPicker()
        NSApp.activate(ignoringOtherApps: true)
        picker.begin { result in
            Task { @MainActor in
                guard result == .OK, let parent = picker.url else { model.endDirectorySelection(); return }
                let confirmation = NSAlert()
                confirmation.messageText = "迁移至此位置？"
                confirmation.informativeText = parent.appendingPathComponent("JotBloom").path + "\n复制并校验后切换，旧位置保留迁移前副本。后续新内容只写入新位置。"
                confirmation.addButton(withTitle: "开始迁移")
                confirmation.addButton(withTitle: "取消")
                let confirmed = confirmation.runModal() == .alertFirstButtonReturn
                model.endDirectorySelection()
                guard confirmed else { return }
                model.migrate(to: parent)
            }
        }
    }
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content).frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).modifier(BloomSurface(color: BloomTheme.well))
    }
    private func note(_ text: String) -> some View {
        Text(text).font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted).fixedSize(horizontal: false, vertical: true)
    }
    private static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .decimal) }
}

/// Keep all three fields in the compact panel. The clipboard is read only
/// by a deliberate press, never by hover, validation or a SwiftUI refresh.
private struct StudioModelFields: View {
    @ObservedObject var model: SettingsViewModel
    let slot: ModelSlot
    let hasKey: Bool
    let readPaste: () -> String?
    private enum Field: String { case address = "接口地址", name = "模型名称", key = "API Key" }
    @FocusState private var focus: Field?
    @State private var receipt: Field?
    @State private var receiptID = UUID()
    @State private var pasteError: String?
    private var prefix: String { slot == .main ? "主模型" : "辅助模型" }

    var body: some View {
        VStack(spacing: 0) {
            if hasKey {
                row(.address, "https://…/v1", slot == .main ? $model.mainURL : $model.auxiliaryURL)
                Divider().padding(.horizontal, 12)
            }
            row(.name, slot == .main ? "填写服务商提供的模型 ID" : "留空使用主模型", slot == .main ? $model.mainModel : $model.auxiliaryModel)
            if hasKey {
                Divider().padding(.horizontal, 12)
                row(.key, "输入新密钥，留空沿用原密钥", Binding(get: { model.keyInputs[slot] ?? "" },
                                                          set: { model.keyInputs[slot] = $0 }))
            }
        }
        .background(StudioPalette.page, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .task(id: receiptID) {
            guard receipt != nil || pasteError != nil else { return }
            try? await Task.sleep(for: .seconds(pasteError == nil ? 1.3 : 3))
            if !Task.isCancelled { receipt = nil; pasteError = nil }
        }
        if let pasteError {
            Text(pasteError).font(.system(size: 11.5)).foregroundStyle(StudioPalette.attention)
        }
    }

    private func row(_ field: Field, _ prompt: String, _ value: Binding<String>) -> some View {
        let binding = Binding(get: { value.wrappedValue }, set: {
            value.wrappedValue = $0
            receipt = nil
            pasteError = nil
            model.configurationEdited()
        })
        let label = prefix + field.rawValue
        return HStack(spacing: 8) {
            Text(field.rawValue).font(.system(size: 12, weight: .medium))
                .foregroundStyle(focus == field ? StudioPalette.signal : StudioPalette.secondary)
                .frame(width: 62, alignment: .leading)
            Group {
                if field == .key {
                    SecureField(prompt, text: binding).onSubmit { model.saveKey(slot) }
                } else {
                    TextField(prompt, text: binding, onEditingChanged: { if !$0 { model.commitOnBlur() } })
                        .onSubmit { _ = model.commitModelEdits() }
                }
            }
            .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1)
            .focused($focus, equals: field)
            .accessibilityLabel(label)
            StudioTool(title: "粘贴" + label, symbol: receipt == field ? "checkmark" : "doc.on.clipboard",
                       active: receipt == field, size: 28) {
                let input = readPaste()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                receiptID = UUID()
                receipt = nil
                guard !input.isEmpty, !input.contains(where: \.isNewline), input.utf8.count <= 8192 else {
                    pasteError = "请先复制一行\(field.rawValue)。"
                    return
                }
                switch field {
                case .address:
                    guard (try? ModelEndpoint.normalize(input)) != nil else {
                        pasteError = "请复制完整的接口地址。"
                        return
                    }
                case .name:
                    guard !input.contains("://"), !input.hasPrefix("sk-"), !input.hasPrefix("Bearer ") else {
                        pasteError = "请只复制模型名称，地址和密钥有各自的输入框。"
                        return
                    }
                case .key:
                    guard !input.contains("://"), !input.contains(where: \.isWhitespace) else {
                        pasteError = "请只复制密钥，去掉空格和其他文字。"
                        return
                    }
                }
                binding.wrappedValue = input
                receipt = field
                focus = field
            }
        }
        .padding(.leading, 13).padding(.trailing, 6)
        .frame(height: 36)
    }
}

struct SettingsOperationFeedback: View {
    @Environment(\.isStudio) private var studio
    @ObservedObject var model: SettingsViewModel
    let leave: (SettingsViewModel.KeyExit) -> Void

    var body: some View {
        if !studio || model.keyExit != nil || model.feedback != nil || model.busy {
            if studio { Divider() }
            Group {
                if let destination = model.keyExit, !model.pendingKeys.isEmpty {
                    HStack(spacing: 8) {
                        Text(model.pendingKeys.count > 1 ? "有两项密钥未保存" : "新密钥还没保存")
                            .font(BloomTypography.font(12, role: .label))
                        Spacer(minLength: 2)
                        Button("继续编辑") { model.keyExit = nil }
                        Button("不保存密钥") {
                            model.discardKeyDrafts()
                            leave(destination)
                        }
                        Button("保存并离开") {
                            model.keyExit = nil
                            model.saveKeys(model.pendingKeys) { leave(destination) }
                        }.buttonStyle(BloomButtonStyle(primary: true))
                    }
                    .buttonStyle(BloomButtonStyle())
                    .disabled(model.busy || model.readingCredential || !model.testing.isEmpty)
                } else {
                    message
                }
            }
            .padding(.horizontal, studio ? 28 : 0)
            .padding(.vertical, studio ? 8 : 0)
        }
    }

    private var message: some View {
        HStack(spacing: 8) {
            if model.busy { ProgressView().controlSize(.small) }
            Text(model.feedback ?? "普通设置即时生效；文字配置在提交或失焦后校验保存。")
                .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if model.migrating { Button("取消迁移") { model.cancelMigration() }.buttonStyle(BloomButtonStyle()) }
        }.frame(minHeight: 28).accessibilityElement(children: .contain)
    }
}
