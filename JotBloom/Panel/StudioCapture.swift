import AppKit
import SwiftUI
import JotBloomCore

/// Preserve TextKit's selection, scroll position and undo groups across a
/// trip to another tool. The editor is detached, never a second responder.
@MainActor
final class StudioDraftCursor: ObservableObject {
    weak var editor: NSTextView?
    fileprivate var document: NSScrollView?
    func releaseDocument() {
        document = nil
        editor = nil
    }
    @Published private(set) var hasSelection = false
    var range: NSRange? {
        didSet {
            guard ((oldValue?.length ?? 0) > 0) != ((range?.length ?? 0) > 0) else { return }
            // TextKit can also update the caret inside updateNSView. Coalesce
            // the chrome change after the native editing transaction.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let selected = (range?.length ?? 0) > 0
                if hasSelection != selected { hasSelection = selected }
            }
        }
    }
    var selectedText: String? {
        guard let editor, !editor.hasMarkedText(), editor.selectedRanges.count == 1 else { return nil }
        let selection = editor.selectedRange()
        guard selection.length > 0, let range = Range(selection, in: editor.string) else { return nil }
        return String(editor.string[range])
    }
    var lastAnimatedReceipt: Int64?

    var composing: Bool { editor?.hasMarkedText() == true }

    @discardableResult
    func insert(_ text: String) -> Bool {
        guard let editor, !composing, editor.isEditable, !text.isEmpty else { return false }
        editor.window?.makeFirstResponder(editor)
        editor.breakUndoCoalescing()
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
        editor.scrollRangeToVisible(editor.selectedRange())
        return true
    }
}

/// Keep undo with the actual document. Resolve the hint against TextKit,
/// not the saved string, which omits in-progress input method composition.
class StudioTextView: NSTextView {
    // On this Mac 20 pt crosses the optical-size boundary. Below it the
    // system Chinese and Latin faces share a baseline and line height.
    static let writingSize: CGFloat = 19.5
    var placeholder: String? {
        didSet { if placeholder != oldValue { needsDisplay = true } }
    }
    private var drewHint = false
    private let edits = UndoManager()
    var ownsEditingHistory: Bool { true }
    override var undoManager: UndoManager? { ownsEditingHistory ? edits : super.undoManager }

    func resetEditingHistory() {
        breakUndoCoalescing()
        edits.removeAllActions()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drewHint = false
        guard let placeholder, string.isEmpty, !hasMarkedText(),
              let font = typingAttributes[.font] as? NSFont ?? font else { return }
        drewHint = true
        let point = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0),
                            y: textContainerOrigin.y)
        (placeholder as NSString).draw(at: point, withAttributes: [
            .font: font, .foregroundColor: NSColor(StudioPalette.tertiary)
        ])
    }

    override func didChangeText() {
        // A first edit might invalidate just one glyph of the placeholder.
        if placeholder != nil, drewHint || string.isEmpty { needsDisplay = true }
        super.didChangeText()
    }
}

/// Routing, attaching a TextKit view, and receiving the key window can
/// occur in any order. Consume the latest request only when all three agree.
@MainActor
final class StudioEditorFocus: NSObject {
    private weak var window: NSWindow?
    private let target: () -> NSTextView?
    private let reveal: (NSTextView) -> Void
    private var request: Int?
    private var focused: Int?
    private var scheduled = false

    init(target: @escaping () -> NSTextView?, reveal: @escaping (NSTextView) -> Void) {
        self.target = target
        self.reveal = reveal
    }

    func requestFocus(_ token: Int?) {
        request = token
        if token == nil { focused = nil }
        schedule()
    }

    func attach(to next: NSWindow?) {
        if window !== next { focused = nil }
        window = next
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        guard let next else { return }
        center.addObserver(self, selector: #selector(windowBecameKey(_:)),
                           name: NSWindow.didBecomeKeyNotification, object: next)
        schedule()
    }

    @objc private func windowBecameKey(_ notification: Notification) { schedule() }

