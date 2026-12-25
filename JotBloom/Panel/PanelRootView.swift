import JotBloomCore
import SwiftUI

struct PanelRootView: View {
    @State private var shelfConfirmation = false
    @ObservedObject var panelState: PanelViewState
    @ObservedObject var inspirationViewModel: InspirationInputViewModel
    @ObservedObject var clipboardViewModel: ClipboardHistoryViewModel
    @ObservedObject var inspirationLibraryViewModel: InspirationLibraryViewModel
    @ObservedObject var globalSearchViewModel: GlobalSearchViewModel
    let onSelectTab: (PanelTab) -> Void
    let onOpenLibraryInspiration: (Int64) -> Void
    let onReturnFromInspirationDetail: () -> Void
    let onSettings: () -> Void
    let onCloseSettings: () -> Void
    let dataDirectory: URL?
    var onExternalLinkOpened: () -> Void = {}
    @Environment(\.openURL) private var systemOpenURL
    var settingsModel: SettingsViewModel? = nil
    var promptModel: PromptLibraryViewModel? = nil
    var chatModel: ChatViewModel? = nil
    var assistantModel: AssistantViewModel? = nil
    var onHandInspiration: ((Inspiration) -> Void)? = nil
    var onCopyNote: (String) -> Bool = { _ in false }
    var fileShelfModel: FileShelfViewModel? = nil
    var fileShelfDrag: FileShelfDragController? = nil
    var onChatCopy: (String) -> Bool = { _ in false }

    private var confirming: Bool {
        clipboardViewModel.confirmingClear || (panelState.modern && shelfConfirmation)
    }

    var body: some View {
        Group {
            if panelState.modern { studioWindow } else { classic }
        }
        .disabled(confirming)
        .accessibilityHidden(confirming)
        .overlay {
            if panelState.modern && confirming {
                Group {
                    if clipboardViewModel.confirmingClear {
                        StudioConfirmation(
                            icon: "clipboard", title: "清空这 \(clipboardViewModel.pendingClearCount) 条剪贴板记录？",
                            message: "历史记录和其中的图片将永久删除。当前剪贴板、新复制的内容和已保存的灵感不受影响。",
                            action: "永久清空", busy: clipboardViewModel.isClearing,
                            danger: true, cancel: { clipboardViewModel.confirmingClear = false },
                            confirm: { clipboardViewModel.clearConfirmed() }
                        ).help(clipboardViewModel.clearConfirmationMessage)
                    } else if let model = fileShelfModel {
                        StudioShelfPrompt(model: model)
                    }
                }
                .padding(.top, max(0, panelState.capHeight - 18))
                .background(StudioPalette.shell)
                .transition(panelState.reducesMotion ? .identity : .opacity)
            } else if clipboardViewModel.confirmingClear {
                ZStack {
                    Color.black.opacity(0.45).contentShape(Rectangle()).onTapGesture { }
                    VStack(alignment: .leading, spacing: 18) {
                        Text("清空剪贴板历史？").font(BloomTypography.font(18, role: .label))
                        Text(clipboardViewModel.clearConfirmationMessage).font(BloomTypography.font(13)).foregroundStyle(BloomTheme.muted)
                        HStack {
                            Spacer()
                            Button("取消") { clipboardViewModel.confirmingClear = false }.buttonStyle(BloomButtonStyle()).keyboardShortcut(.cancelAction)
                            Button(clipboardViewModel.isClearing ? "正在清空…" : "确认清空") { clipboardViewModel.clearConfirmed() }.buttonStyle(BloomButtonStyle(primary: true))
                        }.disabled(clipboardViewModel.isClearing)
                    }.padding(24).frame(width: 370).modifier(BloomSurface(color: BloomTheme.well, radius: 24))
                }
            }
        }
        .animation(panelState.modern && !panelState.reducesMotion ? StudioPalette.touch : nil, value: confirming)
        .background(panelState.modern ? StudioPalette.shell : BloomTheme.surface)
        .background {
            if !panelState.modern { BloomScrollbars(reduceMotion: panelState.reducesMotion) }
        }
        .font(BloomTypography.font(13))
        .foregroundStyle(panelState.modern ? StudioPalette.text : BloomTheme.text)
        .tint(panelState.modern ? StudioPalette.signal : BloomTheme.blue)
        .environment(\.isStudio, panelState.modern)
        .environment(\.studioFilePreview, panelState.fileShelfPreview)
        .environment(\.colorScheme, panelState.tone == .dark ? .dark : .light)
        .preferredColorScheme(panelState.tone == .dark ? .dark : .light)
        .environment(\.bloomVisible, panelState.isPresented)
        .environment(\.openURL, BloomExternalLinks.action(using: systemOpenURL, onOpened: onExternalLinkOpened))
        .environment(\.bloomExpanded, panelState.isExpanded)
        .environment(\.bloomLibraryResize, panelState.libraryResize)
        .environment(\.bloomReduceMotion, panelState.reducesMotion)
        .environment(\.bloomKeyboardNavigation, panelState.keyboardNavigation)
        .onChange(of: panelState.selectedTab) { tab in
            switch tab {
            case .mirror, .fileShelf: break
            case .inspiration:
                inspirationViewModel.requestInputFocus()
            case .clipboard:
                clipboardViewModel.requestListFocus()
            case .prompts:
                promptModel?.requestFocus()
            case .chat:
                chatModel?.focus()
            case .inspirationLibrary:
                if inspirationLibraryViewModel.screen == .list {
                    inspirationLibraryViewModel.requestListFocus()
                }
            case .globalSearch:
                if !isInspirationDetailVisible {
                    globalSearchViewModel.requestInputFocus()
                }
            }
        }
    }

