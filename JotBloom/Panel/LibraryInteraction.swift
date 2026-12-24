import AppKit
import JotBloomCore
import SwiftUI
import UniformTypeIdentifiers

/// Shared space budget for the three compact library pages, in logical points.
enum BloomListLayout {
    static let horizontalInset: CGFloat = 12
    static let verticalInset: CGFloat = 8
    static let spacing: CGFloat = 6
    static let rowSpacing: CGFloat = 8
    static let sidebarWidth: CGFloat = 112
    static let columnSpacing: CGFloat = 12
    static let footerHeight: CGFloat = 24
    static let controlSize: CGFloat = 24

    static func time(_ milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d"
        return formatter.string(from: date)
    }
}

private enum StudioFilePreviewKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var studioFilePreview: Bool {
        get { self[StudioFilePreviewKey.self] }
        set { self[StudioFilePreviewKey.self] = newValue }
    }
}

/// Compact panels use a filter strip; browsing panels reveal the navigation rail.
struct BloomAdaptiveLibrary<Sidebar: View, Filters: View, Content: View>: View {
    let kind: LibraryLayoutMetrics.ContentKind
    let expanded: Bool
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let filters: () -> Filters
    @ViewBuilder let content: (LibraryLayoutMetrics) -> Content

    @Environment(\.bloomLibraryResize) private var resize

    @Environment(\.isStudio) private var studio
    @Environment(\.studioFilePreview) private var preview
    @Environment(\.studioListSlide) private var slide

    var body: some View {
        if studio {
            VStack(spacing: 7) {
                GeometryReader { area in
                    let leading = preview ? 0 : StudioCollections.width(in: area.size.width) + 4
                    filters().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .padding(.leading, leading)
                }.frame(height: 36)
                GeometryReader { proxy in
                    let layout = LibraryLayoutMetrics(viewport: proxy.size, kind: kind)
                    content(layout)
                        .offset(x: slide)
                        .frame(width: layout.gridWidth, height: layout.gridHeight)
                        .clipped()
                }
            }
        } else { classic }
    }

    private var classic: some View {
        GeometryReader { geometry in
            let layout = resize?.layout(for: kind) ?? LibraryLayoutMetrics(size: geometry.size, expanded: expanded, kind: kind)
            let reveal = layout.sidebarReveal
            let railWidth = min(112, max(96, geometry.size.width * 0.18))
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .leading) {
                    if reveal < 1 { filters() }
                }.frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
                    .opacity(max(0, 1 - reveal * 3)).offset(y: -6 * reveal)
                    .allowsHitTesting(resize == nil && reveal == 0)
                    .accessibilityHidden(reveal > 0)
                HStack(alignment: .top, spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        if reveal > 0 {
                            sidebar().frame(width: railWidth)
                                .overlay(alignment: .trailing) {
                                    Rectangle().fill(BloomTheme.libraryEdge).frame(width: 0.5).offset(x: 8)
                                }
                        }
                    }.frame(width: railWidth).padding(.trailing, 16)
                        .frame(width: layout.sidebarWidth + 16 * reveal, alignment: .leading)
                        .clipped().opacity(reveal * reveal)
                        .allowsHitTesting(resize == nil && reveal == 1)
                        .accessibilityHidden(reveal < 1)
                    content(layout)
                        .frame(width: layout.gridWidth, height: layout.gridHeight)
                        .clipped()
                        // Column-count changes cannot be interpolated; soften their single reflow.
                        .opacity(resize?.changesColumns(for: kind) == true ? 0.35 + 0.65 * abs(2 * (resize?.progress ?? 1) - 1) : 1)
                }.offset(y: 30 * (1 - reveal))
            }.frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .clipped()
        }
    }
}

struct BloomLibraryFilter: View {
    @Environment(\.isStudio) private var studio
    let title: String
    let active: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(BloomTypography.font(studio ? 12 : 11, role: .label))
                .foregroundStyle(active ? (studio ? StudioPalette.signal : BloomTheme.blue) : (studio ? StudioPalette.secondary : BloomTheme.muted))
                .padding(.horizontal, studio ? 12 : 10).frame(height: studio ? 28 : 24)
                .background(active ? (studio ? StudioPalette.signal : BloomTheme.blue).opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? [.isSelected] : [])
    }
}

