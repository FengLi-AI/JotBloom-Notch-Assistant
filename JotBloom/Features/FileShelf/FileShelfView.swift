import AppKit
import QuickLookUI
import JotBloomCore
import SwiftUI

struct FileShelfView: View {
    @ObservedObject var model: FileShelfViewModel
    @ObservedObject var drag: FileShelfDragController
    @Environment(\.bloomExpanded) private var expanded
    @Environment(\.isStudio) private var studio
    @Environment(\.bloomVisible) private var visible
    @Environment(\.bloomReduceMotion) private var reduceMotion
    private var inspection: FileShelfViewModel.Inspection? { studio && visible ? model.inspection : nil }
    @State private var selecting = false
    @State private var needsRelink: UUID?
    private var kinds: [ShelfFileKind?] { [nil] + ShelfFileKind.allCases.map(Optional.some) }
    var body: some View {
        VStack(spacing: studio ? 5 : 8) {
            if !studio {
            HStack(spacing: 8) {
                Text("中转站").font(BloomTypography.font(13, role: .label))
                if drag.hovering { Text("松手加入").font(BloomTypography.font(10)).foregroundStyle((studio ? StudioPalette.signal : BloomTheme.blue)) }
                Spacer(minLength: 0)
                timeMenu
                Button(selecting ? "完成" : "批量选择") { selecting.toggle(); if !selecting { model.selection = [] } }
                    .buttonStyle(.plain).font(BloomTypography.font(11)).foregroundStyle((studio ? StudioPalette.signal : BloomTheme.blue))
                Menu {
                    Button("添加本地文件…") { chooseFile(replacing: nil) }
                    Button("刷新原文件状态") { Task { await model.refresh() } }
                    Divider()
                    Button("清空中转站…", role: .destructive) { model.confirmingClear = true }.disabled(model.items.isEmpty)
                } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("中转站操作").accessibilityLabel("中转站操作")
            }.frame(height: 24)
            }
            BloomAdaptiveLibrary(kind: .files, expanded: expanded, sidebar: {
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(kinds, id: \.self) { kind in
                            BloomLibrarySidebarButton(title: kind?.title ?? "全部", symbol: kind?.symbol ?? "square.grid.2x2", active: model.kind == kind) { model.kind = kind }
                        }
                    }
                }.scrollIndicators(.hidden)
            }, filters: {
                if studio {
                    studioTools
                } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 3) {
                        ForEach(kinds, id: \.self) { kind in
                            BloomLibraryFilter(title: kind?.title ?? "全部", active: model.kind == kind) { model.kind = kind }
                        }
                    }
                }.scrollIndicators(.hidden)
                }
            }) { layout in
                    FileShelfGrid(model: model, drag: drag, metrics: layout, batchSelection: selecting, onChooseReplacement: { chooseFile(replacing: $0) })
                        .overlay {
                            if studio && model.visibleItems.isEmpty && model.items.isEmpty && model.ready {
                                StudioEmpty(symbol: drag.hovering ? "tray.and.arrow.down.fill" : "tray.and.arrow.down",
                                            title: drag.hovering ? "松手加入中转站" : "把文件拖到这里",
                                            detail: "只保存引用，随时拖到其他应用里使用。")
                                    .background(StudioPalette.signal.opacity(drag.hovering ? 0.085 : 0),
                                                in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                                    .allowsHitTesting(false)
                            } else if model.visibleItems.isEmpty {
                                VStack(spacing: 6) {
                                    Image(systemName: "folder.badge.plus").font(.system(size: 25, weight: .light))
                                    Text(model.ready ? (model.items.isEmpty ? "拖入文件，稍后从这里拖出使用" : "没有符合条件的文件") : "正在读取中转站…")
                                        .font(BloomTypography.font(11))
                                    if !model.items.isEmpty { Text("可切换类型或重置时间筛选").font(BloomTypography.font(10)) }
                                }.foregroundStyle(BloomTheme.muted).allowsHitTesting(false)
                            }
                        }
                        .overlay {
                            if !studio && drag.hovering {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(BloomTheme.blue.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                    .allowsHitTesting(false)
                            }
                        }
                        .opacity(inspection == nil ? 1 : 0)
                        .accessibilityHidden(inspection != nil)
                        .allowsHitTesting(inspection == nil)
                        .overlay {
                            if let inspection {
                                ShelfInspector(file: inspection.current, needsRelink: $needsRelink)
                                    .transition(reduceMotion ? .identity : .opacity)
                            }
                        }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let inspection {
                HStack(spacing: 6) {
                    StudioGlyph(inspection.current.kind.symbol, 12)
                    Text(inspection.current.name).lineLimit(1).truncationMode(.middle)
                        .help(inspection.current.name)
                    Spacer(minLength: 6)
                    let relink = needsRelink == inspection.current.id
                    Button {
                        let id = inspection.current.id
                        if relink { chooseFile(replacing: id) }
                        else if let file = model.filesForHandoff([id])?[id] {
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        } else { needsRelink = id }
                    } label: {
                        Label(relink ? "重新关联…" : "在访达中显示", systemImage: relink ? "link" : "magnifyingglass")
                            .foregroundStyle(StudioPalette.signal).fixedSize().padding(.horizontal, 6).frame(height: 24)
                    }.buttonStyle(StudioPress(radius: 7))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(StudioPalette.secondary)
                .frame(height: 24).padding(.leading, 6)
            } else if studio {
                studioStatus
            } else {
                HStack(spacing: 8) {
                    if selecting || !model.selection.isEmpty {
                        Text("已选 \(model.selection.count) 项").font(BloomTypography.font(10))
                        Button("全选") { model.selectAll() }.buttonStyle(.plain)
                        Button("移除") { Task { await model.removeSelection() } }.buttonStyle(.plain).disabled(model.selection.isEmpty)
                        if let feedback = model.feedback { Text(feedback).lineLimit(1).help(feedback) }
                    } else {
                        Text(model.feedback ?? "\(model.visibleItems.count) 项 · 只存引用，原文件不变")
                            .lineLimit(1).help(model.feedback ?? "拖动排序；拖出使用；右键可定位原文件或调整顺序")
                    }
                    if model.canUndo { Button("撤销") { Task { await model.undo() } }.buttonStyle(.plain).foregroundStyle(BloomTheme.blue) }
                    Spacer(minLength: 0)
                    if model.busy { ProgressView().controlSize(.mini) }
                }.font(BloomTypography.font(10)).foregroundStyle(BloomTheme.muted)
                    .frame(height: 24).padding(.trailing, 32)
            }
        }.padding(.horizontal, 12).padding(.vertical, studio ? 2 : 8)
            .preference(key: StudioShelfConfirmation.self, value: studio && model.confirmingClear)
            .disabled(model.busy || model.confirmingClear)
            .accessibilityHidden(model.confirmingClear)
            .overlay {
                if !studio && model.confirmingClear {
                    ZStack {
                        Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture { }
                        VStack(alignment: .leading, spacing: 16) {
                            Text("清空中转站的 \(model.items.count) 项？").font(BloomTypography.font(16, role: .label))
                            Text("将移除所有类型和日期下的引用，不会删除原文件。").font(BloomTypography.font(12))
                            HStack {
                                Spacer()
                                Button("取消") { model.confirmingClear = false }.keyboardShortcut(.cancelAction).buttonStyle(BloomButtonStyle())
                                Button("确认清空") { Task { await model.clearConfirmed() } }.keyboardShortcut(.defaultAction).buttonStyle(BloomButtonStyle(primary: true))
                            }.disabled(model.busy)
                        }.padding(20).frame(width: 330).modifier(BloomSurface(color: BloomTheme.well, radius: 16))
                    }
                }
            }
            .onChange(of: visible) { if !$0 { model.endInspection() } }
            .onChange(of: drag.hovering) { if $0 { model.endInspection() } }
            .onDisappear { model.endInspection() }
            .task { if !model.ready { await model.load() }; if !drag.active { await model.refresh() } }
    }
    private var studioStatus: some View {
        HStack(spacing: 6) {
            if model.busy { ProgressView().controlSize(.mini) }
            if drag.hovering {
                Label("松手放到这里", systemImage: "arrow.down.to.line").foregroundStyle(StudioPalette.signal)
            } else if let receipt = model.shelfReceipt {
                Text(receipt).lineLimit(1).help(model.feedback ?? receipt)
            } else if !model.visibleItems.isEmpty {
                Text("\(model.visibleItems.count) 项").monospacedDigit()
                    .help("拖出使用，双击打开，右键在访达中显示")
            }
            if model.canUndo {
                Button { Task { await model.undo() } } label: {
                    Label("撤销", systemImage: "arrow.uturn.backward")
                        .foregroundStyle(StudioPalette.signal).padding(.horizontal, 6).frame(height: 24)
                }.buttonStyle(StudioPress(radius: 7)).help("恢复移除前的文件列表")
            }
            Spacer(minLength: 0)
            if !drag.hovering && (selecting || !model.selection.isEmpty) {
                HStack(spacing: 6) {
                    Text("已选 \(model.selection.count) 项").monospacedDigit()
                    if model.selection.count < model.visibleItems.count {
                        Button { model.selectAll() } label: {
                            Text("全选").foregroundStyle(StudioPalette.signal)
                                .padding(.horizontal, 6).frame(height: 24)
                        }.buttonStyle(StudioPress(radius: 7)).help("全选 · ⌘A")
                    }
                    if !model.selection.isEmpty {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { model.inspectSelection() }
                        } label: {
                            Label("快速查看", systemImage: "eye")
                                .padding(.horizontal, 6).frame(height: 24)
                                .foregroundStyle(StudioPalette.signal)
                        }.buttonStyle(StudioPress(radius: 7)).help("快速查看 · 空格")
                    }
                    Button { Task { await model.removeSelection() } } label: {
                        Label("移出", systemImage: "minus.circle")
                            .padding(.horizontal, 6).frame(height: 24)
                            .foregroundStyle(StudioPalette.text)
                    }.buttonStyle(StudioPress(radius: 7)).disabled(model.selection.isEmpty)
                        .help("只移除文件引用，原文件保留")
                }.fixedSize()
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(StudioPalette.secondary)
        .frame(height: 24).padding(.leading, 6)
    }

    private var studioTools: some View {
        HStack(spacing: 4) {
            if let inspection {
                if inspection.files.count > 1 {
                    StudioTool(title: "上一个文件", symbol: "chevron.left", size: 28) {
                        model.stepInspection(forward: false)
                    }.disabled(inspection.index == 0)
                    Text("\(inspection.index + 1) / \(inspection.files.count)")
                        .font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1)
                        .foregroundStyle(StudioPalette.secondary)
                    StudioTool(title: "下一个文件", symbol: "chevron.right", size: 28) {
                        model.stepInspection(forward: true)
                    }.disabled(inspection.index == inspection.files.count - 1)
                }
                Button {
                    model.endInspection()
                } label: {
                    Text("完成").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 9).frame(height: 28)
                }.buttonStyle(StudioPress(radius: 14)).foregroundStyle(StudioPalette.signal)
            } else if drag.hovering {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(StudioPalette.signal).frame(width: 32, height: 32)
            } else {
                Menu {
                    ForEach(kinds, id: \.self) { kind in
                        Button { model.kind = kind } label: {
                            Label(kind?.title ?? "全部类型",
                                  systemImage: model.kind == kind ? "checkmark" : kind?.symbol ?? "square.grid.2x2")
                        }
                    }
                    Divider()
                    Menu("加入时间") { dates }
                } label: {
                    StudioFilterLabel(title: model.kind?.title ?? (model.date == .all ? "筛选" : timeTitle),
                                      active: model.kind != nil || model.date != .all)
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 15))
                    .help("按文件类型和加入时间筛选")
                if selecting {
                    Button("完成") { selecting = false; model.selection = [] }
                        .buttonStyle(StudioPress()).foregroundStyle(StudioPalette.signal)
                } else {
                    StudioTool(title: "添加文件或文件夹", symbol: "plus", size: 31) { chooseFile(replacing: nil) }
                }
                BloomRowMenu(title: "中转站操作", size: 30) {
                    Button(selecting ? "结束选择" : "批量选择") { selecting.toggle(); if !selecting { model.selection = [] } }
                    Button("刷新原文件状态") { Task { await model.refresh() } }
                    Divider()
                    Button("清空中转站…", role: .destructive) { model.confirmingClear = true }.disabled(model.items.isEmpty)
                }
            }
        }
    }

    private var timeTitle: String {
        switch model.date {
        case .all: return "时间"
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .month(let day): return day.formatted(.dateTime.year().month())
        case .day(let day): return day.formatted(.dateTime.month().day())
        }
    }
    private var months: [Date] { Array(Set(model.items.compactMap { Calendar.current.dateInterval(of: .month, for: $0.addedAt)?.start })).sorted(by: >) }
    @ViewBuilder private var dates: some View {
        Button("全部时间") { model.date = .all }
        Button("今天") { model.date = .today }
        Button("昨天") { model.date = .yesterday }
        ForEach(months, id: \.self) { month in
            Menu(month.formatted(.dateTime.year().month())) {
                Button("整月") { model.date = .month(month) }
                let days = Array(Set(model.items.filter { Calendar.current.isDate($0.addedAt, equalTo: month, toGranularity: .month) }.map { Calendar.current.startOfDay(for: $0.addedAt) })).sorted(by: >)
                ForEach(days, id: \.self) { day in
                    Button(day.formatted(.dateTime.month().day())) { model.date = .day(day) }
                }
            }
        }
        Divider()
        Button("重置所有筛选") { model.resetFilters() }
    }
    private var timeMenu: some View {
        Menu {
            dates
        } label: {
            Label(timeTitle, systemImage: "calendar").font(BloomTypography.font(10))
                .foregroundStyle(model.date == .all ? BloomTheme.muted : (studio ? StudioPalette.signal : BloomTheme.blue))
                .padding(.horizontal, 6).frame(height: 24)
        }.menuStyle(.borderlessButton).fixedSize().help("按加入时间筛选；可与类型组合").accessibilityLabel("按时间筛选：\(timeTitle)")
    }
    private func chooseFile(replacing id: UUID?) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true; picker.canChooseFiles = true; picker.allowsMultipleSelection = id == nil
        picker.prompt = id == nil ? "加入中转站" : "关联原文件"
        drag.onActivity(true)
        picker.begin { response in
            drag.onActivity(false)
            guard response == .OK else { return }
            Task { @MainActor in
                if let id, let url = picker.urls.first { await model.replace(id, with: url) }
                else { model.resetFilters(); _ = await model.add(picker.urls) }
            }
        }
    }
}