    @ViewBuilder private var routedContent: some View {
        if (panelState.fileShelfPreview || (!panelState.isSettingsOpen && panelState.selectedTab == .fileShelf)), let fileShelfModel, let fileShelfDrag {
            FileShelfView(model: fileShelfModel, drag: fileShelfDrag)
        } else if panelState.isSettingsOpen {
            PanelSettingsView(state: panelState, dataDirectory: dataDirectory, onBack: onCloseSettings, model: settingsModel, assistantModel: assistantModel)
        } else if isInspirationDetailVisible {
            InspirationDetailView(
                viewModel: inspirationLibraryViewModel,
                onBack: onReturnFromInspirationDetail,
                backDestinationName: detailBackDestinationName,
                onHandToAssistant: onHandInspiration,
                onCopy: onCopyNote
            )
        } else {
            switch panelState.selectedTab {
            case .inspiration:
                InspirationInputView(
                    viewModel: inspirationViewModel,
                    inputHeight: panelState.inputHeight,
                    isExpanded: panelState.isExpanded
                )
            case .mirror:
                StudioMirror(model: panelState.mirror, state: panelState)
            case .fileShelf: EmptyView()
            case .clipboard:
                ClipboardHistoryView(viewModel: clipboardViewModel, promptModel: promptModel,
                                     settings: settingsModel, openSettings: {
                    onSettings()
                    if panelState.isSettingsOpen { panelState.settingsSection = "clipboard" }
                })
            case .prompts:
                if let promptModel { PromptLibraryView(model: promptModel) }
            case .chat:
                if let chatModel, let assistantModel {
                    AssistantRootView(model: assistantModel, chat: chatModel, panel: panelState, onCopy: onChatCopy)
                } else if let chatModel { ChatView(model: chatModel, onCopy: onChatCopy, studioPanel: panelState) }
            case .inspirationLibrary:
                InspirationLibraryView(
                    viewModel: inspirationLibraryViewModel,
                    onOpen: onOpenLibraryInspiration,
                    onHandToAssistant: onHandInspiration,
                    write: { onSelectTab(.inspiration) }
                )
            case .globalSearch:
                GlobalSearchView(viewModel: globalSearchViewModel, panel: panelState)
            }
        }
    }

