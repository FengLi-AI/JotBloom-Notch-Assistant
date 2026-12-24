import Combine
import JotBloomCore
import SwiftUI

extension InspirationCategory {
    var studioName: String {
        switch self {
        case .article: return "文章"
        case .work: return "作品"
        case .product: return "产品"
        case .idea: return "想法"
        }
    }

    var studioSymbol: String {
        switch self {
        case .article: return "doc.text"
        case .work: return "paintbrush.pointed"
        case .product: return "cube"
        case .idea: return "lightbulb"
        }
    }
}

extension Inspiration {
    /// Keep the original text in the editor. In a read-only preview suppress
    /// the repeated first line when it was also used to generate the heading.
    var readableBody: String {
        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heading.isEmpty, body.hasPrefix(heading) else { return body }
        let remainder = body.dropFirst(heading.count)
        guard remainder.isEmpty || remainder.first?.isNewline == true else { return body }
        return String(remainder.drop(while: \.isNewline))
    }
}

struct InspirationLibraryView: View {
    @ObservedObject var viewModel: InspirationLibraryViewModel
    let onOpen: (Int64) -> Void
    var onHandToAssistant: ((Inspiration) -> Void)? = nil
    var write: () -> Void = {}

    @Environment(\.bloomReduceMotion) private var reduceMotion
    @Environment(\.bloomLibraryResize) private var resize
    @Environment(\.bloomExpanded) private var expanded
    @Environment(\.isStudio) private var studio
    @State private var listFocused = false
    @StateObject private var libraryDrag = BloomLibraryDrag()

    var body: some View {
        listScreen
            .onPreferenceChange(BloomLibraryFrames.self) { libraryDrag.measured($0) }
            .onDisappear { libraryDrag.reset() }
            .onChange(of: viewModel.filterCategory) { _ in libraryDrag.reset() }
    }

