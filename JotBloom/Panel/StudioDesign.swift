import AppKit
import SwiftUI
import JotBloomCore

private enum StudioKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var isStudio: Bool {
        get { self[StudioKey.self] }
        set { self[StudioKey.self] = newValue }
    }
}

/// A neutral blue-black frame blends into the camera. Use saturated blue
/// only on the main action, lighter blue for text on a dark background.
enum StudioPalette {
    static let shell = BloomTheme.adaptive(dark: (0, 0, 0), light: (250, 251, 255))
    static let page = shell
    static let well = BloomTheme.adaptive(dark: (22, 22, 25), light: (237, 240, 248))
    static let raised = BloomTheme.adaptive(dark: (39, 39, 44), light: (224, 229, 241))
    static let text = BloomTheme.adaptive(dark: (253, 253, 255), light: (16, 17, 25))
    static let secondary = BloomTheme.adaptive(dark: (188, 188, 197), light: (69, 73, 91))
    static let tertiary = BloomTheme.adaptive(dark: (147, 148, 160), light: (102, 106, 124))
    static let line = BloomTheme.adaptive(dark: (54, 54, 62), light: (210, 214, 225))
    static let hairline = BloomTheme.adaptive(dark: (36, 36, 42), light: (222, 225, 236))
    static let signal = BloomTheme.adaptive(dark: (103, 181, 255), light: (1, 91, 225))
    static let solid = BloomTheme.adaptive(dark: (22, 105, 251), light: (0, 96, 238))
    static let selection = BloomTheme.adaptive(dark: (13, 34, 61), light: (222, 235, 255))
    static let paper = solid
    static let ink = Color.white
    static let attention = BloomTheme.adaptive(dark: (255, 181, 86), light: (168, 76, 0))
    static let motion = Animation.interactiveSpring(response: 0.34, dampingFraction: 0.81, blendDuration: 0.1)
    static let touch = Animation.easeOut(duration: 0.13)

    static func mapped(_ color: Color) -> Color {
        if color == BloomTheme.well { return well }
        if color == BloomTheme.surface { return page }
        if color == BloomTheme.shell { return shell }
        if color == BloomTheme.raised { return raised }
        if color == BloomTheme.libraryCard { return well }
        if color == BloomTheme.userBubble || color == BloomTheme.selected { return selection }
        return color
    }
}

private struct BloomLinkTone: ViewModifier {
    @Environment(\.isStudio) private var studio
    func body(content: Content) -> some View {
        content.foregroundStyle(studio ? StudioPalette.signal : BloomTheme.blue)
    }
}

extension View {
    func bloomLinkTone() -> some View { modifier(BloomLinkTone()) }
}

struct StudioPress: ButtonStyle {
    var hoverFill: Color = StudioPalette.text.opacity(0.075)
    var radius: CGFloat = 10
    var disabledOpacity = 0.46
    @Environment(\.isEnabled) private var enabled
    @Environment(\.bloomReduceMotion) private var reduceMotion
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hoverFill.opacity(hover && enabled ? 1 : 0),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : disabledOpacity)
            .contentShape(Rectangle())
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.95)
            .onHover { hover = $0 }
            .animation(reduceMotion ? nil : StudioPalette.touch, value: hover)
            .animation(reduceMotion ? nil : StudioPalette.touch, value: configuration.isPressed)
    }
}

struct StudioGlyph: View {
    let name: String
    let size: CGFloat
    var weight: Font.Weight = .medium

    init(_ name: String, _ size: CGFloat = 15, weight: Font.Weight = .medium) {
        self.name = name
        self.size = size
        self.weight = weight
    }

    @Environment(\.displayScale) private var scale

