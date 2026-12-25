import AppKit
import SwiftUI
import JotBloomCore

extension PanelSlot {
    var studioSymbol: String {
        switch self {
        case .inspiration: return "square.and.pencil"
        case .inspirationLibrary: return "rectangle.stack"
        case .clipboard: return "clipboard"
        case .prompts: return "text.quote"
        case .fileShelf: return "tray"
        case .chat: return "sparkles"
        case .globalSearch: return "magnifyingglass"
        }
    }

    var studioTitle: String {
        self == .inspiration ? "速记" : title
    }
}

private struct StudioGrip: NSViewRepresentable {
    let move: (CGSize?) -> Void
    func makeNSView(context: Context) -> StudioGripView { StudioGripView() }
    func updateNSView(_ view: StudioGripView, context: Context) { view.move = move }
}

private final class StudioGripView: NSView {
    var move: ((CGSize?) -> Void)?
    private var start: NSPoint?
    private var dragged = false
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        dragged = false
        if event.clickCount == 2 { start = nil; move?(nil); return }
        start = NSEvent.mouseLocation
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let current = NSEvent.mouseLocation
        dragged = true
        move?(CGSize(width: current.x - start.x, height: current.y - start.y))
    }
    override func mouseUp(with event: NSEvent) {
        if dragged { move?(nil) }
        dragged = false
        start = nil
    }
}


/// The entire panel is one object. No tool rail, title bar or persistent
/// search field. The leading control always returns to the previous surface.
struct StudioHeader: View {
    @ObservedObject var state: PanelViewState
    @ObservedObject var draft: InspirationInputViewModel
    let select: (PanelTab) -> Void
    let settings: () -> Void
    let back: () -> Void
    let guide: () -> Void
    let settingsModel: SettingsViewModel?
    var detailBack: (name: String, action: () -> Void)?
    var sharingMark = false
    var sharingGrip = false
    @State private var overGrip = false
    @GestureState private var pull = CGSize.zero

    private var home: Bool { !inSettings && state.selectedTab == .inspiration && !state.fileShelfPreview }
    private var inSettings: Bool { state.isSettingsOpen && !state.fileShelfPreview }
    private var searching: Bool { !inSettings && state.selectedTab == .globalSearch }
    private var previous: PanelTab {
        if state.selectedTab == .mirror { return state.returnAfterMirror }
        return searching ? state.searchOrigin ?? .inspiration : .inspiration
    }
    private var title: String {
        if !inSettings, let detailBack { return detailBack.name }
        let tab = inSettings ? state.selectedTab : previous
        return PanelSlot(rawValue: tab.rawValue)?.studioTitle ?? "速记"
    }
    private var side: CGFloat { state.anchor == .island ? 40 : 34 }