private struct BloomCardPressedKey: PreferenceKey {
    static var defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

/// Uses the button's native pressed state, without adding a gesture that competes with scrolling or dragging.
struct BloomLibraryPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.preference(key: BloomCardPressedKey.self, value: configuration.isPressed)
    }
}

struct BloomLibraryCard: ViewModifier {
    @Environment(\.isStudio) private var studio
    enum SelectionStyle { case persistent, interaction }
    @Environment(\.bloomKeyboardNavigation) private var keyboardNavigation
    @Environment(\.bloomReduceMotion) private var reduceMotion
    @State private var pressed = false
    let selected: Bool
    var hovered = false
    var selectionStyle: SelectionStyle = .persistent
    var simple = false

    private var highlighted: Bool {
        selectionStyle == .persistent ? selected : pressed || (selected && keyboardNavigation)
    }

    @ViewBuilder func body(content: Content) -> some View {
        if studio && simple {
            content
                .background(highlighted ? StudioPalette.selection : hovered ? StudioPalette.well : Color.clear,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .bottom) {
                    if !highlighted && !hovered {
                        Rectangle().fill(StudioPalette.hairline).frame(height: 0.55)
                            .padding(.leading, 37).padding(.trailing, 8).offset(y: 3.75)
                            .allowsHitTesting(false)
                    }
                }
                .onPreferenceChange(BloomCardPressedKey.self) { pressed = $0 }
                .animation(reduceMotion ? nil : StudioPalette.touch, value: highlighted)
        } else if studio {
            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
            content
                .background(highlighted ? StudioPalette.selection : hovered ? StudioPalette.raised : StudioPalette.well, in: shape)
                .overlay {
                    shape.strokeBorder(highlighted ? StudioPalette.signal.opacity(0.6) : StudioPalette.line.opacity(hovered ? 0.72 : 0.27),
                                       lineWidth: highlighted ? 1.1 : 0.6).allowsHitTesting(false)
                }
                .onPreferenceChange(BloomCardPressedKey.self) { pressed = $0 }
                .animation(reduceMotion ? nil : StudioPalette.touch, value: highlighted)
        } else { classic(content) }
    }

    private func classic(_ content: Content) -> some View {
        content
            .background(BloomTheme.libraryCard, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10).fill(BloomTheme.blue.opacity(highlighted ? (selectionStyle == .persistent ? 0.07 : 0.035) : hovered ? 0.03 : 0))
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(highlighted ? BloomTheme.blue.opacity(selectionStyle == .persistent ? 0.8 : 0.4) : BloomTheme.libraryEdge, lineWidth: highlighted ? (selectionStyle == .persistent ? 1.2 : 1) : 0.6)
                    .allowsHitTesting(false)
            }
            .onPreferenceChange(BloomCardPressedKey.self) { pressed = $0 }
            .animation(reduceMotion || selectionStyle == .persistent ? nil : .easeOut(duration: pressed ? 0.06 : 0.18), value: highlighted)
    }
}

struct BloomLibrarySidebarButton: View {
    @Environment(\.isStudio) private var studio
    let title: String
    let symbol: String
    let active: Bool
    var count: Int? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if symbol == "clock" || symbol == "calendar" {
                    Image(systemName: symbol).font(.system(size: 14)).frame(width: 14, height: 14)
                } else {
                    BloomSymbol(symbol, size: 14)
                }
                Text(title).font(BloomTypography.font(12, role: .label)).lineLimit(1)
                Spacer(minLength: 0)
                if let count {
                    Text("\(count)").font(BloomTypography.font(10)).monospacedDigit()
                }
            }
            .foregroundStyle(active ? (studio ? StudioPalette.signal : BloomTheme.blue) : (studio ? StudioPalette.secondary : BloomTheme.muted))
            .padding(.horizontal, 9).frame(height: 32)
            .background(active ? (studio ? StudioPalette.signal : BloomTheme.blue).opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(active ? [.isSelected] : [])
    }
}

struct BloomListFooter<Content: View>: View {
    @Environment(\.isStudio) private var studio
    let help: String
    var controlCount = 1
    @ViewBuilder let content: () -> Content
    @State private var showingHelp = false