    private var classic: some View {
        GeometryReader { viewport in
        VStack(spacing: 0) {
            PanelChromeView(
                state: panelState,
                onSelectTab: onSelectTab,
                onSettings: onSettings
            )
                .frame(height: panelState.notchHeight)
                .bloomMeasure("chrome")
                .overlay {
                    if panelState.hasPhysicalNotch, let fileShelfDrag {
                        ShelfNotchReceiver(drag: fileShelfDrag).frame(width: panelState.notchWidth)
                    }
                }

            GeometryReader { content in
            Group {
                routedContent
            }.frame(width: content.size.width, height: content.size.height, alignment: .topLeading)
                .clipped()
            }
        }.frame(width: viewport.size.width, height: viewport.size.height, alignment: .top)
        }
        .overlay(alignment: .bottomTrailing) {
            if panelState.fileShelfPreview || (!panelState.isSettingsOpen && !(panelState.selectedTab == .prompts && panelState.isPromptEditorOpen)) { HStack(spacing: 8) {
                if !panelState.fileShelfPreview && panelState.selectedTab == .clipboard && panelState.isExpanded {
                    BloomIconButton(title: "清空剪贴板历史", symbol: "trash", destructive: true, raised: true, size: footerControlSize) { clipboardViewModel.confirmingClear = true }
                        .disabled(clipboardViewModel.items.isEmpty || clipboardViewModel.isClearing)
                }
                BloomIconButton(title: panelState.isExpanded ? "收回面板" : "展开面板", symbol: panelState.isExpanded ? "chevron.up" : "chevron.down", raised: true, size: footerControlSize) {
                panelState.toggleExpansion()
            }
            }
            .padding(.trailing, usesCompactFooter ? BloomListLayout.horizontalInset : 16)
            .bloomMeasure("panelFooterControls")
            .padding(.bottom, usesCompactFooter ? BloomListLayout.verticalInset + 1 : 16)
            }
        }
    }