    /// Shift only the glyph, never the tap target. These are optical
    /// corrections at 16 pt for asymmetrical symbols in a square cell.
    private var opticalOffset: CGSize {
        let delta: (CGFloat, CGFloat)
        switch name {
        case "clipboard": delta = (0, -0.85)
        case "tray", "sparkles", "checkmark", "star": delta = (0, -0.5)
        case "square.and.arrow.up", "tray.and.arrow.down", "pencil.line": delta = (0, -1)
        case "plus.bubble", "questionmark.bubble", "bubble.left", "rectangle.stack": delta = (0, 0.5)
        case "pin.fill", "arrow.up": delta = (0, 0.85)
        case "chevron.left", "text.alignleft": delta = (0.6, 0)
        case "chevron.right": delta = (-0.85, 0)
        case "checklist", "doc.badge.plus": delta = (1, 0.25)
        case "arrow.up.right", "doc.on.clipboard": delta = (-0.7, 0.5)
        case "folder.badge.plus": delta = (-1, 0)
        case "square.and.pencil": delta = (-0.5, -0.5)
        default: return .zero
        }
        let pixels = max(1, scale)
        func aligned(_ points: CGFloat) -> CGFloat {
            (points * min(1.2, size / 16) * pixels).rounded() / pixels
        }
        return CGSize(width: aligned(delta.0), height: aligned(delta.1))
    }

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: weight))
            .symbolRenderingMode(.monochrome)
            .offset(opticalOffset)
            .accessibilityHidden(true)
    }
}

struct StudioTool: View {
    let title: String
    let symbol: String
    var active = false
    var size: CGFloat = 31
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            StudioGlyph(symbol, 14)
                .frame(width: size, height: size)
                .foregroundStyle(active ? StudioPalette.signal : StudioPalette.secondary)
                .background(active ? StudioPalette.signal.opacity(0.13) : .clear, in: Circle())
        }
        .buttonStyle(StudioPress(radius: size / 2))
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(title)
    }
}

@MainActor protocol StudioSharingWindow: AnyObject {
    func share(_ text: String, from anchor: NSView)
}

/// Resolve the actual selection at mouse-down, including a selection which
/// has changed length since SwiftUI last laid out the label. No general
/// pasteboard is involved. Declining an invalid selection never sends more.
struct StudioShare: View {
    let title: String
    var caption: String? = nil
    let content: @MainActor () -> String?
    @State private var anchor = Anchor()

    private final class Anchor { weak var view: NSView? }
    private struct Mount: NSViewRepresentable {
        let anchor: Anchor
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            anchor.view = view
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }

    var body: some View {
        Button {
            guard let view = anchor.view, let parent = view.window as? StudioSharingWindow,
                  let text = content(), !text.isEmpty else { return }
            parent.share(text, from: view)
        } label: {
            HStack(spacing: 6) {
                StudioGlyph("square.and.arrow.up", caption == nil ? 14 : 12.5)
                if let caption { Text(caption).font(.system(size: 12)).monospacedDigit().lineLimit(1) }
            }
            .padding(.horizontal, caption == nil ? 0 : 6)
            .frame(minWidth: 31, minHeight: caption == nil ? 31 : 25)
            .foregroundStyle(StudioPalette.secondary)
            .contentShape(Rectangle())
            .background(Mount(anchor: anchor).allowsHitTesting(false))
        }
        .buttonStyle(StudioPress(radius: 15))
        .help(title + "，也可直接拖到其他应用")
        .accessibilityLabel(title)
        .accessibilityHint("也可以拖到其他应用")
        .onDrag {
            guard let value = content(), !value.isEmpty else { return NSItemProvider() }
            return NSItemProvider(object: value as NSString)
        } preview: {
            HStack(spacing: 7) {
                StudioGlyph("text.alignleft", 14).foregroundStyle(StudioPalette.signal)
                Text(caption ?? "灵感全文").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(StudioPalette.text)
            }.padding(.horizontal, 15).frame(height: 36)
                .background(StudioPalette.well, in: Capsule())
                .overlay(Capsule().strokeBorder(StudioPalette.text.opacity(0.16), lineWidth: 0.7))
        }
    }
}