    var body: some View {
        HStack(spacing: 8) {
            content()
                .lineLimit(1)
            Spacer(minLength: 0)
            if !studio {
            BloomIconButton(title: "操作帮助", symbol: "info.circle", size: BloomListLayout.controlSize) {
                showingHelp.toggle()
            }
            .popover(isPresented: $showingHelp, arrowEdge: .bottom) {
                Text(help).font(BloomTypography.font(12)).padding(14)
                    .frame(maxWidth: 320, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
        }
        }
        .padding(.horizontal, studio ? 10 : 0)
        .font(BloomTypography.font(studio ? 11.5 : 10))
        .foregroundStyle(studio ? StudioPalette.tertiary : BloomTheme.muted)
        .padding(.trailing, studio ? 0 : CGFloat(controlCount) * (BloomListLayout.controlSize + 8))
        .frame(height: studio ? 17 : BloomListLayout.footerHeight)
    }
}

/// A stable, keyboard-accessible action area without a full row of utility icons.
struct BloomRowMenu<Content: View>: View {
    let title: String
    @Environment(\.isStudio) private var studio
    var size: CGFloat = BloomListLayout.controlSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        if studio {
            Menu(content: content) {
                StudioGlyph("ellipsis", 14, weight: .semibold)
                    .frame(width: size, height: size).foregroundStyle(StudioPalette.secondary)
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: size / 2))
                .frame(width: size, height: size).help(title).accessibilityLabel(title)
        } else {
        Menu(content: content) {
            Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .medium))
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .frame(width: size, height: size)
        .foregroundStyle(BloomTheme.muted)
        .help(title).accessibilityLabel(title)
        }
    }
}

@MainActor
final class BloomLibraryDrag: ObservableObject {
    var frames: [Int64: CGRect] = [:]
    @Published var source: Int64?
    @Published var target: Int64?
    @Published var after = false
    @Published private(set) var position: LibraryDropPosition?
    @Published private(set) var lifted = CGRect.zero
    private var initialFrame = CGRect.zero
    var handles: [Int64: CGRect] = [:]
    @Published private(set) var settling = false
    var viewport = CGRect.zero
    var order = [Int64]()
    var allowMotion = true
    var scroll: ((Int64, UnitPoint) -> Void)?
    private var grip = CGSize.zero
    private var lastPoint = CGPoint.zero
    private var edgeTask: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?

    func update(source: Int64, point: CGPoint) {
        self.source = source
        let match = frames.first { $0.key != source && $0.value.contains(point) }
        target = match?.key
        after = match.map { point.y > $0.value.midY } ?? false
    }

    func lift(start: CGPoint, point: CGPoint) {
        guard !settling else { return }
        if source == nil {
            guard let id = handles.first(where: { $0.value.insetBy(dx: -2, dy: -3).contains(start) })?.key,
                  let initial = frames[id], order.contains(id) else { return }
            initialFrame = initial
            grip = CGSize(width: start.x - initial.midX, height: start.y - initial.midY)
            source = id
        }
        lastPoint = point
        project()
        if edgeTask == nil {
            edgeTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                    guard let self, self.source != nil, !self.settling else { return }
                    self.scrollIfNeeded()
                }
            }
        }
    }

    func measured(_ value: [Int64: CGRect]) {
        frames = value
        if source != nil && !settling { project() }
    }

    private func project() {
        guard let source else { return }
        let frame = initialFrame
        let grid = frame.width < viewport.width * 0.8
        let proposed = lastPoint.x - grip.width - frame.midX
        let dx = grid ? proposed : min(3, max(-3, proposed * 0.08))
        let dy = lastPoint.y - grip.height - frame.midY
        var card = frame.offsetBy(dx: dx, dy: dy)
        card.origin.y = max(viewport.minY, min(viewport.maxY - card.height, card.minY))
        if card != lifted { lifted = card }
        let destination = LibraryDropPosition(source: source, order: order, slots: frames,
                                              viewport: viewport, pointer: lastPoint, grip: grip)
        if position != destination { position = destination }
    }

    private func scrollIfNeeded() {
        guard viewport.contains(lastPoint), let scroll else { return }
        let down = lastPoint.y >= viewport.maxY - 20
        guard down || lastPoint.y <= viewport.minY + 20 else { return }
        let indices = order.indices.filter { index in
            guard let slot = frames[order[index]] else { return false }
            return slot.intersection(viewport).height >= 0.75 * slot.height
        }
        guard let edge = down ? indices.last : indices.first else { return }
        let next = edge + (down ? 1 : -1)
        guard order.indices.contains(next) else { return }
        withAnimation(allowMotion ? .easeOut(duration: 0.15) : nil) {
            scroll(order[next], down ? .bottom : .top)
        }
    }

    func finish(_ move: (Int64, Int64, Bool) -> Void) {
        edgeTask?.cancel(); edgeTask = nil
        guard let position, !settling else { reset(); return }
        settling = true
        lifted = frames[position.target] ?? lifted
        move(position.source, position.target, position.after)
        // A failed write or a cancelled refresh must always release the lift.
        resetTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 700_000_000) } catch { return }
            self?.reset()
        }
    }

    func reset() {
        edgeTask?.cancel(); edgeTask = nil
        resetTask?.cancel(); resetTask = nil
        guard source != nil else { return }
        source = nil
        target = nil
        after = false
        position = nil
        lifted = .zero
        settling = false
    }
}

