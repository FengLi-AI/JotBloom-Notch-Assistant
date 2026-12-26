import AppKit
import JotBloomCore
import SwiftUI

struct PanelSettingsView: View {
    @ObservedObject private var extensions = ApplicationExtensionHost.shared
    @ObservedObject var state: PanelViewState
    let dataDirectory: URL?
    let onBack: () -> Void
    var model: SettingsViewModel? = nil
    var assistantModel: AssistantViewModel? = nil
    @Environment(\.bloomReduceMotion) private var reduceMotion
    @State private var appearanceAnchor: NSView?
    private var sections: [(String, String, String)] {
        StudioSettingsMenu.sections(modern: state.modern, extensionTitle: extensions.module?.settingsTitle)
    }

    var body: some View {
        Group {
            if state.modern { studioSettings } else { classicSettings }
        }
        .onDisappear { if !state.settingsSuspended { model?.leaveSettings() } }
    }

    private func openSection(_ section: String) {
        StudioSettingsMenu.select(section, state: state, model: model)
    }

    private var studioSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    sectionContent
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.top, 5).padding(.bottom, 20)
            }.id(state.settingsSection)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, StudioPalette.page], startPoint: .top, endPoint: .bottom)
                        .frame(height: 17).allowsHitTesting(false)
                }
            if let model { feedback(model) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StudioPalette.page)
    }

    private var classicSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Button(action: onBack) { BloomActionLabel(title: "返回", symbol: "chevron.left") }
                    .buttonStyle(BloomButtonStyle())
                Text("设置").font(BloomTypography.font(19, role: .label))
                Spacer()
                Text("让萌生适合你的习惯").font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
            }.bloomMeasure("settingsHeader")
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 8) {
                    VStack(spacing: 4) {
                    ForEach(sections, id: \.0) { section in
                        Button {
                            openSection(section.0)
                        } label: {
                            BloomActionLabel(title: section.1, symbol: section.2)
                                .font(BloomTypography.font(12, role: .label)).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12).frame(height: 42)
                                .foregroundStyle(state.settingsSection == section.0 ? Color.white : BloomTheme.muted)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    }
                    .background(alignment: .top) {
                        BloomSelectionSurface(radius: 12).frame(height: 42)
                            .offset(y: CGFloat(sections.firstIndex(where: { $0.0 == state.settingsSection }) ?? 0) * 46)
                            .animation(reduceMotion ? nil : BloomTheme.selectionAnimation, value: state.settingsSection)
                            .bloomMeasure("settingsSelection")
                    }
                    .padding(4).background(BloomTheme.shell, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    Spacer()
                    Text("萌生 · JotBloom\n本地优先，随时记录")
                        .font(BloomTypography.font(10)).foregroundStyle(BloomTheme.muted).lineSpacing(5)
                }.frame(width: 124)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { sectionContent }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(1)
                }
            }
            if let model { feedback(model) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BloomTheme.surface)
    }

    private func feedback(_ model: SettingsViewModel) -> some View {
        SettingsOperationFeedback(model: model) { destination in
            switch destination {
            case .done: onBack()
            case .section(let section): openSection(section)
            }
        }
    }

    @ViewBuilder private var sectionContent: some View {
        switch state.settingsSection {
        case "extensions":
            if let module = extensions.module { module.settingsView }
        case "tabs":
            if state.modern {
                heading("工具顺序", "调整速记左上角「萌生」菜单的顺序。⌘1 到 ⌘6 会随之调整。")
            } else {
                heading("顶部标签", "调整两侧排列；⌘1–6 跟随位置变化。搜索和设置为固定工具按钮。")
            }
            VStack(spacing: 5) {
                ForEach(Array(state.preferences.order.enumerated()), id: \.element) { index, slot in
                    HStack(spacing: 10) {
                        Text("\(index + 1)").font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
                        BloomSymbol(state.modern ? slot.studioSymbol : slot.symbol).foregroundStyle(state.modern ? StudioPalette.signal : BloomTheme.blue).frame(width: 20)
                        Text(state.modern ? slot.studioTitle : slot.title).font(BloomTypography.font(12, role: .label))
                        if !slot.isAvailable { Text("待开放").font(BloomTypography.font(10)).foregroundStyle(BloomTheme.muted) }
                        Spacer()
                        Button { state.preferences.move(slot, by: -1) } label: { BloomSymbol("chevron.up") }
                            .disabled(index == 0).help("前移\(slot.title)").accessibilityLabel("前移\(slot.title)")
                        Button { state.preferences.move(slot, by: 1) } label: { BloomSymbol("chevron.down") }
                            .disabled(index == 5).help("后移\(slot.title)").accessibilityLabel("后移\(slot.title)")
                    }.buttonStyle(BloomButtonStyle()).padding(9).modifier(BloomSurface(color: BloomTheme.well, radius: 14))
                }
            }
            defaultPicker
            Text("修改即时生效并保存；默认标签在下次呼出时生效。")
                .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
        case "clipboard":
            heading("剪贴板", state.modern ? "选择要保留的内容和来源。" : "现有剪贴板采集规则保持不变。本页不读取或展示剪贴板内容。")
            if let model { SettingsControls(model: model, section: "clipboard") } else {
            pending("剪贴板监听", "当前正式功能仍在监听；暂停开关将在第六阶段接入。", symbol: "doc.on.clipboard")
            pending("采集与保留规则", "来源排除、保留上限等偏好将在后续阶段提供。", symbol: "line.3.horizontal.decrease.circle")
            }
        case "storage":
            heading("存储与隐私", "你的灵感与剪贴板历史保存在本机。")
            VStack(alignment: .leading, spacing: 10) {
                BloomActionLabel(title: "当前保存位置", symbol: "externaldrive").font(BloomTypography.font(13, role: .label))
                Text(model?.dataDirectory.path ?? dataDirectory?.path ?? "由应用的数据目录解析器管理")
                    .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted).textSelection(.enabled)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).modifier(BloomSurface(color: BloomTheme.well))
            if let model { SettingsControls(model: model, section: "storage") } else {
                pending("更改保存位置", "尚未接入迁移服务。", symbol: "folder")
            }
        case "about":
            AboutSettingsView()
        case "systemPrompt":
            heading("系统提示词", state.modern ? "调整助手的回答方式。保存后仅对新会话生效。" : "调整 助手方式。保存后仅新会话生效，已有会话保持原设置。")
            if let model { SystemPromptEditor(model: model) }
        case "assistant":
            if state.modern { heading("助手", "管理记忆、联网搜索和本机任务的执行方式。") }
            if let assistantModel {
                MemorySettingsButton(memory: assistantModel.coordinator.memory,interaction: assistantModel.onSystemInteraction)
                AssistantSearchSettingsView(coordinator: assistantModel.coordinator,
                                            settings: assistantModel.coordinator.agentSettings,
                                            interaction: assistantModel.onSystemInteraction,
                                            onKeyEditing: { state.editingSearchKey = $0 })
                AssistantAgentSettingsView(coordinator: assistantModel.coordinator, settings: assistantModel.coordinator.agentSettings, onSystemInteraction: assistantModel.onSystemInteraction)
            }
        case "ai":
            if !state.modern {
                heading("AI 接口", "配置期间暂停剪贴板记录，切出后 10 分钟内可回来继续填写。")
            }
            if let model { SettingsControls(model: model, section: "ai", readPaste: state.pasteTextOnDemand) } else {
            pending("服务地址与模型", "API 地址、模型选择和连接检查将在第六阶段接入。", symbol: "network")
            pending("API Key", "密钥将使用 macOS 钥匙串保存。本版不接收、不存储密钥。", symbol: "key")
            }
            if let model {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("灵感 AI 标题与分类", isOn: Binding(get: { model.value.inspirationAIEnabled }, set: model.setInspirationAI))
                        .toggleStyle(BloomToggleStyle())
                    Text("开启后，新保存灵感的前 2000 字符发送给辅助模型（未单独配置时使用主模型），可能产生费用。不会自动处理历史记录；可随时关闭。本地原文始终完整保存。")
                        .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
                }.padding(16).modifier(BloomSurface(color: BloomTheme.well))
            }
        default:
            if state.modern {
                studioGeneral
            } else {
                heading("通用", "少一点打扰，多一点顺手。")
                editionSetting
                appearanceSetting
            VStack(alignment: .leading, spacing: 8) {
                Text("快捷操作").font(BloomTypography.font(13, role: .label))
                Text("\(model?.value.shortcut.label ?? "⌥Space")  呼出 / 收起\n⌘↓ / ⌘↑  展开 / 收回\n⌘F  搜索    ⌘,  设置    ⌘Q  退出\nEsc  先退出设置或详情，再收起面板")
                    .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted).lineSpacing(7)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).modifier(BloomSurface(color: BloomTheme.well))
            defaultPicker
            Toggle(isOn: $state.preferences.reduceMotion) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("减少动态效果").font(BloomTypography.font(13, role: .label))
                    Text("关闭尺寸与展开动效；同时遵循系统辅助功能设置。")
                        .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
                }
            }.toggleStyle(BloomToggleStyle()).frame(maxWidth: .infinity, alignment: .leading)
                .padding(16).modifier(BloomSurface(color: BloomTheme.well))
            }
            if let model { SettingsControls(model: model, section: "general") } else {
                pending("开机自动启动", "尚未接入系统登录项。", symbol: "power")
            }

        }
    }

    private var studioGeneral: some View {
        Group {
            VStack(spacing: 0) {
                setting("界面版本", note: BloomInstall.isPreview ? "体验资料与正式版分开保存" : "切换后保留现有内容和设置") {
                    HStack(spacing: 3) {
                        ForEach([PanelEdition.modern, .classic], id: \.self) { edition in
                            let selected = state.preferences.edition == edition
                            Button { state.preferences.edition = edition } label: {
                                HStack(spacing: 6) {
                                    StudioGlyph(edition == .modern ? "capsule.fill" : "rectangle.topthird.inset.filled", 12)
                                    Text(edition == .modern ? "新版" : "经典版")
                                        .font(.system(size: 13, weight: .medium))
                                }
                                .foregroundStyle(selected ? StudioPalette.text : StudioPalette.secondary)
                                .frame(width: 79, height: 30)
                                .background(selected ? StudioPalette.raised : .clear, in: Capsule())
                            }.buttonStyle(StudioPress(radius: 15))
                                .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }.padding(3).background(StudioPalette.page, in: Capsule())
                        .accessibilityLabel("界面版本")
                }
                Divider()
                setting("颜色模式") { studioAppearance }
                if state.preferences.usesDaylight {
                    HStack(spacing: 8) {
                        Text("按本地时间切换").font(.system(size: 12)).foregroundStyle(StudioPalette.secondary)
                        Spacer(minLength: 4)
                        daylightPicker(morning: true)
                        daylightPicker(morning: false)
                    }
                    .padding(.bottom, 10)
                }
                Divider()
                setting("展开位置", note: placementNote) {
                    Menu {
                        ForEach([PanelPlacement.automatic, .belowIsland, .floating], id: \.self) { value in
                            Button { state.preferences.placement = value } label: {
                                Label(placement(value), systemImage: value == state.preferences.placement ? "checkmark" : "display")
                            }
                        }
                    } label: {
                        StudioFilterLabel(title: placement(state.preferences.placement), symbol: "display")
                    }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 14))
                        .accessibilityLabel("展开位置")
                }
                Divider()
                setting("默认打开") {
                    Menu {
                        ForEach((state.preferences.order + [.globalSearch]).filter(\.isAvailable), id: \.self) { slot in
                            Button { state.preferences.defaultSlot = slot } label: {
                                Label(slot.studioTitle, systemImage: slot == state.preferences.defaultSlot ? "checkmark" : slot.studioSymbol)
                            }
                        }
                    } label: {
                        StudioFilterLabel(title: state.preferences.defaultSlot.studioTitle,
                                          symbol: state.preferences.defaultSlot.studioSymbol)
                    }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 14))
                }
                Divider()
                pullShortcuts
                Divider()
                setting("减少动态效果", note: "也会跟随系统的辅助功能设置") {
                    Toggle("减少动态效果", isOn: $state.preferences.reduceMotion).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 3)
            .background(StudioPalette.well, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            DisclosureGroup("快捷操作") { shortcuts }
                .font(.system(size: 13, weight: .medium)).padding(.horizontal, 8)
        }
    }

    private var pullShortcuts: some View {
        let choices = state.preferences.pullSlots
        let home = state.preferences.defaultSlot
        let positions = ["左侧", "中间", "右侧"]
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("按住下滑").font(.system(size: 13.5, weight: .medium))
                Spacer(minLength: 2)
                if state.preferences.customPullSlots == nil {
                    Text("自动避开首页").foregroundStyle(StudioPalette.secondary)
                } else {
                    Button { state.preferences.resetPullSlots() } label: {
                        Text("恢复自动").padding(.horizontal, 5).frame(height: 22)
                    }.buttonStyle(StudioPress(radius: 8)).foregroundStyle(StudioPalette.signal)
                }
            }.font(.system(size: 12)).frame(height: 22)
            HStack(spacing: 5) {
                ForEach(choices.indices, id: \.self) { index in
                    let selected = choices[index]
                    Menu {
                        ForEach((state.preferences.order + [.globalSearch]).filter { $0.isAvailable && $0 != home }, id: \.self) { slot in
                            Button { state.preferences.setPullSlot(slot, at: index) } label: {
                                Label(slot.studioTitle, systemImage: slot == selected ? "checkmark" : slot.studioSymbol)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            StudioGlyph(selected.studioSymbol, 13).foregroundStyle(StudioPalette.signal)
                            Text(selected.studioTitle).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            StudioGlyph("chevron.down", 9, weight: .semibold).foregroundStyle(StudioPalette.tertiary)
                        }
                        .frame(maxWidth: .infinity).frame(height: 33)
                        .background(StudioPalette.raised, in: Capsule())
                    }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 17))
                    .accessibilityLabel(positions[index] + "快捷入口，" + selected.studioTitle)
                    .help("修改" + positions[index] + "入口，选中已有工具会交换位置")
                }
            }
        }.padding(.top, 9).padding(.bottom, 13)
    }

    private func setting<Control: View>(_ title: String, note: String? = nil, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .medium))
                if let note {
                    Text(note).font(.system(size: 11.5)).foregroundStyle(StudioPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 1)
            control().fixedSize()
        }
        .padding(.vertical, 4).frame(minHeight: 51)
    }

    private func placement(_ value: PanelPlacement) -> String {
        switch value {
        case .automatic: return "自动适配屏幕"
        case .belowIsland: return "灵动岛下方"
        case .floating: return "可移动浮窗"
        }
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 22) {
                VStack(spacing: 10) {
                    shortcut("呼出或收起", model?.value.shortcut.label ?? "⌥Space")
                    shortcut("展开或收回", "⌘↓  ⌘↑")
                    shortcut("切换工具", "⌘1 – 6")
                    shortcut("暂时停靠", "⌘M")
                }
                Divider()
                VStack(spacing: 10) {
                    shortcut("搜索与跳转", "⌘K  ⌘F")
                    shortcut("设置", "⌘,")
                    shortcut("返回或收起", "Esc")
                    shortcut("退出萌生", "⌘Q")
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).modifier(BloomSurface(color: BloomTheme.well))
    }

    private func shortcut(_ name: String, _ keys: String) -> some View {
        HStack {
            Text(name).font(.system(size: 12)).foregroundStyle(StudioPalette.secondary)
            Spacer(minLength: 4)
            StudioKeycap(text: keys)
        }
    }

    private var editionSetting: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("界面版本").font(.system(size: 13, weight: .medium))
                    Text(BloomInstall.isPreview ? "仅切换体验版内的界面" : "共用资料、草稿和快捷键")
                        .font(.system(size: 11)).foregroundStyle(BloomTheme.muted)
                }
                Spacer(minLength: 2)
                if state.modern {
                    HStack(spacing: 4) {
                        StudioSegment(title: "新版", symbol: "rectangle.leadinghalf.inset.filled",
                                      selected: true) { }
                        StudioSegment(title: "经典版", symbol: "rectangle.topthird.inset.filled",
                                      selected: false) { state.preferences.edition = .classic }
                    }.accessibilityElement(children: .contain).accessibilityLabel("界面版本")
                } else {
                    Picker("界面版本", selection: $state.preferences.edition) {
                        Text("新版").tag(PanelEdition.modern)
                        Text("经典版").tag(PanelEdition.classic)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 164)
                }
            }
            if state.modern {
                Divider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("展开位置").font(.system(size: 13, weight: .medium))
                        Text(placementNote).font(.system(size: 11.5))
                            .foregroundStyle(StudioPalette.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Picker("展开位置", selection: $state.preferences.placement) {
                        Text("自动适配屏幕").tag(PanelPlacement.automatic)
                        Text("灵动岛下方").tag(PanelPlacement.belowIsland)
                        Text("可移动浮窗").tag(PanelPlacement.floating)
                    }.labelsHidden().frame(width: 164)
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BloomSurface(color: BloomTheme.well))
    }

    private var placementNote: String {
        switch state.anchor {
        case .notch: return "从刘海展开，保留两侧操作区。"
        case .island:
            if state.usesCamera {
                return "点按胶囊打开萌生，下拉选工具。选「灵动岛下方」保留系统手势。"
            }
            return "让出系统区域，用快捷键或菜单栏唤起。"
        case .floating: return "拖动顶部短线可移动，双击复位。"
        }
    }

    private var appearanceSetting: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(state.modern ? "颜色模式" : "界面外观").font(BloomTypography.font(13, role: .label))
                Text("立即切换，自动记住你的选择").font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
            }
            Spacer(minLength: 0)
            appearanceControl

        }.padding(16).modifier(BloomSurface(color: BloomTheme.well))
    }

    private var studioAppearance: some View {
        let modes: [PanelAppearance?] = [.dark, .light, nil]
        let current: PanelAppearance? = state.preferences.usesDaylight ? nil : state.preferences.appearance
        return HStack(spacing: 0) {
            ForEach(modes, id: \.self) { mode in
                Button {
                    if let mode { state.preferences.appearance = mode }
                    else { state.preferences.usesDaylight = true }
                } label: {
                    HStack(spacing: 5) {
                        StudioGlyph(mode == nil ? "sun.horizon" : mode == .dark ? "moon" : "sun.max", 12)
                        Text(mode == nil ? "日出日落" : mode == .dark ? "深色" : "浅色")
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(mode == current ? StudioPalette.text : StudioPalette.secondary)
                    .frame(width: mode == nil ? 91 : 68, height: 30)
                }.buttonStyle(StudioPress(radius: 15))
                    .accessibilityAddTraits(mode == current ? .isSelected : [])
                    .help(mode == nil ? "按设定的本地时间切换，不使用定位" : mode == .dark ? "一直使用深色" : "一直使用浅色")
            }
        }
        .background(alignment: .leading) {
            Capsule().fill(StudioPalette.raised).frame(width: current == nil ? 91 : 68, height: 30)
                .offset(x: CGFloat(modes.firstIndex(of: current) ?? 0) * 68)
                .animation(reduceMotion ? nil : StudioPalette.motion, value: current)
        }
        .padding(3).background(StudioPalette.page, in: Capsule())
        .accessibilityLabel("颜色模式")
    }

    private func daylightPicker(morning: Bool) -> some View {
        let schedule = state.preferences.daylight
        let selected = morning ? schedule.morning : schedule.evening
        let label = morning ? "切换为浅色" : "切换为深色"
        return Menu {
            ForEach(morning ? 0..<12 : 12..<24, id: \.self) { hour in
                Button {
                    state.preferences.daylight = PanelDaylight(morning: morning ? hour : schedule.morning,
                                                             evening: morning ? schedule.evening : hour)
                } label: {
                    let time = String(format: "%02d:00", hour)
                    if hour == selected { Label(time, systemImage: "checkmark") }
                    else { Text(time) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                StudioGlyph(morning ? "sun.max" : "moon", 12)
                Text(String(format: "%02d:00", selected)).monospacedDigit()
                StudioGlyph("chevron.down", 9)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(StudioPalette.text).padding(.horizontal, 9).frame(height: 27)
            .background(StudioPalette.page, in: Capsule())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 14))
        .fixedSize().help(label).accessibilityLabel(label).accessibilityValue(String(format: "%02d:00", selected))
    }

    private var appearanceControl: some View {
        HStack(spacing: 4) {
            ForEach(PanelAppearance.allCases, id: \.self) { appearance in
                Button {
                    guard state.preferences.appearance != appearance else { return }
                    if let anchor = appearanceAnchor, let action = state.onChangeAppearance {
                        action(appearance, anchor.convert(anchor.bounds, to: nil))
                    } else { state.preferences.appearance = appearance }
                } label: {
                    BloomActionLabel(title: appearance == .dark ? "深色" : "浅色", symbol: appearance == .dark ? "moon" : "sun.max")
                        .font(BloomTypography.font(12, role: .label))
                        .foregroundStyle(state.preferences.appearance == appearance ? (state.modern ? StudioPalette.text : Color.white) : (state.modern ? StudioPalette.secondary : BloomTheme.muted))
                        .frame(width: 78, height: state.modern ? 30 : 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(state.preferences.appearance == appearance ? .isSelected : [])
                .accessibilityValue(state.preferences.appearance == appearance ? "当前外观" : "")
            }
        }
        .background(alignment: .leading) {
            Group {
                if state.modern { StudioPalette.raised } else { BloomAccent(moving: true) }
            }.frame(width: 78, height: state.modern ? 30 : 34)
                .clipShape(RoundedRectangle(cornerRadius: state.modern ? 15 : 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BloomTheme.buttonEdge, lineWidth: state.modern ? 0 : BloomTheme.buttonStroke))
                .offset(x: state.preferences.appearance == .light ? 82 : 0)
                .animation(reduceMotion ? nil : BloomTheme.selectionAnimation, value: state.preferences.appearance)
        }
        .background(BloomAppearanceAnchor { view in if appearanceAnchor !== view { appearanceAnchor = view } })
        .bloomMeasure("appearanceControl")
        .padding(state.modern ? 3 : 4).background(state.modern ? StudioPalette.page : BloomTheme.shell, in: RoundedRectangle(cornerRadius: state.modern ? 18 : 16))
    }

    private var defaultPicker: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(state.modern ? "默认打开" : "打开时的默认标签").font(BloomTypography.font(13, role: .label))
            Spacer(minLength: 0)
            Picker("打开时的默认标签", selection: $state.preferences.defaultSlot) {
                ForEach((state.preferences.order + [.globalSearch]).filter(\.isAvailable), id: \.self) { slot in
                    Text(state.modern ? slot.studioTitle : slot.title).tag(slot)
                }
            }.labelsHidden().font(BloomTypography.font(12, role: .label)).frame(width: 130).offset(y: -2)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).modifier(BloomSurface(color: BloomTheme.well))
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.modern { Text(title).font(BloomTypography.font(20, role: .label)) }
            Text(subtitle).font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 4)
    }

    private func pending(_ title: String, _ subtitle: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BloomActionLabel(title: title, symbol: symbol).font(BloomTypography.font(13, role: .label))
                Spacer()
                Text("待接入").font(BloomTypography.font(10)).foregroundStyle(BloomTheme.muted)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(BloomTheme.raised, in: Capsule())
            }
            Text(subtitle).font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).modifier(BloomSurface(color: BloomTheme.well))
    }
}