    private var listScreen: some View {
        VStack(spacing: BloomListLayout.spacing) {
            BloomAdaptiveLibrary(kind: .inspirations, expanded: expanded, sidebar: { categoryRail }, filters: { categoryFilters }) { layout in
                    Group {
                        if studio, viewModel.items.isEmpty, viewModel.isInitialLoading {
                            StudioReading(label: "正在读取灵感库")
                        } else if !viewModel.isReady, viewModel.isInitialLoading {
                            ProgressView()
                                .controlSize(.small)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .accessibilityLabel("正在读取灵感库")
                        } else if !viewModel.isReady {
                            initialLoadFailure
                        } else if viewModel.items.isEmpty {
                            if studio {
                                if viewModel.filterCategory == nil {
                                    StudioEmpty(symbol: "rectangle.stack", title: "灵感库还是空的",
                                                detail: "用速记写下想法，或把一段文字拖到面板顶栏。", button: "去速记", action: write)
                                } else {
                                    StudioEmpty(symbol: "folder", title: "这个分类还没有灵感",
                                                detail: "打开一条灵感，可以在底部修改分类。", button: "查看全部") { viewModel.filter(nil) }
                                }
                            } else {
                                Text(viewModel.filterCategory == nil ? "暂无内容" : "这个分类还没有灵感\n可在灵感详情中修改分类")
                                    .font(BloomTypography.font(13)).foregroundColor(BloomTheme.muted)
                                    .multilineTextAlignment(.center)
                            }
                        } else {
                            if studio {
                                studioList(layout)
                            } else {
                                inspirationList(layout: layout)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .allowsHitTesting(!viewModel.switchingCategory)
                    .bloomMeasure("libraryViewport")
            }

            BloomListFooter(help: "↑↓：选择 · Enter：打开详情\n⌘Delete：删除，可撤销\n按住行左侧拖动柄排序，右键可上移 / 下移") {
                if let feedback = viewModel.feedback {
                    listFeedback(feedback)
                } else {
                    Text(studio ? "\(viewModel.items.count) 条灵感" : "已加载 \(viewModel.items.count) 条灵感")
                        .opacity(studio && viewModel.items.isEmpty && viewModel.isInitialLoading ? 0 : 1)
                        .bloomMeasure("libraryFooterText")
                }
            }
        }
        .padding(.horizontal, BloomListLayout.horizontalInset)
        .padding(.vertical, studio ? 2 : BloomListLayout.verticalInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BloomListFocusTarget(request: viewModel.listFocusRequest, isFocused: $listFocused))
    }

    private var categoryRail: some View {
        ScrollView {
            VStack(spacing: 4) {
                category("全部", symbol: "square.grid.2x2", value: nil)
                category("文章", symbol: "doc.text", value: .article)
                category("作品", symbol: "paintbrush.pointed", value: .work)
                category("产品", symbol: "cube", value: .product)
                category("idea", symbol: "lightbulb", value: .idea)
            }.padding(4)
        }.bloomMeasure("categoryRail")
            .scrollIndicators(.hidden)
    }

    @ViewBuilder private var categoryFilters: some View {
        if studio {
            Menu {
                Button {
                    libraryDrag.reset()
                    viewModel.filter(nil)
                } label: {
                    Label("全部灵感", systemImage: viewModel.filterCategory == nil ? "checkmark" : "rectangle.stack")
                }
                Divider()
                ForEach([InspirationCategory.article, .work, .product, .idea], id: \.self) { item in
                    Button {
                        libraryDrag.reset()
                        viewModel.filter(item)
                    } label: {
                        Label(item.studioName, systemImage: viewModel.filterCategory == item ? "checkmark" : item.studioSymbol)
                    }
                }
            } label: {
                StudioFilterLabel(title: viewModel.filterCategory?.studioName ?? "全部分类", active: viewModel.filterCategory != nil)
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(StudioPress(radius: 15))
                .disabled(viewModel.isReordering).help("按分类查看灵感")
        } else { classicFilters }
    }

    private var classicFilters: some View {
        HStack(spacing: 4) {
            categoryFilter("全部", value: nil)
            categoryFilter("文章", value: .article)
            categoryFilter("作品", value: .work)
            categoryFilter("产品", value: .product)
            categoryFilter(studio ? "想法" : "idea", value: .idea)
            Spacer(minLength: 0)
        }.disabled(viewModel.isReordering)
    }

    private func categoryFilter(_ title: String, value: InspirationCategory?) -> some View {
        BloomLibraryFilter(title: title, active: viewModel.filterCategory == value) {
            libraryDrag.reset(); viewModel.filter(value)
        }
    }

    private func category(_ title: String, symbol: String, value: InspirationCategory?) -> some View {
        BloomLibrarySidebarButton(title: title, symbol: symbol, active: viewModel.filterCategory == value) {
            libraryDrag.reset(); viewModel.filter(value)
        }.disabled(viewModel.isReordering)
            .help("显示\(title)灵感")
            .accessibilityLabel("\(title)灵感")
    }

    private func studioList(_ layout: LibraryLayoutMetrics) -> some View {
        let amount = min(1, max(0, (layout.gridWidth - 544) / 130))
        let width = max(1, layout.gridWidth * (1 - 0.55 * amount))
        return HStack(alignment: .top, spacing: 0) {
            inspirationList(layout: layout, previewing: amount > 0.79)
                .frame(width: width)
            if amount > 0, let item = viewModel.selectedItem ?? viewModel.items.first {
                HStack(spacing: 12) {
                    Rectangle().fill(StudioPalette.hairline).frame(width: 0.6)
                    readingPane(item)
                }
                .padding(.leading, 12)
                .frame(width: max(320, layout.gridWidth - width), alignment: .leading)
                .frame(width: max(0, layout.gridWidth - width), alignment: .leading)
                .clipped().opacity(Double(amount * amount))
                .allowsHitTesting(amount > 0.79)
            }
        }
    }

    private func readingPane(_ item: Inspiration) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Text(item.category.studioName).foregroundStyle(StudioPalette.signal)
                Text(SavedTime.text(item.createdAtUTCms)).foregroundStyle(StudioPalette.tertiary)
                    .lineLimit(1).truncationMode(.head)
            }.font(.system(size: 11, weight: .medium))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !title.isEmpty {
                        Text(title).font(.system(size: 21, weight: .semibold)).lineSpacing(3)
                    }
                    let remainder = item.readableBody
                    if !remainder.isEmpty {
                        Text(remainder).font(.system(size: 15)).lineSpacing(6)
                    }
                }
                .textSelection(.enabled)
                .foregroundStyle(StudioPalette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.id(item.id)
            HStack(spacing: 8) {
                Button { onOpen(item.id) } label: {
                    BloomActionLabel(title: "编辑", symbol: "square.and.pencil")
                }.buttonStyle(BloomButtonStyle(primary: true))
                if let onHandToAssistant {
                    Button { onHandToAssistant(item) } label: {
                        BloomActionLabel(title: "交给助手", symbol: "sparkles")
                    }.buttonStyle(BloomButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.vertical, 9).padding(.horizontal, 6)
    }

    private func inspirationList(layout: LibraryLayoutMetrics, previewing: Bool = false) -> some View {
        ScrollViewReader { proxy in
            StudioScroll {
                LazyVStack(spacing: BloomListLayout.rowSpacing) {
                    ForEach(viewModel.items) { inspiration in
                        InspirationLibraryRow(
                            inspiration: inspiration,
                            isSelected: viewModel.selectedID == inspiration.id,
                            onSelect: { viewModel.select(inspiration.id) },
                            onOpen: { onOpen(inspiration.id) },
                            onDelete: {
                                viewModel.select(inspiration.id)
                                viewModel.delete(identifier: inspiration.id)
                            },
                            onHandToAssistant: onHandToAssistant.map { action in { action(inspiration) } },
                            drag: libraryDrag,
                            onMove: { viewModel.move($0, relativeTo: $1, after: $2) },
                            rowHeight: layout.cardHeight,
                            compact: !layout.showsSidebar,
                            previewing: previewing
                        )
                        .id(inspiration.id)
                        .modifier(BloomReorder(id: inspiration.id, drag: libraryDrag))
                        .contextMenu {
                            if let index = viewModel.items.firstIndex(where: { $0.id == inspiration.id }) {
                                Button("上移") { if index > 0 { viewModel.move(inspiration.id, relativeTo: viewModel.items[index - 1].id) } }.disabled(index == 0 || viewModel.isReordering)
                                Button("下移") { if index + 1 < viewModel.items.count { viewModel.move(inspiration.id, relativeTo: viewModel.items[index + 1].id, after: true) } }.disabled(index + 1 == viewModel.items.count || viewModel.isReordering)
                            }
                        }
                        .onAppear {
                            viewModel.loadNextPageIfNeeded(
                                currentItemID: inspiration.id
                            )
                        }
                    }

                    if viewModel.isLoadingNextPage {
                        ProgressView()
                            .controlSize(.small)
                            .frame(height: 28)
                            .accessibilityLabel("正在加载更多灵感")
                    }
                }
            }
            .modifier(StudioSortArea(drag: libraryDrag, order: viewModel.items.map(\.id), reader: proxy,
                move: { viewModel.move($0, relativeTo: $1, after: $2) }) { id in
                    if let item = viewModel.items.first(where: { $0.id == id }) {
                        InspirationLibraryRow(inspiration: item, isSelected: true, onSelect: {}, onOpen: {},
                            onDelete: {}, drag: libraryDrag, onMove: { _,_,_ in },
                            rowHeight: layout.cardHeight, compact: true, previewing: previewing)
                    }
                })
            .onAppear { if let id = viewModel.selectedID { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: resize == nil) { settled in if settled, let id = viewModel.selectedID { proxy.scrollTo(id) } }
            .onChange(of: viewModel.selectedID) { identifier in
                guard let identifier, !libraryDrag.settling else { return }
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

    private var initialLoadFailure: some View {
        VStack(spacing: 8) {
            Text(viewModel.feedback?.message ?? "无法读取灵感库，请重新打开。")
                .font(BloomTypography.font(13))
                .foregroundColor(BloomTheme.muted)
            Button("重试") {
                viewModel.retryInitialLoad()
            }
            .buttonStyle(BloomButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func listFeedback(
        _ feedback: InspirationLibraryFeedback
    ) -> some View {
        HStack(spacing: 8) {
            if feedback.kind == .loadMoreError {
                Button(feedback.message) {
                    viewModel.loadNextPage()
                }
                .buttonStyle(.plain)
                .foregroundColor(studio ? StudioPalette.signal : BloomTheme.blue)
                .accessibilityHint("重新加载下一页")
            } else {
                Text(feedback.message)
                    .foregroundColor(BloomTheme.muted)
            }

            if feedback.kind == .deleted, viewModel.canUndo {
                Button("撤销") {
                    viewModel.undoDeletion()
                }
                .buttonStyle(.plain)
                .font(BloomTypography.font(12, role: .label))
                .foregroundColor(studio ? StudioPalette.signal : BloomTheme.blue)
            }
        }
        .font(BloomTypography.font(11))
        .help(feedback.message)
        .accessibilityElement(children: .contain)
    }
}
