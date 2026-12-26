import JotBloomCore
import SwiftUI

/// The note keeps its editor and selection while these two groups trade space.
/// At rest the destinations for reading and saving are the two named actions.
struct StudioCaptureBar: View {
    let width: CGFloat
    let compact: Bool
    let controls: Namespace.ID
    let quoting: Bool
    let filled: Bool
    let receiving: Bool
    let attention: Bool
    let primary: Primary
    let canCommit: Bool
    @Binding var overCommit: Bool
    let select: (PanelTab) -> Void
    let insert: () -> Void
    let ask: () -> Void
    let commit: () -> Void

    enum Primary: String {
        case save = "保存", paste = "粘贴", saving = "保存中", received = "已收录"
    }

    private enum Item {
        case library, clipboard, shelf, insertion, assistant, commit
        static let tools: [Self] = [.library, .clipboard, .shelf, .insertion]
    }

    @Environment(\.bloomReduceMotion) private var reduced
    @Environment(\.bloomVisible) private var visible
    @FocusState private var focused: Item?
    @State private var hovered: Item?
    @State private var expanded: Item = .library

    private var target: Item? { visible ? hovered ?? focused : nil }
    private var gap: CGFloat { compact ? 8 : 10 }
    private var layoutWidth: CGFloat { max(width, 348) }
    private var scale: CGFloat { width / layoutWidth }
    private var height: CGFloat { 46 * scale }