    var body: some View {
        GeometryReader { proxy in
            let sensor = state.anchor == .notch ? state.notchWidth + 8 : min(88, proxy.size.width * 0.18)
            let wing = max(1, (proxy.size.width - sensor) / 2)
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    if inSettings && !state.showingIntro {
                        StudioSettingsMenu(state: state, model: settingsModel)
                    } else if home, state.insertion != nil {
                        Button {
                            state.finishInsertion()
                            draft.requestInputFocus()
                        } label: {
                            HStack(spacing: 5) {
                                StudioGlyph("chevron.left", 13, weight: .semibold)
                                Text("速记").font(.system(size: 14, weight: .medium))
                            }.padding(.horizontal, 10).frame(height: side)
                                .foregroundStyle(StudioPalette.secondary)
                        }.buttonStyle(StudioPress(radius: 16))
                    } else if home {
                        switcher
                    } else {
                        Button {
                            if inSettings { back() } else if let detailBack { detailBack.action() } else { select(previous) }
                        } label: {
                            HStack(spacing: 6) {
                                StudioGlyph("chevron.left", 13, weight: .semibold)
                                Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            }.padding(.horizontal, 10).frame(height: side).foregroundStyle(StudioPalette.secondary)
                        }
                        .buttonStyle(StudioPress(radius: 17))
                        .help("返回" + title)
                    }
                    Spacer(minLength: 0)
                }.padding(.leading, 17).frame(width: wing)
                center.frame(width: sensor)
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    if state.pinned && wing > side * 4 + 22 {
                        StudioTool(title: "取消固定", symbol: "pin.fill", active: true, size: side) { state.pinned = false }
                    }
                    if !inSettings && !searching && wing > side * 3 + 18 {
                        StudioTool(title: "搜索内容或功能", symbol: "magnifyingglass", size: side) { select(.globalSearch) }
                    }
                    if inSettings {
                        Button(action: back) {
                            Text("完成").font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(StudioPalette.signal).padding(.horizontal, 13).frame(height: 32)
                        }.buttonStyle(StudioPress(radius: 16))
                    } else {
                        more.overlay(alignment: .topTrailing) {
                            ActivityDot(center: state.activities).offset(x: -3, y: 4).allowsHitTesting(false)
                        }
                        Button {
                            if state.canPark { state.onPark?() }
                            else { state.onDismissPanel?() }
                        } label: {
                            StudioGlyph(state.canPark ? "chevron.up" : "xmark", 12.5, weight: .bold)
                                .foregroundStyle(StudioPalette.secondary)
                                .frame(width: side - 7, height: side - 7)
                                .background(StudioPalette.text.opacity(0.10), in: Circle())
                                .frame(width: side, height: side)
                        }.buttonStyle(StudioPress(radius: side * 0.5))
                            .accessibilityLabel(state.canPark ? "暂时停靠" : "收起")
                            .help(state.canPark ? "停靠到顶部，保留当前进度" : "收起萌生")
                    }
                }.padding(.trailing, 18).frame(width: wing)
            }.frame(height: proxy.size.height)
        }
        .frame(height: state.capHeight)
    }

    private var switcher: some View {
        Menu {
            ForEach(state.preferences.order, id: \.self) { item in
                Button {
                    if let tab = PanelTab(rawValue: item.rawValue) { select(tab) }
                } label: { Label(item.studioTitle, systemImage: item.studioSymbol) }
                if item == .chat {
                    Button { select(.mirror) } label: { Label("镜子", systemImage: "camera") }
                }
            }
            Divider()
            Button { state.onOpenTasks?() } label: { Label("任务与提醒", systemImage: "checklist") }
        } label: {
            HStack(spacing: 7) {
                StudioMark(open: !draft.isSaving, side: 25).opacity(sharingMark ? 0 : 1)
                Text("萌生").font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(StudioPalette.text).fixedSize()
                StudioGlyph("chevron.down", 9, weight: .bold).foregroundStyle(StudioPalette.tertiary)
            }.padding(.horizontal, 7).frame(height: side)
        }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 16)).fixedSize()
            .accessibilityLabel("速记，切换工具").help("切换工具")
    }

    private var more: some View {
        Menu {
            if state.selectedTab != .mirror {
                Button { state.activities.openInbox() } label: { Label("最近动态", systemImage: "bell") }
            }
            Button { state.onOpenTasks?() } label: { Label("任务与提醒", systemImage: "checklist") }
            Button { state.pinned.toggle() } label: {
                Label(state.pinned ? "取消固定" : "固定在最前", systemImage: state.pinned ? "pin.slash" : "pin")
            }
            Divider()
            Button(action: settings) { Label("设置…", systemImage: "gearshape") }
            Button(action: guide) { Label("使用指南", systemImage: "questionmark.circle") }
        } label: {
            StudioGlyph("ellipsis", 17, weight: .bold)
                .foregroundStyle(StudioPalette.secondary).frame(width: side, height: side)
        }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 16)).fixedSize()
            .accessibilityLabel("更多操作与设置").help("更多操作与设置")
    }

    @ViewBuilder private var center: some View {
        if state.anchor == .notch {
            // The physical camera toggles visibility. The wider grip below
            // it remains pull-only and never highlights the parking button.
            StudioPull(sensor: true, camera: state.cameraFrame,
                       action: { state.onDismissPanel?() }) { state.onPull?($0, $1) }
                .accessibilityHidden(true)
        } else {
            ZStack {
                Capsule().fill(StudioPalette.tertiary.opacity(overGrip ? 0.92 : 0.33))
                    .frame(width: overGrip ? 42 : 32, height: 4)
                    .opacity(sharingGrip ? 0 : 1)
                    .offset(y: state.anchor == .island && !state.reducesMotion ? min(7, max(-7, pull.height * 0.19)) : 0)
                    .animation(state.reducesMotion ? nil : StudioPalette.touch, value: overGrip)
                if state.anchor == .floating {
                    StudioGrip { state.onDragWindow?($0) }.help("拖动窗口，双击复位")
                } else {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { state.toggleExpansion() }
                        .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                            .updating($pull) { value, valueNow, _ in valueNow = value.translation }
                            .onChanged { state.onPull?($0.translation, false) }
                            .onEnded { state.onPull?($0.translation, true) })
                        .help("轻点切换大小，下拉展开，上推收起")
                }
            }.onHover { overGrip = $0 }
        }
    }
}