    private func schedule() {
        guard request != nil, request != focused, window != nil, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            scheduled = false
            // Routing can change before SwiftUI dismantles the old view.
            guard let token = request, token != focused, let window, window.isKeyWindow,
                  let editor = target(), editor.window === window, editor.isEditable,
                  window.firstResponder === editor || window.makeFirstResponder(editor) else { return }
            focused = token
            if !editor.hasMarkedText() { reveal(editor) }
            // A departing list may reclaim focus. Never take it back from
            // another field that the user has just clicked.
            DispatchQueue.main.async { [weak self, weak editor, weak window] in
                guard let self, let editor, let window, request == token, focused == token,
                      editor === target(), editor.isEditable, editor.window === window, window.isKeyWindow,
                      window.firstResponder === window || window.firstResponder is ListKeyboardResponder
                else { return }
                window.makeFirstResponder(editor)
            }
        }
    }
}

private struct StudioDraftEditor: NSViewRepresentable {
    @ObservedObject var model: InspirationInputViewModel
    let cursor: StudioDraftCursor
    let focusRequest: Int
    @ObservedObject var state: PanelViewState
    private var size: CGFloat { StudioTextView.writingSize }

    final class Editor: StudioTextView {}

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: InspirationInputViewModel
        let cursor: StudioDraftCursor
        var updating = false
        init(_ model: InspirationInputViewModel, _ cursor: StudioDraftCursor) {
            self.model = model
            self.cursor = cursor
        }
        func textDidChange(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView, view === cursor.editor else { return }
            if !view.hasMarkedText() && model.text != view.string { model.text = view.string }
        }
        func textDidEndEditing(_ notification: Notification) {
            textDidChange(notification)
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let editor = notification.object as? NSTextView, editor === cursor.editor,
                  !editor.hasMarkedText() else { return }
            cursor.range = editor.selectedRange()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model, cursor) }

    // SwiftUI may retain the previous NSView while setting up the next
    // route. Each representable owns a fresh mount. Only the live TextKit
    // document moves between mounts, never the representable itself.
    final class Mount: NSView {
        weak var scroll: NSScrollView?
        weak var state: PanelViewState?
        lazy var focus = StudioEditorFocus(target: { [weak self] in
            guard let self, state?.acceptsDraftFocus == true,
                  let scroll, scroll.superview === self, let editor = scroll.documentView as? Editor,
                  let co = editor.delegate as? Coordinator, editor === co.cursor.editor else { return nil }
            return editor
        }, reveal: { $0.scrollRangeToVisible($0.selectedRange()) })

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focus.attach(to: window)
        }

        override func layout() {
            super.layout()
            guard let scroll, scroll.superview === self, !bounds.isEmpty else { return }
            if scroll.frame != bounds { scroll.frame = bounds }
        }
    }

    func makeNSView(context: Context) -> Mount {
        let mount = Mount()
        let scroll: NSScrollView
        if let existing = cursor.document, let view = existing.documentView as? Editor,
           view.string.utf16.elementsEqual(model.text.utf16), !view.hasMarkedText() {
            scroll = existing
            view.delegate = nil
            view.breakUndoCoalescing()
            view.needsDisplay = true
        } else {
            scroll = newDocument()
            cursor.document = scroll
        }
        let editor = scroll.documentView as! NSTextView
        mount.scroll = scroll
        mount.addSubview(scroll)
        editor.delegate = context.coordinator
        cursor.editor = editor
        return mount
    }

    private func newDocument() -> NSScrollView {
        let scroll = Editor.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let editor = scroll.documentView as! Editor
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFindBar = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.textContainerInset = NSSize(width: 0, height: 3)
        editor.font = NSFont.systemFont(ofSize: size)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        editor.defaultParagraphStyle = style
        editor.typingAttributes = [.paragraphStyle: style, .font: NSFont.systemFont(ofSize: size)]
        editor.textColor = NSColor(StudioPalette.text)
        editor.insertionPointColor = NSColor(StudioPalette.signal)
        editor.placeholder = "记下此刻的想法…"
        editor.setAccessibilityLabel("灵感内容")
        editor.string = model.text
        let end = editor.string.utf16.count
        let saved = cursor.range.flatMap { Range($0, in: editor.string) == nil ? nil : $0 }
        let selection = saved ?? NSRange(location: end, length: 0)
        editor.setSelectedRange(selection)
        cursor.range = selection
        return scroll
    }

    func updateNSView(_ mount: Mount, context: Context) {
        guard let scroll = mount.scroll, scroll.superview === mount,
              let editor = scroll.documentView as? Editor, editor.delegate === context.coordinator else { return }
        let co = context.coordinator
        if editor.font?.pointSize != size, !editor.hasMarkedText() {
            editor.font = NSFont.systemFont(ofSize: size)
        }
        if editor.isEditable != model.isReady { editor.isEditable = model.isReady }
        if !editor.hasMarkedText(), model.text != editor.string {
            co.updating = true
            editor.resetEditingHistory()
            editor.string = model.text
            let insertion = NSRange(location: model.text.utf16.count, length: 0)
            cursor.range = insertion
            editor.setSelectedRange(insertion)
            editor.scrollRangeToVisible(editor.selectedRange())
            editor.needsDisplay = true
            co.updating = false
        }
        mount.state = state
        mount.focus.requestFocus(state.acceptsDraftFocus && editor.isEditable ? focusRequest : nil)
    }

    static func dismantleNSView(_ mount: Mount, coordinator: Coordinator) {
        mount.focus.requestFocus(nil)
        guard let scroll = mount.scroll, scroll.superview === mount,
              let editor = scroll.documentView as? NSTextView, editor.delegate === coordinator else { return }
        editor.delegate = nil
        editor.breakUndoCoalescing()
        if coordinator.cursor.editor === editor {
            coordinator.cursor.range = editor.selectedRange()
            coordinator.cursor.editor = nil
        }
        scroll.removeFromSuperview()
    }
}


