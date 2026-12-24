import AppKit
import SwiftUI

struct ChatComposer: NSViewRepresentable {
    @Environment(\.isStudio) private var studio
    @Environment(\.bloomExpanded) private var expanded
    @Binding var text: String
    var focusRequest: Int
    var enabled: Bool
    var onSend: () -> Void
    var onFiles: (([URL]) -> Void)? = nil
    var onHover: (Bool) -> Void = { _ in }
    var compact: Bool = false
    var placeholder: String? = nil
    var session: String? = nil
    var acceptsFocus: () -> Bool = { true }

    // Measure the actual wrapped text, including an empty final editing line.
    // A long paste scrolls inside the document, never resizes the whole panel.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard studio, let width = proposal.width, width.isFinite, width > 20,
              let editor = nsView.documentView as? NSTextView, let font = editor.font else { return nil }
        let limit: CGFloat = expanded ? 148 : compact ? 54 : 92
        let padding = editor.textContainerInset.width + (editor.textContainer?.lineFragmentPadding ?? 5)
        let sample = String(text.prefix(512)) + "\u{200B}"
        let bounds = (sample as NSString).boundingRect(
            with: NSSize(width: max(1, width - 2 * padding), height: limit + 32),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        // A single line shares the 34 pt button rail. Use symmetric
        // TextKit insets so the caret, placeholder and marked text agree.
        let height = min(limit, max(34, ceil(bounds.height) + 2 * editor.textContainerInset.height))
        return CGSize(width: width, height: height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = studio ? StudioComposerScroll() : NSScrollView()
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true
        if studio { scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay }
        let editor = ChatTextView(frame: .zero)
        editor.isRichText = false; editor.isAutomaticQuoteSubstitutionEnabled = false
        if studio {
            editor.allowsUndo = true
            editor.studio = true
            editor.isAutomaticDashSubstitutionEnabled = false
        }
        editor.drawsBackground = false; editor.textColor = NSColor(studio ? StudioPalette.text : BloomTheme.text)
        editor.insertionPointColor = NSColor(studio ? StudioPalette.signal : BloomTheme.blue)
        editor.font = studio ? NSFont.systemFont(ofSize: 15) : BloomTypography.nsFont(14)
        editor.textContainerInset = NSSize(width: 5, height: studio ? 7 : 5)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]; editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.delegate = context.coordinator; editor.send = onSend; editor.receiveFiles = onFiles; editor.hover = onHover
        editor.registerForDraggedTypes([.fileURL])
        editor.setAccessibilityLabel("助手输入，回车发送，Shift 回车换行")
        scroll.documentView = editor
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = view.documentView as? ChatTextView else { return }
        editor.send = onSend; editor.receiveFiles = onFiles; editor.hover = onHover; editor.isEditable = enabled
        editor.textColor = NSColor(studio ? StudioPalette.text : BloomTheme.text)
        editor.insertionPointColor = NSColor(studio ? StudioPalette.signal : BloomTheme.blue)
        let changedSession = studio && session != context.coordinator.session
        if !editor.hasMarkedText(), changedSession || editor.string != text {
            if studio {
                editor.resetEditingHistory()
                context.coordinator.session = session
            }
            editor.string = text
            if studio { editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0)) }
        }
        if let composer = view as? StudioComposerScroll {
            editor.placeholder = placeholder
            composer.focus.requestFocus(enabled && acceptsFocus() ? focusRequest : nil)
        } else if context.coordinator.focus != focusRequest {
            context.coordinator.focus = focusRequest
            DispatchQueue.main.async { [weak editor] in
                guard let editor, let window = editor.window, window.isVisible else { return }
                window.makeFirstResponder(editor)
            }
        }
    }
    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
        guard let composer = view as? StudioComposerScroll else { return }
        composer.focus.requestFocus(nil)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatComposer
        var focus = -1
        var session: String?
        init(_ parent: ChatComposer) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            guard !parent.studio || !editor.hasMarkedText() else { return }
            if parent.text != editor.string { parent.text = editor.string }
        }
    }
}

/// At the end of a live resize TextKit reflows the document. Keep a
/// typing caret in view, without pulling a reader away from a manual scroll.
private final class StudioComposerScroll: NSScrollView {
    lazy var focus = StudioEditorFocus(target: { [weak self] in
        guard let editor = self?.documentView as? ChatTextView,
              let co = editor.delegate as? ChatComposer.Coordinator,
              co.parent.enabled, co.parent.acceptsFocus() else { return nil }
        return editor
    }, reveal: { ($0 as? ChatTextView)?.showInsertionPoint() })

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focus.attach(to: window)
    }

    private var viewport = NSSize.zero
    private var following = true
    private var queued = false

    override func layout() {
        super.layout()
        let size = contentView.bounds.size
        guard size != viewport, size.width > 1, size.height > 1 else { return }
        viewport = size
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            queued = false
            guard following, let editor = documentView as? ChatTextView,
                  let window, window.firstResponder === editor, !editor.hasMarkedText() else { return }
            editor.showInsertionPoint()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        following = (documentView?.bounds.maxY ?? 0) - contentView.bounds.maxY < 6
    }
    func followEdits() { following = true }
}

final class ChatTextView: StudioTextView {
    var studio = false
    override var ownsEditingHistory: Bool { studio }

    func showInsertionPoint() {
        let selection = selectedRange()
        guard selection.length == 0, !hasMarkedText() else { return }
        if selection.location == string.utf16.count { scrollToEndOfDocument(nil) }
        else { scrollRangeToVisible(selection) }
    }

    override func didChangeText() {
        (enclosingScrollView as? StudioComposerScroll)?.followEdits()
        super.didChangeText()
    }

    var send: (() -> Void)?
    var receiveFiles: (([URL]) -> Void)?
    var hover: (Bool) -> Void = { _ in }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.types?.contains(.fileURL) == true { return draggingUpdated(sender) }
        let operation = super.draggingEntered(sender)
        hover(!operation.isEmpty); return operation
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.types?.contains(.fileURL) == true {
            let accepts = isEditable && receiveFiles != nil && sender.draggingSourceOperationMask.contains(.copy)
            hover(accepts); return accepts ? .copy : []
        }
        let operation = super.draggingUpdated(sender)
        hover(!operation.isEmpty); return operation
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hover(false); super.draggingExited(sender) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if sender.draggingPasteboard.types?.contains(.fileURL) == true {
            return isEditable && receiveFiles != nil && sender.draggingSourceOperationMask.contains(.copy)
        }
        return super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { hover(false) }
        if sender.draggingPasteboard.types?.contains(.fileURL) == true {
            guard isEditable, let receiveFiles else { return false }
            let urls = FileShelfDragController.urls(sender.draggingPasteboard)
            guard !urls.isEmpty else { return false }
            receiveFiles(urls); return true
        }
        return super.performDragOperation(sender)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            if !hasMarkedText(), !event.modifierFlags.contains(.shift) { send?(); return }
        }
        super.keyDown(with: event)
    }
}
