import AppKit
import Combine
import JotBloomCore
import SwiftUI

struct GlobalSearchView: View {
    @ObservedObject var viewModel: GlobalSearchViewModel
    @ObservedObject var panel: PanelViewState

    @Environment(\.bloomReduceMotion) private var reduceMotion
    @Environment(\.bloomExpanded) private var expanded
    @FocusState private var inputFocused: Bool
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            if panel.modern { studioContent } else {
            TextField("搜索全部内容", text: $viewModel.query)
                .textFieldStyle(.plain)
                .font(BloomTypography.font(13))
                .padding(.horizontal, 10)
                .frame(height: 36)
                .modifier(BloomSurface(color: BloomTheme.well))
                .focused($inputFocused)
                .accessibilityLabel("全局搜索")

            Spacer().frame(height: 8)

            scopeBar
                .padding(.bottom, 8)

            content

            feedbackRow
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, panel.modern ? 0 : 8)
        .padding(.bottom, panel.modern ? 6 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            DispatchQueue.main.async {
                inputFocused = true
            }
        }
        .onReceive(viewModel.$focusRequest.dropFirst()) { _ in
            DispatchQueue.main.async {
                inputFocused = true
            }
        }
    }

    @ViewBuilder private var studioContent: some View {
        let pending = viewModel.phase == .searching || viewModel.phase == .debouncing
        let home = viewModel.phase == .idle
        let destinations = viewModel.scope == .all
            ? PanelDestination.matching(viewModel.query, order: panel.preferences.order) : []
        HStack(spacing: 11) {
            ZStack {
                if busy && pending { ProgressView().controlSize(.small) }
                else { StudioGlyph("magnifyingglass", 17).foregroundStyle(StudioPalette.signal) }
            }.frame(width: 19)
            TextField("搜索内容、功能或设置", text: $viewModel.query)
                .textFieldStyle(.plain).font(.system(size: 17))
                .focused($inputFocused).accessibilityLabel("全局搜索")
                .onChange(of: viewModel.query) { text in
                    panel.launchIndex = 0
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { viewModel.selectScope(.all) }
                }
            if !viewModel.query.isEmpty {
                StudioTool(title: "清空输入", symbol: "xmark.circle.fill", size: 28) {
                    viewModel.query = ""
                    inputFocused = true
                }
            }
            if !home {
                Menu {
                    ForEach(GlobalSearchScope.allCases, id: \.self) { scope in
                        Button {
                            viewModel.selectScope(scope)
                            inputFocused = true
                        } label: {
                            let title = scope.title + (pending ? "" : "   \(viewModel.count(for: scope))")
                            if viewModel.scope == scope { Label(title, systemImage: "checkmark") }
                            else { Text(title) }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(viewModel.scope.title)
                        if viewModel.count(for: viewModel.scope) > 0 {
                            Text(String(viewModel.count(for: viewModel.scope))).monospacedDigit().foregroundStyle(StudioPalette.tertiary)
                        }
                        StudioGlyph("chevron.down", 9, weight: .bold)
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(viewModel.scope == .all ? StudioPalette.secondary : StudioPalette.signal)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(StudioPalette.well, in: Capsule())
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 15))
                .accessibilityLabel("筛选结果，当前\(viewModel.scope.title)")
                .help("按来源筛选")
            }
        }.padding(.leading, 6).frame(height: 42)
            // Don't strobe a spinner between keystrokes.
            .task(id: pending) {
                busy = false
                guard pending else { return }
                do { try await Task.sleep(nanoseconds: 360_000_000) } catch { return }
                busy = true
            }
        Rectangle().fill(StudioPalette.hairline).frame(height: 1).padding(.bottom, 6)
        if home || (!destinations.isEmpty && viewModel.snapshot.isEmpty) {
            StudioLauncher(panel: panel, destinations: destinations, home: home)
            if viewModel.phase == .failure { failureState }
        } else {
            if !destinations.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(destinations) { item in
                            Button { panel.onLaunch?(item) } label: {
                                HStack(spacing: 6) {
                                    StudioGlyph(item.symbol, 13)
                                    Text(item.title)
                                    StudioGlyph("arrow.up.right", 10)
                                }
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(StudioPalette.signal)
                                .padding(.horizontal, 10).frame(height: 29)
                                .background(StudioPalette.selection, in: Capsule())
                            }.buttonStyle(StudioPress(radius: 15)).help(item.detail)
                        }
                    }
                }.frame(height: 32).padding(.bottom, 4)
            }
            if pending && viewModel.snapshot.isEmpty {
                // Keep the launcher in place until the first result is ready.
                // A stale item under the pointer must never be actionable.
                StudioLauncher(panel: panel, destinations: PanelDestination.matching("", order: panel.preferences.order), home: true)
                    .allowsHitTesting(false).accessibilityHidden(true).opacity(0.76)
            } else {
                content.allowsHitTesting(!pending)
            }
        }
        if viewModel.feedback != nil { feedbackRow }
    }

    private var scopeBar: some View {
        HStack(spacing: 6) {
            ForEach(GlobalSearchScope.allCases, id: \.self) { scope in
                Button { viewModel.selectScope(scope) } label: {
                    HStack(spacing: 6) {
                        Text(scope.title)
                        Text(viewModel.phase == .searching || viewModel.phase == .debouncing
                             ? "…" : String(viewModel.count(for: scope)))
                            .monospacedDigit()
                    }
                }
                .buttonStyle(SearchScopeButtonStyle(selected: viewModel.scope == scope))
                .accessibilityLabel("\(scope.title)，\(viewModel.count(for: scope)) 条结果")
                .accessibilityValue(viewModel.scope == scope ? "已选中" : "未选中")
                .help("只查看\(scope.title)搜索结果，保留当前关键词")
            }
        }
        .background(alignment: .leading) {
            BloomSelectionSurface(radius: 10).frame(width: 96, height: 30)
                .offset(x: CGFloat(GlobalSearchScope.allCases.firstIndex(of: viewModel.scope) ?? 0) * 102)
                .animation(reduceMotion ? nil : BloomTheme.selectionAnimation, value: viewModel.scope)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .idle:
            stateMessage("输入关键词，搜索剪贴板、提示词和灵感（⌘F）")
        case .failure:
            failureState
        case .empty:
            VStack(spacing: 12) {
                Text("没有找到相关内容，试试更短的关键词")
                    .font(BloomTypography.font(13)).foregroundStyle(BloomTheme.muted)
                Button("清除关键词") { viewModel.query = ""; inputFocused = true }
                    .buttonStyle(BloomButtonStyle())
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .debouncing, .searching, .results:
            if viewModel.snapshot.isEmpty {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
            } else if viewModel.visibleResults.isEmpty {
                VStack(spacing: 12) {
                    Text("\(viewModel.scope.title)中没有匹配结果")
                        .font(BloomTypography.font(13)).foregroundStyle(BloomTheme.muted)
                    Button("查看全部结果") { viewModel.selectScope(.all) }
                        .buttonStyle(BloomButtonStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                resultsList
            }
        }
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            StudioScroll {
                LazyVStack(spacing: panel.modern ? 2 : expanded ? 6 : 4) {
                    ForEach(SearchResultSource.allCases, id: \.self) { source in
                        searchGroup(source, results: viewModel.displayedResults(for: source))
                    }
                }
                .padding(.bottom, panel.modern ? 3 : 28)
            }
            .id(viewModel.scope)
            .onAppear { if let id = viewModel.selectedID { proxy.scrollTo(id, anchor: .center) } }
            .task(id: expanded) {
                // The panel animates its height; restore the selected row after
                // the final viewport is laid out, including a return from editing.
                try? await Task.sleep(nanoseconds: reduceMotion ? 20_000_000 : 400_000_000)
                guard !Task.isCancelled, let id = viewModel.selectedID else { return }
                proxy.scrollTo(id, anchor: .center)
            }
            .onChange(of: viewModel.selectedID) { identifier in
                guard let identifier else { return }
                if reduceMotion {
                    proxy.scrollTo(identifier, anchor: .center)
                } else {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(identifier, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func searchGroup(
        _ source: SearchResultSource,
        results: [GlobalSearchResult]
    ) -> some View {
        if !results.isEmpty {
            if !panel.modern && viewModel.scope == .all {
                HStack {
                    Text(source.displayName)
                        .font(BloomTypography.font(11, role: .label))
                        .foregroundColor(BloomTheme.muted)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if viewModel.snapshot.results(for: source).count > 2,
                       let scope = GlobalSearchScope.allCases.first(where: { $0.source == source }) {
                        Button { viewModel.selectScope(scope) } label: {
                            Text("查看全部 \(viewModel.count(for: scope)) 条 ›")
                                .font(BloomTypography.font(11))
                                .foregroundStyle(panel.modern ? StudioPalette.signal : BloomTheme.blue)
                                .padding(.horizontal, 8).frame(minHeight: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看\(scope.title)全部 \(viewModel.count(for: scope)) 条结果")
                    }
                }
                .frame(minHeight: 28)
                .padding(.horizontal, 8)
            }

            ForEach(results) { result in
                GlobalSearchRow(
                    result: result,
                    isSelected: viewModel.selectedID == result.id && (!panel.modern || panel.keyboardNavigation),
                    isCopied: viewModel.copiedResultID == result.id,
                    onActivate: { viewModel.activate(result.id) }
                )
                .id(result.id)
            }
            if panel.modern, viewModel.scope == .all,
               let scope = GlobalSearchScope.allCases.first(where: { $0.source == source }),
               viewModel.count(for: scope) > results.count {
                Button { viewModel.selectScope(scope) } label: {
                    HStack(spacing: 5) {
                        Text("查看\(scope.title)全部 \(viewModel.count(for: scope)) 条")
                        StudioGlyph("chevron.right", 9, weight: .bold)
                    }.padding(.horizontal, 10).frame(height: 27)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(StudioPalette.signal)
                }.buttonStyle(StudioPress(radius: 12)).padding(.leading, 29)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func stateMessage(_ message: String) -> some View {
        Text(message)
            .font(BloomTypography.font(13))
            .foregroundColor(BloomTheme.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var failureState: some View {
        VStack(spacing: 8) {
            Text("无法搜索本地内容，请重试")
                .font(BloomTypography.font(13))
                .foregroundColor(BloomTheme.muted)
            Button("重试") {
                viewModel.retry()
            }
            .buttonStyle(BloomButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var feedbackRow: some View {
        if let feedback = viewModel.feedback {
            Text(feedback.message)
                .font(BloomTypography.font(11))
                .foregroundColor(
                    feedback.kind == .error
                        ? Color(nsColor: .systemRed)
                        : BloomTheme.muted
                )
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .bottomLeading)
                .padding(.trailing, 44)
                .accessibilityLabel(feedback.message)
        } else {
            Color.clear
                .frame(height: 34, alignment: .bottom)
                .accessibilityHidden(true)
        }
    }
}

private struct StudioLauncher: View {
    @ObservedObject var panel: PanelViewState
    let destinations: [PanelDestination]
    let home: Bool

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                if home {
                    HStack(spacing: 0) {
                        ForEach(Array(destinations.prefix(6).enumerated()), id: \.element.id) { index, item in
                            let selected = panel.launchIndex == index && panel.keyboardNavigation
                            Button { panel.onLaunch?(item) } label: {
                                StudioJump(item: item, selected: selected)
                            }
                            .buttonStyle(StudioPress(radius: 17))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .help(item.detail).id(item.id)
                        }
                    }
                    .padding(.vertical, 2)
                    Rectangle().fill(StudioPalette.hairline).frame(height: 1)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 0) {
                        ForEach(Array(destinations.enumerated().dropFirst(6)), id: \.element.id) { index, item in
                            row(index, item)
                        }
                    }.padding(.top, 1)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(destinations.enumerated()), id: \.element.id) { index, item in
                            row(index, item)
                        }
                    }
                }
            }
            .onChange(of: panel.launchIndex) { selection in
                if panel.keyboardNavigation, destinations.indices.contains(selection) {
                    scroll.scrollTo(destinations[selection].id)
                }
            }
        }
    }

    private func row(_ index: Int, _ item: PanelDestination) -> some View {
        let selected = panel.launchIndex == index && panel.keyboardNavigation
        return Button { panel.onLaunch?(item) } label: {
            HStack(spacing: 10) {
                StudioGlyph(item.symbol, 14).frame(width: 20)
                    .foregroundStyle(home ? StudioPalette.tertiary : StudioPalette.signal)
                Text(item.title).font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(home ? StudioPalette.secondary : StudioPalette.text).fixedSize()
                if !home {
                    Text(item.detail).font(.system(size: 12)).lineLimit(1).foregroundStyle(StudioPalette.tertiary)
                }
                Spacer(minLength: 2)
                StudioGlyph(selected ? "return" : "arrow.up.right", 10).foregroundStyle(StudioPalette.tertiary)
            }.padding(.horizontal, 10)
            .frame(height: home ? 36 : 43)
            .background(selected ? StudioPalette.selection : .clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(StudioPress(radius: 12))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item.detail)
        .id(item.id)
    }
}

/// Search can afford richer silhouettes. The smaller controls in the editor stay monochrome.
private struct StudioJump: View {
    let item: PanelDestination
    let selected: Bool
    @State private var hovered = false
    @Environment(\.bloomReduceMotion) private var reduced

    private var active: Bool { (hovered || selected) && !reduced }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if item.target == .tool(.inspiration) {
                    StudioMark(open: true, side: 28)
                } else if item.target == .tool(.inspirationLibrary) {
                    NoteStack(open: active, filled: true).scaleEffect(0.75)
                } else if case let .tool(slot) = item.target {
                    StudioMiniature(slot: slot, active: active)
                }
            }
            .frame(width: 40, height: 33)
            .offset(y: active ? -1.5 : 0)
            .scaleEffect(active ? 1.075 : 1)
            .animation(reduced ? nil : StudioPalette.motion, value: active)
            .accessibilityHidden(true)
            Text(item.title).font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(selected || hovered ? StudioPalette.text : StudioPalette.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity).frame(height: 72)
        .background(selected ? StudioPalette.selection : .clear,
                    in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(reduced ? nil : StudioPalette.touch, value: hovered)
    }
}

private struct SearchScopeButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.bloomReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BloomTypography.font(12, role: .label))
            .foregroundStyle(selected ? Color.white : BloomTheme.muted)
            .padding(.horizontal, 8).frame(width: 96, height: 30)
            .animation(reduceMotion ? nil : BloomTheme.selectionAnimation, value: selected)
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