enum StudioInsertion: String, CaseIterable {
    case clips = "剪贴板", prompts = "提示词", notes = "灵感"

    var icon: String {
        switch self {
        case .clips: return "clipboard"
        case .prompts: return "text.quote"
        case .notes: return "lightbulb"
        }
    }
}

/// The writing surface has two states, a note or a source to insert from.
/// The native editor stays alive, including its selection and undo stack.
struct StudioCapture: View {
    @ObservedObject var state: PanelViewState
    @ObservedObject var model: InspirationInputViewModel
    @ObservedObject var clipboard: ClipboardHistoryViewModel
    let prompts: PromptLibraryViewModel?
    let select: (PanelTab) -> Void
    let open: (Int64) -> Void

    @Namespace private var controls
    private var source: StudioInsertion? { state.insertion }
    @State private var templates: [Prompt] = []
    @State private var loading = false
    @State private var templatesError = false
    @State private var pasteFailed = false
    @State private var pasteAttempt = 0
    @State private var flight: CGFloat = 0
    @State private var accepting = false
    @State private var delivered: Int64?
    @State private var overCommit = false
    @Environment(\.colorScheme) private var scheme
    @State private var receiving = false
    @ObservedObject var cursor: StudioDraftCursor
    private var saved: Bool {
        model.feedback?.savedID != nil && model.text.isEmpty
    }
    private var empty: Bool { model.text.isEmpty }
    private var reduced: Bool { state.reducesMotion }

