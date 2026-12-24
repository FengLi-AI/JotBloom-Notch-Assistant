import AppKit
import Combine
import JotBloomCore
import SwiftUI

struct InspirationDetailView: View {
    @ObservedObject var viewModel: InspirationLibraryViewModel
    let onBack: () -> Void
    let backDestinationName: String
    var onHandToAssistant: ((Inspiration) -> Void)? = nil
    var onCopy: (String) -> Bool = { _ in false }

    private enum Field: Hashable {
        case title
        case body
    }

    @Environment(\.isStudio) private var studio
    @FocusState private var focusedField: Field?

    var body: some View {
        if studio {
            StudioNote(model: viewModel,
                       handOff: onHandToAssistant, copy: onCopy)
                .id(viewModel.detailInspiration?.id)
        } else {
            classic
        }
    }

    private var classic: some View {
        VStack(spacing: 0) {
            backRow

            Spacer().frame(height: 8)

            TextField("标题", text: $viewModel.detailTitle)
                .textFieldStyle(.plain)
                .font(BloomTypography.font(18, role: .label))
                .padding(.horizontal, 14)
                .frame(height: 46)
                .modifier(BloomSurface(color: BloomTheme.well))
                .focused($focusedField, equals: .title)
                .disabled(viewModel.isDetailLoading)
                .accessibilityLabel("灵感标题")

            Spacer().frame(height: 8)

            TextEditor(text: $viewModel.detailBody)
                .font(BloomTypography.font(14))
                .scrollContentBackground(.hidden)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(BloomSurface(color: BloomTheme.well))
                .focused($focusedField, equals: .body)
                .disabled(viewModel.isDetailLoading)
                .accessibilityLabel("灵感正文")

            Spacer().frame(height: 8)

            if let feedback = viewModel.feedback, feedback.kind == .error {
                Text(feedback.message).font(BloomTypography.font(11))
                    .foregroundStyle(BloomTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 6)
            }
            metadataRow
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if viewModel.isDetailLoading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("正在读取灵感详情")
            }
        }
        .onReceive(viewModel.$detailFocusRequest.dropFirst()) { _ in
            DispatchQueue.main.async {
                focusedField = .title
            }
        }
        .onChange(of: focusedField) { newValue in
            if newValue == nil {
                viewModel.flushAfterFocusLoss()
            }
        }
    }

    private var backRow: some View {
        HStack(spacing: 8) {
            Button {
                onBack()
            } label: {
                BloomActionLabel(title: "返回\(backDestinationName)", symbol: "chevron.left")
                    .font(BloomTypography.font(14, role: .label))
                    .padding(.horizontal, 10).frame(height: 28)
                    .modifier(BloomSurface(color: BloomTheme.raised, radius: 12))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("返回\(backDestinationName)")
            .accessibilityLabel("返回\(backDestinationName)")

            Text(viewModel.saveStatusMessage)
            .font(BloomTypography.font(11))
            .foregroundColor(BloomTheme.muted)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(statusAccessibilityLabel)
            if let onHandToAssistant, let item = viewModel.detailInspiration {
                Button("交给助手") { onHandToAssistant(item) }.buttonStyle(BloomButtonStyle())
                    .disabled(viewModel.isDetailLoading || viewModel.isSavingText)
            }
            if viewModel.textSaveFailed {
                Button("重试保存") { viewModel.commandSave() }
                    .buttonStyle(BloomButtonStyle())
                    .disabled(viewModel.isSavingText || viewModel.isSavingCategory)
            }
        }
        .frame(minHeight: 32)
    }

    private var metadataRow: some View {
        HStack(spacing: 10) {
            Picker(
                "分类",
                selection: Binding(
                    get: { viewModel.detailCategory },
                    set: viewModel.chooseCategory
                )
            ) {
                ForEach(InspirationCategory.allCases, id: \.self) { category in
                    Text(category.rawValue).tag(category)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(viewModel.isDetailLoading || viewModel.isSavingCategory)
            .accessibilityLabel("灵感分类")

            Spacer(minLength: 8)
            Button("AI 整理") { viewModel.retryEnrichment() }
                .disabled(viewModel.enrichmentEnabled?() != true || viewModel.isSavingText || viewModel.isSavingCategory)
                .help("生成短标题与分类；手动修改过的字段保留。需先在 AI 接口设置开启灵感 AI 整理。")

            if let detail = viewModel.detailInspiration {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("保存于 \(SavedTime.text(detail.createdAtUTCms))")
                }
                .font(BloomTypography.font(10)).lineLimit(1)
            }
        }
        .font(BloomTypography.font(11))
        .foregroundColor(BloomTheme.muted)
        .padding(.trailing, 36)
        .frame(height: 28)
    }

    private var statusAccessibilityLabel: String {
        viewModel.saveStatusMessage
    }

}

private struct StudioNote: View {
    @ObservedObject var model: InspirationLibraryViewModel
    let handOff: ((Inspiration) -> Void)?
    let copy: (String) -> Bool
    @State private var editingTitle = false
    @FocusState private var titleFocused: Bool
    @State private var copied: Bool?
    @State private var copyAttempt = 0
    @State private var slowRead = false

    private var separateTitle: Bool { !model.titleFollowsFirstLine || editingTitle }

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Text(SavedTime.text(model.detailInspiration?.createdAtUTCms ?? 0))
                    .font(.system(size: 11.5)).foregroundStyle(StudioPalette.tertiary)
                    .padding(.leading, 7).opacity(model.detailInspiration == nil ? 0 : 1)
                Spacer(minLength: 4)
                if model.textSaveFailed {
                    Button("重试保存") { model.commandSave() }.buttonStyle(BloomButtonStyle())
                        .disabled(model.isSavingText || model.isSavingCategory)
                }
                if model.titleFollowsFirstLine {
                    StudioTool(title: "自定义标题，保留原文", symbol: "pencil.line",
                               active: editingTitle) { editingTitle.toggle() }
                }
                StudioShare(title: "共享灵感全文") {
                    guard !model.isDetailLoading else { return nil }
                    return model.completeDocument
                }.disabled(model.completeDocument.isEmpty || model.isDetailLoading || slowRead)
                StudioTool(title: copied == true ? "已复制完整灵感" : "复制完整灵感",
                           symbol: copied == true ? "checkmark" : "doc.on.doc", active: copied == true) {
                    copied = copy(model.completeDocument)
                    copyAttempt &+= 1
                }.disabled(model.completeDocument.isEmpty || slowRead)
                if let handOff, let item = model.detailInspiration {
                    Button { handOff(item) } label: {
                        HStack(spacing: 6) {
                            StudioGlyph("sparkles", 13)
                            Text("交给助手").font(.system(size: 12.5, weight: .medium))
                        }.padding(.horizontal, 11).frame(height: 30)
                            .background(StudioPalette.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }.buttonStyle(StudioPress()).help("作为素材加入对话，由你确认发送")
                        .allowsHitTesting(!model.isDetailLoading)
                        .disabled(slowRead || model.textSaveFailed)
                }
            }
            if separateTitle && model.detailInspiration != nil {
                // A generated heading is already part of the body. Opening
                // this field is just a proposal until a new title is typed.
                TextField(model.titleFollowsFirstLine ? "添加标题，保留原文" : "标题", text: Binding(
                    get: { model.titleFollowsFirstLine ? "" : model.detailTitle },
                    set: { value in
                        if !model.titleFollowsFirstLine || !value.isEmpty { model.editIndependentTitle(value) }
                    }))
                    .textFieldStyle(.plain).font(.system(size: StudioTextView.writingSize, weight: .semibold))
                    .frame(height: 33).padding(.horizontal, 8)
                    .focused($titleFocused).accessibilityLabel("灵感标题")
                    .allowsHitTesting(!model.isDetailLoading)
                    .disabled(slowRead)
                    .onAppear {
                        // Wait for the field editor to join the key panel
                        // before moving focus out of its TextKit document.
                        DispatchQueue.main.async {
                            if editingTitle && !model.isDetailLoading { titleFocused = true }
                        }
                    }
                    .onSubmit { titleFocused = false }
                    .onChange(of: titleFocused) { focused in
                        if !focused { editingTitle = false }
                    }
            }
            NoteDocument(model: model, emphasizeHeading: !separateTitle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 3).padding(.top, 4)
            if let feedback = model.feedback, feedback.kind == .error {
                Text(feedback.message).font(.system(size: 12)).foregroundStyle(StudioPalette.attention)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
            }
            Rectangle().fill(StudioPalette.hairline).frame(height: 1).padding(.horizontal, 6)
            HStack(spacing: 12) {
                Menu {
                    ForEach(InspirationCategory.allCases, id: \.self) { category in
                        Button { model.chooseCategory(category) } label: {
                            Label(category.studioName, systemImage: category == model.detailCategory ? "checkmark" : category.studioSymbol)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        StudioGlyph(model.detailCategory.studioSymbol, 13)
                        Text(model.detailCategory.studioName).font(.system(size: 12.5, weight: .medium))
                        StudioGlyph("chevron.down", 9, weight: .semibold)
                    }.foregroundStyle(StudioPalette.signal)
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(StudioPalette.selection.opacity(0.74), in: RoundedRectangle(cornerRadius: 9))
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress()).fixedSize()
                .allowsHitTesting(!model.isDetailLoading)
                .disabled(slowRead || model.isSavingCategory)
                .accessibilityLabel("修改分类，当前为" + model.detailCategory.studioName)
                if model.enrichmentEnabled?() == true {
                    Button("AI 整理") { model.retryEnrichment() }
                        .buttonStyle(StudioPress()).disabled(model.isSavingText || model.isSavingCategory)
                        .help("发送原文前 2000 字生成标题与分类，手动修改过的字段保留")
                }
                Spacer(minLength: 6)
                if let copied {
                    Text(copied ? "已复制" : "复制失败").foregroundStyle(copied ? StudioPalette.signal : StudioPalette.attention)
                } else {
                    Text(model.isDetailLoading && !slowRead ? (model.detailInspiration == nil ? "" : "已保存") : model.saveStatusMessage)
                        .foregroundStyle(model.textSaveFailed ? StudioPalette.attention : StudioPalette.secondary)
                }
            }.font(.system(size: 11.5)).lineLimit(1).padding(.horizontal, 6).frame(height: 30)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .task(id: model.isDetailLoading) {
            slowRead = false
            guard model.isDetailLoading else { return }
            do { try await Task.sleep(nanoseconds: 155_000_000) } catch { return }
            slowRead = true
        }
        .task(id: copyAttempt) {
            guard copied != nil else { return }
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if !Task.isCancelled { copied = nil }
        }
    }
}

/// Use one plain-text document for the generated heading and body. TextKit
/// renders the first paragraph at display size; no markup enters the store.
private struct NoteDocument: NSViewRepresentable {
    @ObservedObject var model: InspirationLibraryViewModel
    let emphasizeHeading: Bool

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: InspirationLibraryViewModel
        var emphasizeHeading = false
        var applying = false
        let regular = NSFont.systemFont(ofSize: 15.5)
        let heading = NSFont.systemFont(ofSize: StudioTextView.writingSize, weight: .semibold)
        var documentID: Int64?
        init(model: InspirationLibraryViewModel) { self.model = model }

        private func attributes(_ primary: Bool) -> [NSAttributedString.Key: Any] {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = primary ? 3 : 5
            style.paragraphSpacing = primary ? 10 : 2
            return [.font: primary ? heading : regular, .paragraphStyle: style,
                    .foregroundColor: NSColor(StudioPalette.text)]
        }

        func style(_ view: NSTextView, initial: Bool = false) {
            guard let storage = view.textStorage, !view.hasMarkedText() else { return }
            applying = true
            defer { applying = false }
            let body = attributes(false)
            let length = storage.length
            let range = (view.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
            let primary = emphasizeHeading && range.length <= 80
            let lead = primary ? attributes(true) : body
            let selection = view.selectedRange()
            // Only the heading and the range affected by this edit can have
            // inherited heading attributes. Do not restyle a whole long note.
            storage.beginEditing()
            if initial { storage.setAttributes(body, range: NSRange(location: 0, length: length)) }
            if range.length > 0 { storage.setAttributes(lead, range: range) }
            if range.length < length && !initial {
                var start = range.length
                while start < length {
                    var run = NSRange()
                    let font = storage.attribute(.font, at: start, effectiveRange: &run) as? NSFont
                    // Font substitution changes the face for Chinese and
                    // emoji, without turning that run into a heading.
                    guard font?.pointSize != regular.pointSize, NSMaxRange(run) > start else { break }
                    let end = NSMaxRange(run)
                    storage.setAttributes(body, range: NSRange(location: start, length: end - start))
                    start = end
                }
            }
            storage.endEditing()
            let atEndOfHeading = range.length == length && view.string.last?.isNewline != true
            view.typingAttributes = selection.location < range.length || atEndOfHeading ? lead : body
        }

        func textDidChange(_ notification: Notification) {
            guard !applying, let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            model.editDocument(view.string)
            style(view)
        }
        func textDidEndEditing(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            model.editDocument(view.string)
            model.flushAfterFocusLoss()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = StudioTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let view = scroll.documentView as! StudioTextView
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.textContainerInset = NSSize(width: 0, height: 3)
        view.insertionPointColor = NSColor(StudioPalette.signal)
        view.setAccessibilityLabel("灵感正文")
        view.string = model.detailBody
        context.coordinator.emphasizeHeading = emphasizeHeading
        context.coordinator.documentID = model.detailInspiration?.id
        context.coordinator.style(view, initial: true)
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? StudioTextView, !view.hasMarkedText() else { return }
        let co = context.coordinator
        view.placeholder = model.isDetailLoading ? nil : "在这里继续写…"
        if view.isEditable == model.isDetailLoading { view.isEditable = !model.isDetailLoading }
        let changed = co.emphasizeHeading != emphasizeHeading
        co.emphasizeHeading = emphasizeHeading
        if co.documentID != model.detailInspiration?.id || view.string != model.detailBody {
            co.applying = true
            co.documentID = model.detailInspiration?.id
            view.resetEditingHistory()
            view.string = model.detailBody
            view.needsDisplay = true
            co.style(view, initial: true)
            co.applying = false
        } else if changed {
            co.style(view)
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        (scroll.documentView as? NSTextView)?.delegate = nil
    }
}