private struct BloomAppearanceAnchor: NSViewRepresentable {
    var resolve: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        DispatchQueue.main.async { resolve(view) }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    private final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The camera's left wing doubles as the entire settings navigator.
struct StudioSettingsMenu: View {
    @ObservedObject var state: PanelViewState
    @ObservedObject private var extensions = ApplicationExtensionHost.shared
    let model: SettingsViewModel?

    static func sections(modern: Bool, extensionTitle: String?) -> [(String, String, String)] {
        var items = [("general", "通用", "slider.horizontal.3"),
                            ("tabs", modern ? "工具顺序" : "顶部标签", "rectangle.3.group"),
                            ("clipboard", "剪贴板", "doc.on.clipboard"),
                            ("storage", "存储与隐私", "externaldrive"),
                            ("ai", "AI 接口", "sparkles"),
                            ("assistant", "助手", "checklist"),
                            ("systemPrompt", "系统提示词", "text.bubble"),
                            ("about", "关于", "info.circle")]
        if let extensionTitle {
            items.insert(("extensions", modern ? "提醒与联动" : extensionTitle, modern ? "bell" : "sparkles"), at: 1)
        }
        return items
    }

    private var items: [(String, String, String)] {
        Self.sections(modern: true, extensionTitle: extensions.module?.settingsTitle)
    }