    var body: some View {
        GeometryReader { bounds in
            let large = bounds.size.width > 630
            let compact = bounds.size.width < 476
            let inset: CGFloat = large ? 32 : compact ? 17 : 26
            let top: CGFloat = large ? 26 : 19
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    StudioDraftEditor(model: model, cursor: cursor, focusRequest: model.focusRequest,
                                      state: state)
                        .padding(.horizontal, 2)
                        .padding(.top, top)
                        .opacity(source == nil ? 1 : 0)
                        .allowsHitTesting(source == nil)
                        .accessibilityHidden(source != nil)
                    if empty && source == nil && !saved && !pasteFailed && model.recentInspirations.isEmpty,
                       ApplicationExtensionHost.shared.module?.allowsPanelCapture != false {
                        Text(state.anchor == .notch ? "也可以把选中的文字拖到刘海" : "也可以把文字拖到面板顶部")
                            .font(.system(size: 13)).foregroundStyle(StudioPalette.tertiary)
                            .padding(.leading, 10).padding(.top, top + 42)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    if let source {
                        picker(source)
                            .padding(.bottom, 9)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .transition(reduced ? .identity : .offset(y: 12).combined(with: .opacity))
                    }
                }
                .frame(maxHeight: .infinity)
                if source == nil {
                    status
                        .padding(.horizontal, 7)
                        .padding(.bottom, 9)
                        .transition(reduced ? .identity : .opacity)
                }
                StudioGlassGroup {
                    if let source {
                        insertToolbar(source, compact: compact)
                            .transition(reduced ? .identity : .opacity)
                    } else {
                        tools(width: max(0, bounds.size.width - inset * 2), compact: compact)
                            .transition(reduced ? .identity : .opacity)
                    }
                }
                .frame(height: 48)
            }
            .padding(.horizontal, inset)
            .padding(.bottom, 22)
            .background(alignment: .bottomTrailing) {
                if source == nil {
                    let intensity = scheme == .light ? 0.095 : 0.19
                    RadialGradient(colors: [StudioPalette.solid.opacity(intensity), .clear],
                                   center: .center, startRadius: 18, endRadius: overCommit ? 150 : 117)
                        .frame(width: 324, height: 315)
                        .scaleEffect(x: 1.32, y: 0.86)
                        .offset(x: 88, y: 140)
                        .opacity(overCommit ? 1 : empty ? 0.34 : 0.74)
                        .animation(reduced ? nil : .easeOut(duration: 0.24), value: overCommit)
                        .animation(reduced ? nil : .easeOut(duration: 0.31), value: empty)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if receiving && !reduced {
                    FoldedNote(angle: 0, tint: Color(red: 0.60, green: 0.87, blue: 1), size: 25)
                        .modifier(SlipFlight(phase: flight, width: bounds.size.width, inset: inset))
                        .allowsHitTesting(false)
                }
            }
        }
        .task(id: pasteAttempt) {
            guard pasteFailed else { return }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled { pasteFailed = false }
        }
        .task(id: model.feedback) {
            accepting = false
            receiving = false
            guard let feedback = model.feedback else { return }
            if let id = feedback.savedID {
                if cursor.lastAnimatedReceipt == id {
                    delivered = id
                    return
                }
                cursor.lastAnimatedReceipt = id
                delivered = (reduced || state.isParked || !state.isPresented) ? id : nil
            }
            if feedback.kind == .success { model.expireSuccess(after: 2_000_000_000) }
            guard saved, !state.isParked, state.isPresented else { return }
            // A fast second click on Save must never read the pasteboard.
            accepting = true
            flight = 0
            receiving = !reduced
            try? await Task.sleep(nanoseconds: 20_000_000)
            guard !Task.isCancelled else { return }
            if !reduced { withAnimation(.linear(duration: 0.46)) { flight = 1 } }
            // The slip crosses the receipt's baseline on its way into the
            // stack. Reveal the title only once the slip has passed below it.
            try? await Task.sleep(nanoseconds: 410_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(reduced ? nil : .easeOut(duration: 0.16)) { delivered = feedback.savedID }
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            receiving = false
            try? await Task.sleep(nanoseconds: 210_000_000)
            if !Task.isCancelled { accepting = false }
        }
        .onChange(of: model.text) { _ in pasteFailed = false }
        .task(id: source) {
            guard source == .prompts else { return }
            loading = true
            templatesError = false
            defer { if !Task.isCancelled { loading = false } }
            do {
                let resulting = try await prompts?.promptsForInsertion() ?? []
                if !Task.isCancelled { templates = resulting }
            } catch { if !Task.isCancelled { templatesError = true } }
        }
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 6) {
            if pasteFailed {
                Text("剪贴板里没有可粘贴的文字").foregroundStyle(StudioPalette.attention)
            } else if let feedback = model.feedback, !saved {
                Text(feedback.message).lineLimit(2).help(feedback.message)
                    .foregroundStyle(feedback.kind == .error ? StudioPalette.attention : StudioPalette.signal)
                if model.canUndoClear {
                    Button("撤销") { model.undoClear(); model.requestInputFocus() }
                        .buttonStyle(.plain).foregroundStyle(StudioPalette.signal)
                }
            } else if saved, let savedID = model.feedback?.savedID {
                let note = model.recentInspirations.first { $0.id == savedID }
                Button { open(savedID) } label: {
                    HStack(spacing: 6) {
                        StudioGlyph("checkmark.circle.fill", 13)
                        Text("已收录").fontWeight(.medium)
                        if let note { Text(note.title).lineLimit(1) }
                        StudioGlyph("chevron.right", 10)
                    }.frame(height: 24).padding(.horizontal, 4)
                }.buttonStyle(StudioPress(radius: 12)).foregroundStyle(StudioPalette.signal)
                    .opacity(delivered == savedID || reduced ? 1 : 0)
                    .offset(y: delivered == savedID || reduced ? 0 : 5)
                    .allowsHitTesting(delivered == savedID || reduced)
                    .help("打开刚刚保存的灵感")
            } else if empty, let note = model.recentInspirations.first {
                Button { open(note.id) } label: {
                    HStack(spacing: 7) {
                        StudioGlyph("clock.arrow.circlepath", 12.5)
                        Text("最近").fixedSize()
                        Text(note.title.isEmpty ? String(note.body.prefix(80)) : note.title)
                            .foregroundStyle(StudioPalette.secondary).lineLimit(1).truncationMode(.tail)
                        StudioGlyph("chevron.right", 9.5)
                    }.frame(height: 24).padding(.horizontal, 4)
                }.buttonStyle(StudioPress(radius: 12)).foregroundStyle(StudioPalette.tertiary)
                    .help("打开最近的灵感")
            } else if model.hasContent {
                let selection = cursor.hasSelection
                StudioShare(title: selection ? "共享所选文字" : "共享速记全文",
                            caption: selection ? "共享所选" : "\(model.characterCount) 字") {
                    guard !cursor.composing, let editor = cursor.editor, editor.string == model.text else { return nil }
                    if selection || editor.selectedRanges.count != 1 || editor.selectedRange().length > 0 {
                        return cursor.selectedText
                    }
                    return model.text
                }.padding(.leading, -6)
            }
            Spacer(minLength: 0)
            if model.canSave {
                Button {
                    if !cursor.composing { model.saveToPrompt() }
                } label: {
                    HStack(spacing: 5) {
                        StudioGlyph("bookmark", 11)
                        Text(cursor.hasSelection ? "全文存为提示词" : "存为提示词")
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .contentShape(Capsule())
                }.buttonStyle(StudioPress(radius: 13)).foregroundStyle(StudioPalette.secondary)
                    .padding(.trailing, -7)
                    .help("保存为提示词。开启 AI 标题时会发送前 2000 字。")
            }
        }.font(.system(size: 12)).frame(height: 24)
    }

    private func tools(width: CGFloat, compact: Bool) -> some View {
        let quoting = cursor.hasSelection && !empty
        let pasting = empty && !model.isSaving
        let success = accepting && saved
        return StudioCaptureBar(
            width: width, compact: compact, controls: controls, quoting: quoting,
            filled: !model.recentInspirations.isEmpty, receiving: receiving,
            attention: state.assistantNeedsAttention,
            primary: success ? .received : model.isSaving ? .saving : pasting ? .paste : .save,
            canCommit: model.isReady && !model.isSaving && (pasting || model.canSave),
            overCommit: $overCommit, select: select, insert: openInsertion,
            ask: {
                guard !cursor.composing else { return }
                if quoting, let quote = cursor.selectedText, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    state.onDraftQuote?(quote)
                } else { select(.chat) }
            },
            commit: {
                guard !cursor.composing, !success else { return }
                if pasting { paste() }
                else { model.save() }
            }
        )
    }

