import AppKit
import JotBloomCore
import SwiftUI

struct PromptLibraryView: View {
    @ObservedObject var model: PromptLibraryViewModel
    @Environment(\.bloomLibraryResize) private var resize
    @Environment(\.bloomExpanded) private var expanded
    @Environment(\.bloomReduceMotion) private var reduceMotion
    @Environment(\.isStudio) private var studio
    @State private var listFocused = false
    @State private var hoveredPromptID: Int64?
    @StateObject private var libraryDrag = BloomLibraryDrag()
    @FocusState private var titleFocused: Bool
    @FocusState private var detailFocused: Bool
    @State private var editingTitle = false
    var body: some View {
        Group {
            if model.isEditorOpen {
                if studio { studioEditor } else { editor }
            } else { list }
        }
            .onPreferenceChange(BloomLibraryFrames.self) { libraryDrag.measured($0) }
            .onDisappear { libraryDrag.reset() }
    }
    private var studioTitle: Binding<String> {
        Binding(
            get: { model.detailUsesAutomaticTitle && !editingTitle ? "" : model.detailTitle },
            set: { value in editingTitle = true; model.detailTitle = value }
        )
    }

    private var studioEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                StudioGlyph("text.quote", 17, weight: .semibold).foregroundStyle(StudioPalette.signal)
                TextField("添加标题", text: studioTitle)
                    .textFieldStyle(.plain).font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
                    .accessibilityLabel("提示词标题，留空使用首行")
                    .help("选填，默认使用正文首行")
                    .disabled(model.busy)
                    .onSubmit { detailFocused = true }
                if !model.creating {
                    StudioTool(title: "另存为副本，保留原文", symbol: "doc.badge.plus") { saveDetail(asNew: true) }
                        .disabled(model.busy || model.detailContent.isEmpty)
                }
                StudioTool(title: "复制正文", symbol: "doc.on.doc") { model.copyDetail() }
                    .disabled(model.busy || model.detailContent.isEmpty)
                Button {
                    saveDetail(asNew: false)
                } label: {
                    let ready = !model.busy && model.hasUnsavedDetail
                    Text(model.creating ? "新建" : "保存")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 60, height: 32)
                        .modifier(StudioActionSurface(shape: Capsule(), active: ready))
                }.buttonStyle(StudioPress(radius: 16))
                    .disabled(model.busy || !model.hasUnsavedDetail || model.detailContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut("s", modifiers: .command)
            }
            .padding(.leading, 5)
            Rectangle().fill(StudioPalette.hairline).frame(height: 1).padding(.horizontal, 4)
            TextEditor(text: $model.detailContent).font(.system(size: 16)).lineSpacing(5)
                .scrollContentBackground(.hidden).focused($detailFocused)
                .padding(.horizontal, 1).padding(.top, 5)
                .overlay(alignment: .topLeading) {
                    if model.detailContent.isEmpty {
                        Text("写下可以反复使用的指令…").font(.system(size: 16))
                            .foregroundStyle(StudioPalette.tertiary).padding(.leading, 8).padding(.top, 6)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("提示词正文").disabled(model.busy)
                .onAppear { detailFocused = true }
            HStack(spacing: 10) {
                let automatic = studioTitle.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let guidance = automatic ? "标题将使用正文首行" : "有未保存的修改"
                Text(model.busy ? "正在处理…" : model.feedback ??
                     (model.creating || model.hasUnsavedDetail ? guidance : "已保存"))
                    .foregroundStyle(StudioPalette.secondary).lineLimit(2)
                Spacer(minLength: 4)
                if model.hasUnsavedDetail {
                    Button(model.creating ? "放弃新建" : "放弃修改") { _ = model.returnFromDetail(discard: true) }
                        .buttonStyle(StudioPress()).foregroundStyle(StudioPalette.secondary)
                        .disabled(model.busy)
                } else if model.savedCopyID != nil {
                    Button("查看新副本") { model.viewSavedCopy() }
                        .buttonStyle(StudioPress()).foregroundStyle(StudioPalette.signal).disabled(model.busy)
                }
            }.font(.system(size: 12)).padding(.horizontal, 6).frame(minHeight: 26)
        }
        .padding(.horizontal, 17).padding(.vertical, 8)
        .onChange(of: model.detailID) { _ in editingTitle = false }
        .onDisappear { editingTitle = false }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button { _ = model.returnFromDetail() } label: { BloomActionLabel(title: "返回\(model.editorBackName)", symbol: "chevron.left") }
                    .buttonStyle(BloomButtonStyle())
                Text("编辑提示词").modifier(BloomType(size: 20, weight: .semibold))
                Spacer()
                Text(model.busy ? "正在处理…" : model.hasUnsavedDetail ? "未保存" : "已保存").font(BloomTypography.font(11)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
            }
            Text("标题").font(BloomTypography.font(12)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
            TextField("提示词标题", text: $model.detailTitle).textFieldStyle(.plain)
                .font(BloomTypography.font(15)).padding(14).modifier(BloomSurface(color: BloomTheme.well, radius: 16))
                .accessibilityLabel("提示词标题").disabled(model.busy)
            Text("正文").font(BloomTypography.font(12)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
            TextEditor(text: $model.detailContent).font(BloomTypography.font(14)).scrollContentBackground(.hidden)
                .focused($detailFocused).onAppear { detailFocused = true }
                .padding(12).modifier(BloomSurface(color: BloomTheme.well, radius: 20))
                .accessibilityLabel("提示词完整正文").disabled(model.busy)
            Text(model.feedback ?? "保存覆盖当前条目；另存会创建独立新条目。")
                .font(BloomTypography.font(11)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).lineLimit(2).frame(minHeight: 30, alignment: .leading)
            if model.savedCopyID != nil {
                Button("查看新副本") { model.viewSavedCopy() }
                    .buttonStyle(BloomButtonStyle()).disabled(model.busy)
                    .help("切到全部并定位副本；不会加入常用，未保存的修改须先处理")
            }
            HStack(spacing: 10) {
                Button("保存") { saveDetail(asNew: false) }.buttonStyle(BloomButtonStyle(primary: true)).keyboardShortcut("s", modifiers: .command)
                Button("另存为新提示词") { saveDetail(asNew: true) }.buttonStyle(BloomButtonStyle())
                Button { model.copyDetail() } label: { BloomActionLabel(title: "复制", symbol: "doc.on.doc") }.buttonStyle(BloomButtonStyle())
                    .help("复制编辑区正文，不保存、不收起面板")
                Spacer(minLength: 0)
                if model.hasUnsavedDetail {
                    Button("放弃修改") { _ = model.returnFromDetail(discard: true) }.buttonStyle(BloomButtonStyle())
                }
            }.disabled(model.busy).padding(.trailing, 32)
        }.padding(16)
    }
    private func saveDetail(asNew: Bool) {
        if let client = NSApp.keyWindow?.firstResponder as? NSTextInputClient, client.hasMarkedText() { return }
        let automatic = studio && studioTitle.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        model.saveDetail(asNew: asNew, automaticTitle: automatic)
    }
    private var list: some View {
        VStack(spacing: BloomListLayout.spacing) {
            BloomAdaptiveLibrary(kind: .prompts, expanded: expanded, sidebar: { promptSidebar }, filters: { promptFilters }) { layout in
                    Group {
                    if model.items.isEmpty && studio {
                        if model.isLoading {
                            StudioReading(label: "正在读取提示词")
                        } else if model.favoritesOnly {
                            StudioEmpty(symbol: "star", title: "还没有常用提示词",
                                        detail: "在提示词上点星标，下次在这里找到它。", button: "查看全部") { model.favoritesOnly = false }
                        } else if model.feedback != nil && model.feedback?.contains("无法读取") == true {
                            StudioEmpty(symbol: "arrow.clockwise", title: "读取失败", detail: "未能打开提示词库。",
                                        button: "重试", action: model.refresh)
                        } else {
                            StudioEmpty(symbol: "text.quote", title: "把常用的指令留在这里",
                                        detail: "随时复制，也可以在速记里直接插入。", button: "新建提示词", action: model.newPrompt)
                        }
                    } else if model.items.isEmpty {
                        VStack(spacing: 12) {
                            Text(model.isLoading ? "正在读取…" : model.favoritesOnly ? "还没有常用提示词，点列表星标加入" : "暂无内容")
                            Text(studio ? "可以把速记里的文字或剪贴板内容存为提示词" : "从灵感输入或剪贴板保存你的常用提示词").font(BloomTypography.font(11))
                            if model.favoritesOnly { Button("查看全部提示词") { model.favoritesOnly = false }.buttonStyle(BloomButtonStyle()) }
                            if model.feedback != nil { Button("重新读取") { model.refresh() }.buttonStyle(BloomButtonStyle()) }
                        }.foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            StudioScroll {
                                VStack(spacing: 12) {
                                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: layout.gap), count: layout.columns), spacing: layout.gap) {
                                        ForEach(model.items) { prompt in row(prompt, layout: layout).id(prompt.id) }
                                    }
                                    if model.hasMore { Button("加载更多") { model.loadMore() }.buttonStyle(BloomButtonStyle()).disabled(model.isLoading) }
                                }
                            }.modifier(StudioSortArea(drag: libraryDrag, order: model.items.map(\.id), reader: proxy,
                               move: { model.move($0, relativeTo: $1, after: $2) }) { id in
                                   if let prompt = model.items.first(where: { $0.id == id }) {
                                       card(prompt, layout: layout)
                                   }
                               })
                                .onAppear { if let id = model.selectedID { proxy.scrollTo(id) } }
                                .onChange(of: model.selectedID) { id in if let id { proxy.scrollTo(id) } }
                                .onChange(of: resize == nil) { settled in if settled, let id = model.selectedID { proxy.scrollTo(id) } }
                                .onChange(of: model.listRevealRequest) { _ in if let id = model.selectedID { proxy.scrollTo(id) } }
                        }
                    }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    .allowsHitTesting(!model.switchingFilter)
                    .bloomMeasure("promptViewport")
                    .onAppear { model.gridColumnCount = layout.columns }
                    .onChange(of: layout.columns) { model.gridColumnCount = $0 }
            }
            BloomListFooter(help: "←→↑↓：选择卡片 · 点击 / Enter：编辑\n复制按钮 / ⌘C：复制正文并保留面板\n星标：加入常用 · ⌘Delete：删除\n按住卡片底部拖动柄排序，右键可上移 / 下移") {
                Text(model.feedback ?? (studio ? "\(model.items.count) 条提示词" : "已加载 \(model.items.count) 条"))
                    .help(model.feedback ?? "当前列表已加载的提示词数量")
                    .bloomMeasure("promptFooterText")
                if model.canUndo { Button("撤销") { model.undoDeletion() }.buttonStyle(.plain).foregroundStyle((studio ? StudioPalette.signal : BloomTheme.blue)) }
                if model.savedCopyID != nil { Button("查看新副本") { model.viewSavedCopy() }.buttonStyle(.plain).foregroundStyle((studio ? StudioPalette.signal : BloomTheme.blue)).disabled(model.busy) }
            }
        }.padding(.horizontal, BloomListLayout.horizontalInset).padding(.vertical, studio ? 2 : BloomListLayout.verticalInset)
            .background(BloomListFocusTarget(request: model.focusRequest, isFocused: $listFocused))
            .onChange(of: titleFocused) { focused in
                if !focused, model.editingID != nil, !model.flushEdit() { titleFocused = true }
            }
    }
    private var promptSidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("提示词").font(BloomTypography.font(11, role: .label)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                .padding(.horizontal, 9).padding(.bottom, 8)
            BloomLibrarySidebarButton(title: "全部", symbol: "square.grid.2x2", active: !model.favoritesOnly) {
                libraryDrag.reset(); model.favoritesOnly = false
            }
            BloomLibrarySidebarButton(title: "常用", symbol: "star", active: model.favoritesOnly) {
                libraryDrag.reset(); model.favoritesOnly = true
            }
            Spacer(minLength: 0)
        }.padding(.top, 4).disabled(model.busy)
    }

    private var promptFilters: some View {
        HStack(spacing: 4) {
            if studio {
                StudioTool(title: model.favoritesOnly ? "显示全部提示词" : "只看常用",
                           symbol: model.favoritesOnly ? "star.fill" : "star", active: model.favoritesOnly, size: 31) {
                    libraryDrag.reset()
                    model.favoritesOnly.toggle()
                }
                StudioAdd(title: "新建", action: model.newPrompt)
            } else {
            BloomLibraryFilter(title: "全部提示词", active: !model.favoritesOnly) { libraryDrag.reset(); model.favoritesOnly = false }
            BloomLibraryFilter(title: "常用", active: model.favoritesOnly) { libraryDrag.reset(); model.favoritesOnly = true }
            Spacer(minLength: 0)
            }
        }.disabled(model.busy)
    }

    private func card(_ prompt: Prompt, layout: LibraryLayoutMetrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.editingID == prompt.id {
                TextField("提示词标题", text: $model.editedTitle)
                    .textFieldStyle(.plain).focused($titleFocused)
                    .onSubmit { if model.flushEdit() { titleFocused = false; model.requestFocus() } }
                    .onAppear { titleFocused = true }
                    .accessibilityLabel("提示词标题")
                    .padding(12).frame(maxHeight: .infinity)
            } else {
                Button { model.openEditor(prompt.id) } label: {
                    VStack(alignment: .leading, spacing: studio ? 2 : 4) {
                        if studio {
                            let title = prompt.title.trimmingCharacters(in: .whitespacesAndNewlines)
                            let content = String(prompt.content.prefix(360)).trimmingCharacters(in: .whitespacesAndNewlines)
                            let standalone = !title.isEmpty && !content.hasPrefix(title)
                            if standalone {
                                Text(title).font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(StudioPalette.text).lineLimit(1)
                            }
                            Text(content).font(.system(size: 13.5, weight: standalone ? .regular : .medium))
                                .foregroundStyle(standalone ? StudioPalette.secondary : StudioPalette.text)
                                .lineSpacing(2).lineLimit(standalone ? 1 : 2)
                                .multilineTextAlignment(.leading)
                        } else {
                        Text(prompt.title).font(BloomTypography.font(studio ? 14 : 12, role: .label))
                            .foregroundStyle(studio ? StudioPalette.text : BloomTheme.text).lineLimit((studio || layout.showsSidebar) ? 1 : layout.cardHeight >= 100 ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(String(prompt.content.prefix(300))).font(BloomTypography.font(studio ? 13 : layout.cardHeight >= 84 ? 12 : 11))
                            .foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).lineSpacing(2).lineLimit(layout.showsSidebar && layout.cardHeight >= 112 ? 3 : layout.cardHeight >= 90 ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }.padding(.horizontal, studio ? 13 : 10).padding(.top, 8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .contentShape(Rectangle())
                        .modifier(StudioHandoff(text: prompt.content, symbol: "text.quote", enabled: !model.busy))
                }.buttonStyle(BloomLibraryPressStyle()).disabled(model.busy)
            }
            HStack(spacing: 2) {
                BloomDragHandle(id: prompt.id, drag: libraryDrag) { model.move($0, relativeTo: $1, after: $2) }.disabled(model.busy)
                Text(BloomListLayout.time(prompt.createdAtUTCms))
                    .font(BloomTypography.font(10)).lineLimit(1).help(SavedTime.text(prompt.createdAtUTCms))
                Spacer(minLength: 0)
                BloomIconButton(title: "复制提示词正文", symbol: "doc.on.doc", helpText: "复制完整正文，不收起面板", size: BloomListLayout.controlSize) { model.copy(prompt.id, collapse: false) }.disabled(model.busy)
                BloomIconButton(title: prompt.isFavorite ? "取消常用" : "加入常用", symbol: prompt.isFavorite ? "star.fill" : "star", active: prompt.isFavorite, size: BloomListLayout.controlSize) { model.toggleFavorite(prompt) }
                    .accessibilityValue(prompt.isFavorite ? "已加入常用" : "未加入常用").disabled(model.busy)
                BloomRowMenu(title: "提示词的更多操作") {
                    Button("编辑提示词") { model.openEditor(prompt.id) }
                    Divider()
                    Button("删除提示词", role: .destructive) { model.delete(prompt.id) }
                }.disabled(model.busy)
            }.frame(height: 24).padding(.horizontal, 8).padding(.bottom, studio ? 3 : 5)
        }.foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).frame(height: layout.cardHeight)
            .modifier(BloomLibraryCard(selected: model.selectedID == prompt.id, hovered: hoveredPromptID == prompt.id, selectionStyle: .interaction))
            .onHover { hoveredPromptID = $0 ? prompt.id : nil }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(model.selectedID == prompt.id ? [.isSelected] : [])
            .bloomMeasure("promptCard.\(prompt.id)")
    }

    private func row(_ prompt: Prompt, layout: LibraryLayoutMetrics) -> some View {
        card(prompt, layout: layout)
            .modifier(BloomReorder(id: prompt.id, drag: libraryDrag))
            .contextMenu {
                if let index = model.items.firstIndex(where: { $0.id == prompt.id }) {
                    Button("上移") { if index > 0 { model.move(prompt.id, relativeTo: model.items[index - 1].id) } }.disabled(index == 0 || model.busy)
                    Button("下移") { if index + 1 < model.items.count { model.move(prompt.id, relativeTo: model.items[index + 1].id, after: true) } }.disabled(index + 1 == model.items.count || model.busy)
                }
            }
    }
}