    static func select(_ section: String, state: PanelViewState, model: SettingsViewModel?) {
        guard model?.maintaining != true, state.settingsSection != section else { return }
        guard model?.allowLeavingPrompt() != false else { return }
        if state.settingsSection == "ai" {
            guard model?.allowLeavingKeys(.section(section)) != false,
                  model?.commitModelEdits() != false else { return }
            model?.leaveSettings()
        }
        model?.recordingShortcut = false
        state.settingsSection = section
    }

    var body: some View {
        let item = items.first(where: { $0.0 == state.settingsSection }) ?? items[0]
        Menu {
            ForEach(items, id: \.0) { entry in
                if entry.0 == "ai" || entry.0 == "about" { Divider() }
                Button { Self.select(entry.0, state: state, model: model) } label: {
                    Label(entry.1, systemImage: entry.0 == item.0 ? "checkmark" : entry.2)
                }
            }
        } label: {
            HStack(spacing: 7) {
                StudioGlyph("gearshape", 15).foregroundStyle(StudioPalette.secondary)
                Text(item.0 == "general" ? "通用设置" : item.1).font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                StudioGlyph("chevron.down", 10, weight: .semibold).foregroundStyle(StudioPalette.secondary)
            }
            .foregroundStyle(StudioPalette.text)
            .padding(.horizontal, 10).frame(height: 33)
        }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 16))
            .help("切换设置分类").accessibilityLabel("设置分类，当前为" + item.1)
    }
}