/// A parked note can be saved in place without taking focus. Never expose
/// the text over a different app, only the number of characters.
struct StudioStrip: View {
    @ObservedObject var state: PanelViewState
    @ObservedObject var draft: InspirationInputViewModel
    let select: (PanelTab) -> Void
    @State private var hover = false
    var sharingMark = false
    var sharingGrip = false
    private var home: Bool { state.selectedTab == .inspiration }
    private var saved: Bool { home && draft.feedback?.savedID != nil && draft.text.isEmpty }
    private var title: String {
        if home {
            if saved { return "已保存" }
            if draft.feedback?.kind == .error { return "未保存" }
            if draft.isSaving { return "保存中" }
            if draft.hasContent { return "\(draft.characterCount) 字" }
        }
        if state.selectedTab == .chat && state.assistantRoute == .tasks { return "任务" }
        return PanelSlot(rawValue: state.selectedTab.rawValue)?.studioTitle ?? "速记"
    }

    var body: some View {
        GeometryReader { geometry in
            let gap = state.anchor == .notch ? state.notchWidth : state.anchor == .floating ? 33.0 : 20.0
            // Anchor each wing to the edge of the moving surface. Widen only
            // the unoccupied middle, never the labels or button hit regions.
            let extra = state.stripSize.width > 0 ? max(0, geometry.size.width - state.stripSize.width) : 0
            let center = gap + extra
            let half = max(1, (geometry.size.width - center) / 2)
            HStack(spacing: 0) {
                Button { state.onRestore?() } label: {
                    HStack(spacing: 6) {
                        if saved {
                            StudioGlyph("checkmark.circle.fill", 19).foregroundStyle(StudioPalette.signal)
                        } else { StudioMark(open: !hover, side: 21).opacity(sharingMark ? 0 : 1) }
                        Text(title).font(.system(size: 13, weight: .semibold)).monospacedDigit().lineLimit(1)
                    }.padding(.leading, 19)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).frame(width: half)
                    .overlay {
                        StudioPull(action: { state.onRestore?() }) { state.onPull?($0, $1) }
                            .accessibilityHidden(true)
                    }
                    .onHover { hover = $0 }.help("继续" + title).accessibilityLabel("继续" + title)
                if state.anchor == .floating {
                    ZStack {
                        Capsule().fill(StudioPalette.tertiary.opacity(0.55)).frame(width: 20, height: 3)
                            .opacity(sharingGrip ? 0 : 1)
                        StudioGrip { state.onDragWindow?($0) }
                    }.frame(width: center).help("拖动工具条，双击复位")
                } else if state.anchor == .island {
                    Capsule().fill(StudioPalette.tertiary.opacity(0.6)).frame(width: gap, height: 3)
                        .opacity(sharingGrip ? 0 : 1)
                        .frame(width: center)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { state.onRestore?() }
                        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                            .onChanged { state.onPull?($0.translation, false) }
                            .onEnded { state.onPull?($0.translation, true) })
                        .help("向下拉开")
                } else {
                    StudioPull(sensor: true, action: { state.onRestore?() }) { state.onPull?($0, $1) }
                        .frame(width: center)
                        .accessibilityHidden(true)
                        .help("轻点或下拉继续")
                }
                HStack(spacing: 3) {
                    if home && (saved || draft.isSaving) {
                        StudioTool(title: saved ? "已收录，打开灵感库" : "保存中", symbol: "rectangle.stack",
                                   active: saved, size: 32) { select(.inspirationLibrary) }
                            .disabled(draft.isSaving)
                    } else if home && draft.canSave {
                        StudioTool(title: "直接保存灵感", symbol: "checkmark", active: true, size: 32) {
                            if !state.draftCursor.composing { draft.save() }
                        }
                    } else if state.activityPending {
                        StudioTool(title: "最近动态", symbol: "bell.fill", active: true, size: 32) {
                            state.activities.openInbox()
                        }
                    } else if state.assistantNeedsAttention {
                        StudioTool(title: "查看待处理任务", symbol: "checklist", active: true, size: 32) { state.onOpenTasks?() }
                    } else {
                        StudioTool(title: home ? "打开灵感库" : "速记",
                                   symbol: home ? "rectangle.stack" : "square.and.pencil", size: 32) {
                            select(home ? .inspirationLibrary : .inspiration)
                        }
                    }
                    StudioTool(title: "隐藏萌生", symbol: "xmark", size: 31) { state.onDismissPanel?() }
                }.frame(width: half)
            }.frame(height: geometry.size.height)
        }
    }
}