struct StudioShelfConfirmation: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Load only the page the user explicitly opened. Resolve identity off
/// the main thread, including moved and unavailable originals. No copies.
private struct ShelfInspector: View {
    let file: FileReference
    @Binding var needsRelink: UUID?
    @State private var result: Result<ShelfInspectionContent, FileReferenceError>?
    @State private var resolvedID: UUID?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 15, style: .continuous).fill(StudioPalette.text.opacity(0.045))
            if resolvedID == file.id, let result {
                switch result {
                case .success(.text("")):
                    Text("空白文档").font(.system(size: 13)).foregroundStyle(StudioPalette.secondary)
                case .success(.text(let text)):
                    ShelfReadingView(text: text, markdown: nil).id(file.id)
                case .success(.markdown(let value)):
                    ShelfReadingView(text: "", markdown: value).id(file.id)
                case .success(.quickLook(let url)):
                    let text = url.pathExtension.lowercased() == "txt"
                    ShelfNativePreview(url: url)
                        .padding(text ? 12 : 0)
                        .background(text ? Color(nsColor: .textBackgroundColor) : .clear)
                case .failure(let problem):
                    Label(problem.localizedDescription, systemImage: "exclamationmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(StudioPalette.secondary).padding(.horizontal, 18)
                }
            } else {
                StudioReading(label: "正在载入预览")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .task(id: file.id) {
            let next = await Task.detached(priority: .userInitiated) { [file] () -> Result<ShelfInspectionContent, FileReferenceError> in
                do { return .success(try ShelfInspectionContent.load(file)) }
                catch { return .failure(error as? FileReferenceError ?? .unavailable) }
            }.value
            guard !Task.isCancelled else { return }
            result = next
            resolvedID = file.id
            if case .failure = next { needsRelink = file.id }
            else { needsRelink = nil }
        }
    }
}