    var body: some View {
        // Size each glass surface in actual window coordinates. Applying a
        // transform to the entire bar can leave unscaled tracking rectangles
        // inside the native glass container on a very narrow display.
        let slot = min(50, floor((layoutWidth - 2 * gap - 144 - 8 - 48) / 4))
        Handoff(expanded) { shares in
            HStack(spacing: gap * scale) {
                HStack(spacing: 0) {
                    ForEach(Item.tools, id: \.self) { item in
                        shortcut(item, slot: slot, progress: shares[item])
                    }
                }
                .padding(.horizontal, 4 * scale).frame(height: height)
                .modifier(StudioGlass(link: controls, key: "collection"))
                Spacer(minLength: 0)
                assistant(shares[.assistant])
                mainAction(shares[.commit])
            }
        }
        .frame(width: width, height: 48)
        .onChange(of: visible) { if !$0 { reset() } }
        .onDisappear { reset() }
        .task(id: target) {
            let next = target ?? .library
            guard visible, next != expanded else { return }
            // Respond with the icon first. Skip transient labels on a fast
            // sweep and bridge the exit/enter events of adjacent buttons.
            if !reduced && focused == nil && next != .commit {
                do { try await Task.sleep(for: .milliseconds(target == nil ? 65 : 42)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduced ? nil : .interactiveSpring(response: 0.32, dampingFraction: 0.84)) {
                expanded = next
            }
        }
    }

    private func reset() {
        hovered = nil
        expanded = .library
        overCommit = false
    }

    private func hover(_ item: Item, _ inside: Bool) {
        if inside { hovered = item }
        else if hovered == item { hovered = nil }
        overCommit = hovered == .commit
    }

    private func shortcut(_ item: Item, slot: CGFloat, progress: CGFloat) -> some View {
        let lit = target == item
        let active = lit && !reduced
        let iconWidth: CGFloat = item == .library ? 34 : item == .shelf ? 26 : 23
        return Button {
            switch item {
            case .library: select(.inspirationLibrary)
            case .clipboard: select(.clipboard)
            case .shelf: select(.fileShelf)
            case .insertion: insert()
            default: break
            }
        } label: {
            HStack(spacing: 0) {
                artwork(item, active: active, detail: progress)
                    .scaleEffect((active ? (item == .library ? 0.91 : 1.055) : 1) * min(1, slot / 42))
                    .offset(y: active && item == .insertion ? -0.5 : 0)
                    .animation(reduced ? nil : StudioPalette.motion, value: active)
                    .frame(width: iconWidth)
                caption(title(item), progress, width: item == .insertion ? 35 : 48, leading: 7, size: 13.5)
            }
            .foregroundStyle(StudioPalette.text)
            .scaleEffect(scale)
            .frame(width: (slot + 48 * progress) * scale, height: height)
            .background {
                Capsule().fill(StudioPalette.text.opacity(lit ? 0.095 : 0))
                    .padding(.vertical, 4 * scale).padding(.horizontal, scale)
                    .animation(reduced ? nil : StudioPalette.touch, value: lit)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused, equals: item)
        .onHover { hover(item, $0) }
        .accessibilityLabel(item == .insertion ? (quoting ? "替换所选文字" : "在光标处插入") : title(item))
        .accessibilityHint(item == .insertion ? "从剪贴板、提示词或灵感中选择内容" : "")
    }

    private func assistant(_ progress: CGFloat) -> some View {
        let active = target == .assistant && !reduced
        return Button(action: ask) {
            HStack(spacing: 0) {
                StudioMiniature(slot: .chat, active: !reduced, detail: progress)
                    .scaleEffect(active ? 0.94 : 0.9)
                    .offset(y: active ? -0.5 : 0)
                    .animation(reduced ? nil : StudioPalette.motion, value: active)
                    .frame(width: 30)
                caption(title(.assistant), progress, width: quoting ? 48 : 36, leading: 6, size: 14)
            }
            .foregroundStyle(StudioPalette.text)
            .scaleEffect(scale)
            .frame(width: (46 + 52 * progress) * scale, height: height)
            .modifier(StudioGlass(role: .control))
            .overlay(alignment: .topTrailing) {
                if attention {
                    Circle().fill(StudioPalette.attention).frame(width: 8 * scale, height: 8 * scale)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(StudioPress(radius: height / 2))
        .focused($focused, equals: .assistant)
        .onHover { hover(.assistant, $0) }
        .accessibilityLabel(quoting ? "引用所选文字问助手" : "打开助手")
        .help(quoting ? "将所选文字引用到助手输入框，确认后再发送" : "打开助手，保留速记")
    }

    private func mainAction(_ progress: CGFloat) -> some View {
        Button(action: commit) {
            HStack(spacing: 0) {
                StudioGlyph(primary == .paste ? "doc.on.clipboard" : "checkmark", 15.5, weight: .semibold)
                    .frame(width: 20)
                caption(primary.rawValue, progress, width: primary.rawValue.count == 2 ? 37 : 52, leading: 7, size: 15)
            }
            .foregroundStyle(.white)
            .scaleEffect(scale)
            .frame(width: (46 + 52 * progress) * scale, height: height)
            .modifier(StudioGlass(role: .primary, link: controls, key: "commit"))
            .contentShape(Capsule())
        }
        .buttonStyle(StudioPress(hoverFill: .white.opacity(0.14), radius: height / 2))
        .disabled(!canCommit)
        .focused($focused, equals: .commit)
        .onHover { hover(.commit, $0) }
        .accessibilityLabel(primary.rawValue)
        .help(primary == .paste ? "粘贴一次文字，不开启剪贴板记录" : primary == .save ? "保存到灵感库" : primary.rawValue)
    }

    private func caption(_ text: String, _ progress: CGFloat, width: CGFloat, leading: CGFloat, size: CGFloat) -> some View {
        // Move and fade the whole word. Clipping to the interpolated width
        // would briefly cut through a Chinese character at every handoff.
        // Reserve room for the first character before the word appears.
        // Both directions follow the same path, even if the user reverses.
        let space = progress + 0.76 * progress * (1 - progress)
        let t = min(1, max(0, (progress - 0.5) / 0.45))
        return Text(text).font(.system(size: size, weight: .semibold))
            .fixedSize()
            .frame(width: width, alignment: .leading)
            .offset(x: leading)
            .frame(width: width * space)
            .opacity(t * t * (3 - 2 * t))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func title(_ item: Item) -> String {
        switch item {
        case .library: "灵感库"
        case .clipboard: "剪贴板"
        case .shelf: "中转站"
        case .insertion: quoting ? "替换" : "插入"
        case .assistant: quoting ? "问助手" : "助手"
        case .commit: primary.rawValue
        }
    }

    @ViewBuilder private func artwork(_ item: Item, active: Bool, detail: CGFloat) -> some View {
        // The library can fan even when it is already open. For the other
        // objects the pose is a function of the shared progress alone. Leaving
        // the button mid-roll must not switch its pose before it folds back.
        switch item {
        case .library: NoteStack(open: active || receiving, filled: filled, size: 18.5, detail: detail)
        case .clipboard: StudioMiniature(slot: .clipboard, active: !reduced, detail: detail).scaleEffect(0.88)
        case .shelf: StudioMiniature(slot: .fileShelf, active: !reduced, detail: detail).scaleEffect(0.9)
        case .insertion: StudioMiniature(insertReplacing: quoting, active: !reduced, detail: detail).scaleEffect(0.89)
        default: EmptyView()
        }
    }

    /// Animate the three internal boundaries on the left and the single
    /// boundary on the right. Each pair of neighbours shares one boundary,
    /// so their actual buttons always fill the same width, even on reversal.
    private struct Handoff<Content: View>: View, Animatable {
        typealias Pair = AnimatablePair<CGFloat, CGFloat>
        var animatableData: AnimatablePair<Pair, Pair>
        let content: (Shares) -> Content

        init(_ item: Item, @ViewBuilder content: @escaping (Shares) -> Content) {
            let first = item == .clipboard || item == .shelf || item == .insertion ? 0.0 : 1.0
            animatableData = .init(.init(first, item == .shelf || item == .insertion ? 0 : 1),
                                   .init(item == .insertion ? 0 : 1, item == .assistant ? 1 : 0))
            self.content = content
        }

        var body: some View {
            let a = min(1, max(0, animatableData.first.first))
            let b = min(1, max(a, animatableData.first.second))
            let c = min(1, max(b, animatableData.second.first))
            let d = min(1, max(0, animatableData.second.second))
            content(Shares(a: a, b: b, c: c, d: d))
        }
    }

    private struct Shares {
        let a, b, c, d: CGFloat
        subscript(_ item: Item) -> CGFloat {
            switch item {
            case .library: a
            case .clipboard: b - a
            case .shelf: c - b
            case .insertion: 1 - c
            case .assistant: d
            case .commit: 1 - d
            }
        }
    }
}