    private func openInsertion() {
        guard !cursor.composing, model.isReady, !model.isSaving else { return }
        cursor.editor?.window?.makeFirstResponder(nil)
        let hasText = clipboard.items.contains { !($0.textContent ?? "").isEmpty }
        let initial: StudioInsertion = hasText ? .clips :
            prompts?.items.isEmpty == false ? .prompts :
            !model.recentInspirations.isEmpty ? .notes : .clips
        withAnimation(reduced ? nil : StudioPalette.motion) { state.insertion = initial }
    }

    private func insertToolbar(_ current: StudioInsertion, compact: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(StudioInsertion.allCases, id: \.self) { value in
                    Button {
                        state.insertion = value
                    } label: {
                        HStack(spacing: 6) {
                            if !compact { StudioGlyph(value.icon, 14, weight: .medium) }
                            Text(value.rawValue).font(.system(size: 13, weight: .medium))
                        }
                        .padding(.horizontal, 13).frame(height: 36)
                        .foregroundStyle(current == value ? StudioPalette.text : StudioPalette.secondary)
                        .background {
                            if current == value {
                                Capsule().fill(StudioPalette.text.opacity(0.13))
                                    .matchedGeometryEffect(id: "active", in: controls)
                            }
                        }
                    }
                    .buttonStyle(StudioPress(radius: 18))
                    .accessibilityAddTraits(current == value ? .isSelected : [])
                }
            }
            .animation(reduced ? nil : StudioPalette.motion, value: current)
            .padding(.horizontal, 5).frame(height: 46)
            .modifier(StudioGlass(link: controls, key: "collection"))
            Spacer(minLength: 3)
            if !compact {
                Text((cursor.range?.length ?? 0) > 0 ? "替换所选文字" : "插入到光标处")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(StudioPalette.tertiary)
                    .lineLimit(1).padding(.trailing, 4)
            }
            Button {
                state.finishInsertion()
                model.requestInputFocus()
            } label: {
                StudioGlyph("xmark", 15, weight: .semibold).frame(width: 46, height: 46)
                    .modifier(StudioGlass(role: .control, link: controls, key: "commit"))
                    .contentShape(Circle())
            }.buttonStyle(StudioPress(radius: 23)).help("取消插入").accessibilityLabel("取消插入")
        }
        .frame(height: 48)
    }

    private func paste() {
        guard !cursor.composing, model.isReady, !model.isSaving else { return }
        let text = state.pasteTextOnDemand() ?? ""
        pasteFailed = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        pasteAttempt &+= 1
        if !pasteFailed { insert(text) }
    }

    private func insert(_ text: String) {
        if cursor.insert(text) {
            state.finishInsertion()
            model.requestInputFocus()
        }
    }

    private func picker(_ value: StudioInsertion) -> some View {
        VStack(spacing: 4) {
            let clips = clipboard.items.filter { !($0.textContent ?? "").isEmpty }.prefix(32)
            if value == .clips && clips.isEmpty {
                VStack(spacing: 10) {
                    Text(pasteFailed ? "剪贴板里没有文字" : "可以只粘贴这一次，无需开启记录")
                    Button("粘贴当前文字", action: paste).buttonStyle(BloomButtonStyle())
                }.frame(maxHeight: .infinity)
            } else if value == .prompts && templates.isEmpty {
                VStack(spacing: 10) {
                    if loading {
                        StudioReading(label: "正在读取提示词")
                    } else {
                        Text(templatesError ? "暂时读不到提示词" : "还没有保存提示词")
                        Button("新建提示词") { select(.prompts); prompts?.newPrompt() }.buttonStyle(BloomButtonStyle())
                    }
                }.frame(maxHeight: .infinity)
            } else if value == .notes && model.recentInspirations.isEmpty {
                Text("保存第一条灵感后，就能在这里复用").frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        switch value {
                        case .clips:
                            ForEach(clips) { clip in
                                row(clip.textContent ?? "", label: clip.sourceApplication.name ?? "剪贴板", symbol: "clipboard")
                            }
                        case .prompts:
                            ForEach(templates) { item in row(item.content, label: item.title, symbol: "text.quote") }
                        case .notes:
                            ForEach(model.recentInspirations) { item in
                                row(item.title.isEmpty || item.body.hasPrefix(item.title) ? item.body :
                                    item.title + (item.body.isEmpty ? "" : "\n" + item.body),
                                    label: item.title, symbol: "doc.text")
                            }
                        }
                    }
                }
            }
        }
        .foregroundStyle(StudioPalette.secondary)
    }

    private func row(_ text: String, label: String, symbol: String) -> some View {
        Button { insert(text) } label: {
            HStack(spacing: 10) {
                StudioGlyph(symbol, 14).foregroundStyle(StudioPalette.signal).frame(width: 18)
                let standalone = !label.isEmpty && !text.hasPrefix(label)
                Text(standalone ? label : String(text.prefix(144)))
                    .font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    .foregroundStyle(StudioPalette.text)
                if standalone {
                    Text(String(text.prefix(144))).font(.system(size: 12.5)).foregroundStyle(StudioPalette.tertiary).lineLimit(1).layoutPriority(-1)
                }
                Spacer(minLength: 3)
                StudioGlyph("plus", 12).foregroundStyle(StudioPalette.signal)
            }.padding(.horizontal, 10).frame(height: 41)
        }.buttonStyle(StudioPress()).help("插入到速记").disabled(!model.isReady || model.isSaving)
    }
}