/// Selectable native text keeps the reader in the same color scheme
/// and avoids a second, white service window between short notes.
private struct ShelfReadingView: NSViewRepresentable {
    let text: String
    let markdown: AttributedString?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let view = scroll.documentView as! NSTextView
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.importsGraphics = false
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.setAccessibilityLabel("文件预览")
        view.textStorage?.setAttributedString(styledText())
        return scroll
    }

    // The host is keyed by file ID. Selection and scroll offset survive
    // panel resizing, while a new document always starts at its first line.
    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    private func styledText() -> NSAttributedString {
        let normal = NSMutableParagraphStyle()
        normal.lineSpacing = 4
        normal.paragraphSpacing = markdown == nil ? 0 : 6
        let base: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.labelColor, .paragraphStyle: normal,
            .font: NSFont.systemFont(ofSize: 14)
        ]
        guard let markdown else { return NSAttributedString(string: text, attributes: base) }
        let output = NSMutableAttributedString()
        var previous: PresentationIntent?
        for run in markdown.runs {
            let intent = run.presentationIntent
            let inline = run.inlinePresentationIntent ?? []
            let startsBlock = previous != intent
            var attributes = base
            var prefix = ""
            var size: CGFloat = 14
            var bold = inline.contains(.stronglyEmphasized)
            var monospaced = inline.contains(.code)
            var item: Int?
            var ordered = false
            for component in intent?.components ?? [] {
                switch component.kind {
                case .header(let level): size = level == 1 ? 18 : 15.5; bold = true
                case .listItem(let ordinal): item = ordinal
                case .orderedList: ordered = true
                case .blockQuote: attributes[.foregroundColor] = NSColor.secondaryLabelColor
                case .codeBlock: monospaced = true
                default: break
                }
            }
            if startsBlock {
                if output.length > 0 { output.append(NSAttributedString(string: "\n", attributes: base)) }
                if let item { prefix = ordered ? "\(item).   " : "•   " }
            }
            if monospaced { attributes[.font] = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) }
            else if bold { attributes[.font] = NSFont.systemFont(ofSize: size, weight: .semibold) }
            if inline.contains(.emphasized) { attributes[.obliqueness] = 0.13 }
            if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if run.link != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            let string = inline.contains(.lineBreak) || inline.contains(.softBreak)
                ? "\n" : String(markdown.characters[run.range])
            output.append(NSAttributedString(string: prefix + string, attributes: attributes))
            previous = intent
        }
        return output
    }
}

private struct ShelfNativePreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let preview = QLPreviewView(frame: .zero, style: .compact) else {
            return NSTextField(labelWithString: "此文件暂时无法预览")
        }
        preview.shouldCloseWithWindow = false
        preview.autostarts = false
        preview.setContentHuggingPriority(.defaultLow, for: .horizontal)
        preview.setContentHuggingPriority(.defaultLow, for: .vertical)
        return preview
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let preview = view as? QLPreviewView, preview.previewItem?.previewItemURL != url else { return }
        preview.previewItem = url as NSURL
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? QLPreviewView)?.close()
    }
}