    private var studioWindow: some View {
        GeometryReader { proxy in
            let parked = panelState.isParked && !panelState.fileShelfPreview
            let target = panelState.workspaceSize == .zero ? proxy.size : panelState.workspaceSize
            let strip = panelState.stripSize == .zero ? CGSize(width: proxy.size.width, height: panelState.capHeight + 4) : panelState.stripSize
            // Work at the live frame size during a normal resize. Only a
            // transition into the strip freezes the underlying document.
            let folding = parked || panelState.animatingStrip || (panelState.stripSize != .zero && proxy.size.height <= strip.height)
            let size = folding ? target : proxy.size
            let cap = panelState.capHeight
            let visibility = PanelResize.Visibility(size: proxy.size, workspace: target, bar: strip)
            let reveal = folding ? visibility.workspace : 1
            let bar = folding ? visibility.strip : 0
            let header = folding ? visibility.header : 1
            let exchanging = folding && header > 0 && bar > 0
            let sharedMark = exchanging && panelState.selectedTab == .inspiration && !panelState.isSettingsOpen &&
                panelState.insertion == nil && !panelState.fileShelfPreview &&
                !(inspirationViewModel.feedback?.savedID != nil && inspirationViewModel.text.isEmpty)
            let sharedGrip = exchanging && panelState.anchor != .notch
            studioBody(content: CGSize(width: size.width, height: max(1, size.height - cap)))
                .frame(width: size.width, height: max(1, size.height - cap))
                .modifier(StudioArrival(scene: scene, enabled: panelState.isPresented &&
                    !panelState.reducesMotion && !folding && !panelState.fileShelfPreview))
                .frame(width: proxy.size.width, height: max(1, proxy.size.height - cap), alignment: .top)
                .clipped()
                .offset(y: cap)
                .allowsHitTesting(!parked && reveal > 0.98)
                .accessibilityHidden(parked)
                .environment(\.bloomVisible, panelState.isPresented && !parked)
                .opacity(reveal)
            if folding && reveal > 0 {
                // Feather the edge crossing the document. Unfinished lines
                // must never show through the grip or the small parked shape.
                let depth = min(55, max(1, proxy.size.height - cap))
                LinearGradient(colors: [.clear, StudioPalette.shell.opacity(0.68), StudioPalette.shell],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: depth)
                    .offset(y: proxy.size.height - depth)
                    .opacity(min(1, max(0, (target.height - proxy.size.height) / 30)))
                    .allowsHitTesting(false)
            }
            if bar > 0 || parked {
                StudioStrip(state: panelState, draft: inspirationViewModel, select: onSelectTab,
                            sharingMark: sharedMark, sharingGrip: sharedGrip)
                    .frame(width: proxy.size.width, height: strip.height)
                    .offset(y: header * 35)
                    .opacity(bar).allowsHitTesting(parked && bar > 0.8)
                    .accessibilityHidden(!parked)
                    .transition(.identity)
            }
            if collectionsVisible {
                StudioCollections(selection: panelState.selectedTab, select: onSelectTab)
                    .frame(width: StudioCollections.width(in: max(1, size.width - 48)))
                    .offset(x: 24 + (proxy.size.width - size.width) * 0.5, y: cap + 2)
                    .opacity(reveal)
                    .allowsHitTesting(!parked && reveal > 0.98 && !shelfConfirmation)
                    .accessibilityHidden(parked || shelfConfirmation)
            }
            StudioHeader(state: panelState, draft: inspirationViewModel, select: onSelectTab, settings: onSettings,
                         back: onCloseSettings, guide: showGuide, settingsModel: settingsModel, detailBack: studioDetailBack,
                         sharingMark: sharedMark, sharingGrip: sharedGrip)
                .frame(width: folding ? proxy.size.width : size.width)
                .offset(y: -bar * 29)
                .opacity(header)
                .allowsHitTesting(!parked && header > 0.8 && !shelfConfirmation)
                .accessibilityHidden(parked || shelfConfirmation)
            // The mark and handle are not duplicated while the other
            // controls roll past one another. Interpolate from the live
            // bounds, so a partial pull can be reversed without a new clock.
            if sharedMark {
                StudioMark(open: !inspirationViewModel.isSaving, side: 21 + 4 * header)
                    .position(x: 29.5 + 7 * header, y: (strip.height * bar + cap * header) / 2)
                    .allowsHitTesting(false)
            }
            if sharedGrip {
                Capsule().fill(StudioPalette.tertiary.opacity(0.57 - 0.24 * header))
                    .frame(width: 20 + header * 12, height: 3 + header)
                    .position(x: proxy.size.width / 2, y: (strip.height * bar + cap * header) / 2)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            if !panelState.fileShelfPreview {
                StudioLip(state: panelState)
                    .offset(x: (proxy.size.width - 84) * 0.5, y: proxy.size.height - 17)
                    .opacity(reveal)
                    .allowsHitTesting(!parked && !shelfConfirmation)
                    .accessibilityHidden(parked || shelfConfirmation)
            }
            if !parked {
                ActivityInbox(center: panelState.activities, capHeight: cap)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            StudioDropHeader(drop: panelState.drop,
                             camera: panelState.anchor == .notch ? panelState.notchWidth : 0,
                             reduced: panelState.reducesMotion)
                .frame(width: proxy.size.width, height: parked ? strip.height : cap)
        }.clipped()
            .onPreferenceChange(StudioShelfConfirmation.self) { shelfConfirmation = $0 }
    }

    private var scene: StudioScene {
        if panelState.fileShelfPreview { return .filePreview }
        if panelState.isSettingsOpen { return .settings(panelState.showingIntro ? "intro" : panelState.settingsSection) }
        if panelState.isPromptEditorOpen || isInspirationDetailVisible { return .editor }
        let tab = panelState.selectedTab
        if let i = StudioCollections.pages.firstIndex(of: tab) { return .collection(i) }
        return tab == .globalSearch ? .search : tab == .chat ? .chat : .capture
    }

    private var collectionsVisible: Bool {
        StudioCollections.pages.contains(panelState.selectedTab) && !panelState.isSettingsOpen &&
            !panelState.fileShelfPreview && !panelState.isPromptEditorOpen && !isInspirationDetailVisible
    }

    private var studioDetailBack: (name: String, action: () -> Void)? {
        if panelState.selectedTab == .chat, case let .detail(_, fromList) = panelState.assistantRoute {
            return (fromList ? "任务" : "对话", { panelState.assistantRoute = fromList ? .tasks : .conversation })
        }
        if isInspirationDetailVisible { return (detailBackDestinationName, onReturnFromInspirationDetail) }
        if panelState.isPromptEditorOpen, let promptModel {
            return (promptModel.editorBackName, { _ = promptModel.returnFromDetail() })
        }
        return nil
    }

    private func showGuide() {
        onSettings()
        if panelState.isSettingsOpen { settingsModel?.reopenOnboarding() }
    }

    @ViewBuilder private func studioBody(content: CGSize) -> some View {
        if panelState.isSettingsOpen && !panelState.fileShelfPreview {
            if panelState.showingIntro, let settingsModel {
                StudioWelcome(model: settingsModel, anchor: panelState.anchor) {
                    onCloseSettings()
                    onSelectTab(.inspiration)
                }
            } else {
                routedContent.padding(.bottom, 10)
            }
        } else if !panelState.fileShelfPreview && panelState.selectedTab == .inspiration {
            StudioCapture(state: panelState, model: inspirationViewModel, clipboard: clipboardViewModel,
                          prompts: promptModel, select: onSelectTab, open: { id in
                onSelectTab(.inspirationLibrary)
                if panelState.selectedTab == .inspirationLibrary { onOpenLibraryInspiration(id) }
            }, cursor: panelState.draftCursor)
        } else if panelState.selectedTab == .mirror && !panelState.fileShelfPreview {
            let margin = MirrorFraming.margins(content: content, attached: panelState.anchor == .notch)
            routedContent
                .padding(.horizontal, margin.side)
                .padding(.top, margin.top)
                .padding(.bottom, MirrorFraming.bottomInset)
        } else {
            routedContent.padding(.horizontal, 12).padding(.bottom, 11)
        }
    }

    private var usesCompactFooter: Bool {
        panelState.fileShelfPreview || (!panelState.isSettingsOpen && !isInspirationDetailVisible &&
            (panelState.selectedTab == .fileShelf || panelState.selectedTab == .clipboard || panelState.selectedTab == .inspirationLibrary ||
                (panelState.selectedTab == .prompts && !panelState.isPromptEditorOpen)))
    }

    private var footerControlSize: CGFloat {
        usesCompactFooter ? BloomListLayout.controlSize : BloomTheme.buttonHeight
    }

    private var detailBackDestinationName: String {
        switch panelState.inspirationDetailOrigin {
        case .globalSearch:
            return "搜索结果"
        case .inspirationLibrary, .none:
            return "灵感库"
        }
    }

    private var isInspirationDetailVisible: Bool {
        guard inspirationLibraryViewModel.screen == .detail else { return false }
        switch panelState.inspirationDetailOrigin {
        case .inspirationLibrary:
            return panelState.selectedTab == .inspirationLibrary
        case .globalSearch:
            return panelState.selectedTab == .globalSearch
        case .none:
            return false
        }
    }
}

/// Collapse only after the system accepts the external URL handoff.
enum BloomExternalLinks {
    static func action(using system: OpenURLAction, onOpened: @escaping () -> Void) -> OpenURLAction {
        OpenURLAction { url in
            system(url) { accepted in if accepted { onOpened() } }
            return .handled
        }
    }
}

struct ShelfNotchReceiver: NSViewRepresentable {
    let drag: FileShelfDragController
    func makeNSView(context: Context) -> NotchDropView { let view = NotchDropView(frame: .zero); view.fileShelf = drag; return view }
    func updateNSView(_ view: NotchDropView, context: Context) { view.fileShelf = drag }
}


private struct StudioShelfPrompt: View {
    @ObservedObject var model: FileShelfViewModel
    var body: some View {
        StudioConfirmation(icon: "tray", title: "移出中转站的全部 \(model.items.count) 项？",
                           message: "包含筛选隐藏的项目。原文件会保留在原处。",
                           action: "全部移出", busy: model.busy,
                           danger: false, cancel: { model.confirmingClear = false },
                           confirm: { Task { await model.clearConfirmed() } })
    }
}

/// A short, reversible change to the current surface. Keep the camera free
/// and do not introduce a second panel or make a destructive action default.
private struct StudioConfirmation: View {
    let icon: String
    let title: String
    let message: String
    let action: String
    let busy: Bool
    let danger: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 26, weight: .medium))
                .foregroundStyle(StudioPalette.signal)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(message).font(.system(size: 12.5)).foregroundStyle(StudioPalette.secondary)
                .lineSpacing(3).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 370)
            HStack(spacing: 10) {
                Button(action: cancel) {
                    Text("取消").frame(width: 104, height: 37)
                        .background(StudioPalette.well, in: Capsule())
                }.keyboardShortcut(.cancelAction)
                    .buttonStyle(StudioPress(radius: 19))
                Button(action: confirm) {
                    Group {
                        if busy { ProgressView().controlSize(.small) } else { Text(action) }
                    }
                    .frame(width: 104, height: 37)
                    .foregroundStyle(danger ? Color.red : StudioPalette.signal)
                    .background(danger ? Color.red.opacity(0.12) : StudioPalette.selection, in: Capsule())
                }.buttonStyle(StudioPress(radius: 19))
            }.font(.system(size: 13, weight: .semibold)).disabled(busy).padding(.top, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}