/// Labelled controls for modes that share the same workspace. Selection
/// always has both a solid backing and a different text colour.
struct StudioSegment: View {
    let title: String
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { StudioGlyph(symbol, 12) }
                Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 11).frame(minHeight: 30)
            .foregroundStyle(selected ? StudioPalette.signal : StudioPalette.secondary)
            .background(selected ? StudioPalette.selection : .clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(StudioPress(radius: 9))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StudioKeycap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .monospacedDigit().fixedSize()
            .padding(.horizontal, 4).frame(minWidth: 18, minHeight: 17)
            .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// Two curved leaves share the base of the pen stroke. Their aperture also
/// expresses the state of the note in the narrow strip.
struct StudioMark: View {
    var open = true
    var side: CGFloat = 20
    @Environment(\.bloomReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            BloomVane(left: true)
                .fill(LinearGradient(colors: Self.colors(left: true),
                                     startPoint: .topLeading, endPoint: .bottom))
                .rotationEffect(.degrees(open ? 0 : 18), anchor: .bottom)
            BloomVane(left: false)
                .fill(LinearGradient(colors: Self.colors(left: false),
                                     startPoint: .topTrailing, endPoint: .bottomLeading))
                .rotationEffect(.degrees(open ? 0 : -14), anchor: .bottom)
        }
        .frame(width: side, height: side)
        .animation(reduceMotion ? nil : .interpolatingSpring(stiffness: 260, damping: 15), value: open)
        .accessibilityHidden(true)
    }

    static func colors(left: Bool) -> [Color] {
        if left {
            return [Color(red: 0.47, green: 0.92, blue: 1),
                    Color(red: 0.11, green: 0.51, blue: 1),
                    Color(red: 0.08, green: 0.27, blue: 0.98)]
        }
        return [Color(red: 0.86, green: 0.97, blue: 1),
                Color(red: 0.29, green: 0.79, blue: 1),
                Color(red: 0.12, green: 0.45, blue: 1),
                Color(red: 0.17, green: 0.24, blue: 0.96)]
    }

    struct BloomVane: Shape {
        let left: Bool
        func path(in rect: CGRect) -> Path {
            Path(Self.path(left: left, in: rect))
        }

        static func path(left: Bool, in rect: CGRect) -> CGPath {
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                .init(x: rect.minX + x * rect.width / 32, y: rect.minY + y * rect.height / 32)
            }
            let p = CGMutablePath()
            if left {
                p.move(to: pt(3, 7))
                p.addCurve(to: pt(14.6, 29.5), control1: pt(1.6, 18), control2: pt(6, 27.5))
                p.addCurve(to: pt(18.8, 19.8), control1: pt(16, 28.6), control2: pt(19.4, 24.5))
                p.addCurve(to: pt(5.1, 5.1), control1: pt(18.1, 10.5), control2: pt(10.5, 6))
                p.addQuadCurve(to: pt(3, 7), control: pt(3.2, 4.8))
            } else {
                p.move(to: pt(13, 29.2))
                p.addCurve(to: pt(27.8, 2.5), control1: pt(11.3, 14.2), control2: pt(18.3, 5.4))
                p.addQuadCurve(to: pt(30, 4.4), control: pt(30.1, 1.7))
                p.addCurve(to: pt(14.4, 29.7), control1: pt(30, 18.9), control2: pt(23.8, 26.3))
                p.addQuadCurve(to: pt(13, 29.2), control: pt(13.5, 30))
            }
            p.closeSubpath()
            return p
        }
    }
}