struct BloomLibraryFrames: PreferenceKey {
    static var defaultValue: [Int64: CGRect] = [:]
    static func reduce(value: inout [Int64: CGRect], nextValue: () -> [Int64: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct StudioHandleFrames: PreferenceKey {
    static var defaultValue: [Int64: CGRect] = [:]
    static func reduce(value: inout [Int64: CGRect], nextValue: () -> [Int64: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Let the viewport own the gesture. The lazy layout may recycle the
/// starting row at an edge, so a noninteractive replica follows the pointer.
struct StudioSortArea<Replica: View>: ViewModifier {
    @Environment(\.isStudio) private var studio
    @Environment(\.bloomReduceMotion) private var reduced
    @ObservedObject var drag: BloomLibraryDrag
    let order: [Int64]
    let reader: ScrollViewProxy
    let move: (Int64, Int64, Bool) -> Void
    @ViewBuilder var replica: (Int64) -> Replica
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        if studio {
            content
                .onPreferenceChange(StudioHandleFrames.self) { drag.handles = $0 }
                .background {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .global)
                    Color.clear
                        .onAppear {
                            drag.viewport = frame
                            drag.order = order
                            drag.allowMotion = !reduced
                            drag.scroll = { id, anchor in reader.scrollTo(id, anchor: anchor) }
                        }
                        .onChange(of: reduced) { drag.allowMotion = !$0 }
                        .onChange(of: order) { next in
                            if drag.settling || (drag.source != nil && !next.starts(with: drag.order)) { drag.reset() }
                            drag.order = next
                        }
                        .onChange(of: frame) { drag.viewport = $0 }
                        .onDisappear { drag.scroll = nil; drag.reset() }
                }
            }
            .overlay(alignment: .topLeading) {
                if let id = drag.source, !drag.lifted.isEmpty {
                    let card = drag.lifted
                    replica(id)
                        .frame(width: card.width, height: card.height)
                        .overlay {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(StudioPalette.signal.opacity(0.78), lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(0.24), radius: 7, y: 4)
                        .scaleEffect(reduced || drag.settling ? 1 : 0.985)
                        .offset(x: card.minX - drag.viewport.minX, y: card.minY - drag.viewport.minY)
                        .animation(reduced || !drag.settling ? nil : StudioPalette.touch, value: card)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .clipped()
            .simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { value in drag.lift(start: value.startLocation, point: value.location) }
                .onEnded { value in
                    guard drag.source != nil else { return }
                    drag.lift(start: value.startLocation, point: value.location)
                    drag.finish(move)
                })
            .onChange(of: dragging) { active in
                if !active && !drag.settling { drag.reset() }
            }
        } else { content }
    }
}

struct BloomReorder: ViewModifier {
    let id: Int64
    @ObservedObject var drag: BloomLibraryDrag
    @Environment(\.isStudio) private var studio
    @Environment(\.bloomReduceMotion) private var reduced

    func body(content: Content) -> some View {
        Group {
            if studio {
                let shift = drag.position?.shifts[id] ?? .zero
                content
                    .opacity(drag.source == id ? 0 : 1)
                    .offset(shift)
                    .animation(reduced || drag.source == nil ? nil : StudioPalette.touch, value: shift)
            } else {
                content.opacity(drag.source == id ? 0.65 : 1)
                    .overlay(alignment: drag.after ? .bottom : .top) {
                        if drag.target == id { Capsule().fill(BloomTheme.blue).frame(height: 2).allowsHitTesting(false) }
                    }
            }
        }
        .background(GeometryReader { geometry in
            Color.clear.preference(key: BloomLibraryFrames.self, value: [id: geometry.frame(in: .global)])
        })
        .zIndex(drag.source == id ? 10 : 0)
    }
}

struct BloomDragHandle: View {
    let id: Int64
    @ObservedObject var drag: BloomLibraryDrag
    let move: (Int64, Int64, Bool) -> Void
    @Environment(\.isStudio) private var studio
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Group {
            if studio {
                Canvas { context, rect in
                    for row in -1...1 {
                        for col in [-1.0, 1.0] {
                            let center = CGPoint(x: rect.width / 2 + 2.1 * col,
                                                 y: rect.height / 2 + CGFloat(row) * 4.1)
                            let dot = CGRect(x: center.x - 1, y: center.y - 1, width: 2, height: 2)
                            context.fill(Path(ellipseIn: dot), with: .color(hovering || drag.source == id
                                ? StudioPalette.signal : StudioPalette.tertiary))
                        }
                    }
                }
            } else {
                BloomSymbol("line.3.horizontal").font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
                    .frame(width: 20, height: 24).contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance: 5, coordinateSpace: .global)
                        .onChanged { drag.update(source: id, point: $0.location) }
                        .onEnded { value in
                            drag.update(source: id, point: value.location)
                            if let target = drag.target { move(id, target, drag.after) }
                            drag.reset()
                        })
            }
        }
        .frame(width: 20, height: 24).contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help("拖动排序，也可右键上移或下移")
        .accessibilityLabel("拖动排序")
        .accessibilityHint("也可使用记录的菜单上移或下移")
        .background {
            if studio && enabled {
                GeometryReader { proxy in
                    Color.clear.preference(key: StudioHandleFrames.self, value: [id: proxy.frame(in: .global)])
                }
            }
        }
    }
}

/// Intercepts secondary clicks only; left clicks still reach the underlying Button.
struct BloomSecondaryClick: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> SecondaryView { SecondaryView() }
    func updateNSView(_ view: SecondaryView, context: Context) { view.action = action }
    final class SecondaryView: NSView {
        var action: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.type == .rightMouseDown else { return nil }
            return super.hitTest(point)
        }
        override func rightMouseDown(with event: NSEvent) { action?() }
    }
}