/// A miniature stack of notes is the entrance to the collection. The top
/// sheet receives a new line when the library changes from empty to filled.
struct NoteStack: View {
    var open: Bool
    var filled: Bool
    var size: CGFloat = 25
    var detail: CGFloat = 1
    @Environment(\.bloomReduceMotion) private var reduced

    var body: some View {
        ZStack {
            FoldedNote(angle: open ? -32 : -19, tint: Color(red: 0.28, green: 0.29, blue: 1),
                       size: size, detail: detail, spine: 10.5)
                .offset(x: -size * (open ? 0.34 : 0.22) * detail,
                        y: -9 * (1 - detail) - size * (open ? 0.18 : 0.07) * detail)
            FoldedNote(angle: open ? 24 : 14, tint: Color(red: 0.07, green: 0.66, blue: 1),
                       size: size, detail: detail, spine: 14.5)
                .offset(x: size * (open ? 0.37 : 0.24) * detail,
                        y: -5.8 * (1 - detail) - size * (open ? 0.18 : 0.04) * detail)
            FoldedNote(angle: open ? -6 : -3, tint: Color(red: 0.72, green: 0.90, blue: 1),
                       size: size, filled: filled, detail: detail)
                .offset(y: 3 * (1 - detail) + size * 0.09 * detail)
        }.frame(width: size * 1.65, height: size * 1.44)
            .animation(reduced ? nil : .interpolatingSpring(stiffness: 302, damping: 17), value: open)
            .accessibilityHidden(true)
    }
}