/// A single sliding lens covers the four places where items are kept.
/// The track stays mounted when its contents change. A scrub only navigates
/// on release so the underneath lists never churn under the pointer.
struct StudioCollections: View {
    static let pages: [PanelTab] = [.inspirationLibrary, .clipboard, .fileShelf, .prompts]
    private static let labels = ["灵感", "剪贴板", "文件", "提示词"]
    static func width(in available: CGFloat) -> CGFloat {
        min(302, max(206, (available * 0.53).rounded()))
    }

    let selection: PanelTab
    let select: (PanelTab) -> Void
    var body: some View {
        StudioPicker(labels: Self.labels, current: Self.pages.firstIndex(of: selection) ?? 0) { index in
            if selection != Self.pages[index] { select(Self.pages[index]) }
        }
    }
}

/// Both collection and assistant pages use the same scrub-to-select control.
/// Scrubbing moves only the highlight. Commit once on release, so dragging
/// across three destinations does not create or focus the intermediate views.
struct StudioPicker: View {
    let labels: [String]
    let current: Int
    var symbols: [String] = []
    var unavailable: Set<Int> = []
    var attention: Int?
    var attentionLabel = ""
    let activate: (Int) -> Void
    @GestureState private var touching: CGFloat?
    @State private var hover: Int?
    @State private var aligned: Int?
    @State private var lastTick: TimeInterval = 0
    @Environment(\.bloomReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    private var count: Int { max(1, labels.count) }

    private func index(_ point: CGFloat, _ width: CGFloat) -> Int {
        min(count - 1, max(0, Int(point / max(1, width))))
    }
    private func receive(_ index: Int) {
        guard labels.indices.contains(index), !unavailable.contains(index) else { return }
        activate(index)
    }

    var body: some View {
        GeometryReader { size in
            let w = max(6, size.size.width / CGFloat(count))
            let touch = touching ?? ((CGFloat(current) + 0.5) * w)
            let permitted = !unavailable.contains(index(touch, w))
            let position = permitted ? min(max(touch / w - 0.5, 0), CGFloat(count - 1)) : CGFloat(current)
            let target = Int(position.rounded())
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(StudioPalette.well.opacity(0.85))
                    .overlay(Capsule().strokeBorder(StudioPalette.text.opacity(0.06), lineWidth: 0.65))
                Capsule(style: .continuous)
                    .fill(scheme == .dark ? Color(white: 0.22) : Color.white)
                    .overlay(Capsule().strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.23), .white.opacity(0.035)],
                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.32 : 0.1), radius: 2, y: 1)
                    .frame(width: w - 4, height: 30)
                    .scaleEffect(x: touching == nil || reduce ? 1 : 1.11,
                                 y: touching == nil || reduce ? 1 : 1.15)
                    .offset(x: 2 + position * w)
                    .animation(reduce ? nil : .interactiveSpring(response: touching == nil ? 0.33 : 0.17,
                                                                 dampingFraction: 0.78), value: position)
                    .animation(reduce ? nil : StudioPalette.motion, value: touching != nil)
                HStack(spacing: 0) {
                    ForEach(labels.indices, id: \.self) { i in
                        segment(i, target: target, width: w)
                    }
                }
            }
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($touching) { value, touch, _ in
                    touch = abs(value.location.y - 18) < 43 ? value.location.x : nil
                }
                .onChanged { value in
                    guard !reduce, abs(value.translation.width) > 5, abs(value.location.y - 18) < 43 else { return }
                    let entry = index(value.location.x, w)
                    let from = aligned ?? index(value.startLocation.x, w)
                    guard entry != from, !unavailable.contains(entry) else { return }
                    aligned = entry
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastTick >= 0.052 {
                        lastTick = now
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                }
                .onEnded { value in
                    aligned = nil
                    let location = value.location
                    guard abs(location.y - 18) < 43, location.x > -24, location.x < size.size.width + 24 else { return }
                    receive(index(location.x, w))
                })
                .onChange(of: touching == nil) { ended in if ended { aligned = nil } }
        }.frame(height: 36)
    }

    private func segment(_ i: Int, target: Int, width: CGFloat) -> some View {
        HStack(spacing: 5) {
            if width >= 74, symbols.indices.contains(i) {
                StudioGlyph(symbols[i], 12.5, weight: .medium).accessibilityHidden(true)
            }
            Text(labels[i]).font(.system(size: width < 58 ? 12 : 13,
                                         weight: i == target ? .semibold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(i == target || hover == i ? StudioPalette.text : StudioPalette.secondary)
        .frame(width: width, height: 36)
        .overlay(alignment: .topTrailing) {
            if attention == i {
                Circle().fill(StudioPalette.attention).frame(width: 6, height: 6)
                    .padding(.trailing, 7).padding(.top, 5).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .opacity(unavailable.contains(i) ? 0.44 : 1)
        .onHover { hover = $0 ? i : hover == i ? nil : hover }
        .help(attention == i ? attentionLabel : labels[i])
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(attention == i ? attentionLabel : labels[i])
        .accessibilityAddTraits(i == current ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { receive(i) }
        .disabled(unavailable.contains(i))
    }
}

struct StudioFilterLabel: View {
    let title: String
    var active = false
    var symbol = "line.3.horizontal.decrease"
    var body: some View {
        HStack(spacing: 6) {
            StudioGlyph(symbol, 12.5, weight: .semibold)
            Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            StudioGlyph("chevron.down", 9.5, weight: .semibold)
        }.foregroundStyle(active ? StudioPalette.signal : StudioPalette.secondary)
            .padding(.horizontal, 7).frame(height: 30)
    }
}


/// A small elastic lip stays attached to the moving edge. Mouse deltas are
/// measured in screen coordinates because the view itself moves under a pull.
struct StudioLip: View {
    @ObservedObject var state: PanelViewState
    @State private var active = false
    @State private var bend: CGFloat = 0
    @State private var aligned = false

    var body: some View {
        ZStack {
            let gravity = state.isExpanded ? -1.0 : 1.0
            let offset = bend == 0 ? active ? gravity * 2.8 : 0 : max(-4, min(4, bend * 0.12))
            StudioLipLine(offset: state.reducesMotion ? 0 : offset)
                .stroke(active || bend != 0 ? StudioPalette.signal : StudioPalette.tertiary.opacity(0.55),
                        style: StrokeStyle(lineWidth: 3.3, lineCap: .round, lineJoin: .round))
                .frame(width: aligned && !state.reducesMotion ? 48 : active || bend != 0 ? 40 : 34, height: 12)
                .animation(state.reducesMotion ? nil : StudioPalette.touch, value: aligned)
                .animation(state.reducesMotion ? nil : StudioPalette.motion, value: active)
                .animation(state.reducesMotion ? nil : StudioPalette.touch, value: bend == 0)
            StudioPull(action: { state.toggleExpansion() }) { change, done in
                bend = done ? 0 : change.height
                aligned = !done && state.pullAction(change) != nil
                state.onPull?(change, done)
            }
        }.frame(width: 84, height: 16)
            .onHover { active = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.isExpanded ? "恢复常规大小" : "放大工作区")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { state.toggleExpansion() }
            .help(state.isExpanded ? "向上推或点击缩回" : state.canPark ? "点按放大，上推停靠" : "点按或下拉放大")
    }

    private struct StudioLipLine: Shape {
        var offset: CGFloat
        var animatableData: CGFloat {
            get { offset }
            set { offset = newValue }
        }
        func path(in rect: CGRect) -> Path {
            let base = rect.midY - offset * 0.4
            return Path { p in
                p.move(to: .init(x: rect.minX, y: base))
                p.addCurve(to: .init(x: rect.midX, y: base + offset),
                           control1: .init(x: rect.minX + 6, y: base),
                           control2: .init(x: rect.midX - 4, y: base + offset))
                p.addCurve(to: .init(x: rect.maxX, y: base),
                           control1: .init(x: rect.midX + 4, y: base + offset),
                           control2: .init(x: rect.maxX - 6, y: base))
            }
        }
    }
}

private struct StudioPull: NSViewRepresentable {
    var sensor = false
    var camera: CGRect?
    var action: (() -> Void)?
    var follow: (CGSize, Bool) -> Void

    func makeNSView(context: Context) -> TrackingLip { TrackingLip() }
    func updateNSView(_ view: TrackingLip, context: Context) {
        view.sensor = sensor
        view.camera = camera
        view.action = action
        view.follow = follow
    }

    final class TrackingLip: NSView {
        var sensor = false
        var camera: CGRect?
        var action: (() -> Void)?
        var follow: ((CGSize, Bool) -> Void)?
        private var origin: CGPoint?
        private var dragged = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() {
            if action != nil, camera == nil { addCursorRect(bounds, cursor: sensor ? .pointingHand : .resizeUpDown) }
        }
        override func mouseDown(with event: NSEvent) {
            // The physical notch is one persistent toggle across both windows.
            // Keep the separate double-click guard on parked strip handles.
            guard origin == nil, !sensor || camera != nil || event.clickCount == 1 else { return }
            origin = window?.convertPoint(toScreen: event.locationInWindow)
            dragged = false
        }
        private func travel(_ event: NSEvent) -> CGSize? {
            guard let origin, let point = window?.convertPoint(toScreen: event.locationInWindow) else { return nil }
            return CGSize(width: point.x - origin.x, height: origin.y - point.y)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let delta = travel(event) else { return }
            if abs(delta.width) + abs(delta.height) > 3 { dragged = true }
            if dragged { follow?(delta, false) }
        }
        override func mouseUp(with event: NSEvent) {
            guard let start = origin, let delta = travel(event) else { return }
            origin = nil
            if dragged { follow?(delta, true); return }
            if let camera, let window {
                guard HotZoneClickPolicy.isCameraTap(from: start,
                    to: window.convertPoint(toScreen: event.locationInWindow), in: camera) else { return }
            }
            action?()
        }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, origin != nil {
                origin = nil
                if dragged {
                    let release = follow
                    DispatchQueue.main.async { release?(.zero, true) }
                }
                dragged = false
            }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}

/// A route change never snapshots a note or crossfades two input methods.
/// The live destination appears on the first frame and settles into place.
/// Only the collection's viewport moves when scrubbing between libraries.
enum StudioScene: Equatable {
    case capture, collection(Int), chat, search, settings(String), editor, filePreview

    func arrival(from old: Self) -> (x: CGFloat, y: CGFloat, slide: CGFloat) {
        guard old != self else { return (0, 0, 0) }
        switch (old, self) {
        case (.filePreview, _), (_, .filePreview): return (0, 0, 0)
        case (.collection(let a), .collection(let b)):
            let distance: CGFloat = abs(b - a) == 1 ? 14 : 19
            return (0, 0, b > a ? distance : -distance)
        case (.settings, .settings): return (0, 6, 0)
        case (_, .settings), (_, .search): return (0, -9, 0)
        case (_, .editor): return (16, 0, 0)
        case (.editor, _): return (-14, 0, 0)
        case (.search, _), (.settings, _): return (0, 7, 0)
        case (.capture, .collection): return (-5, 11, 0)
        case (_, .chat): return (7, 10, 0)
        case (_, .capture): return (-10, -4, 0)
        default: return (11, 0, 0)
        }
    }
}

private enum StudioListSlide: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}
extension EnvironmentValues {
    var studioListSlide: CGFloat {
        get { self[StudioListSlide.self] }
        set { self[StudioListSlide.self] = newValue }
    }
}

struct StudioArrival: ViewModifier {
    let scene: StudioScene
    let enabled: Bool
    @State private var displayed: StudioScene?

    func body(content: Content) -> some View {
        let delta = scene.arrival(from: enabled ? displayed ?? scene : scene)
        content
            .environment(\.studioListSlide, delta.slide)
            .offset(x: delta.x, y: delta.y)
            .onAppear { displayed = scene }
            .onChange(of: scene) { next in
                guard enabled else { displayed = next; return }
                withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.88, blendDuration: 0.06)) {
                    displayed = next
                }
            }
    }
}