/// A single key light on the leading rim of a button. Only the action that
/// commits the user's work receives a saturated fill.
struct StudioActionSurface<S: Shape>: ViewModifier {
    let shape: S
    let active: Bool
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .foregroundStyle(active ? .white : StudioPalette.text)
            .background {
                shape.fill(active ?
                    LinearGradient(colors: [Color(red: 0.15, green: 0.59, blue: 1),
                                            Color(red: 0.04, green: 0.38, blue: 1),
                                            Color(red: 0.12, green: 0.30, blue: 0.93)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing) :
                    LinearGradient(colors: [StudioPalette.raised, StudioPalette.well],
                                   startPoint: .top, endPoint: .bottom))
                    .overlay(shape.stroke(LinearGradient(colors: [
                        .white.opacity(active ? 0.48 : 0.16), .white.opacity(0.018),
                        .white.opacity(active ? 0.1 : 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            }
            .shadow(color: active ? StudioPalette.solid.opacity(scheme == .dark ? 0.24 : 0.17) : .clear, radius: 10, y: 4)
    }
}

struct StudioEmpty: View {
    let symbol: String
    let title: String
    let detail: String
    var button: String? = nil
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 8) {
            StudioGlyph(symbol, 23, weight: .regular)
                .frame(width: 32, height: 26)
                .foregroundStyle(StudioPalette.signal).padding(.bottom, 4)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail).font(.system(size: 12.5)).lineSpacing(3)
                .foregroundStyle(StudioPalette.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let button {
                Button(button, action: action)
                    .buttonStyle(BloomButtonStyle(primary: true)).padding(.top, 8)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A plain text action for the trailing edge of any library filter bar.
struct StudioAdd: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                StudioGlyph("plus", 11.5, weight: .semibold)
                Text(title).font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(StudioPalette.signal)
            .padding(.horizontal, 10).frame(height: 28)
        }.buttonStyle(StudioPress()).accessibilityLabel(title)
    }
}

/// Fast local reads finish before this indicator appears. No one-frame
/// spinner, zero counts, or empty-library call to action during a cold read.
struct StudioReading: View {
    let label: String
    @State private var waiting = false
    var body: some View {
        ZStack {
            if waiting { ProgressView().controlSize(.small).accessibilityLabel(label) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do { try await Task.sleep(nanoseconds: 155_000_000) } catch { return }
            waiting = true
        }
    }
}

/// Glass belongs on the floating control layer. Documents, lists and large
/// surfaces remain opaque, including the housing around the camera.
struct StudioGlassGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder var body: some View {
#if compiler(>=6.2)
        if #available(macOS 26, *), !opaque, contrast == .standard {
            GlassEffectContainer(spacing: 7) { content() }
        } else { content() }
#else
        content()
#endif
    }
}

struct StudioGlass: ViewModifier {
    var role: Role = .bar
    var link: Namespace.ID?
    var key = ""
    enum Role { case bar, control, primary }
    @Environment(\.controlActiveState) private var activity
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.bloomReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder func body(content: Content) -> some View {
#if compiler(>=6.2)
        if #available(macOS 26, *), !opaque, contrast == .standard {
            let glass = role == .primary ? Glass.regular.tint(StudioPalette.solid) : .regular
            let surface = content
                .background {
                    // Glass loses its tint when a pinned panel yields focus.
                    // Keep the available action readable, particularly on paper.
                    if role == .primary && enabled && activity != .key {
                        Capsule().inset(by: 0.75).fill(StudioPalette.solid.opacity(0.91))
                    }
                }
                .glassEffect(glass.interactive(!reduced && role != .bar), in: Capsule(style: .continuous))
            if let link, !reduced {
                surface.glassEffectID(key, in: link)
            } else { surface }
        } else { fallback(content) }
#else
        fallback(content)
#endif
    }

    @ViewBuilder private func fallback(_ content: Content) -> some View {
        if role == .primary && contrast == .standard {
            content.modifier(StudioActionSurface(shape: Capsule(), active: true))
        } else {
            // A continuous inset capsule can leave short straight strokes
            // outside its ends, especially as the control becomes a circle.
            let shape = Capsule(style: .circular)
            content
                .background(role == .primary ? Color(red: 0.02, green: 0.30, blue: 0.79) : StudioPalette.well, in: shape)
                .overlay(shape.strokeBorder(StudioPalette.text.opacity(contrast == .increased ? 0.52 : (scheme == .dark ? 0.13 : 0.08)),
                                            lineWidth: contrast == .increased ? 1.25 : 0.7))
        }
    }
}

/// Soften only the cut edge, never a fully visible first or last row. The
/// anchors are read by the overlay, without publishing pointer/scroll ticks
/// to an observable view model. Keep the native scroller off the content.
private struct StudioDocumentBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct StudioScroll<Content: View>: View {
    @Environment(\.isStudio) private var studio
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if studio {
            ScrollView {
                content.padding(.trailing, 10)
                    .anchorPreference(key: StudioDocumentBounds.self, value: .bounds) { $0 }
            }
            .overlayPreferenceValue(StudioDocumentBounds.self) { anchor in
                GeometryReader { viewport in
                    if let anchor {
                        let document = viewport[anchor]
                        VStack(spacing: 0) {
                            edge(top: true, overflow: -document.minY)
                            Spacer(minLength: 0)
                            edge(top: false, overflow: document.maxY - viewport.size.height)
                        }
                        .padding(.trailing, 9)
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(.trailing, -10)
        } else {
            ScrollView { content }
        }
    }

    private func edge(top: Bool, overflow: CGFloat) -> some View {
        LinearGradient(colors: [StudioPalette.shell, StudioPalette.shell.opacity(0.76), StudioPalette.shell.opacity(0)],
                       startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top)
            .frame(height: 12)
            .opacity(min(1, max(0, Double(overflow) / 8)))
    }
}