private struct FoldedNote: View {
    let angle: Double
    let tint: Color
    let size: CGFloat
    var filled = true
    var detail: CGFloat = 1
    var spine: CGFloat?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.21, style: .continuous)
        // Keep the face opaque as the two spines unfold behind it.
        let coverage = 1 - (1 - detail) * (1 - detail) * (1 - detail)
        let unfold = spine == nil ? detail : detail * detail
        shape.fill(LinearGradient(colors: [tint, tint.opacity(0.94)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                shape.fill(LinearGradient(colors: [.white.opacity(0.48), .clear, .blue.opacity(0.26)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                shape.strokeBorder(.white.opacity(0.54), lineWidth: 0.65)
                VStack(alignment: .leading, spacing: size * 0.108) {
                    ForEach(0..<(filled ? 3 : 2), id: \.self) { i in
                        Capsule().fill(Color(red: 0.08, green: 0.29, blue: 0.68).opacity(i == 0 ? 0.78 : 0.4))
                            .frame(width: size * (i == 2 ? 0.35 : 0.57), height: max(1, size * 0.07))
                    }
                }.scaleEffect(unfold).opacity(unfold)
            }
            .opacity(coverage)
            .overlay {
                let ink = StudioPalette.text.opacity(0.94 * (1 - coverage))
                if spine == nil { shape.strokeBorder(ink, lineWidth: 1.75) }
                else { shape.fill(ink) }
            }
            .frame(width: (spine ?? 19) * (1 - detail) + size * 0.89 * detail,
                   height: (spine == nil ? 14 : 1.7) * (1 - unfold) + size * 1.07 * unfold)
            .shadow(color: .black.opacity(0.23 * detail), radius: 2.5, x: 0, y: 2)
            .rotationEffect(.degrees(angle * detail), anchor: .bottom)
    }
}



/// A sheet leaves the commit button, rolls over the other tools and settles
/// into the live library. The editor is already available for the next note.
private struct SlipFlight: AnimatableModifier {
    var phase: CGFloat
    let width: CGFloat
    let inset: CGFloat
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }
    func body(content: Content) -> some View {
        let t = min(max(phase, 0), 1)
        let lift = 4 * t * (1 - t)
        let travel = t * t * (3 - 2 * t)
        let start = width - inset - 59
        let end = inset + 21
        return content
            .rotationEffect(.degrees(Double(22 * sin(t * .pi * 2) - 6 * t)))
            .scaleEffect(0.80 + 0.46 * lift)
            .opacity(min(min(t * 9, (1 - t) * 12), 1))
            .offset(x: start + (end - start) * travel, y: -31 - 78 * lift)
    }
}
