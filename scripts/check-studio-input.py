#!/usr/bin/env python3
"""Exercise the actual TextKit views without launching JotBloom or opening any store."""

from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
capture = (root / "JotBloom/Panel/StudioCapture.swift").read_text()
library = (root / "JotBloom/Features/InspirationLibrary/InspirationDetailView.swift").read_text()
editor = capture[capture.index("class StudioTextView:"):capture.index("@MainActor\nfinal class StudioEditorFocus")]
draft = capture[capture.index("private struct StudioDraftEditor:"):capture.index("    func makeCoordinator() -> Coordinator")]
draft_delegate = draft[draft.index("    @MainActor\n    final class Coordinator:"):]
cursor = capture[capture.index("@MainActor\nfinal class StudioDraftCursor"):capture.index("class StudioTextView:")]
note = library[library.index("private struct NoteDocument:"):]
delegate = note[note.index("    @MainActor\n    final class Coordinator:"):note.index("    func makeCoordinator()")]

# Only the theme and the persistence boundary are stand-ins. The strings
# are entered through NSTextInputClient, including the pre-edit phase.
preamble = """
import AppKit
import SwiftUI
enum StudioPalette { static let tertiary = Color.gray, text = Color.white }
@MainActor final class InspirationInputViewModel {
    var text = ""
}
@MainActor final class InspirationLibraryViewModel {
    var text = ""
    func editDocument(_ value: String) { text = value }
    func flushAfterFocusLoss() {}
}
"""
checks = r'''
@main struct Check {
    @MainActor static func main() {
        var failures = 0
        func check(_ name: String, _ passed: Bool) {
            print("\(name)=\(passed)")
            if !passed { failures += 1 }
        }
        let scroll = StudioTextView.scrollableTextView()
        let view = scroll.documentView as! StudioTextView
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 64)
        view.isRichText = false
        view.drawsBackground = false
        view.allowsUndo = true
        view.textContainerInset = NSSize(width: 0, height: 3)
        let model = InspirationLibraryViewModel()
        let co = Coordinator(model: model)
        co.emphasizeHeading = true
        co.style(view, initial: true)
        view.delegate = co
        view.placeholder = "在这里继续写…"

        // Only the hint reaches the trailing portion of this offscreen
        // surface. Testing the alpha channel avoids color profile assumptions.
        func trailingInk() -> Int {
            let w = Int(view.bounds.width), h = Int(view.bounds.height)
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32)!
            let context = NSGraphicsContext(bitmapImageRep: bitmap)!
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let g = context.cgContext
            NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: true)
            g.translateBy(x: 0, y: CGFloat(h))
            g.scaleBy(x: 1, y: -1)
            g.clear(view.bounds)
            view.draw(view.bounds)
            let bytes = bitmap.bitmapData!
            var ink = 0
            for y in 0..<h {
                for x in 80..<w where bytes[(y * w + x) * 4 + 3] > 60 { ink += 1 }
            }
            return ink
        }
        func input(_ text: String) { view.insertText(text, replacementRange: view.selectedRange()) }
        func fontSize() -> CGFloat { (view.typingAttributes[.font] as? NSFont)?.pointSize ?? 0 }
        let hint = trailingInk()
        check("empty_hint_visible", hint > 0)
        view.setMarkedText("hai", selectedRange: NSRange(location: 3, length: 0), replacementRange: view.selectedRange())
        check("composition_hides_hint", view.hasMarkedText() && model.text.isEmpty && trailingInk() == 0)
        view.insertText("海", replacementRange: view.markedRange())
        check("composition_committed", !view.hasMarkedText() && model.text == "海" && trailingInk() == 0)
        view.insertText("", replacementRange: NSRange(location: 0, length: view.string.utf16.count))
        check("empty_hint_restored", hint == trailingInk() && model.text.isEmpty)
        input("海上拍摄")
        let heading = fontSize()
        input(" 42")
        check("mixed_heading", heading == co.heading.pointSize && fontSize() == heading)
        input("\n")
        check("body_after_return", fontSize() == co.regular.pointSize)
        input("第 1 段 🌊")
        view.breakUndoCoalescing()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        let before = model.text
        input("，拍下白色浪花。")
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        check("undo_available", model.text != before && view.undoManager?.canUndo == true)
        view.undoManager?.undo()
        check("undo_updates_model", view.string == before && model.text == before)
        view.resetEditingHistory()
        check("document_boundary", view.undoManager?.canUndo == false && view.undoManager?.canRedo == false)
        check("no_window", view.window == nil)

        let draft = InspirationInputViewModel(), cursor = StudioDraftCursor()
        let coordinator = Draft.Coordinator(draft, cursor)
        view.delegate = coordinator
        cursor.editor = view
        view.string = ""
        view.setSelectedRange(.init(location: 0, length: 0))
        let original = "把海浪声留在明信片里"
        input(original)
        let chosen = NSRange(location: 2, length: 2)
        view.setSelectedRange(chosen)
        check("draft_selection", cursor.selectedText == "浪声" && draft.text == original)
        view.setMarkedText("pian", selectedRange: .init(location: 4, length: 0), replacementRange: chosen)
        check("draft_preedit_is_private", view.string.utf16.count == original.utf16.count + 2
              && cursor.composing && cursor.selectedText == nil && draft.text == original)
        coordinator.textDidEndEditing(Notification(name: NSText.didEndEditingNotification, object: view))
        check("draft_preedit_focus_loss", draft.text == original && !cursor.insert("不要写入"))
        view.insertText("片", replacementRange: view.markedRange())
        check("draft_commits_after_composition", !cursor.composing && view.string == draft.text
              && draft.text == original.replacingOccurrences(of: "浪声", with: "片"))
        let beforeMark = draft.text
        view.setSelectedRange(.init(location: view.string.utf16.count, length: 0))
        view.setMarkedText("hai", selectedRange: .init(location: 3, length: 0), replacementRange: view.selectedRange())
        view.insertText("", replacementRange: view.markedRange())
        check("draft_cancel_preedit", !cursor.composing && view.string == beforeMark && draft.text == beforeMark)
        // Finish the text input event before the separate button click.
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        view.setSelectedRange(.init(location: 2, length: 1))
        let inserted = cursor.insert("浪声")
        check("draft_replaces_at_caret", inserted && view.string == original && draft.text == original)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        view.undoManager?.undo()
        check("draft_replace_single_undo", draft.text == beforeMark && view.string == beforeMark)
        exit(failures == 0 ? 0 : 1)
    }
}
'''

with tempfile.TemporaryDirectory(prefix="studio-input-") as temp:
    folder = Path(temp)
    source = folder / "Check.swift"
    source.write_text(preamble + cursor + editor + delegate + "\nenum Draft {\n" + draft_delegate + "}\n" + checks)
    executable = folder / "Check"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-module-cache-path",
                    str(folder / "cache"), str(source), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