/// Only the readable part of a card participates in a system drag. The
/// separate grip keeps its in-place sorting gesture, including autoscroll.
/// NSItemProvider uses the private drag pasteboard, not NSPasteboard.general.
struct StudioHandoff: ViewModifier {
    let text: String?
    let symbol: String
    var enabled = true
    var png: (@MainActor () async throws -> Data)?
    @Environment(\.isStudio) private var studio

    init(text: String?, symbol: String, enabled: Bool = true, png: (@MainActor () async throws -> Data)? = nil) {
        self.text = text
        self.symbol = symbol
        self.enabled = enabled
        self.png = png
    }

    @ViewBuilder func body(content: Content) -> some View {
        if studio, enabled, let text, !text.isEmpty {
            content
                .onDrag { NSItemProvider(object: text as NSString) } preview: {
                    stamp(String(text.prefix(86)))
                }
                .accessibilityHint("拖到其他应用插入正文")
        } else if studio, enabled, let png {
            content
                .onDrag { Self.provider(image: png) } preview: { stamp("图片") }
                .accessibilityHint("拖到其他应用插入图片")
        } else { content }
    }

    private func stamp(_ label: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(StudioPalette.signal)
            Text(label).font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(StudioPalette.text).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 14).frame(maxWidth: 230, minHeight: 36)
        .fixedSize(horizontal: true, vertical: false)
        .background(StudioPalette.well, in: Capsule())
        .overlay(Capsule().strokeBorder(StudioPalette.text.opacity(0.16), lineWidth: 0.7))
    }

    static func provider(image: @escaping @MainActor () async throws -> Data) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = "图片"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            let progress = Progress(totalUnitCount: 1)
            let request = Task { @MainActor in
                defer { progress.completedUnitCount = 1 }
                do {
                    try Task.checkCancellation()
                    let data = try await image()
                    try Task.checkCancellation()
                    completion(data, nil)
                } catch { completion(nil, error) }
            }
            progress.cancellationHandler = { request.cancel() }
            return progress
        }
        return provider
    }
}
