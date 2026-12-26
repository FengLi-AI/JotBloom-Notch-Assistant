import AppKit
import Carbon.HIToolbox
import Combine
import JotBloomCore
import OSLog
import QuartzCore
import SwiftUI

/// Synchronize continuous motion with the display hosting this panel. A
/// disconnected screen stops its link, so an in-flight dismissal must also
/// have a way to finish offscreen. There is no clock while the panel rests.
@MainActor
final class PanelFrameClock: NSObject {
    private var linkStop: (() -> Void)?
    private var timer: Timer?
    private var check: Timer?
    private var lastFrame: CFTimeInterval = 0
    private var step: ((PanelFrameClock) -> Void)?

    init(screen: NSScreen?, classicRate: Double = 60, step: @escaping (PanelFrameClock) -> Void) {
        self.step = step
        super.init()
        if #available(macOS 14, *), let screen {
            let ceiling = Float(min(120, max(30, screen.maximumFramesPerSecond)))
            let link = screen.displayLink(target: self, selector: #selector(refresh(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, ceiling), maximum: ceiling, preferred: ceiling)
            linkStop = { link.invalidate() }
            lastFrame = CACurrentMediaTime()
            link.add(to: .main, forMode: .common)
            let safety = Timer(timeInterval: 0.07, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    guard CACurrentMediaTime() - self.lastFrame > 0.065 else { return }
                    self.linkStop?()
                    self.linkStop = nil
                    timer.invalidate()
                    self.useTimer(rate: 60)
                    self.advance()
                }
            }
            check = safety
            RunLoop.main.add(safety, forMode: .common)
        } else {
            useTimer(rate: screen.map { Double(max(30, min(120, $0.maximumFramesPerSecond))) } ?? classicRate)
        }
    }

    @objc private func refresh(_ sender: AnyObject) { advance() }

    private func advance() {
        lastFrame = CACurrentMediaTime()
        step?(self)
    }

    private func useTimer(rate: Double) {
        let fallback = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.advance()
            }
        }
        timer = fallback
        RunLoop.main.add(fallback, forMode: .common)
    }

    func invalidate() {
        step = nil
        timer?.invalidate()
        timer = nil
        check?.invalidate()
        check = nil
        linkStop?()
        linkStop = nil
    }
}

@MainActor
final class PanelController: NSObject, PanelPresenting, NSWindowDelegate, NSSharingServicePickerDelegate {
    var onRequestHide: (() -> Void)?
    private(set) var yieldingFocus = false
    private var credentialTimeout: Task<Void, Never>?
    var onCredentialPrivacyChange: ((Bool) -> Void)? {
        get { panelState.onCredentialPrivacyChange }
        set { panelState.onCredentialPrivacyChange = newValue }
    }
    var onRequestResume: (() -> Void)?
#if DEBUG
    var onDebugSettingsRequest: (() -> Void)?
#endif

    private let logger = Logger(subsystem: "com.jotbloom.mengsheng", category: "panel")
    private let inspirationViewModel: InspirationInputViewModel
    private let clipboardViewModel: ClipboardHistoryViewModel
    private let inspirationLibraryViewModel: InspirationLibraryViewModel
    private let globalSearchViewModel: GlobalSearchViewModel
    private let panelState = PanelViewState()
    var mirror: StudioMirrorModel { panelState.mirror }
    var activities: StudioActivityCenter { panelState.activities }
    private let dataDirectory: URL?
    private let settingsModel: SettingsViewModel?
    private let promptModel: PromptLibraryViewModel?
    private let chatModel: ChatViewModel?
    private let assistantModel: AssistantViewModel?
    private let fileShelfModel: FileShelfViewModel?
    private let fileShelfDrag: FileShelfDragController?
    private var fileDragActive = false
    private var shelfPreviousPreview = false
    private var shelfPreviousExpansion = false
    var onCopyNote: (String) -> Bool = { _ in false }
    var onChatCopy: (String) -> Bool = { _ in false }
    private var sharePicker: NSSharingServicePicker?
    private var systemInteractionDepth = 0
    private var focusEventGeneration: UInt64 = 0
    private var restoringSystemFocus = false
    private var suspendedForDirectorySelection = false
    private var restoreAfterDirectorySelection = false
    private var appearanceReveal: BloomThemeRevealView?
    private var closingVisual: NSWindow?
    private var closingMotion: PanelSurfaceMotion?
    private struct StudioRetraction {
        let preserveEditor: Bool
    }
    private var retraction: StudioRetraction?
    private var surfaceMotion: PanelSurfaceMotion { (panel.contentView as! PanelCanvas).surface.motion }
    private var frameAnimationTimer: PanelFrameClock?
    private var currentMetrics: ScreenMetrics?
    private var displayID: CGDirectDisplayID?
    private var floatingPositions: [CGDirectDisplayID: FloatingPanelPosition] = [:]
    private var pullStart: CGRect?
    private var alignedPull: PanelPullAction?
    private var dragStart: CGPoint?
    private var layoutQueued = false
    private var needsRestyle = false
    private var modernFrameTarget: CGRect?
    var onLayoutChange: (() -> Void)?
    var onStripChange: (() -> Void)?
    var parkedFrame: CGRect? {
        guard isParked, panelState.isPresented, let metrics = currentMetrics else { return nil }
        return layout(metrics, expanded: panelState.isExpanded).frame
    }
    var interfacePreferences: PanelPreferences { panelState.preferences }
    var usesStudio: Bool { panelState.modern }
    var retainsCopies: Bool { panelState.modern && (panelState.pinned || panelState.isParked) }
    var pasteTextOnDemand: () -> String? {
        get { panelState.pasteTextOnDemand }
        set { panelState.pasteTextOnDemand = newValue }
    }
    var studioDrop: StudioDrop { panelState.drop }
    private var expansionChangesAnimated = true
    private var expansionUpdateGeneration: UInt64 = 0
    private var detailTransitionInProgress = false
    private var promptPreviousExpansion = false
    private var cancellables: Set<AnyCancellable> = []
    private var shortcutEventMonitor: Any?
    private lazy var panel: JotBloomPanel = makePanel()
#if DEBUG
    private var automaticDismissalEnabled = true
    private var debugCloseSurface: CGSize?
    private var debugReopenSurface: CGSize?
#endif

    init(
        inspirationViewModel: InspirationInputViewModel,
        clipboardViewModel: ClipboardHistoryViewModel,
        inspirationLibraryViewModel: InspirationLibraryViewModel,
        globalSearchViewModel: GlobalSearchViewModel,
        dataDirectory: URL? = nil,
        settingsModel: SettingsViewModel? = nil,
        promptModel: PromptLibraryViewModel? = nil,
        chatModel: ChatViewModel? = nil,
        assistantModel: AssistantViewModel? = nil,
        fileShelfModel: FileShelfViewModel? = nil,
        fileShelfDrag: FileShelfDragController? = nil
    ) {
        self.inspirationViewModel = inspirationViewModel
        self.clipboardViewModel = clipboardViewModel
        self.inspirationLibraryViewModel = inspirationLibraryViewModel
        self.globalSearchViewModel = globalSearchViewModel
        self.dataDirectory = dataDirectory
        self.settingsModel = settingsModel
        self.promptModel = promptModel
        self.chatModel = chatModel
        self.assistantModel = assistantModel
        self.fileShelfModel = fileShelfModel
        self.fileShelfDrag = fileShelfDrag
        super.init()
        assistantModel?.coordinator.$tasks.sink { [weak self] tasks in
            self?.panelState.assistantNeedsAttention = tasks.contains { $0.status.group == .attention } || assistantModel?.coordinator.deliveredReminders.isEmpty == false
        }.store(in: &cancellables)
        fileShelfDrag?.panelFrame = { [weak self] in self?.panel.visibleSurface ?? .zero }
        fileShelfDrag?.onActivity = { [weak self] active in
            self?.focusEventGeneration &+= 1
            self?.fileDragActive = active
        }
        // A range belongs to a specific draft. In particular, editing in
        // Classic must not select unrelated text when switching back.
        inspirationViewModel.$text.dropFirst().sink { [weak self] incoming in
            guard let self, panelState.draftCursor.editor == nil, panelState.draftCursor.range != nil,
                  !incoming.utf16.elementsEqual(inspirationViewModel.text.utf16) else { return }
            panelState.draftCursor.range = nil
        }.store(in: &cancellables)
        panelState.observeActivity()
        panelState.mirror.systemDialog = { [weak self] in self?.setSystemInteraction($0) }
        studioDrop.signalVisible = { [weak self] in self?.activities.cameraOccupied == true }
        studioDrop.modern = { [weak self] in self?.panelState.modern == true }
        studioDrop.entryPreferences = { [weak self] in self?.panelState.preferences ?? PanelPreferences() }
        studioDrop.attached = { [weak self] in
#if JOTBLOOM_LAB
            guard ScreenLocator.labScreen != .plain else { return false }
#endif
            return self?.panelState.preferences.placement == .automatic
        }
        studioDrop.coversCamera = { [weak self] frame in
            guard let self, panelState.modern, panelState.isPresented, panelState.usesCamera else { return false }
            return panel.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        studioDrop.presented = { [weak self] in self?.panelState.isPresented == true }
        studioDrop.reduced = { [weak self] in self?.panelState.reducesMotion ?? true }
        studioDrop.canAppend = { [weak self] in
            guard let self else { return false }
            return inspirationViewModel.isReady && !inspirationViewModel.hasPendingSave &&
                !panelState.draftCursor.composing && !panelState.fileShelfPreview && !suspendedForDirectorySelection
        }
        studioDrop.append = { [weak self] text in
            guard let self, !panelState.draftCursor.composing,
                  inspirationViewModel.appendDroppedText(text) else { return false }
            panelState.draftCursor.range = NSRange(location: inspirationViewModel.text.utf16.count, length: 0)
            return true
        }
        studioDrop.reveal = { [weak self] notice in
            guard let self else { return }
            switch notice.kind {
            case .draft:
                requestSelectTab(.inspiration)
            case .text:
                requestSelectTab(.inspirationLibrary) { [weak self] in
                    if case let .saved(id?) = notice.progress {
                        self?.openInspirationFromLibrary(identifier: id)
                    }
                }
            case .files:
                requestSelectTab(.fileShelf) { [weak self] in self?.fileShelfModel?.resetFilters() }
            }
        }
        observePanelLayout()
        panelState.onChangeAppearance = { [weak self] appearance, rect in self?.changeAppearance(appearance, controlRect: rect) }
        settingsModel?.onShortcutRecordingChanged = { [weak self] active in self?.setShortcutRecording(active) }
        chatModel?.onSystemInteraction = { [weak self] in self?.setSystemInteraction($0) }
        chatModel?.onAccepted = { [weak self] in
            guard let self, panelState.selectedTab == .chat, !panelState.isSettingsOpen else { return }
            if !panelState.modern && !panelState.isExpanded { panelState.expand() }
        }
        chatModel?.onOpenSettings = { [weak self] in
            self?.openSettings()
            self?.panelState.settingsSection = "ai"
        }
        promptModel?.onEditorOpened = { [weak self] in
            guard let self else { return }
            promptPreviousExpansion = panelState.isExpanded
            panelState.isPromptEditorOpen = true
            if !panelState.modern { panelState.expand() }
        }
        promptModel?.onEditorClosed = { [weak self] in
            guard let self else { return }
            panelState.isPromptEditorOpen = false
            if !panelState.modern && !promptPreviousExpansion { panelState.collapse() }
        }
        globalSearchViewModel.onOpenPrompt = { [weak self] id in
            guard let self else { return }
            requestSelectTab(.prompts)
            guard panelState.selectedTab == .prompts else { return }
            promptModel?.openEditor(id, returnName: "搜索结果", onReturn: { [weak self] in
                guard let self else { return }
                requestSelectTab(.globalSearch)
                globalSearchViewModel.refresh(preferredID: .init(source: .prompt, recordID: id))
                globalSearchViewModel.requestInputFocus()
            })
        }
        promptModel?.$feedback.compactMap { $0 }.sink { [weak self] message in
            guard let self, panelState.selectedTab == .clipboard else { return }
            clipboardViewModel.reportSaveFeedback(message)
        }.store(in: &cancellables)

        inspirationLibraryViewModel.onRequestExpand = { [weak self] in
            guard let self, !panelState.modern else { return }
            panelState.expand()
        }
        inspirationLibraryViewModel.onDetailLoadFailure = {
            [weak self] identifier, message in
            self?.handleInspirationDetailLoadFailure(
                identifier: identifier,
                message: message
            )
        }
        globalSearchViewModel.onOpenInspiration = { [weak self] identifier in
            self?.openInspirationFromSearch(identifier: identifier)
        }

        panelState.$isExpanded
            .dropFirst()
            .sink { [weak self] isExpanded in
                // @Published emits before assignment. Resizing synchronously can
                // lay out the embedded native grid using the previous SwiftUI route.
                guard let self else { return }
                if panelState.modern {
                    queueLayout()
                    return
                }
                expansionUpdateGeneration &+= 1
                // present/dismiss own their final frame. A deferred reset must not
                // cancel the new presentation's fade and leave its alpha at zero.
                guard expansionChangesAnimated else { return }
                let generation = expansionUpdateGeneration
                let wasExpanded = panelState.isExpanded
                // Stage the visual starting point before @Published assigns the
                // new route. Deferring this lets SwiftUI render the endpoint for
                // one frame, then jump back when the window animation begins.
                let prepared = prepareLibraryResize(expanded: isExpanded, wasExpanded: wasExpanded)
                DispatchQueue.main.async { [weak self] in
                    guard let self, expansionUpdateGeneration == generation,
                          panelState.isPresented, !suspendedForDirectorySelection,
                          panelState.isExpanded == isExpanded else { return }
                    resizePanel(expanded: isExpanded, animated: true, wasExpanded: wasExpanded, transitionPrepared: prepared)
                }
            }
            .store(in: &cancellables)

        let notifications = NotificationCenter.default
        notifications.publisher(for: .NSSystemTimeZoneDidChange)
            .merge(with: notifications.publisher(for: .NSSystemClockDidChange),
                   NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.panelState.refreshClock() }
            .store(in: &cancellables)
        studioDrop.wake.tone = panelState.tone
        panelState.$preferences.combineLatest(panelState.$localHour)
            .map { preferences, hour in preferences.resolvedAppearance(at: hour) }
            .removeDuplicates().dropFirst()
            .sink { [weak self] tone in
                guard let self else { return }
                studioDrop.wake.tone = tone
                if panelState.modern, panelState.isPresented, !panelState.reducesMotion, !surfaceMotion.isAnimating {
                    let crossfade = CATransition()
                    crossfade.type = .fade
                    crossfade.duration = 0.18
                    crossfade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.contentView?.layer?.add(crossfade, forKey: "studio.tone")
                }
                panel.appearance = NSAppearance(named: tone == .dark ? .darkAqua : .aqua)
            }.store(in: &cancellables)
        panelState.$preferences.dropFirst().sink { [weak self] preferences in
            guard let self else { return }
            if preferences.edition != panelState.preferences.edition && preferences.edition == .classic {
                panelState.draftCursor.releaseDocument()
            }
            if preferences.edition != panelState.preferences.edition ||
                preferences.placement != panelState.preferences.placement {
                queueLayout(restyle: true)
            }
            if preferences.reduceMotion != panelState.preferences.reduceMotion {
                DispatchQueue.main.async { [weak self] in self?.onLayoutChange?() }
            }
            if retraction != nil && (preferences.reduceMotion || preferences.edition != panelState.preferences.edition) {
                finishRetraction()
                return
            }
            // Published preferences are delivered before assignment. Other
            // preference changes are laid out together after assignment.
            guard preferences.reduceMotion, !panelState.preferences.reduceMotion else { return }
            resizePanel(expanded: panelState.isExpanded, animated: false)
            panel.alphaValue = 1
            surfaceMotion.finish()
            closingMotion?.finish(); closingMotion = nil
            closingVisual?.close()
            closingVisual = nil
        }.store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                panelState.objectWillChange.send()
                if panelState.reducesMotion {
                    if retraction != nil { finishRetraction(); return }
                    resizePanel(expanded: panelState.isExpanded, animated: false)
                    panel.alphaValue = 1
                    surfaceMotion.finish()
                    closingMotion?.finish(); closingMotion = nil
                    closingVisual?.close()
                    closingVisual = nil
                }
            }.store(in: &cancellables)
    }

#if DEBUG
    /// Sample intermediate layout, not only the final 300/700-point window frame.
    func debugPolishLayoutProbe(output: URL) async throws -> [(String, Bool)] {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_POLISH_SMOKE"] == "1" else { return [] }
        var checks: [(String, Bool)] = []
        var samples: [[String: Double]] = []
        func settle() async throws { try await Task.sleep(nanoseconds: 500_000_000) }
        func trace(_ name: String, expanding: Bool, action: () -> Void) async throws {
            let top = panel.frame.maxY
            var previous = panel.frame.height
            var monotonic = true, topFixed = true, chromeFixed = true, headerFixed = true, shadowFollows = true
            var measuredHeaderFrames = 0
            let expectedHeaderY = panelState.notchHeight + (name.contains("settings") ? 16 : BloomListLayout.verticalInset)
            action()
            for index in 0..<26 {
                try await Task.sleep(nanoseconds: 16_000_000)
                panel.contentView?.layoutSubtreeIfNeeded()
                let height = panel.frame.height
                if index == 0 { print("EDGE_SHADOW_FRAME", name, panel.frame, panel.childWindows?.first?.frame as Any) }
                shadowFollows = shadowFollows && panel.childWindows?.first?.frame == panel.frame.insetBy(dx: -PanelOutline.canvasPadding, dy: -PanelOutline.canvasPadding)
                monotonic = monotonic && (expanding ? height >= previous - 0.5 : height <= previous + 0.5)
                topFixed = topFixed && abs(panel.frame.maxY - top) < 0.5
                let chromeY = BloomLayoutDiagnostics.frames["chrome"]?.minY ?? -999
                let headerY = BloomLayoutDiagnostics.frames[name.contains("settings") ? "settingsHeader" : "libraryViewport"]?.minY ?? -999
                chromeFixed = chromeFixed && abs(chromeY) < 0.5
                // A newly mounted SwiftUI header publishes its first measurement asynchronously.
                // Missing data is not a position; still require at least 25 of the 26 samples.
                if headerY != -999 {
                    measuredHeaderFrames += 1
                    headerFixed = headerFixed && abs(headerY - expectedHeaderY) < 0.5
                }
                samples.append(["height": height, "chromeY": chromeY, "headerY": headerY, "frame": Double(index)])
                if [0, 5, 12, 25].contains(index) {
                    try debugCapturePromptPanel(to: output.appendingPathComponent("polish-\(name)-\(index).png"))
                }
                previous = height
            }
            checks += [(name + "_height_monotonic", monotonic), (name + "_window_top_fixed", topFixed),
                       (name + "_chrome_fixed", chromeFixed), (name + "_title_fixed", headerFixed && measuredHeaderFrames >= 25), (name + "_shadow_follows", shadowFollows)]
        }
        requestSelectTab(.inspirationLibrary); panelState.collapse(); try await settle()
        try await trace("library-expand", expanding: true) { panelState.expand() }
        try await trace("library-collapse", expanding: false) { panelState.collapse() }
        for tab: PanelTab in [.clipboard, .prompts, .inspirationLibrary] {
            requestSelectTab(tab); panelState.collapse(); try await settle()
            try await trace("settings-from-" + tab.rawValue, expanding: true) { openSettings() }
            closeSettings(); try await settle()
        }
        requestSelectTab(.inspiration); panelState.collapse(); try await settle()
        inspirationViewModel.text = "想给每周的灵感留五分钟。先选出一条还想继续的，写下下一步。"
        try await settle()
        if let input = BloomLayoutDiagnostics.frames["inspirationInput"],
           let actions = BloomLayoutDiagnostics.frames["inspirationActions"],
           let header = BloomLayoutDiagnostics.frames["captureHeader"] {
            checks.append(("input_to_actions_12", abs(actions.minY - input.maxY - 12) < 0.5))
            checks.append(("actions_bottom_inset_16", abs(panel.frame.height - actions.maxY - 16) < 0.5))
            checks.append(("capture_header_top_inset_10", abs(header.minY - input.minY - 10) < 0.5))
        } else { checks.append(("input_metrics_available", false)) }
        try debugCapturePromptPanel(to: output.appendingPathComponent("polish-input-populated.png"))
        let data = try JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("polish-motion-samples.json"))
        return checks
    }

    func debugUI13Probe(output: URL) async throws -> [(String, Bool)] {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_UI13_SMOKE"] == "1" else { return [] }
        var checks: [(String, Bool)] = []
        func pause(_ ms: UInt64 = 520) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
        func blueCenter(_ name: String, region: CGRect, horizontal: Bool = false) throws -> Double {
            let url = output.appendingPathComponent(name + ".png")
            try debugCapturePromptPanel(to: url)
            let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url))!
            let scale = Double(bitmap.pixelsWide) / panel.frame.width
            var total = 0.0, count = 0.0
            for y in stride(from: Int(region.minY * scale), to: Int(region.maxY * scale), by: 3) {
                for x in stride(from: Int(region.minX * scale), to: Int(region.maxX * scale), by: 3) {
                    guard x < bitmap.pixelsWide, y < bitmap.pixelsHigh,
                          let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.blueComponent > 0.38 && color.blueComponent > color.redComponent * 1.6 && color.blueComponent > color.greenComponent * 1.2 {
                        total += Double(horizontal ? x : y) / scale; count += 1
                    }
                }
            }
            return count > 0 ? total / count : -1000
        }
        requestSelectTab(.inspirationLibrary); panelState.expand(); inspirationLibraryViewModel.filter(nil); try await pause()
        let region = CGRect(x: 16, y: panelState.notchHeight + 12, width: 104, height: 186)
        let start = try blueCenter("ui13-category-start", region: region)
        inspirationLibraryViewModel.filter(.product); try await pause()
        let end = try blueCenter("ui13-category-end", region: region)
        checks.append(("ui13_category_reaches_product", abs(end - start - 108) < 4))
        inspirationLibraryViewModel.filter(.article); try await pause(100)
        inspirationLibraryViewModel.filter(.idea); try await pause()
        checks.append(("ui13_rapid_filter_keeps_latest_state", inspirationLibraryViewModel.filterCategory == .idea))
        try debugCapturePromptPanel(to: output.appendingPathComponent("ui13-category-interrupted-end.png"))
        requestSelectTab(.prompts); promptModel?.favoritesOnly = false; try await pause()
        let promptRegion = CGRect(x: 16, y: panelState.notchHeight + 36, width: 104, height: 76)
        let promptStart = try blueCenter("ui13-prompt-start", region: promptRegion)
        promptModel?.favoritesOnly = true; try await pause()
        let promptEnd = try blueCenter("ui13-prompt-end", region: promptRegion)
        checks.append(("ui13_prompt_sidebar_selects_favorites", abs(promptEnd - promptStart - 36) < 4))
        requestSelectTab(.globalSearch); globalSearchViewModel.selectScope(.all); try await pause()
        let searchRegion = CGRect(x: 16, y: 82, width: 408, height: 33)
        let searchStart = try blueCenter("ui13-search-start", region: searchRegion, horizontal: true)
        globalSearchViewModel.selectScope(.prompt); try await pause(140)
        let searchMiddle = try blueCenter("ui13-search-middle", region: searchRegion, horizontal: true)
        try await pause()
        let searchEnd = try blueCenter("ui13-search-end", region: searchRegion, horizontal: true)
        checks.append(("ui13_search_selection_slides", searchMiddle > searchStart + 3 && searchMiddle < searchEnd - 3 && searchEnd > searchStart + 100))
        openSettings(); panelState.settingsSection = "general"; try await pause()
        let settingsRegion = CGRect(x: 20, y: 100, width: 114, height: 322)
        let settingsStart = try blueCenter("ui13-settings-start", region: settingsRegion)
        panelState.settingsSection = "storage"; try await pause(140)
        let settingsMiddle = try blueCenter("ui13-settings-middle", region: settingsRegion)
        try await pause()
        let settingsEnd = try blueCenter("ui13-settings-end", region: settingsRegion)
        checks.append(("ui13_settings_selection_slides", settingsMiddle > settingsStart + 3 && settingsMiddle < settingsEnd - 3 && abs(settingsEnd - settingsStart - 138) < 4))
        panelState.settingsSection = "general"; try await pause()
        func indicators(_ view: NSView) -> [BloomScrollIndicator] {
            (view as? BloomScrollIndicator).map { [$0] } ?? view.subviews.flatMap(indicators)
        }
        if let content = panel.contentView, let indicator = indicators(content).max(by: {
            ($0.scroll?.documentView?.bounds.height ?? 0) < ($1.scroll?.documentView?.bounds.height ?? 0)
        }), let scroll = indicator.scroll {
            checks.append(("ui13_system_scrollbar_replaced", !scroll.hasVerticalScroller))
            scroll.contentView.scroll(to: .init(x: 0, y: 120)); scroll.reflectScrolledClipView(scroll.contentView)
            try await pause(60)
            checks.append(("ui13_scrollbar_slides_in", indicator.shown && indicator.debugSlide > 0 && indicator.debugSlide < 10))
            try await pause(300)
            checks.append(("ui13_scrollbar_thin_visible", indicator.shown && indicator.debugThumbRect.width == 3 && indicator.debugSlide == 0))
            try debugCapturePromptPanel(to: output.appendingPathComponent("ui13-scrollbar-visible.png"))
            let origin = scroll.contentView.bounds.minY
            let thumb = indicator.debugThumbRect
            let hitPoint = indicator.convert(.init(x: thumb.midX, y: thumb.midY), to: indicator.superview)
            checks.append(("ui13_scrollbar_hit_target", indicator.hitTest(hitPoint) === indicator))
            let point = indicator.convert(.init(x: thumb.midX, y: thumb.midY), to: nil)
            func mouse(_ type: NSEvent.EventType, point: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            indicator.mouseDown(with: mouse(.leftMouseDown, point: point))
            let destination = indicator.convert(.init(x: thumb.midX, y: thumb.midY + 35), to: nil)
            indicator.mouseDragged(with: mouse(.leftMouseDragged, point: destination))
            indicator.mouseUp(with: mouse(.leftMouseUp, point: destination))
            checks.append(("ui13_scrollbar_drag_moves_document", scroll.contentView.bounds.minY > origin + 20))
            try await pause(1300)
            checks.append(("ui13_scrollbar_lingers", indicator.shown))
            try await pause(800)
            checks.append(("ui13_scrollbar_slides_out", !indicator.shown && indicator.debugSlide > 0 && indicator.debugSlide < 10))
            try await pause(400)
            checks.append(("ui13_scrollbar_hidden_after_idle", !indicator.shown && indicator.debugSlide == 10))
            try debugCapturePromptPanel(to: output.appendingPathComponent("ui13-scrollbar-idle.png"))
            panelState.preferences.reduceMotion = true; try await pause(100)
            scroll.contentView.scroll(to: .init(x: 0, y: 80)); scroll.reflectScrolledClipView(scroll.contentView)
            try await pause(20)
            checks.append(("ui13_reduced_motion_scrollbar_immediate", indicator.shown && indicator.debugSlide == 0))
            panelState.preferences.reduceMotion = false
        } else { checks.append(("ui13_scrollbar_installed", false)) }
        panelState.settingsSection = "about"; try await pause()
        try debugCapturePromptPanel(to: output.appendingPathComponent("ui13-about.png"))
        closeSettings(); requestSelectTab(.inspiration); panelState.collapse(); try await pause()
        try debugCapturePromptPanel(to: output.appendingPathComponent("ui13-input.png"))
        let data = try JSONSerialization.data(withJSONObject: ["categoryStart": start, "categoryEnd": end, "promptStart": promptStart, "promptEnd": promptEnd], options: .prettyPrinted)
        try data.write(to: output.appendingPathComponent("ui13-selection-motion.json"))
        return checks
    }

    func debugUI12Probe(output: URL) async throws -> [(String, Bool)] {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_UI12_SMOKE"] == "1" else { return [] }
        var checks: [(String, Bool)] = []
        func settle() async throws { try await Task.sleep(nanoseconds: 480_000_000) }
        func matches(_ expanded: Bool) -> Bool {
            panelState.isExpanded == expanded && currentMetrics.map {
                panel.frame == PanelGeometry.panelFrame(for: $0, expanded: expanded)
            } == true
        }
        for normal: PanelTab in [.inspiration, .clipboard, .prompts, .inspirationLibrary] {
            for expanded in [false, true] {
                for first: PanelTab in [.chat, .globalSearch] {
                    requestSelectTab(normal); debugSetExpanded(expanded); try await settle()
                    requestSelectTab(first); try await settle()
                    let entered = matches(true)
                    requestSelectTab(first == .chat ? .globalSearch : .chat); try await settle()
                    let crossed = matches(true)
                    openSettings(); try await settle(); closeSettings(); try await settle()
                    requestSelectTab(normal); try await settle()
                    checks.append(("ui12_\(normal.rawValue)_\(expanded)_via_\(first.rawValue)", entered && crossed && matches(expanded)))
                }
            }
        }
        checks.append(("ui12_bundled_misans", BloomTypography.bundledFontsAvailable))
        checks.append(("ui12_labels_regular", BloomTypography.nsFont(12, role: .label).fontName == "MiSans-Regular"))
        checks.append(("ui12_body_normal", BloomTypography.nsFont(12).fontName == "MiSans-Normal"))
        requestSelectTab(.inspiration); panelState.collapse(); try await settle()
        inspirationViewModel.text = "给闪过的想法，一点空间。记录下来，然后继续手头的事。"
        try await settle()
        try debugCapturePromptPanel(to: output.appendingPathComponent("ui12-gradient-a.png"))
        try await Task.sleep(nanoseconds: 3_000_000_000)
        try debugCapturePromptPanel(to: output.appendingPathComponent("ui12-gradient-b.png"))
        requestSelectTab(.inspirationLibrary); try await settle()
        try debugCapturePromptPanel(to: output.appendingPathComponent("ui12-library.png"))
        openSettings(); panelState.settingsSection = "about"; try await settle()
        try debugCapturePromptPanel(to: output.appendingPathComponent("ui12-about.png"))
        closeSettings()
        return checks
    }

    func debugThemeProbe(output: URL) async throws -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        let original = panelState.preferences
        let dismissalWasEnabled = automaticDismissalEnabled
        automaticDismissalEnabled = false
        defer { panelState.preferences = original; automaticDismissalEnabled = dismissalWasEnabled }
        func settle() async throws { try await Task.sleep(nanoseconds: 600_000_000) }
        inspirationViewModel.text = "给闪过的想法，一点空间。\n记下来，然后继续手头的事。"
        chatModel?.draft = "把这周值得继续的灵感，留到周五再看看。"
        for appearance in PanelAppearance.allCases {
            panelState.preferences.appearance = appearance
            try await settle()
            let prefix = appearance.rawValue
            checks.append((prefix + "_native_appearance", panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == (appearance == .dark ? .darkAqua : .aqua)))
            for expanded in [false, true] {
                requestSelectTab(.inspiration); panelState.collapse(); try await settle()
                if expanded { panelState.expand(); try await settle() }
                for tab: PanelTab in [.inspiration, .clipboard, .prompts, .inspirationLibrary, .chat, .globalSearch] {
                    requestSelectTab(tab); try await settle()
                    let label = prefix + "-" + tab.rawValue + (expanded ? "-expanded" : "-default")
                    let url = output.appendingPathComponent(label + ".png")
                    try debugCapturePromptPanel(to: url)
                    let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url))!
                    // Sample the unadorned page background, not just a resolved palette token.
                    let color = bitmap.colorAt(x: bitmap.pixelsWide - 10, y: bitmap.pixelsHigh / 2)!.usingColorSpace(.deviceRGB)!
                    checks.append((label + "_rendered_palette", appearance == .dark ? color.redComponent < 0.18 : color.redComponent > 0.80 && color.redComponent < 0.995))
                    let bottom = BloomLayoutDiagnostics.frames["panelFooterControls"]?.maxY ?? -999
                    let compactFooter = [.clipboard, .prompts, .inspirationLibrary].contains(tab)
                    let bottomInset: CGFloat = compactFooter ? BloomListLayout.verticalInset + 1 : 16
                    checks.append((label + "_bottom_inset", abs(panel.frame.height - bottom - bottomInset) < 0.5))
                    checks.append((label + "_expansion", panelState.isExpanded == (expanded || tab == .chat || tab == .globalSearch)))
                }
                requestSelectTab(.clipboard); try await settle()
                checks.append((prefix + "_returns_normal_size_" + String(expanded), panelState.isExpanded == expanded))
            }
            openSettings(); panelState.settingsSection = "general"; try await settle()
            try debugCapturePromptPanel(to: output.appendingPathComponent(prefix + "-settings.png"))
            let frame = panel.frame
            let draft = inspirationViewModel.text
            let chatDraft = chatModel?.draft
            panelState.preferences.appearance = appearance == .dark ? .light : .dark
            try await settle()
            checks.append((prefix + "_switch_preserves_settings_frame_and_drafts", panel.frame == frame && panelState.isSettingsOpen && panelState.settingsSection == "general" && inspirationViewModel.text == draft && chatModel?.draft == chatDraft))
            panelState.preferences.appearance = appearance
            for section in ["ai", "systemPrompt", "about"] {
                panelState.settingsSection = section; try await settle()
                try debugCapturePromptPanel(to: output.appendingPathComponent(prefix + "-settings-" + section + ".png"))
            }
            closeSettings(); try await settle()
        }
        print("THEME_OUTPUT", output.path)
        return checks
    }

    func debugThemePolish11(output: URL, show: () -> Void) async throws -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        let previous = automaticDismissalEnabled; automaticDismissalEnabled = false
        defer { automaticDismissalEnabled = previous }
        func pause(_ ms: UInt64 = 500) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
        for appearance in PanelAppearance.allCases {
            panelState.preferences.appearance = appearance
            requestSelectTab(.inspiration); panelState.collapse(); try await pause()
            inspirationViewModel.text = "给闪过的想法，一点空间。"; try await pause()
            try debugCapturePromptPanel(to: output.appendingPathComponent(appearance.rawValue + "-buttons-active.png"))
            inspirationViewModel.text = ""; try await pause()
            try debugCapturePromptPanel(to: output.appendingPathComponent(appearance.rawValue + "-buttons-disabled.png"))
            for (tab, label): (PanelTab, String) in [(.clipboard, "clipboard"), (.prompts, "prompt"), (.inspirationLibrary, "library")] {
                requestSelectTab(tab); try await pause()
                let bottom = BloomLayoutDiagnostics.frames[label + "FooterText"]?.maxY ?? -999
                checks.append((appearance.rawValue + "_" + label + "_description_bottom_16", abs(panel.frame.height - bottom - 16) < 0.5))
                try debugCapturePromptPanel(to: output.appendingPathComponent(appearance.rawValue + "-" + label + ".png"))
            }
        }
        panelState.preferences.appearance = .light
        onRequestHide?(); try await pause(); show()
        var alphas: [CGFloat] = []
        for index in 0..<5 {
            try await pause(45)
            alphas.append(panel.alphaValue)
            checks.append(("light_show_appearance_" + String(index), panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua))
            try debugCapturePromptPanel(to: output.appendingPathComponent("light-show-" + String(index) + ".png"))
        }
        checks.append(("light_show_alpha_monotonic", zip(alphas, alphas.dropFirst()).allSatisfy { $0 <= $1 }))
        if let shadow = panel.childWindows?.first?.contentView,
           let bitmap = shadow.bitmapImageRepForCachingDisplay(in: shadow.bounds) {
            shadow.cacheDisplay(in: shadow.bounds, to: bitmap)
            checks.append(("shadow_panel_interior_transparent", (bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 1) < 0.01))
            try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("shadow-alpha.png"))
        } else { checks.append(("shadow_available", false)) }
        openSettings(); panelState.settingsSection = "general"; try await pause()
        for target in [PanelAppearance.dark, .light] {
            guard let frame = BloomLayoutDiagnostics.frames["appearanceControl"] else { checks.append(("control_measured", false)); continue }
            let rect = NSRect(x: frame.minX, y: panel.frame.height - frame.maxY, width: frame.width, height: frame.height)
            let draft = inspirationViewModel.text; let windowFrame = panel.frame
            changeAppearance(target, controlRect: rect)
            var radii: [CGFloat] = []
            for index in 0..<5 {
                try await pause(90)
                if let reveal = appearanceReveal { radii.append(reveal.debugRadius) }
                try debugCapturePromptPanel(to: output.appendingPathComponent("switch-" + target.rawValue + "-" + String(index) + ".png"))
            }
            checks.append((target.rawValue + "_reveal_expands", radii.count >= 3 && (radii.last ?? 0) > (radii.first ?? 0) + 50 && zip(radii, radii.dropFirst()).allSatisfy { $0 <= $1 }))
            try await pause(1200)
            checks.append((target.rawValue + "_reveal_cleanup", appearanceReveal == nil))
            checks.append((target.rawValue + "_reveal_preserves_frame_draft", panel.frame == windowFrame && inspirationViewModel.text == draft && panelState.preferences.appearance == target))
            try debugCapturePromptPanel(to: output.appendingPathComponent(target.rawValue + "-settings-end.png"))
        }
        panelState.preferences.reduceMotion = true
        if let frame = BloomLayoutDiagnostics.frames["appearanceControl"] {
            changeAppearance(.dark, controlRect: NSRect(x: frame.minX, y: panel.frame.height - frame.maxY, width: frame.width, height: frame.height))
            checks.append(("reduced_motion_switch_immediate", appearanceReveal == nil && panelState.preferences.appearance == .dark))
        }
        print("POLISH11_OUTPUT", output.path)
        return checks
    }

    func debugCircularThemeUpdate(output: URL) async throws -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        let previous = automaticDismissalEnabled; automaticDismissalEnabled = false
        defer { automaticDismissalEnabled = previous }
        func pause(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
        openSettings(); panelState.settingsSection = "general"
        panelState.preferences.appearance = .light; try await pause(500)
        for target in [PanelAppearance.dark, .light] {
            guard let frame = BloomLayoutDiagnostics.frames["appearanceControl"] else { checks.append(("control_measured", false)); continue }
            let rect = NSRect(x: frame.minX, y: panel.frame.height - frame.maxY, width: frame.width, height: frame.height)
            let originalFrame = panel.frame
            changeAppearance(target, controlRect: rect)
            try await pause(50)
            checks.append((target.rawValue + "_control_opening_rounded", appearanceReveal?.debugRoundedControlOpening == true))
            var radii: [CGFloat] = []
            for _ in 0..<5 { try await pause(100); if let reveal = appearanceReveal { radii.append(reveal.debugRadius) } }
            checks.append((target.rawValue + "_circle_expands", radii.count == 5 && (radii.last ?? 0) > (radii.first ?? 0) + 40 && zip(radii, radii.dropFirst()).allSatisfy { $0 <= $1 }))
            try await pause(650)
            checks.append((target.rawValue + "_continues_past_old_duration", appearanceReveal != nil))
            try await pause(450)
            checks.append((target.rawValue + "_completed_and_cleaned", appearanceReveal == nil && panelState.preferences.appearance == target && panel.frame == originalFrame))
            try debugCapturePromptPanel(to: output.appendingPathComponent(target.rawValue + "-end.png"))
        }
        print("CIRCULAR_UPDATE_OUTPUT", output.path)
        return checks
    }

    /// Check opacity as well as window ordering: an ordered, fully transparent panel
    /// used to pass lifecycle checks while the companion correctly stayed hidden.
    /// Exercise the real presentation layer, not just final geometry or screenshots.
    /// Called only by the isolated debug harness after desktop coordination.
    func debugSurfaceMotionProbe(toggle: () -> Void) async throws -> [(String, Bool)] {
        let preferences = panelState.preferences
        let dismissal = automaticDismissalEnabled
        automaticDismissalEnabled = false
        defer { panelState.preferences = preferences; automaticDismissalEnabled = dismissal }
        var checks: [(String, Bool)] = []
        func pause(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
        func near(_ a: CGSize, _ b: CGSize, tolerance: CGFloat = 5) -> Bool {
            abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
        }
        func settled() -> Bool {
            panel.isVisible && panel.alphaValue == 1 && !surfaceMotion.isAnimating &&
            closingVisual == nil && closingMotion == nil && frameAnimationTimer == nil &&
            currentMetrics.map { panel.frame == PanelGeometry.panelFrame(for: $0, expanded: panelState.isExpanded) } == true
        }
        func phase(_ name: String) {
            print("SURFACE_PHASE \(name) uptime=\(ProcessInfo.processInfo.systemUptime)"); fflush(stdout)
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            print("SURFACE system_reduce_motion=true; normal-motion path requires a system without that preference")
            return [("system_reduce_motion_respected", !surfaceMotion.isAnimating)]
        }
        panelState.preferences.reduceMotion = false
        panelState.preferences.defaultSlot = .clipboard
        try await pause(1000); toggle(); try await pause(1000)
        phase("open"); toggle()
        let initial = surfaceMotion.snapshot().size
        let frame = panel.frame
        let began = CACurrentMediaTime()
        var samples: [(time: Double, size: CGSize, lift: CGFloat)] = []
        var originalTextScale = true
        for _ in 0..<40 {
            try await pause(16)
            let size = surfaceMotion.debugRenderedSize ?? surfaceMotion.snapshot().size
            let lift = surfaceMotion.debugRenderedLift
            let elapsed = CACurrentMediaTime() - began
            samples.append((elapsed, size, lift))
            originalTextScale = originalTextScale && surfaceMotion.debugTextHasOriginalScale
            print("SURFACE_SAMPLE open t=\(elapsed) width=\(size.width) height=\(size.height) lift=\(lift)")
        }
        let early = samples.min { abs($0.time - 0.133) < abs($1.time - 0.133) }!
        let frontRatio = (early.size.height - early.lift) / frame.height
        let narrowest = samples.min { $0.size.width < $1.size.width }!
        print("SURFACE_MEASURE front_ratio=\(frontRatio) narrowest_t=\(narrowest.time) lift_max=\(samples.map(\.lift).max() ?? 0)")
        checks.append(("open_moves_without_prepress_hold", samples[1].size.height > initial.height + 3))
        checks.append(("front_height_not_rushed", (0.50...0.75).contains(frontRatio)))
        checks.append(("width_recoil_follows_growth", (0.09...0.20).contains(narrowest.time)))
        checks.append(("surface_lift_is_subtle", samples.map(\.lift).max().map { (1...12).contains($0) } == true))
        checks.append(("material_matches_moving_boundary", surfaceMotion.debugSurfaceAndMaskAgree))
        checks.append(("text_scale_stays_one", originalTextScale))
        checks.append(("top_center_anchor_and_full_layout", panel.frame == frame && panel.contentView?.bounds.size == frame.size && surfaceMotion.debugAnchorIsTopCenter))
        try await pause(800)
        checks.append(("ordinary_open_settles", settled()))
        phase("close"); toggle(); try await pause(600)
        checks.append(("close_has_no_lingering_visual", !panel.isVisible && closingVisual == nil && closingMotion == nil))
        try await pause(400)
        phase("early_close_and_reverse"); toggle(); try await pause(80)
        toggle()
        checks.append(("early_close_transfers_surface", closingMotion?.debugAnimationStartSize.map { near($0, debugCloseSurface ?? .zero) } ?? false))
        checks.append(("close_releases_interaction", !panel.isVisible && closingVisual?.ignoresMouseEvents == true))
        try await pause(70)
        toggle()
        checks.append(("reopen_transfers_surface", surfaceMotion.debugAnimationStartSize.map { near($0, debugReopenSurface ?? .zero) } ?? false))
        checks.append(("reopen_single_visual_owner", closingVisual == nil && closingMotion == nil && panel.isVisible))
        try await pause(1400)
        checks.append(("interruption_settles", settled()))
        phase("rapid_toggle_burst")
        for interval: UInt64 in [16, 32, 60, 100, 40, 90, 20, 140] { toggle(); try await pause(interval) }
        try await pause(1400)
        checks.append(("rapid_toggle_burst_settles", settled()))
        phase("late_dismissal_reverse")
        toggle(); try await pause(410); toggle(); try await pause(1400)
        checks.append(("late_close_reopen_nonnegative", settled()))
        phase("content_size_changes")
        toggle(); try await pause(1400); toggle(); try await pause(50)
        panelState.expand(); try await pause(80); panelState.collapse(); try await pause(1400)
        checks.append(("resize_during_opening_settles", settled() && !panelState.isExpanded))
        panelState.expand(); try await pause(1400)
        let expandedFrame = panel.frame
        toggle(); try await pause(70); toggle()
        checks.append(("expanded_reopen_keeps_start_frame", panel.frame == expandedFrame))
        try await pause(1400)
        checks.append(("expanded_reopen_returns_to_default", settled() && !panelState.isExpanded))
        phase("reduce_motion")
        toggle(); try await pause(1400); toggle(); try await pause(60)
        panelState.preferences.reduceMotion = true
        try await pause(30)
        checks.append(("reduce_motion_interrupts_mask", settled()))
        toggle()
        checks.append(("reduce_motion_close_immediate", !panel.isVisible && closingVisual == nil))
        toggle(); try await pause(30)
        checks.append(("reduce_motion_open_immediate", settled()))
        return checks
    }

    /// Isolated native-window checks for the accepted DynamicNotchKit direction.
    func debugDynamicMotionProbe(toggle: () -> Void) async throws -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        let original = panelState.preferences
        automaticDismissalEnabled = false
        defer { panelState.preferences = original; automaticDismissalEnabled = true }
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JOTBLOOM_DYNAMIC_EVIDENCE"]!)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func pause(_ milliseconds: UInt64) async throws { try await Task.sleep(nanoseconds: milliseconds * 1_000_000) }
        func settled() -> Bool {
            panel.isVisible && !surfaceMotion.isAnimating && closingVisual == nil && frameAnimationTimer == nil &&
            currentMetrics.map { panel.frame == PanelGeometry.panelFrame(for: $0, expanded: panelState.isExpanded) } == true
        }
        func near(_ a: CGSize?, _ b: CGSize?) -> Bool {
            guard let a, let b else { return false }
            return abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
        }
        panelState.preferences.reduceMotion = false
        panelState.preferences.defaultSlot = .clipboard
        try await pause(1100); toggle(); try await pause(1000)
        toggle()
        let frame = panel.frame, began = CACurrentMediaTime()
        var samples: [[String: Any]] = []
        var anchorFixed = true, unclipped = true, originalWidth = true, samePath = true
        for index in 0..<60 {
            try await pause(16)
            let s = surfaceMotion.snapshot()
            anchorFixed = anchorFixed && panel.frame == frame && surfaceMotion.debugAnchorIsTopCenter
            unclipped = unclipped && surfaceMotion.debugCanvasContainsSurface
            originalWidth = originalWidth && surfaceMotion.debugTextHasOriginalWidth
            samePath = samePath && surfaceMotion.debugSurfaceAndMaskAgree
            samples.append(["t": CACurrentMediaTime() - began, "width": s.size.width, "height": s.size.height,
                            "shoulder": s.shoulder, "bottomRadius": s.radius, "contentProgress": s.contentOpacity,
                            "contentScaleY": surfaceMotion.debugContentScaleY, "windowTop": panel.frame.maxY])
            if [5, 12, 30, 59].contains(index) { try debugCapturePromptPanel(to: output.appendingPathComponent("open-\(index).png")) }
        }
        checks += [("top_center_fixed", anchorFixed), ("shoulders_and_overshoot_inside_canvas", unclipped),
                   ("content_never_stretches_horizontally", originalWidth), ("mask_and_surface_share_path", samePath),
                   ("open_settles_with_native_text_scale", settled() && surfaceMotion.debugTextHasOriginalScale),
                   ("outward_shoulders_at_rest", PanelOutline.path(in: CGRect(origin: .zero, size: frame.size)).boundingBoxOfPath.width == frame.width + 30)]
        toggle(); try await pause(1000)
        checks.append(("close_removes_ghost", !panel.isVisible && closingVisual == nil && closingMotion == nil))
        toggle(); try await pause(95); toggle()
        checks.append(("close_inherits_current_surface", near(closingMotion?.debugAnimationStartSize, debugCloseSurface)))
        checks.append(("outgoing_surface_releases_input", !panel.isVisible && closingVisual?.ignoresMouseEvents == true))
        try await pause(65); toggle()
        checks.append(("reverse_inherits_current_surface", near(surfaceMotion.debugAnimationStartSize, debugReopenSurface)))
        try await pause(1000)
        checks.append(("reverse_settles_without_duplicate_window", settled()))
        for interval: UInt64 in [30, 45, 90, 55, 120, 60, 35, 100] { toggle(); try await pause(interval) }
        try await pause(1100)
        checks.append(("rapid_reversal_settles", settled()))
        panelState.expand(); try await pause(1100)
        checks.append(("expanded_layout_preserved", settled() && panelState.isExpanded))
        try debugCapturePromptPanel(to: output.appendingPathComponent("expanded.png"))
        toggle(); try await pause(90); toggle(); try await pause(1200)
        checks.append(("expanded_close_reverse_returns_to_default", settled() && !panelState.isExpanded))
        for tab: PanelTab in [.inspiration, .clipboard, .prompts, .inspirationLibrary, .fileShelf, .chat, .globalSearch] {
            requestSelectTab(tab); try await pause(120)
            checks.append(("route_preserved_" + tab.rawValue, panelState.selectedTab == tab && panel.isVisible))
        }
        requestSelectTab(.clipboard)
        panelState.preferences.reduceMotion = true
        toggle(); checks.append(("reduced_close_is_immediate", !panel.isVisible && closingVisual == nil))
        toggle(); try await pause(30)
        checks.append(("reduced_open_is_immediate", settled() && surfaceMotion.debugTextHasOriginalScale))
        panelState.preferences.reduceMotion = false
        try JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("native-motion-samples.json"))
        try JSONSerialization.data(withJSONObject: checks.map { ["check": $0.0, "passed": $0.1] }, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("native-checks.json"))
        try JSONSerialization.data(withJSONObject: NSScreen.screens.map { screen in
            ["frame": NSStringFromRect(screen.frame), "safeAreaTop": screen.safeAreaInsets.top,
             "notch": PanelGeometry.physicalNotchFrame(for: ScreenLocator.metrics(for: screen)).map(NSStringFromRect) ?? "none"] as [String: Any]
        }, options: [.prettyPrinted]).write(to: output.appendingPathComponent("screens.json"))
        try debugCapturePromptPanel(to: output.appendingPathComponent("resting-panel.png"))
        return checks
    }

    func debugConfigureSurfacePreview() {
        panelState.preferences.defaultSlot = .clipboard
    }

    func debugPresentationProbe(toggle: () -> Void) async throws -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        let preferences = panelState.preferences
        defer { panelState.preferences = preferences }
        func settle() async throws { try await Task.sleep(nanoseconds: 600_000_000) }
        func visible() -> Bool {
            panel.isVisible && panelState.isPresented && panel.alphaValue == 1 &&
                panel.childWindows?.first?.alphaValue == 1 && frameAnimationTimer == nil &&
                currentMetrics.map { panel.frame == PanelGeometry.panelFrame(for: $0, expanded: panelState.isExpanded) } == true
        }
        try await settle()
        checks.append(("startup_panel_opaque", visible()))
        toggle(); try await settle()
        for slot: PanelSlot in [.inspiration, .clipboard, .prompts, .inspirationLibrary, .fileShelf, .chat, .globalSearch] {
            panelState.preferences.defaultSlot = slot
            toggle(); try await settle()
            checks.append(("notch_open_" + slot.rawValue, visible() && panelState.selectedTab.rawValue == slot.rawValue))
            toggle(); try await settle()
            checks.append(("notch_close_" + slot.rawValue, !panel.isVisible && !panelState.isPresented && closingVisual == nil))
        }
        panelState.preferences.defaultSlot = .clipboard
        toggle()
        panelState.expand(); panelState.collapse()
        toggle(); toggle()
        try await settle()
        checks.append(("queued_resize_then_reopen_opaque", visible() && !panelState.isExpanded))
        toggle(); try await settle()
        toggle(); beginFileShelfPreview()
        try await settle()
        checks.append(("shelf_preview_during_fade_opaque", visible() && panelState.isExpanded && panelState.fileShelfPreview))
        toggle(); try await settle()
        toggle()
        try await Task.sleep(nanoseconds: 50_000_000)
        let openingAlpha = panel.alphaValue
        toggle()
        checks.append(("early_close_preserves_opacity", closingVisual.map { abs($0.alphaValue - openingAlpha) < 0.01 } ?? (openingAlpha == 0)))
        try await settle()
        checks.append(("early_close_cleans_up", !panel.isVisible && closingVisual == nil))
        toggle(); beginFileShelfPreview()
        try await Task.sleep(nanoseconds: 100_000_000)
        checks.append(("shelf_resize_continues_fade", panel.alphaValue > 0))
        try await settle()
        toggle(); try await settle()
        panelState.preferences.reduceMotion = true
        toggle(); try await settle()
        checks.append(("reduced_motion_open_opaque", visible()))
        toggle(); try await settle()
        checks.append(("reduced_motion_close_hidden", !panel.isVisible && closingVisual == nil))
        return checks
    }

    func debugReviewLifecycleProbe(show: () -> Void, toggle: () -> Void) async throws -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        func settle() async throws { try await Task.sleep(nanoseconds: 550_000_000) }
        try await settle()
        if ProcessInfo.processInfo.environment["JOTBLOOM_THEME_CIRCULAR_UPDATE"] == "1", let dataDirectory {
            return try await debugCircularThemeUpdate(output: dataDirectory)
        }
        if ProcessInfo.processInfo.environment["JOTBLOOM_THEME_POLISH11"] == "1", let dataDirectory {
            return try await debugThemePolish11(output: dataDirectory, show: show)
        }
        if ProcessInfo.processInfo.environment["JOTBLOOM_THEME_SMOKE"] == "1", let dataDirectory {
            checks += try await debugThemeProbe(output: dataDirectory)
        }
        if ProcessInfo.processInfo.environment["JOTBLOOM_THEME_MOTION_SMOKE"] == "1", let dataDirectory {
            let previousAppearance = panelState.preferences.appearance
            automaticDismissalEnabled = false
            for appearance in PanelAppearance.allCases {
                panelState.preferences.appearance = appearance
                let folder = dataDirectory.appendingPathComponent(appearance.rawValue)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                checks += try await debugUI13Probe(output: folder).map { (appearance.rawValue + "_" + $0.0, $0.1) }
            }
            panelState.preferences.appearance = previousAppearance
            automaticDismissalEnabled = true
            print("THEME_MOTION_OUTPUT", dataDirectory.path)
        }
        checks.append(("review_automatic_dismissal_enabled", automaticDismissalEnabled))
        checks.append(("review_shadow_noninteractive", panel.childWindows?.count == 1 && panel.childWindows?.first?.ignoresMouseEvents == true && panel.childWindows?.first?.isKeyWindow == false))
        if ProcessInfo.processInfo.environment["JOTBLOOM_EDGE_PROBE"] == "1", let dataDirectory {
            if let frameView = panel.contentView?.superview {
                if let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) {
                    frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])?.write(to: dataDirectory.appendingPathComponent("window-frame.png"))
                }
            }
            print("EDGE_OUTPUT", dataDirectory.path)
            checks += try await debugPolishLayoutProbe(output: dataDirectory)
        }
        if let dataDirectory {
            openSettings(); panelState.settingsSection = "about"; try await settle()
            try debugCapturePromptPanel(to: dataDirectory.appendingPathComponent("ui12-about.png"))
            closeSettings(); try await settle()
        }
        _ = debugPerformKeyEquivalent(keyCode: UInt16(kVK_Escape)); try await settle()
        checks.append(("review_escape_hides", !panel.isVisible))
        checks.append(("review_shadow_hides_with_panel", panel.childWindows?.allSatisfy { !$0.isVisible } == true))
        show(); try await settle()
        checks.append(("review_reopens", panel.isVisible))
        checks.append(("review_shadow_reattaches_on_reopen", panel.childWindows?.first?.isVisible == true && panel.childWindows?.first?.frame == panel.frame.insetBy(dx: -PanelOutline.canvasPadding, dy: -PanelOutline.canvasPadding)))
        toggle(); try await settle()
        checks.append(("review_toggle_hides", !panel.isVisible))
        show(); try await settle()
        // An accessory app's ordinary test window needs activation before it can
        // receive focus. Assert that precondition instead of treating no focus
        // transfer as a panel dismissal failure.
        NSApp.activate(ignoringOtherApps: true); try await settle()
        panel.makeKey(); try await settle()
        let other = NSWindow(contentRect: .init(x: 100, y: 100, width: 100, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.makeKeyAndOrderFront(nil); try await settle()
        checks.append(("review_other_window_received_focus", other.isKeyWindow))
        checks.append(("review_external_focus_hides", !panel.isVisible))
        other.close()
        show(); try await settle()
        let url = URL(string: "https://fengli-ai.github.io/JotBloom-Notch-Assistant/")!
        let declined = BloomExternalLinks.action(using: .init { _ in .discarded }, onOpened: { self.onRequestHide?() })
        declined(url); try await settle()
        checks.append(("review_declined_url_keeps_panel", panel.isVisible))
        let accepted = BloomExternalLinks.action(using: .init { _ in .handled }, onOpened: { self.onRequestHide?() })
        accepted(url); try await settle()
        checks.append(("review_accepted_url_hides_panel", !panel.isVisible && !panelState.isPresented))
        return checks
    }
    var debugSettingsOpen: Bool { panelState.isSettingsOpen }
    func debugRunPlaceholderProbe(output: URL) async throws -> [(String, Bool)] {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_PLACEHOLDER_SMOKE"] == "1" else { return [] }
        var checks: [(String, Bool)] = []
        func settle() async throws { try await Task.sleep(nanoseconds: 150_000_000) }
        debugSelectInspiration()
        // Let the previous search responder and the new editor finish mounting.
        try await Task.sleep(nanoseconds: 550_000_000)
        for expanded in [false, true] {
            debugSetExpanded(expanded)
            inspirationViewModel.text = ""
            inspirationViewModel.requestInputFocus()
            try await Task.sleep(nanoseconds: 550_000_000)
            let size = expanded ? "700" : "300"
            guard let editor = panel.firstResponder as? NSTextView else {
                checks.append(("placeholder_editor_focused_" + size, false)); continue
            }
            func capture(_ state: String) throws {
                try debugCapturePromptPanel(to: output.appendingPathComponent("placeholder-\(size)-\(state).png"))
            }
            checks.append(("empty_focused_" + size, editor.string.isEmpty && inspirationViewModel.text.isEmpty))
            try capture("focused-empty")
            panel.makeFirstResponder(nil); try await settle(); try capture("unfocused-empty")
            panel.makeFirstResponder(editor); try await settle(); try capture("refocused-empty")
            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            checks.append(("candidate_not_committed_" + size, editor.hasMarkedText() && inspirationViewModel.text.isEmpty))
            try capture("candidate")
            editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.unmarkText(); try await settle()
            checks.append(("candidate_cancel_empty_" + size, editor.string.isEmpty && !editor.hasMarkedText()))
            try capture("candidate-cancelled")
            editor.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0)); try await settle()
            checks.append(("committed_text_" + size, inspirationViewModel.text == "你好"))
            try capture("committed")
            inspirationViewModel.clearInput(); try await settle()
            checks.append(("clear_keeps_focus_" + size, editor.string.isEmpty && panel.firstResponder === editor))
            try capture("cleared")
            inspirationViewModel.undoClear(); try await settle()
            checks.append(("undo_restores_text_" + size, editor.string == "你好"))
            try capture("undo")
            editor.selectAll(nil); editor.insertText("A", replacementRange: editor.selectedRange()); try await settle()
            checks.append(("latin_text_" + size, inspirationViewModel.text == "A"))
            try capture("latin")
            editor.selectAll(nil); editor.deleteBackward(nil); try await settle()
            checks.append(("delete_to_empty_" + size, editor.string.isEmpty && inspirationViewModel.text.isEmpty))
            try capture("deleted")
        }
        return checks
    }
    /// Uses only the temporary models created by the Stage 10B harness.
    func debugRunTenCVisualProbe(output: URL) async throws -> [(String, Bool)] {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_STAGE10C_SMOKE"] == "1" else { return [] }
        let originalPreferences = panelState.preferences
        defer { panelState.preferences = originalPreferences }
        var checks: [(String, Bool)] = []
        func settle() async throws { try await Task.sleep(nanoseconds: 550_000_000) }
        func correctFrame(_ expanded: Bool) -> Bool {
            currentMetrics.map { panel.frame == PanelGeometry.panelFrame(for: $0, expanded: expanded)
                && panel.contentView?.bounds.height == panel.frame.height } ?? false
        }
        panelState.preferences.defaultSlot = .globalSearch
        dismiss(); _ = present(); try await settle()
        checks.append(("default_search_actual_expanded_frame", correctFrame(true) && panelState.selectedTab == .globalSearch))
        for index in 0..<10 {
            if index.isMultiple(of: 2) { panelState.collapse() } else { panelState.expand() }
            try await Task.sleep(nanoseconds: 35_000_000)
        }
        try await settle()
        checks.append(("ten_resize_reversals_settle", correctFrame(true) && frameAnimationTimer == nil))
        for _ in 0..<5 { dismiss(); _ = present(); try await Task.sleep(nanoseconds: 30_000_000) }
        try await settle()
        checks.append(("rapid_reopen_no_ghost", panel.isVisible && closingVisual == nil && correctFrame(true)))
        panelState.preferences.reduceMotion = true
        panelState.collapse()
        checks.append(("reduced_motion_compact_immediate", correctFrame(false) && frameAnimationTimer == nil))
        panelState.expand()
        checks.append(("reduced_motion_expanded_immediate", correctFrame(true) && frameAnimationTimer == nil))
        panelState.preferences.reduceMotion = false
        for tab: PanelTab in [.inspiration, .clipboard, .prompts, .inspirationLibrary] {
            requestSelectTab(tab)
            for expanded in [false, true] {
                if expanded { panelState.expand() } else { panelState.collapse() }
                try await settle()
                checks.append(("\(tab.rawValue)_\(expanded ? 700 : 300)_geometry", correctFrame(expanded)))
                try debugCapturePromptPanel(to: output.appendingPathComponent("10c-\(tab.rawValue)-\(expanded ? 700 : 300).png"))
            }
        }
        debugSendKeyDown(keyCode: UInt16(kVK_DownArrow)); try await settle()
        checks.append(("keyboard_reveals_focus", panelState.keyboardNavigation))
        if let event = NSEvent.mouseEvent(with: .mouseMoved, location: .init(x: 200, y: 100), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { panel.sendEvent(event) }
        checks.append(("mouse_hides_focus", !panelState.keyboardNavigation))
        openSettings(); try await settle()
        checks.append(("settings_expands", panelState.isSettingsOpen && correctFrame(true)))
        try debugCapturePromptPanel(to: output.appendingPathComponent("10c-settings-700.png"))
        closeSettings(); requestSelectTab(.inspiration); try await settle()
        inspirationViewModel.requestInputFocus(); try await settle()
        if let textView = panel.firstResponder as? NSTextView {
            textView.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            checks.append(("ime_candidate_present", textView.hasMarkedText()))
            _ = debugPerformKeyEquivalent(keyCode: UInt16(kVK_Escape))
            checks.append(("ime_escape_does_not_dismiss", panel.isVisible))
            debugClearMarkedText()
        } else { checks.append(("ime_editor_focused", false)) }
        var iconLoads = 0
        let cache = BloomApplicationIconCache { id in iconLoads += 1; return id == "known" ? NSImage(size: .init(width: 16, height: 16)) : nil }
        _ = cache.image(for: "known"); _ = cache.image(for: "known")
        _ = cache.image(for: "missing"); _ = cache.image(for: "missing")
        _ = cache.image(for: nil); _ = cache.image(for: "")
        checks.append(("source_icon_caches_hits_and_misses", iconLoads == 2))
        return checks
    }
    func debugOpenTenBInspiration(_ id: Int64) {
        requestSelectTab(.inspirationLibrary)
        openInspirationFromLibrary(identifier: id)
    }
    /// Exercises real views and delegate handoffs with isolated test files only.
    func debugFileShelfProbe(output: URL, show: () -> Void) async throws -> Bool {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_FILE_SHELF_REVIEW"] != nil,
              let model = fileShelfModel, let drag = fileShelfDrag, let first = model.items.first else { return false }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        automaticDismissalEnabled = false
        panelState.preferences.reduceMotion = true
        var checks: [(String, Bool)] = []
        func settle() async { try? await Task.sleep(nanoseconds: 280_000_000) }
        func findGrid(_ view: NSView?) -> ShelfCollectionView? {
            guard let view else { return nil }
            if let grid = view as? ShelfCollectionView { return grid }
            return view.subviews.lazy.compactMap { findGrid($0) }.first
        }
        for appearance: PanelAppearance in [.dark, .light] {
            panelState.preferences.appearance = appearance
            for scale in [0.85, 1.0, 1.2] {
                for expanded in [false, true] {
                    debugSetExpanded(expanded)
                    await settle()
                    panel.setFrame(NSRect(x: 400, y: 60, width: 640 * scale, height: (expanded ? 700 : 300) * scale), display: true)
                    await settle()
                    let name = "\(appearance.rawValue)-\(Int(scale * 100))-\(expanded ? "expanded" : "compact")"
                    try debugCapturePromptPanel(to: output.appendingPathComponent(name + ".png"))
                    if let grid = findGrid(panel.contentView), let layout = grid.collectionViewLayout {
                        let visible = layout.layoutAttributesForElements(in: grid.visibleRect).filter { grid.visibleRect.insetBy(dx: -1, dy: -1).contains($0.frame) }
                        let valid = grid.numberOfItems(inSection: 0) == model.items.count && visible.count >= min(6, model.items.count)
                            && visible.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= grid.bounds.width + 1 }
                        checks.append((name, valid))
                    } else { checks.append((name, false)) }
                }
            }
        }
        panelState.preferences.appearance = .dark
        _ = present(); debugShowFileShelf(); await settle()
        guard let grid = findGrid(panel.contentView), let owner = grid.owner else { return false }
        if let layout = grid.collectionViewLayout {
            let gap = layout.layoutAttributesForDropTarget(at: NSPoint(x: 10, y: layout.collectionViewContentSize.height + 40))
            checks.append(("native_empty_space_is_append_target", gap?.representedElementCategory == .interItemGap && gap?.indexPath?.item == model.items.count))
        }
        if let layout = grid.collectionViewLayout as? ShelfFlowLayout {
            let total = model.items.count
            func frames() -> [NSRect] { (0..<total).compactMap { layout.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame } }
            let originalFrames = frames()
            layout.reducesMotion = true
            layout.setDrag(excluding: [1], insertion: 1)
            checks.append(("lift_keeps_neighbors_in_place", frames().enumerated().allSatisfy { $0.offset == 1 || $0.element == originalFrames[$0.offset] }))
            checks.append(("lift_hides_only_dragged_item", (0..<total).filter { layout.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.alpha == 0 } == [1]))
            layout.setDrag(excluding: [1], insertion: total - 1)
            let movedFrames = frames()
            checks.append(("single_gap_no_source_hole", (1..<(total - 1)).allSatisfy { movedFrames[$0 + 1] == originalFrames[$0] }))
            layout.setDrag(excluding: [], insertion: nil)
            checks.append(("outside_restores_full_order_no_gap", frames() == originalFrames && layout.insertion == nil))
            layout.setDrag(excluding: [0, 2], insertion: 2)
            checks.append(("batch_drag_uses_one_gap", layout.excluded.count == 2 && layout.insertion == 2 && layout.originalIndex(forInsertion: 2) == 4))
            layout.setDrag(excluding: [], insertion: nil)
            layout.reducesMotion = false
            layout.setDrag(excluding: [1], insertion: total - 1)
            try await Task.sleep(nanoseconds: 80_000_000)
            let intermediate = frames()
            checks.append(("reorder_has_intermediate_positions", intermediate[2] != originalFrames[2] && intermediate[2] != movedFrames[2]))
            await settle()
            checks.append(("reorder_settles_at_target", frames()[2] == movedFrames[2]))
            try debugCapturePromptPanel(to: output.appendingPathComponent("single-gap-sort.png"))
            layout.setDrag(excluding: [], insertion: nil, animated: false)
        }
        let ids = Set(model.items.prefix(2).map(\.id))
        model.selection = ids
        let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        let paths = Set(model.items.indices.prefix(2).map { IndexPath(item: $0, section: 0) })
        checks.append(("native_drag_selection_available", owner.collectionView(grid, canDragItemsAt: paths, with: event)))
        let pasteboard = NSPasteboard.withUniqueName()
        let writers = paths.sorted().compactMap { owner.collectionView(grid, pasteboardWriterForItemAt: $0) }
        pasteboard.writeObjects(writers)
        checks.append(("native_pasteboard_original_urls", Set(FileShelfDragController.urls(pasteboard)) == Set(model.items.prefix(2).map(\.url))))
        pasteboard.releaseGlobally()
        let previous = model.items.map(\.id)
        drag.startInternal(ids)
        let internalInfo = FileShelfReviewDrag(urls: model.items.prefix(2).map(\.url), source: grid)
        let accepted = owner.collectionView(grid, acceptDrop: internalInfo, indexPath: IndexPath(item: model.items.count, section: 0), dropOperation: .before)
        drag.endInternal(.move)
        await settle()
        checks.append(("native_group_reorder", accepted && model.items.map(\.id) == Array(previous.dropFirst(2)) + Array(previous.prefix(2)) && panel.isVisible))
        let reordered = model.items.map(\.id)
        drag.startInternal(ids); drag.endInternal([])
        checks.append(("rejected_drag_keeps_order_and_panel", model.items.map(\.id) == reordered && panel.isVisible))
        model.kind = .image; model.date = .yesterday
        requestSelectTab(.inspiration); panelState.collapse()
        inspirationViewModel.text = "文件中转站回归测试草稿"
        let external = FileShelfReviewDrag(urls: [first.url])
        checks.append(("notch_hover_keeps_page_size_filters", drag.enter(external, notchFrame: NSRect(x: 500, y: 900, width: 179, height: 32)) && !panelState.fileShelfPreview && !panelState.isExpanded && model.kind == .image && model.date == .yesterday && drag.notchFeedback.phase == .hover))
        drag.cancel()
        checks.append(("cancel_restores_page_filters_and_draft", !panelState.fileShelfPreview && !panelState.isExpanded && panelState.selectedTab == .inspiration && model.kind == .image && model.date == .yesterday && inspirationViewModel.text == "文件中转站回归测试草稿"))
        let receiver = NotchDropView(frame: NSRect(x: 0, y: 0, width: 175, height: 32)); receiver.fileShelf = drag
        let cancelledDrag = FileShelfReviewDrag(urls: [first.url])
        _ = receiver.draggingEntered(cancelledDrag); receiver.draggingEnded(cancelledDrag)
        checks.append(("native_drag_end_restores_cancelled_preview", !drag.active && !panelState.fileShelfPreview && model.kind == .image && model.date == .yesterday))
        onRequestHide?()
        await settle()
        let quick = FileShelfReviewDrag(urls: [first.url])
        checks.append(("notch_accepts_original_url", receiver.draggingEntered(quick) == .copy && receiver.performDragOperation(quick)))
        await settle()
        checks.append(("notch_capture_stays_hidden_and_keeps_draft", !panel.isVisible && !panelState.fileShelfPreview && model.items.first?.id == first.id && inspirationViewModel.text == "文件中转站回归测试草稿"))
        checks.append(("notch_success_label", drag.notchFeedback.feedback.stage.label == "已收录至中转站"))
        var feedbackPhases: [NotchFeedbackPhase] = []
        for _ in 0..<400 { drag.notchFeedback.advance(0.01); feedbackPhases.append(drag.notchFeedback.phase) }
        checks.append(("notch_success_rim_and_cleanup", feedbackPhases.contains(.glow) && feedbackPhases.contains(.flash) && drag.notchFeedback.phase == .idle))
        show(); debugShowFileShelf(); await settle()
        if let nextGrid = findGrid(panel.contentView), let nextOwner = nextGrid.owner {
            let next = FileShelfReviewDrag(urls: [first.url])
            checks.append(("grid_drop_accepted", nextOwner.collectionView(nextGrid, acceptDrop: next, indexPath: IndexPath(item: model.items.count, section: 0), dropOperation: .before)))
            await settle()
            checks.append(("grid_drop_stays_open_at_position", panel.isVisible && model.items.last?.id == first.id))
        }
        model.kind = .image; model.date = .yesterday
        let second = FileShelfReviewDrag(urls: [first.url]); _ = drag.enter(second); drag.cancel()
        checks.append(("cancel_preserves_shelf_filters", !panelState.fileShelfPreview && panelState.selectedTab == .fileShelf && model.kind == .image && model.date == .yesterday))
        model.resetFilters()
        drag.startInternal([first.id]); drag.endInternal(.copy)
        checks.append(("external_handoff_hides_without_removing", !panel.isVisible && model.items.contains { $0.id == first.id }))
        show(); debugShowFileShelf(); await settle()
        model.kind = .image; model.confirmingClear = true
        await settle(); try debugCapturePromptPanel(to: output.appendingPathComponent("clear-confirmation.png"))
        checks.append(("clear_confirmation_protects_all_records", !drag.canReceive && !prepareForDismissal()))
        model.confirmingClear = false; model.resetFilters()
        let report = checks.map { ["name": $0.0, "passed": $0.1] as [String: Any] }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("checks.json"))
        for (name, passed) in checks { print("FILE_SHELF_REVIEW \(name)=\(passed)") }
        print("FILE_SHELF_REVIEW passed=\(checks.filter(\.1).count)/\(checks.count)"); fflush(stdout)
        panelState.preferences.reduceMotion = false
        return checks.allSatisfy(\.1)
    }

    func debugShowFileShelf() { automaticDismissalEnabled = false; requestSelectTab(.fileShelf) }

    func debugLibraryMotionProbe(output: URL) async throws -> Bool {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = present()
        var checks: [(String, Bool)] = []
        var sequences: [[String: Any]] = []
        for (appearance, scale): (PanelAppearance, Double) in [(.dark, 0.85), (.dark, 1.0), (.dark, 1.2), (.light, 1.0)] {
            let screen = NSScreen.main!.frame
            let size = CGSize(width: 1470 * scale, height: 956 * scale)
            let metrics = ScreenMetrics(frame: .init(x: screen.midX - size.width / 2, y: screen.maxY - size.height, width: size.width, height: size.height), auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil, statusBarThickness: 32)
            currentMetrics = metrics
            panelState.update(metrics: metrics)
            panelState.preferences.appearance = appearance
            panelState.preferences.reduceMotion = false
            let tabs: [PanelTab] = ProcessInfo.processInfo.environment["JOTBLOOM_SHELF_RESIZE_ONLY"] == "1" ? [.fileShelf] : [.clipboard, .prompts, .inspirationLibrary, .fileShelf]
            for tab in tabs {
                requestSelectTab(tab); debugSetExpanded(false)
                try await Task.sleep(nanoseconds: 500_000_000)
                let prefix = tab == .clipboard ? "clipboard" : tab == .prompts ? "prompt" : tab == .fileShelf ? "shelf" : "library"
                let kind: LibraryLayoutMetrics.ContentKind = tab == .clipboard ? .clipboard : tab == .prompts ? .prompts : tab == .fileShelf ? .files : .inspirations
                for expanding in [true, false] {
                    let name = "\(appearance.rawValue)-\(Int(scale * 100))-\(prefix)-\(expanding ? "expand" : "collapse")"
                    var frames: [[String: Any]] = []
                    var heights: [CGFloat] = []
                    let start = ProcessInfo.processInfo.systemUptime
                    let inset = panelState.notchHeight + (tab == .fileShelf ? 80 : 46)
                    let before = LibraryLayoutMetrics(size: .init(width: panel.frame.width - 24, height: panel.frame.height - inset), expanded: !expanding, kind: kind)
                    debugSetExpanded(expanding)
                    checks.append((name + "-first-frame", panelState.libraryResize?.layout(for: kind) == before && panelState.libraryResize?.progress == 0))
                    var reveals: [CGFloat] = []
                    var cardHeights: [CGFloat] = []
                    for index in 0..<16 {
                        let filename = name + "-\(index).png"
                        try debugCapturePromptPanel(to: output.appendingPathComponent(filename))
                        heights.append(panel.frame.height)
                        let live = panelState.libraryResize?.layout(for: kind) ?? LibraryLayoutMetrics(size: .init(width: panel.frame.width - 24, height: panel.frame.height - inset), expanded: expanding, kind: kind)
                        reveals.append(live.sidebarReveal); cardHeights.append(live.cardHeight)
                        frames.append(["file": filename, "time": ProcessInfo.processInfo.systemUptime - start,
                                       "height": panel.frame.height, "progress": panelState.libraryResize?.progress ?? 1])
                        try await Task.sleep(nanoseconds: 30_000_000)
                    }
                    let monotonic = zip(heights, heights.dropFirst()).allSatisfy { expanding ? $0.1 >= $0.0 - 0.1 : $0.1 <= $0.0 + 0.1 }
                    let continuous = zip(reveals, reveals.dropFirst()).allSatisfy { expanding ? $0.1 >= $0.0 : $0.1 <= $0.0 }
                    checks.append((name, monotonic && continuous && panelState.libraryResize == nil && panelState.isExpanded == expanding))
                    if tab == .fileShelf { checks.append((name + "-icons-scale", zip(cardHeights, cardHeights.dropFirst()).allSatisfy { expanding ? $0.1 >= $0.0 : $0.1 <= $0.0 })) }
                    sequences.append(["name": name, "frames": frames])
                }
                debugSetExpanded(true); try await Task.sleep(nanoseconds: 90_000_000)
                debugSetExpanded(false); try await Task.sleep(nanoseconds: 60_000_000)
                debugSetExpanded(true); try await Task.sleep(nanoseconds: 500_000_000)
                checks.append(("\(appearance.rawValue)-\(Int(scale * 100))-\(prefix)-interruption", panelState.libraryResize == nil && panelState.isExpanded && abs(panel.frame.height - 700 * scale) < 0.1))
            }
        }
        panelState.preferences.reduceMotion = true
        debugSetExpanded(false)
        try await Task.sleep(nanoseconds: 20_000_000)
        checks.append(("reduced-motion-no-animation", panelState.libraryResize == nil && panel.frame.height == 300))
        try JSONSerialization.data(withJSONObject: sequences, options: [.prettyPrinted]).write(to: output.appendingPathComponent("motion.json"))
        for (name, passed) in checks { print("MOTION \(name)=\(passed)") }
        print("MOTION passed=\(checks.filter(\.1).count)/\(checks.count)"); fflush(stdout)
        panelState.preferences.reduceMotion = false
        panelState.preferences.appearance = .dark
        _ = present(); requestSelectTab(.prompts)
        return checks.allSatisfy(\.1)
    }

    /// Captures the real SwiftUI hierarchy at the supported size limits using isolated fixtures.
    func debugAdaptiveLibraryProbe(output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        await fileShelfModel?.waitForPendingOperations()
        panelState.preferences.reduceMotion = true
        var report: [[String: Any]] = []
        for appearance: PanelAppearance in [.dark, .light] {
            panelState.preferences.appearance = appearance
            for scale in [0.85, 1.0, 1.2] {
                for expanded in [false, true] {
                    for tab: PanelTab in [.clipboard, .prompts, .inspirationLibrary] {
                        requestSelectTab(tab)
                        debugSetExpanded(expanded)
                        clipboardViewModel.filterDate(.all)
                        if let first = promptModel?.items.first { promptModel?.select(first.id) }
                        if let first = inspirationLibraryViewModel.items.first { inspirationLibraryViewModel.select(first.id) }
                        panelState.usePointerNavigation()
                        try await Task.sleep(nanoseconds: 250_000_000)
                        let size = NSSize(width: 640 * scale, height: (expanded ? 700 : 300) * scale)
                        panel.setFrame(NSRect(origin: .init(x: 400, y: 60), size: size), display: true)
                        try await Task.sleep(nanoseconds: 250_000_000)
                        let name = "\(appearance.rawValue)-\(Int(scale * 100))-\(tab.rawValue)-\(expanded ? "expanded" : "compact")"
                        try debugCapturePromptPanel(to: output.appendingPathComponent(name + ".png"))
                        let prefix = tab == .clipboard ? "clipboard" : tab == .prompts ? "prompt" : "library"
                        let frames = BloomLayoutDiagnostics.frames
                        let viewport = frames[prefix + "Viewport"] ?? .zero
                        let cards = frames.filter { $0.key.hasPrefix(prefix + "Card.") }.map(\.value)
                        let visible = cards.filter { viewport.insetBy(dx: -1, dy: -1).contains($0) }
                        let columnCount = tab == .clipboard ? clipboardViewModel.gridColumnCount : tab == .prompts ? promptModel?.gridColumnCount ?? 0 : 1
                        var keyboardOK = true
                        if tab == .clipboard, let first = clipboardViewModel.visibleItems.first {
                            clipboardViewModel.select(first.id)
                            debugSendKeyDown(keyCode: UInt16(kVK_DownArrow))
                            keyboardOK = clipboardViewModel.selectedID == clipboardViewModel.visibleItems[min(columnCount, clipboardViewModel.visibleItems.count - 1)].id
                        } else if tab == .prompts, let model = promptModel, let first = model.items.first {
                            model.select(first.id)
                            debugSendKeyDown(keyCode: UInt16(kVK_DownArrow))
                            keyboardOK = model.selectedID == model.items[min(columnCount, model.items.count - 1)].id
                        }
                        let valid = panelState.selectedTab == tab && !visible.isEmpty && keyboardOK && viewport.width > 0 && viewport.maxY <= size.height
                        report.append(["name": name, "valid": valid, "visibleCards": visible.count, "columns": columnCount,
                                       "cardHeight": visible.first?.height ?? 0, "viewport": NSStringFromRect(viewport), "keyboard": keyboardOK])
                        print("ADAPTIVE \(name) visible=\(visible.count) columns=\(columnCount) keyboard=\(keyboardOK) valid=\(valid)")
                    }
                }
            }
        }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("review.json"))
        panelState.preferences.appearance = .dark
        _ = present()
        requestSelectTab(.prompts)
        debugSetExpanded(true)
        try await Task.sleep(nanoseconds: 350_000_000)
        let expandedHeight = panel.frame.height
        debugSetExpanded(false)
        try await Task.sleep(nanoseconds: 350_000_000)
        let compactHeight = panel.frame.height
        print("ADAPTIVE native_expansion=\(expandedHeight > compactHeight) expanded=\(expandedHeight) compact=\(compactHeight)")
        if let first = promptModel?.items.first { promptModel?.select(first.id) }
        print("ADAPTIVE completed=\(report.count) passed=\(report.filter { $0["valid"] as? Bool == true }.count)"); fflush(stdout)
    }

    func debugSetExpanded(_ expanded: Bool) {
        if expanded { panelState.expand() } else { panelState.collapse() }
    }
    var debugSnapshot: (
        isVisible: Bool,
        isKey: Bool,
        textInputFocused: Bool,
        selectedTab: String,
        isExpanded: Bool,
        inspirationLibraryScreen: String,
        inspirationLibraryItemCount: Int,
        searchPhase: String,
        searchResultCount: Int,
        searchFocusRequest: Int,
        hasMarkedText: Bool,
        detailOrigin: String
    ) {
        (
            isVisible: panel.isVisible,
            isKey: panel.isKeyWindow,
            textInputFocused: panel.firstResponder is NSTextView,
            selectedTab: panelState.selectedTab.rawValue,
            isExpanded: panelState.isExpanded,
            inspirationLibraryScreen: String(
                describing: inspirationLibraryViewModel.screen
            ),
            inspirationLibraryItemCount: inspirationLibraryViewModel.items.count,
            searchPhase: String(describing: globalSearchViewModel.phase),
            searchResultCount: globalSearchViewModel.snapshot.allResults.count,
            searchFocusRequest: globalSearchViewModel.focusRequest,
            hasMarkedText: panel.debugHasMarkedText,
            detailOrigin: String(describing: panelState.inspirationDetailOrigin)
        )
    }

    func debugSelectClipboard() {
        requestSelectTab(.clipboard)
    }

    func debugSelectPrompts() { requestSelectTab(.prompts) }
    func debugChatInputProbe() -> [(String, Bool)] {
        func editor(in view: NSView) -> ChatTextView? {
            if let text = view as? ChatTextView { return text }
            for child in view.subviews { if let found = editor(in: child) { return found } }
            return nil
        }
        guard let content = panel.contentView, let text = editor(in: content) else { return [("chat_editor_found", false)] }
        let send = text.send, previous = text.string
        var sent = 0
        text.send = { sent += 1 }
        defer { text.send = send; text.string = previous; text.didChangeText() }
        func enter(_ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            text.keyDown(with: event)
        }
        panel.makeFirstResponder(text)
        text.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        enter(); let markedSafe = sent == 0
        text.unmarkText(); text.string = "换行"; text.setSelectedRange(NSRange(location: 2, length: 0))
        enter(.shift); let newline = text.string.contains("\n") && sent == 0
        enter()
        return [("marked_enter_does_not_send", markedSafe), ("shift_enter_newline", newline), ("enter_sends_once", sent == 1)]
    }
    func debugChatScrollOffset(set value: CGFloat? = nil) -> CGFloat? {
        func scrolls(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        guard let content = panel.contentView,
              let scroll = scrolls(content).max(by: { ($0.documentView?.bounds.height ?? 0) < ($1.documentView?.bounds.height ?? 0) }) else { return nil }
        if let value {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: value)); scroll.reflectScrolledClipView(scroll.contentView)
        }
        return scroll.contentView.bounds.minY
    }
    func debugShowAssistantRoute(_ route: AssistantRoute) {
        _ = showChat(); panelState.assistantRoute = route
    }
    func debugCapturePromptPanel(to url: URL) throws {
        guard let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw SettingsError.responseInvalid }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw SettingsError.responseInvalid }
        try png.write(to: url)
    }

    func debugSelectInspiration() {
        requestSelectTab(.inspiration)
    }

    func debugSelectInspirationLibrary() {
        requestSelectTab(.inspirationLibrary)
    }

    func debugSelectGlobalSearch() {
        requestSelectTab(.globalSearch)
    }

    @discardableResult
    func debugPerformKeyEquivalent(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = []
    ) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        ) else {
            return false
        }
        return panel.performKeyEquivalent(with: event)
    }

    func debugSendKeyDown(keyCode: UInt16) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        ) else {
            return
        }
        panel.sendEvent(event)
    }

    func debugClearMarkedText() {
        panel.debugClearMarkedText()
    }

    func debugSetAutomaticDismissalEnabled(_ enabled: Bool) {
        automaticDismissalEnabled = enabled
    }

    func debugSettingsProbe(output: URL) async throws -> Bool {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_STAGE6_SMOKE"] == "1", let settingsModel else { return false }
        automaticDismissalEnabled = false
        _ = present(); openSettings()
        try await Task.sleep(nanoseconds: 600_000_000)
        var passed = panelState.isSettingsOpen && panelState.isExpanded
        settingsModel.recordingShortcut = true
        debugSendKeyDown(keyCode: UInt16(kVK_Escape))
        passed = passed && !settingsModel.recordingShortcut && panelState.isSettingsOpen
        for section in ["general", "tabs", "clipboard", "storage", "ai", "systemPrompt", "about"] {
            panelState.settingsSection = section
            try await Task.sleep(nanoseconds: 180_000_000)
            guard let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
            view.layoutSubtreeIfNeeded(); view.cacheDisplay(in: view.bounds, to: bitmap)
            if let data = bitmap.representation(using: .png, properties: [:]) { try data.write(to: output.appendingPathComponent(section + ".png")) }
            passed = passed && panelState.isExpanded && view.bounds.height > 300
            if section == "about" {
                func findScroll(_ node: NSView) -> NSScrollView? {
                    if let scroll = node as? NSScrollView { return scroll }
                    return node.subviews.lazy.compactMap { findScroll($0) }.first
                }
                if let scroll = findScroll(view), let document = scroll.documentView {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentSize.height)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try await Task.sleep(nanoseconds: 150_000_000)
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    if let data = bitmap.representation(using: .png, properties: [:]) { try data.write(to: output.appendingPathComponent("about-contacts.png")) }
                }
            }
        }
        closeSettings()
        passed = passed && !panelState.isSettingsOpen && !panelState.isExpanded
        dismiss()
        return passed
    }

    func debugShortcutRecordingProbe() async throws -> [(String, Bool)] {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_STAGE6_SMOKE"] == "1", let model = settingsModel else { return [] }
        var checks: [(String, Bool)] = []
        let original = model.value.shortcut
        let register = model.onShortcut
        defer {
            model.recordingShortcut = false
            model.onShortcut = { _ in true }; model.setShortcut(original)
            model.onShortcut = register
            closeSettings(); dismiss()
        }
        _ = present(); openSettings()
        try await Task.sleep(nanoseconds: 250_000_000)
        func send(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, type: NSEvent.EventType = .keyDown, characters: String = " ") {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: keyCode) else { return }
            NSApp.sendEvent(event)
        }
        model.onShortcut = { _ in true }
        model.toggleShortcutRecording()
        try await Task.sleep(nanoseconds: 100_000_000)
        send(UInt16(kVK_Control), [.control], type: .flagsChanged, characters: "")
        checks.append(("recorder_modifier_preview", model.shortcutPreview == "⌃…" && model.recordingShortcut))
        send(UInt16(kVK_ANSI_K), [.control, .option], characters: "k")
        checks.append(("recorder_app_dispatch_saves_combination", !model.recordingShortcut && model.value.shortcut.keyCode == 40 && model.value.shortcut.modifiers == UInt32(controlKey | optionKey)))
        let accepted = model.value.shortcut
        model.onShortcut = { _ in false }
        model.toggleShortcutRecording()
        send(UInt16(kVK_ANSI_J), [.command, .option], characters: "j")
        checks.append(("recorder_conflict_feedback_retains_previous", model.recordingShortcut && model.value.shortcut == accepted && model.feedback?.contains("无法注册") == true))
        send(UInt16(kVK_Space), [.shift])
        checks.append(("recorder_shift_only_feedback", model.recordingShortcut && model.feedback == SettingsError.invalidShortcut.localizedDescription && model.value.shortcut == accepted))
        send(UInt16(kVK_Space), [.command])
        checks.append(("recorder_reserved_command_space_retained", model.recordingShortcut && model.value.shortcut == accepted))
        send(UInt16(kVK_Escape), [])
        checks.append(("recorder_escape_only_cancels", !model.recordingShortcut && shortcutEventMonitor == nil && panelState.isSettingsOpen))
        model.onShortcut = { _ in true }
        model.toggleShortcutRecording()
        send(UInt16(kVK_ANSI_K), [.command, .option], characters: "k")
        checks.append(("recorder_command_event_before_menu", !model.recordingShortcut && model.value.shortcut.modifiers == UInt32(cmdKey | optionKey)))
        model.toggleShortcutRecording(); model.leaveSettings()
        checks.append(("recorder_leaving_removes_monitor", shortcutEventMonitor == nil && !model.recordingShortcut))
        return checks
    }

    func debugStageNineSettings(section: String) {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_STAGE9_SMOKE"] == "1" else { return }
        openSettings(); panelState.settingsSection = section
    }

    /// Isolated regression evidence for folder handoff, first-render controls and IME.
    func debugSettingsFixesProbe(output: URL) async throws -> [(String, Bool)] {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_STAGE6_SMOKE"] == "1", let settingsModel else { return [] }
        var checks: [(String, Bool)] = []
        automaticDismissalEnabled = false
        settingsModel.onSystemInteraction = { [weak self] in self?.setSystemInteraction($0) }
        settingsModel.onDirectorySelection = { [weak self] in self?.setDirectorySelection($0) }
        defer {
            settingsModel.endDirectorySelection()
            settingsModel.onSystemInteraction = nil
            settingsModel.onDirectorySelection = nil
            dismiss()
        }
        func snapshot(_ name: String) throws {
            guard let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            view.layoutSubtreeIfNeeded(); view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: output.appendingPathComponent(name + ".png"))
        }

        // Enter and re-enter without clicking any settings control.
        panelState.settingsSection = "general"
        for attempt in 1...2 {
            _ = present(); openSettings()
            try await Task.sleep(nanoseconds: 550_000_000)
            try snapshot("fix-settings-entry-\(attempt)")
            checks.append(("settings_entry_\(attempt)_expanded", panelState.isSettingsOpen && panelState.isExpanded && panelState.settingsSection == "general"))
            if attempt == 1 { dismiss() }
        }
        panelState.settingsSection = "storage"
        try await Task.sleep(nanoseconds: 100_000_000)
        let originalFrame = panel.frame
        let picker = SettingsControls.makeDirectoryPicker()
        picker.directoryURL = output
        checks.append(("directory_picker_allows_new_folder", picker.canCreateDirectories && picker.canChooseDirectories && !picker.canChooseFiles && !picker.allowsMultipleSelection))
        checks.append(("directory_handoff_hides_without_reset", settingsModel.beginDirectorySelection() && !panel.isVisible && panelState.isSettingsOpen && panelState.settingsSection == "storage"))
        checks.append(("directory_handoff_reentry_blocked", !settingsModel.beginDirectorySelection() && settingsModel.blocksPanelInteraction && !present()))
        // A separate system task finishing must not bring the hidden panel forward.
        setSystemInteraction(true); setSystemInteraction(false)
        checks.append(("directory_handoff_ignores_other_completion", !panel.isVisible))
        var pickerVisibleWithoutOverlay = false
        let cancelled: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            picker.begin { continuation.resume(returning: $0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                pickerVisibleWithoutOverlay = picker.isVisible && !self.panel.isVisible
                picker.cancel(nil)
            }
        }
        checks.append(("native_directory_picker_visible_without_overlay", pickerVisibleWithoutOverlay))
        settingsModel.endDirectorySelection()
        try await Task.sleep(nanoseconds: 120_000_000)
        checks.append(("directory_cancel_restores_exact_settings", cancelled == .cancel && panel.isVisible && panel.isKeyWindow && panel.frame == originalFrame && panelState.settingsSection == "storage" && panelState.isSettingsOpen && !settingsModel.blocksPanelInteraction && systemInteractionDepth == 0))
        try snapshot("fix-directory-return")
        settingsModel.endDirectorySelection()
        checks.append(("directory_completion_idempotent", systemInteractionDepth == 0 && panel.isVisible))

        // Exercise the real SwiftUI .task lifecycle on initial entry and app-like reentry.
        for attempt in 1...3 {
            panelState.settingsSection = "ai"
            try await Task.sleep(nanoseconds: 150_000_000)
            if attempt == 3 { try snapshot("ai-no-keychain-read") }
            dismiss(); _ = present(); openSettings()
            try await Task.sleep(nanoseconds: 550_000_000)
        }

        closeSettings(); debugSelectInspiration()
        inspirationViewModel.text = ""
        inspirationViewModel.requestInputFocus()
        try await Task.sleep(nanoseconds: 500_000_000)
        checks.append(("empty_editor_focused", panel.firstResponder is NSTextView))
        try snapshot("fix-input-focused-empty")
        if let editor = panel.firstResponder as? NSTextView {
            editor.setMarkedText("adife", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(nanoseconds: 100_000_000)
            checks.append(("ime_marked_text_preserved", editor.hasMarkedText()))
            try snapshot("fix-input-composing")
            editor.insertText("灵感测试", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(nanoseconds: 100_000_000)
            checks.append(("ime_commit_updates_binding", !editor.hasMarkedText() && inspirationViewModel.text == "灵感测试"))
            inspirationViewModel.text = ""
            panel.makeFirstResponder(nil)
            try await Task.sleep(nanoseconds: 100_000_000)
            try snapshot("fix-input-unfocused-empty")
        } else {
            checks.append(("ime_marked_text_preserved", false))
        }
        return checks
    }

    /// Unlike the visual probes, this regression MUST run with automatic dismissal enabled.
    func debugAuthorizationFocusProbe(startTest: () -> Void) async throws -> [(String, Bool)] {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_STAGE6_SMOKE"] == "1", let settingsModel else { return [] }
        let originalHide = onRequestHide
        var hideRequests = 0
        onRequestHide = { [weak self] in
            hideRequests += 1
            self?.dismiss()
            settingsModel.leaveSettings()
        }
        settingsModel.onSystemInteraction = { [weak self] in self?.setSystemInteraction($0) }
        defer {
            automaticDismissalEnabled = false
            onRequestHide = originalHide
            settingsModel.onSystemInteraction = nil
            dismiss()
        }
        _ = present(); openSettings(); panelState.settingsSection = "ai"
        try await Task.sleep(nanoseconds: 550_000_000)
        automaticDismissalEnabled = true
        startTest()
        for _ in 0..<150 {
            if settingsModel.readingCredential { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        // Two simulated authorization windows take and return key-window status.
        for _ in 0..<2 {
            panel.resignKey()
            try await Task.sleep(nanoseconds: 10_000_000)
            panel.makeKey()
        }
        var checks = [("authorization_focus_two_handoffs_no_hide", hideRequests == 0 && panel.isVisible)]
        for _ in 0..<200 {
            if !settingsModel.readingCredential { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        // Notification delivery may lag behind the window's actual key state.
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        try await Task.sleep(nanoseconds: 20_000_000)
        checks.append(("authorization_to_network_handoff_not_cancelled", hideRequests == 0 && panel.isVisible && !settingsModel.testing.isEmpty))
        for _ in 0..<300 {
            if settingsModel.testing.isEmpty { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        try await Task.sleep(nanoseconds: 30_000_000)
        checks.append(("authorization_result_visible_after_late_resign", panel.isVisible && panel.isKeyWindow && hideRequests == 0 && settingsModel.connectionStatus[.main]?.hasPrefix("连接成功") == true && systemInteractionDepth == 0))
        // A dismissal queued before an operation starts must not survive that operation.
        panel.resignKey()
        setSystemInteraction(true)
        panel.makeKey()
        setSystemInteraction(false)
        try await Task.sleep(nanoseconds: 30_000_000)
        checks.append(("queued_pre_authorization_resign_invalidated", panel.isVisible && hideRequests == 0))
        setSystemInteraction(true); setSystemInteraction(true)
        panel.resignKey()
        setSystemInteraction(false)
        try await Task.sleep(nanoseconds: 20_000_000)
        checks.append(("nested_authorization_keeps_focus_guard", panel.isVisible && hideRequests == 0 && systemInteractionDepth == 1))
        setSystemInteraction(false)
        try await Task.sleep(nanoseconds: 30_000_000)
        checks.append(("focus_guard_released_after_actual_key_return", panel.isKeyWindow && !restoringSystemFocus && systemInteractionDepth == 0))
        // A genuine later focus loss must still dismiss: the protection cannot become sticky.
        panel.resignKey()
        try await Task.sleep(nanoseconds: 40_000_000)
        checks.append(("ordinary_focus_loss_still_dismisses", hideRequests == 1 && !panel.isVisible))
        _ = present(); openSettings(); panelState.settingsSection = "ai"
        try await Task.sleep(nanoseconds: 550_000_000)
        startTest()
        for _ in 0..<150 {
            if settingsModel.readingCredential { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        // Explicit dismissal is different from a system focus handoff: preserve cancellation.
        dismiss(); settingsModel.leaveSettings()
        try await Task.sleep(nanoseconds: 350_000_000)
        checks.append(("explicit_close_during_auth_does_not_resurrect", !panel.isVisible && settingsModel.testing.isEmpty && !settingsModel.readingCredential && systemInteractionDepth == 0))
        return checks
    }

    /// Runs only inside the existing isolated Stage 5 harness, never against user data.
    func debugRunInterfaceProbe() async throws -> Bool {
        guard ProcessInfo.processInfo.environment["JOTBLOOM_STAGE5_SMOKE"] == "1" else { return false }
        let originalPreferences = panelState.preferences
        defer { panelState.preferences = originalPreferences; dismiss() }
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("jotbloom-native-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var checks: [(String, Bool)] = []
        func settle() async { try? await Task.sleep(nanoseconds: 550_000_000) }
        func capture(_ name: String) throws {
            guard let view = panel.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.layoutSubtreeIfNeeded()
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if name == "input-300" {
                checks.append(("square_top_rounded_bottom", (bitmap.colorAt(x: 2, y: 2)?.alphaComponent ?? 0) > 0.99
                    && (bitmap.colorAt(x: 2, y: bitmap.pixelsHigh - 3)?.alphaComponent ?? 1) < 0.1))
            }
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: output.appendingPathComponent(name + ".png"))
            }
        }
        panelState.preferences = PanelPreferences(defaultSlot: .inspirationLibrary)
        _ = present()
        await settle()
        checks.append(("default_library", panelState.selectedTab == .inspirationLibrary && !panelState.isExpanded))
        checks.append(("library_default_focus_hidden", !panelState.keyboardNavigation && panel.firstResponder is ListKeyboardResponder))
        try capture("library-300")
        let previousSelection = inspirationLibraryViewModel.selectedID
        debugSendKeyDown(keyCode: UInt16(kVK_DownArrow))
        await settle()
        checks.append(("library_keyboard_focus", panelState.keyboardNavigation && panel.firstResponder is ListKeyboardResponder))
        checks.append(("library_keyboard_selection", inspirationLibraryViewModel.selectedID != previousSelection))
        try capture("library-keyboard-300")
        if let event = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 200, y: 100),
                                         modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: panel.windowNumber, context: nil,
                                         eventNumber: 0, clickCount: 0, pressure: 0) {
            panel.sendEvent(event)
        }
        await settle()
        checks.append(("pointer_hides_focus_keeps_navigation", !panelState.keyboardNavigation && panel.firstResponder is ListKeyboardResponder))
        try capture("library-pointer-300")
        panel.makeFirstResponder(nil)
        debugSendKeyDown(keyCode: UInt16(kVK_UpArrow))
        await settle()
        checks.append(("arrow_restores_list_responder", panelState.keyboardNavigation && panel.firstResponder is ListKeyboardResponder))
        openSettings()
        await settle()
        checks.append(("settings_expands", panelState.isSettingsOpen && panelState.isExpanded))
        try capture("settings-general-700")
        let count = inspirationLibraryViewModel.items.count
        _ = debugPerformKeyEquivalent(keyCode: UInt16(kVK_Delete), modifiers: .command)
        _ = debugPerformKeyEquivalent(keyCode: UInt16(kVK_UpArrow), modifiers: .command)
        checks.append(("settings_keyboard_isolated", count == inspirationLibraryViewModel.items.count && panelState.isExpanded))
        panelState.settingsSection = "tabs"
        await settle()
        try capture("settings-tabs-700")
        _ = debugPerformKeyEquivalent(keyCode: UInt16(kVK_Escape))
        await settle()
        checks.append(("settings_restores_compact_route", !panelState.isSettingsOpen && !panelState.isExpanded && panelState.selectedTab == .inspirationLibrary))
        panelState.expand()
        await settle()
        try capture("library-700")
        if let item = inspirationLibraryViewModel.items.first {
            openInspirationFromLibrary(identifier: item.id)
            await settle()
            let editedBody = inspirationLibraryViewModel.detailBody + "\nUI 设置往返保存验证"
            inspirationLibraryViewModel.detailBody = editedBody
            openSettings()
            await settle()
            checks.append(("detail_flush_before_settings", panelState.isSettingsOpen && !inspirationLibraryViewModel.isSavingText))
            closeSettings()
            await settle()
            checks.append(("detail_restored", isInspirationDetailVisible && inspirationLibraryViewModel.detailBody == editedBody))
            try capture("detail-700")
            returnFromInspirationDetail()
            await settle()
        } else { checks.append(("detail_fixture_available", false)) }
        for _ in 0..<5 { panelState.preferences.move(.globalSearch, by: -1) }
        _ = debugPerformKeyEquivalent(keyCode: UInt16(kVK_ANSI_1), modifiers: .command)
        await settle()
        checks.append(("shortcut_follows_order", panelState.selectedTab == .globalSearch))
        checks.append(("prompt_slot_available", debugPerformKeyEquivalent(keyCode: UInt16(kVK_ANSI_4), modifiers: .command) && panelState.selectedTab == .prompts))
        checks.append(("chat_slot_disabled", !debugPerformKeyEquivalent(keyCode: UInt16(kVK_ANSI_6), modifiers: .command)))
        _ = debugPerformKeyEquivalent(keyCode: UInt16(kVK_ANSI_1), modifiers: .command)
        globalSearchViewModel.query = "stage5-shared"
        await settle()
        try capture("search-700")
        openSettings()
        _ = debugPerformKeyEquivalent(keyCode: UInt16(kVK_ANSI_F), modifiers: .command)
        checks.append(("command_f_exits_settings", !panelState.isSettingsOpen && panelState.selectedTab == .globalSearch))
        panelState.preferences = PanelPreferences(reduceMotion: true)
        dismiss()
        _ = present()
        panelState.expand()
        if let metrics = currentMetrics {
            checks.append(("reduced_motion_immediate_frame", panel.frame == PanelGeometry.panelFrame(for: metrics, expanded: true)))
        }
        panelState.preferences.reduceMotion = false
        for _ in 0..<4 {
            panelState.expand()
            try? await Task.sleep(nanoseconds: 25_000_000)
            dismiss()
            _ = present()
        }
        await settle()
        checks.append(("rapid_toggle_no_stale_close", panel.isVisible && closingVisual == nil))
        panelState.expand()
        try? await Task.sleep(nanoseconds: 40_000_000)
        panelState.collapse()
        try? await Task.sleep(nanoseconds: 30_000_000)
        panelState.expand()
        try? await Task.sleep(nanoseconds: 50_000_000)
        panelState.collapse()
        inspirationViewModel.text = "让灵感有一个随手落下的地方\n先记下，再慢慢整理。"
        await settle()
        checks.append(("settled_compact_geometry", currentMetrics.map {
            panel.frame == PanelGeometry.panelFrame(for: $0)
                && panel.contentView?.bounds.height == panel.frame.height
        } ?? false))
        try capture("input-300")
        panelState.expand()
        await settle()
        try capture("input-700")
        for expanded in [true, false] {
            if expanded { panelState.expand() } else { panelState.collapse() }
            inspirationViewModel.text = ""
            inspirationViewModel.requestInputFocus()
            await settle()
            let height = expanded ? "700" : "300"
            checks.append(("empty_input_font_" + height,
                           (panel.firstResponder as? NSTextView)?.font?.pointSize == (expanded ? 15 : 14)))
            try capture("input-placeholder-" + height)
            inspirationViewModel.text = "有什么想法，先记下来…"
            await settle()
            try capture("input-baseline-" + height)
        }
        requestSelectTab(.clipboard)
        panelState.expand()
        await settle()
        try capture("clipboard-700")
        panelState.collapse()
        await settle()
        try capture("clipboard-300")
        debugSendKeyDown(keyCode: UInt16(kVK_DownArrow))
        await settle()
        checks.append(("clipboard_keyboard_focus", panelState.keyboardNavigation && panel.firstResponder is ListKeyboardResponder))
        try capture("clipboard-keyboard-300")
        dismiss()
        _ = present()
        await settle()
        checks.append(("reopen_resets_keyboard_hint", !panelState.keyboardNavigation))
        print("JOTBLOOM_UI_SMOKE " + checks.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
              + " captures=\(output.path)")
        return checks.allSatisfy(\.1)
    }
#endif

    private func changeAppearance(_ appearance: PanelAppearance, controlRect: NSRect) {
        guard appearance != panelState.preferences.appearance else { return }
        appearanceReveal?.removeFromSuperview(); appearanceReveal = nil
        guard !panelState.reducesMotion, panel.isVisible, let content = panel.contentView,
              let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            panelState.preferences.appearance = appearance; return
        }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let image = NSImage(size: content.bounds.size); image.addRepresentation(bitmap)
        let rect = content.convert(controlRect, from: nil)
        let origin = NSPoint(x: rect.minX + (appearance == .dark ? 39 : 121), y: rect.midY)
        let reveal = BloomThemeRevealView(frame: content.bounds, image: image, origin: origin, controls: rect)
        content.addSubview(reveal, positioned: .above, relativeTo: nil)
        appearanceReveal = reveal
        panelState.preferences.appearance = appearance
        DispatchQueue.main.async { [weak self, weak reveal] in
            guard let self, let reveal, self.appearanceReveal === reveal else { return }
            content.layoutSubtreeIfNeeded(); content.displayIfNeeded()
            reveal.start { [weak self, weak reveal] in
                reveal?.removeFromSuperview()
                if self?.appearanceReveal === reveal { self?.appearanceReveal = nil }
            }
        }
    }

    func beginFileShelfPreview() {
        shelfPreviousExpansion = panelState.isExpanded
        shelfPreviousPreview = panelState.fileShelfPreview
        panelState.fileShelfPreview = true
        if !panelState.modern { panelState.expand() }
    }
    func finishFileShelfPreview(cancelled: Bool, close: Bool) {
        if cancelled {
            panelState.fileShelfPreview = shelfPreviousPreview
            if !shelfPreviousExpansion { panelState.collapse() }
        }
        // Keep the temporary route until dismissal so an unrelated unfinished editor
        // is preserved, rather than being flushed by a successful quick drop.
    }

    var isPanelKeyWindow: Bool {
        panel.isKeyWindow
    }

    var reducesShelfMotion: Bool { panelState.reducesMotion }

    @discardableResult
    func present() -> Bool {
        guard !suspendedForDirectorySelection else { return false }
        focusEventGeneration &+= 1
        restoringSystemFocus = false
        guard let screen = ScreenLocator.screenUnderMouse() else {
            logger.error("Panel presentation skipped because no screen is available")
            return false
        }

        let metrics = ScreenLocator.metrics(for: screen)
        let retreat = retraction == nil ? nil : surfaceMotion.snapshot()
        let retreatFrame = retraction == nil ? nil : panel.frame
        if retraction != nil { finishRetraction(reopening: true) }
        frameAnimationTimer?.invalidate()
        frameAnimationTimer = nil
        panelState.libraryResize = nil
        currentMetrics = metrics
        displayID = ScreenLocator.identifier(for: screen)
        modernFrameTarget = nil
        expansionChangesAnimated = false
        panelState.fileShelfPreview = false
        let entry = panelState.modern ? studioDrop.entry : nil
        // A click on the camera carries the default slot. A downward pull
        // explicitly requests a different tool and overrides the return.
        let requestedTool = entry != nil && entry != panelState.preferences.defaultSlot
        let resume = panelState.settingsSuspended && panelState.canSuspendSettings &&
            ((!requestedTool && !fileDragActive) || settingsModel?.hasUnsavedSystemPrompt == true)
        suspendSettings(false)
        if !resume { panelState.resetForPresentation(entry: entry) }
        panelState.update(metrics: metrics)
        expansionChangesAnimated = true

        // Transfer the current presentation before removing the outgoing surface.
        // Reopening during dismissal never restarts at the collapsed endpoint.
        configureSurface(metrics)
        let finalFrame = targetFrame(metrics, expanded: panelState.isExpanded)
        modernFrameTarget = panelState.modern ? finalFrame : nil
        panelState.setViewport(finalFrame.size)
        let returningFrame = retreatFrame ?? closingVisual?.frame
        let sameAnchor = returningFrame.map {
            abs($0.midX - finalFrame.midX) < 0.5 && abs($0.maxY - finalFrame.maxY) < 0.5
        } ?? false
        let wake = studioDrop.wake.take(at: finalFrame)
        let wakingSurface: PanelSurfaceMotion.Snapshot? = wake.map {
            $0.handoff?.headerHeight = panelState.capHeight
            $0.handoff?.landsOnMark = panelState.selectedTab == .inspiration && !resume
            return .init(size: $0.size, radius: $0.radius, contentOpacity: 0, shoulder: $0.shoulder,
                         unfold: 0, handoff: $0.handoff)
        }
        let returningSurface = (sameAnchor ? retreat ?? closingMotion?.snapshot() : nil) ?? wakingSurface
#if DEBUG
        debugReopenSurface = returningSurface?.size
#endif
        closingMotion?.finish(); closingMotion = nil
        closingVisual?.close()
        closingVisual = nil
        surfaceMotion.finish()
        panel.alphaValue = 1
        panel.setFrame(!panelState.reducesMotion && sameAnchor ? returningFrame! : finalFrame, display: true)
        panel.appearance = NSAppearance(named: panelState.tone == .dark ? .darkAqua : .aqua)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.contentView?.displayIfNeeded()
        if !panelState.reducesMotion {
            surfaceMotion.prepare(from: returningSurface)
        }
        panel.orderFrontRegardless()
        surfaceMotion.attachShadow(panel.surfaceShadowView)
        studioDrop.dismiss()
        panelState.setPresented(true)
        if panelState.modern, !fileDragActive {
            if panelState.selectedTab != .prompts { promptModel?.prepareFirstScreen() }
            if panelState.selectedTab != .inspirationLibrary, inspirationLibraryViewModel.screen == .list,
               inspirationLibraryViewModel.items.isEmpty, !inspirationLibraryViewModel.isInitialLoading {
                inspirationLibraryViewModel.activate()
            }
        }
        if !fileDragActive {
            panel.makeKey()
            if !resume { completeTabSelection(panelState.selectedTab) }
        }
        if !panelState.reducesMotion {
            // Commit the starting surface after route/focus updates, before its
            // spring clock starts. Initial drawing must not consume the reveal.
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.contentView?.displayIfNeeded()
            CATransaction.flush()
            surfaceMotion.animate(opening: true, to: finalFrame.size)
            if panel.frame != finalFrame {
                animatePanel(to: finalFrame, duration: 0.36, curve: (0.22, 1, 0.36, 1))
            }
        }

        logger.debug("Panel presented on a \(Int(screen.frame.width), privacy: .public) by \(Int(screen.frame.height), privacy: .public) point screen")
        return true
    }

    func prepareForDismissal() -> Bool {
        guard !fileDragActive, fileShelfModel?.busy != true, fileShelfModel?.confirmingClear != true else { return false }
        guard settingsModel?.confirmingClear != true else { return false }
        if panelState.fileShelfPreview { return true }
        let suspending = yieldingFocus && panelState.canSuspendSettings
        guard suspending || settingsModel?.allowLeavingPrompt() != false,
              chatModel?.canLeaveChat() != false else { return false }
        guard chatModel?.confirmingDelete != true else { return false }
        chatModel?.cancelAuthorization()
        guard !clipboardViewModel.confirmingClear, !clipboardViewModel.isClearing else { return false }
        guard promptModel?.flushEdit() != false else { return false }
        if promptModel?.isEditorOpen == true, !panelState.modern { return promptModel?.closeEditor() ?? true }
        return true
    }

    func dismiss() {
        // Directory selection preserves the route, scroll position and expanded size.
        guard !suspendedForDirectorySelection, retraction == nil, prepareForDismissal() else { return }
        panel.toolMenu?.dismiss()
        let preservingEditor = panelState.fileShelfPreview
        suspendSettings(yieldingFocus && panelState.canSuspendSettings)
        modernFrameTarget = nil
        dragStart = nil
        pullStart = nil
        settingsModel?.recordingShortcut = false
        promptModel?.panelDismissed()
        focusEventGeneration &+= 1
        restoringSystemFocus = false
        frameAnimationTimer?.invalidate()
        frameAnimationTimer = nil
        panel.settleSurface()
        appearanceReveal?.removeFromSuperview()
        appearanceReveal = nil
        detailTransitionInProgress = false
        if panelState.modern && panel.isVisible && !panelState.reducesMotion {
            // Rendering a glass-backed NSHostingView to an NSBitmapImageRep
            // loses compositor-only layers. Keep the original surface alive
            // for the spring, but immediately release mouse and keyboard.
            let current = surfaceMotion.snapshot()
#if DEBUG
            debugCloseSurface = current.size
#endif
            retraction = StudioRetraction(preserveEditor: preservingEditor)
            activities.setRetracting(true)
            panel.ignoresMouseEvents = true
            panel.setAccessibilityHidden(true)
            panelState.setPresented(false)
            if panel.isKeyWindow { panel.resignKey() }
            surfaceMotion.prepare(from: current)
            surfaceMotion.attachShadow(panel.surfaceShadowView)
            if panelState.usesCamera {
                studioDrop.wake.beginFold(from: panel.frame) { [weak self] destination in
                    guard let self, retraction != nil else { return }
                    destination?.handoff?.headerHeight = panelState.capHeight
                    destination?.handoff?.landsOnMark = panelState.selectedTab == .inspiration && !panelState.isSettingsOpen
                    animateRetraction(to: destination)
                }
            }
            animateRetraction(to: nil)
        } else {
            if !panelState.modern { animateDismissalVisual() }
            panel.orderOut(nil)
            surfaceMotion.finish()
            panelState.setPresented(false)
            resetDismissedRoute(preservingEditor: preservingEditor)
        }
        logger.debug("Panel dismissed")
    }

    private func animateRetraction(to wake: StudioWake.Geometry?) {
        let landing = wake.map { PanelSurfaceMotion.Snapshot(size: $0.size, radius: $0.radius, contentOpacity: 0,
                                                              shoulder: $0.shoulder, unfold: 0, handoff: $0.handoff) }
        surfaceMotion.animate(opening: false, to: panel.frame.size, landing: landing) { [weak self] in
            self?.finishRetraction()
        }
    }

    private func finishRetraction(reopening: Bool = false) {
        guard let pending = retraction else { return }
        retraction = nil
        studioDrop.wake.finishFold(reopening: reopening)
        activities.setRetracting(false, reopening: reopening)
        if !reopening { panel.orderOut(nil) }
        surfaceMotion.finish()
        panel.ignoresMouseEvents = false
        panel.setAccessibilityHidden(false)
        resetDismissedRoute(preservingEditor: pending.preserveEditor)
    }

    private func suspendSettings(_ suspended: Bool) {
        credentialTimeout?.cancel()
        credentialTimeout = nil
        panelState.settingsSuspended = suspended
        guard suspended, panelState.protectingCredentials else { return }
        credentialTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(600)) } catch { return }
            self?.expireCredentialEntry()
        }
    }

    private func expireCredentialEntry() {
        guard !panelState.isPresented || isParked, panelState.settingsSuspended, panelState.protectingCredentials else { return }
        panelState.settingsSuspended = false
        settingsModel?.keyInputs.removeAll()
        if isParked { panelState.closeSettings() }
        else { resetDismissedRoute(preservingEditor: false) }
    }

    private func resetDismissedRoute(preservingEditor: Bool) {
        studioDrop.dismiss()
        // NSPanel.orderOut keeps the SwiftUI tree alive, including scroll
        // views, secure editors and their insertion points.
        guard !panelState.settingsSuspended else { return }
        if !preservingEditor {
            if panelState.modern && promptModel?.isEditorOpen == true { _ = promptModel?.closeEditor() }
            inspirationLibraryViewModel.resetForPanelDismissal()
            globalSearchViewModel.resetForPanelDismissal()
        }
        expansionChangesAnimated = false
        panelState.fileShelfPreview = false
        panelState.resetForPresentation()
        expansionChangesAnimated = true
    }

    func close() {
        suspendSettings(false)
        if retraction != nil { finishRetraction() }
        studioDrop.stop()
        expansionUpdateGeneration &+= 1
        panelState.setPresented(false)
        settingsModel?.recordingShortcut = false
        setShortcutRecording(false)
        focusEventGeneration &+= 1
        restoringSystemFocus = false
        frameAnimationTimer?.invalidate()
        frameAnimationTimer = nil
        surfaceMotion.finish()
        closingMotion?.finish(); closingMotion = nil
        closingVisual?.close()
        panel.delegate = nil
        panel.close()
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === panel, !panel.isKeyWindow { panel.toolMenu?.dismiss() }
        if panelState.showsKeyboardHints { panelState.showsKeyboardHints = false }
        if notification.object as? NSWindow === panel, !panel.isKeyWindow, settingsModel?.recordingShortcut == true {
            settingsModel?.recordingShortcut = false
            settingsModel?.feedback = "录制已取消：键盘焦点离开了萌生。若组合被系统接收，请重新录制其他组合，例如 ⌃⌥K。"
        }
        guard notification.object as? NSWindow === panel, panelState.isPresented, retraction == nil,
              panel.isVisible, !panel.isKeyWindow, systemInteractionDepth == 0, !fileDragActive,
              !restoringSystemFocus, settingsModel?.maintaining != true else { return }
#if DEBUG
        guard automaticDismissalEnabled else { return }
#endif
        let expected = focusEventGeneration
        DispatchQueue.main.async { [weak self] in
            // A queued resign is obsolete once focus returned or a system operation started.
            guard let self, focusEventGeneration == expected,
                  panel.isVisible, !panel.isKeyWindow, systemInteractionDepth == 0, !fileDragActive,
                  !restoringSystemFocus, settingsModel?.maintaining != true,
                  !(panelState.modern && (panelState.pinned || panelState.isParked)) else { return }
            self.yieldToAnotherApp()
        }
    }

    private func yieldToAnotherApp() {
        guard panelState.isPresented, retraction == nil else { return }
        yieldingFocus = true
        defer { yieldingFocus = false }
        // Keep a reachable entry on displays without a camera target. The
        // strip's explicit close action still hides the window completely.
        if parkFloatingWorkspace() { return }
        onRequestHide?()
    }

    func parkFloatingWorkspace() -> Bool {
        panelState.modern && panelState.anchor == .floating && (isParked || park(onFocusLoss: true))
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        focusEventGeneration &+= 1
        finishSystemFocusRestorationIfKey()
    }

    // A system service may transfer focus to its own application. Suppress
    // auto-hide while the picker is open, without reactivating Bloom when
    // the user has chosen a receiver.
    fileprivate func presentShare(_ text: String, from anchor: NSView) {
        guard panelState.modern, !isParked, panel.isVisible, anchor.window === panel,
              sharePicker == nil, systemInteractionDepth == 0 else { return }
        let picker = NSSharingServicePicker(items: [text])
        picker.delegate = self
        sharePicker = picker
        setSystemInteraction(true)
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    nonisolated func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        let finished = ObjectIdentifier(sharingServicePicker)
        DispatchQueue.main.async { [weak self] in
            guard let self, let picker = self.sharePicker, ObjectIdentifier(picker) == finished else { return }
            self.sharePicker = nil
            self.setSystemInteraction(false, restoreFocus: false)
            if !self.panel.isKeyWindow {
                self.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: self.panel))
            }
        }
    }

    func setSystemInteraction(_ active: Bool, restoreFocus: Bool = true) {
        guard active || systemInteractionDepth > 0 else { return }
        focusEventGeneration &+= 1
        systemInteractionDepth = max(0, systemInteractionDepth + (active ? 1 : -1))
        guard restoreFocus, systemInteractionDepth == 0, !suspendedForDirectorySelection, panel.isVisible else { return }
        restoringSystemFocus = true
        let expected = focusEventGeneration
        // Let the system dialog unwind first. Releasing the guard before making key
        // lets its delayed resign notification dismiss this nonactivating panel.
        DispatchQueue.main.async { [weak self] in
            guard let self, focusEventGeneration == expected, systemInteractionDepth == 0,
                  panel.isVisible, !suspendedForDirectorySelection else { return }
            if !panel.isKeyWindow { NSApp.activate(ignoringOtherApps: true) }
            panel.makeKeyAndOrderFront(nil)
            finishSystemFocusRestorationIfKey()
        }
    }

    private func finishSystemFocusRestorationIfKey() {
        guard restoringSystemFocus else { return }
        let expected = focusEventGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, focusEventGeneration == expected, systemInteractionDepth == 0,
                  panel.isVisible, panel.isKeyWindow else { return }
            restoringSystemFocus = false
        }
    }

    func setDirectorySelection(_ active: Bool) {
        guard active != suspendedForDirectorySelection else { return }
        suspendedForDirectorySelection = active
        if active {
            if retraction != nil { finishRetraction() }
            restoreAfterDirectorySelection = panel.isVisible
            frameAnimationTimer?.invalidate()
            frameAnimationTimer = nil
            surfaceMotion.finish()
            closingMotion?.finish(); closingMotion = nil
            closingVisual?.close()
            closingVisual = nil
            panel.orderOut(nil)
        } else if restoreAfterDirectorySelection {
            restoreAfterDirectorySelection = false
            // Do not call present(): it resets the current settings page and size.
            resizePanel(expanded: panelState.isExpanded, animated: false)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            panel.makeKey()
        }
    }

    private func makePanel() -> JotBloomPanel {
        let panel = JotBloomPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isStrip = { [weak self] in self?.isParked == true }
        panel.onPark = { [weak self] in self?.park() ?? false }
        panel.onSettingsKey = { [weak self] event in self?.handleSettingsKey(event) ?? false }
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // The system shadow adds a uniform bright rim. Draw our edge and shadow separately.
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.tabbingMode = .disallowed
        panel.animationBehavior = .none
        panel.delegate = self
        panel.acceptsMouseMovedEvents = true
        panel.onCommandHeld = { [weak self] held in
            guard let self, panelState.modern, panelState.showsKeyboardHints != held else { return }
            panelState.showsKeyboardHints = held
        }
        panel.onKeyboardInteraction = { [weak self] in self?.panelState.useKeyboardNavigation() }
        panel.onPointerInteraction = { [weak self] in self?.panelState.usePointerNavigation() }
        panel.appearance = NSAppearance(named: panelState.tone == .dark ? .darkAqua : .aqua)
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if panelState.fileShelfPreview { onRequestHide?(); return }
            if panelState.insertion != nil {
                panelState.finishInsertion()
                inspirationViewModel.requestInputFocus()
                return
            }
            if promptModel?.editingID != nil { promptModel?.cancelEdit(); return }
            if promptModel?.isEditorOpen == true, !panelState.isSettingsOpen {
                _ = promptModel?.returnFromDetail(); return
            }
            if panelState.isSettingsOpen {
                closeSettings()
            } else if isInspirationDetailVisible {
                returnFromInspirationDetail()
            } else if panelState.modern && panelState.selectedTab == .globalSearch && !globalSearchViewModel.query.isEmpty {
                globalSearchViewModel.query = ""
                globalSearchViewModel.requestInputFocus()
            } else if panelState.modern && panelState.selectedTab == .globalSearch, let origin = panelState.searchOrigin {
                requestSelectTab(origin)
            } else {
                onRequestHide?()
            }
        }
        panel.onSaveInspiration = { [weak self] in
            guard self?.panelState.insertion == nil else { return }
            self?.inspirationViewModel.save()
        }
        panelState.onDraftQuote = { [weak self] text in
            guard let self, panelState.modern, !panelState.draftCursor.composing else { return }
            requestSelectTab(.chat) { [weak self] in
                guard let self, let chatModel else { return }
                panelState.assistantRoute = .conversation
                if !chatModel.stageQuote(text) {
                    chatModel.feedback = "暂时无法引用，原文还在速记里。请稍后再试。"
                }
            }
        }
        panel.onDiscuss = { [weak self] in
            guard let self, panelState.insertion == nil else { return }
            if panelState.modern {
                guard inspirationViewModel.canSave else { return }
                let cursor = panelState.draftCursor
                if let quote = cursor.selectedText { panelState.onDraftQuote?(quote) }
                else if !cursor.hasSelection { panelState.onDraftQuote?(inspirationViewModel.text) }
            } else { inspirationViewModel.discuss() }
        }
        panel.isChatActive = { [weak self] in
            self?.panelState.selectedTab == .chat && self?.panelState.fileShelfPreview == false && self?.panelState.isSettingsOpen == false
        }
        panel.onNewChat = { [weak self] in self?.chatModel?.requestNew() }
        panel.onSaveChatSummary = { [weak self] in
            guard let chat = self?.chatModel else { return }
            if chat.summaryPreview { chat.saveSummary() } else { chat.summarize() }
        }
        panel.onSaveInspirationDetail = { [weak self] in
            self?.inspirationLibraryViewModel.commandSave()
        }
        panel.onExpand = { [weak self] in self?.panelState.expand() }
        panel.onCollapse = { [weak self] in
            guard self?.panelState.fileShelfPreview == true || self?.promptModel?.isEditorOpen != true else { return }
            self?.panelState.collapse()
        }
        panel.isClipboardActive = { [weak self] in
            (self?.panelState.selectedTab == .clipboard || (self?.panelState.selectedTab == .prompts && self?.promptModel?.editingID == nil && self?.promptModel?.isEditorOpen != true))
                && self?.panelState.fileShelfPreview == false && self?.panelState.isSettingsOpen == false && self?.clipboardViewModel.confirmingClear == false
        }
        panel.isInspirationActive = { [weak self] in
            self?.panelState.selectedTab == .inspiration
                && self?.panelState.fileShelfPreview == false && self?.panelState.isSettingsOpen == false && self?.clipboardViewModel.confirmingClear == false
        }
        panel.isInspirationLibraryListActive = { [weak self] in
            self?.panelState.selectedTab == .inspirationLibrary
                && self?.panelState.fileShelfPreview == false && self?.panelState.isSettingsOpen == false && self?.clipboardViewModel.confirmingClear == false
                && self?.isInspirationDetailVisible == false
        }
        panel.isInspirationLibraryDetailActive = { [weak self] in
            self?.isInspirationDetailVisible == true && self?.panelState.fileShelfPreview == false
        }
        panel.isGlobalSearchActive = { [weak self] in
            self?.panelState.selectedTab == .globalSearch
                && self?.panelState.fileShelfPreview == false && self?.panelState.isSettingsOpen == false && self?.clipboardViewModel.confirmingClear == false
                && self?.isInspirationDetailVisible == false
        }
        panel.onSelectInspiration = { [weak self] in
            self?.requestSelectTab(.inspiration)
        }
        panel.onSelectClipboard = { [weak self] in
            self?.requestSelectTab(.clipboard)
        }
        panel.onSelectInspirationLibrary = { [weak self] in
            self?.requestSelectTab(.inspirationLibrary)
        }
        panel.onSelectGlobalSearch = { [weak self] in
            self?.requestSelectTab(.globalSearch)
        }
        panel.onLauncher = { [weak self] in
            guard let self, panelState.modern else { return false }
            openLauncher()
            return true
        }
        panelState.onLaunch = { [weak self] destination in
            guard let self, panelState.selectedTab == .globalSearch, !isInspirationDetailVisible,
                  !panelState.isSettingsOpen, !panelState.fileShelfPreview else { return }
            switch destination.target {
            case let .tool(slot):
                if let tab = PanelTab(rawValue: slot.rawValue) { requestSelectTab(tab) }
            case .mirror:
                requestSelectTab(.mirror)
            case .tasks:
                openAssistantTasks()
            case let .settings(section):
                openSettings()
                if panelState.isSettingsOpen { panelState.settingsSection = section }
            }
        }
        panel.onSettings = { [weak self] in self?.toggleSettings() }
        panel.onSelectSlot = { [weak self] index in
            guard let self, panelState.preferences.order.indices.contains(index),
                  let tab = PanelTab(rawValue: panelState.preferences.order[index].rawValue) else { return false }
            requestSelectTab(tab)
            return true
        }
        panel.onMoveClipboardSelection = { [weak self] offset in
            if self?.panelState.selectedTab == .prompts { self?.promptModel?.moveGridSelection(rows: offset); return }
            self?.clipboardViewModel.moveGridSelection(rows: offset)
            self?.clipboardViewModel.requestListFocus()
        }
        panel.onMoveClipboardHorizontalSelection = { [weak self] offset in
            if self?.panelState.selectedTab == .prompts { self?.promptModel?.moveSelection(by: offset); return }
            self?.clipboardViewModel.moveSelection(by: offset)
            self?.clipboardViewModel.requestListFocus()
        }
        panel.onActivateClipboardSelection = { [weak self] in
            if self?.panelState.selectedTab == .prompts { self?.promptModel?.openSelected(); return }
            self?.clipboardViewModel.copySelected(collapseAfterCopy: true)
        }
        panel.onCopyClipboardSelection = { [weak self] in
            if self?.panelState.selectedTab == .prompts { self?.promptModel?.copySelected(collapse: false); return }
            self?.clipboardViewModel.copySelected(collapseAfterCopy: false)
        }
        panel.onDeleteClipboardSelection = { [weak self] in
            if self?.panelState.selectedTab == .prompts { self?.promptModel?.deleteSelected(); return }
            self?.clipboardViewModel.deleteSelected()
        }
        panel.onUndoClipboardDeletion = { [weak self] in
            if self?.panelState.selectedTab == .prompts { self?.promptModel?.undoDeletion(); return }
            self?.clipboardViewModel.undoDeletion()
        }
        panel.onMoveInspirationSelection = { [weak self] offset in
            self?.inspirationLibraryViewModel.moveSelection(by: offset)
            self?.inspirationLibraryViewModel.requestListFocus()
        }
        panel.onOpenInspirationSelection = { [weak self] in
            self?.openSelectedLibraryInspiration()
        }
        panel.onDeleteInspirationSelection = { [weak self] in
            self?.inspirationLibraryViewModel.deleteSelected()
        }
        panel.onUndoInspirationDeletion = { [weak self] in
            self?.inspirationLibraryViewModel.undoDeletion()
        }
        panel.onMoveSearchSelection = { [weak self] offset in
            guard let self else { return }
            let destinations = searchDestinations
            if !destinations.isEmpty {
                panelState.moveLauncher(offset, count: destinations.count)
            } else { globalSearchViewModel.moveSelection(by: offset) }
        }
        panel.onActivateSearchSelection = { [weak self] in
            guard let self else { return }
            let destinations = searchDestinations
            if destinations.indices.contains(panelState.launchIndex) {
                panelState.onLaunch?(destinations[panelState.launchIndex])
            } else { globalSearchViewModel.activateSelected() }
        }
        panel.onCopySearchSelection = { [weak self] in
            self?.globalSearchViewModel.copySelectedWithoutCollapsing() ?? false
        }
        panel.onQuit = { NSApp.terminate(nil) }

        let materialView = PanelMaterialView(frame: .zero)
        materialView.studioDrop = studioDrop
        materialView.reservedCamera = { [weak self] in
            guard let self, panelState.usesCamera else { return 0 }
            return panelState.notchWidth
        }
        materialView.headerHeight = { [weak self] in
            guard let self, panelState.modern, panelState.isPresented else { return 0 }
            return panelState.isParked ? panelState.stripSize.height : panelState.capHeight
        }

        let hostingView = NSHostingView(
            rootView: PanelRootView(
                panelState: panelState,
                inspirationViewModel: inspirationViewModel,
                clipboardViewModel: clipboardViewModel,
                inspirationLibraryViewModel: inspirationLibraryViewModel,
                globalSearchViewModel: globalSearchViewModel,
                onSelectTab: { [weak self] tab in
                    self?.requestSelectTab(tab)
                },
                onOpenLibraryInspiration: { [weak self] identifier in
                    self?.openInspirationFromLibrary(identifier: identifier)
                },
                onReturnFromInspirationDetail: { [weak self] in
                    self?.returnFromInspirationDetail()
                },
                onSettings: { [weak self] in self?.toggleSettings() },
                onCloseSettings: { [weak self] in self?.closeSettings() },
                dataDirectory: dataDirectory,
                onExternalLinkOpened: { [weak self] in self?.yieldToAnotherApp() },
                settingsModel: settingsModel,
                promptModel: promptModel,
                chatModel: chatModel,
                assistantModel: assistantModel,
                onHandInspiration: { [weak self] item in
                    // Leaving a detail can wait for an asynchronous save. Attach
                    // only after that transition succeeds, using the saved title.
                    self?.requestSelectTab(.chat) { [weak self] in
                        guard let self else { return }
                        panelState.assistantRoute = .conversation
                        let saved = inspirationLibraryViewModel.detailInspiration
                        let title = saved?.id == item.id ? saved?.title ?? item.title : item.title
                        chatModel?.addAttachments([.init(kind: .inspiration, reference: String(item.id), title: title)])
                        chatModel?.focus()
                    }
                },
                onCopyNote: { [weak self] in self?.onCopyNote($0) ?? false },
                fileShelfModel: fileShelfModel,
                fileShelfDrag: fileShelfDrag,
                onChatCopy: { [weak self] in self?.onChatCopy($0) ?? false }
            )
        )
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        // SwiftUI's outgoing 700pt settings layout must not impose a stale window minimum.
        hostingView.sizingOptions = []
        materialView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: materialView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: materialView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: materialView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: materialView.bottomAnchor)
        ])

        panel.contentView = PanelCanvas(materialView)
        return panel
    }

    private func setShortcutRecording(_ active: Bool) {
        if let shortcutEventMonitor {
            NSEvent.removeMonitor(shortcutEventMonitor)
            self.shortcutEventMonitor = nil
        }
        guard active else { return }
        // An explicit recording action must own keyboard focus, even in a nonactivating panel.
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel)
        shortcutEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.panel.isKeyWindow, self.panelState.isSettingsOpen,
                  self.settingsModel?.recordingShortcut == true,
                  event.window == nil || event.window === self.panel else { return event }
            // Capture before the SwiftUI responder or application menu consumes the combination.
            return self.handleSettingsKey(event) ? nil : event
        }
    }

    private func handleSettingsKey(_ event: NSEvent) -> Bool {
        if fileDragActive, event.keyCode == UInt16(kVK_Escape) { fileShelfDrag?.cancel(); return true }
        if fileShelfModel?.confirmingClear == true {
            if event.keyCode == UInt16(kVK_Escape) { fileShelfModel?.confirmingClear = false; return true }
            return ![UInt16(kVK_Tab), UInt16(kVK_Return), UInt16(kVK_Space)].contains(event.keyCode)
        }
        if panelState.fileShelfPreview || (!panelState.isSettingsOpen && panelState.selectedTab == .fileShelf) {
            if panelState.modern, let shelf = fileShelfModel, shelf.inspection != nil {
                if event.keyCode == UInt16(kVK_Escape) || event.keyCode == UInt16(kVK_Space) {
                    if !event.isARepeat { shelf.endInspection() }
                    return true
                }
                if event.keyCode == UInt16(kVK_LeftArrow) || event.keyCode == UInt16(kVK_RightArrow) {
                    shelf.stepInspection(forward: event.keyCode == UInt16(kVK_RightArrow))
                    return true
                }
                // The collection remains mounted under Quick Look. Don't send
                // destructive or open commands to the invisible selection.
                if [kVK_Delete, kVK_ForwardDelete, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) { return true }
                return false
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "a" { fileShelfModel?.selectAll(); return true }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "z" { Task { await fileShelfModel?.undo() }; return true }
            if event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete) { Task { await fileShelfModel?.removeSelection() }; return true }
        }
        if chatModel?.confirmingDelete == true {
            if event.keyCode == UInt16(kVK_Escape) { chatModel?.confirmingDelete = false; return true }
            return event.keyCode != UInt16(kVK_Tab) && event.keyCode != UInt16(kVK_Return) && event.keyCode != UInt16(kVK_Space)
        }
        if clipboardViewModel.confirmingClear || clipboardViewModel.isClearing {
            if event.keyCode == UInt16(kVK_Escape), !clipboardViewModel.isClearing { clipboardViewModel.confirmingClear = false; return true }
            // Let Tab/Return activate the dialog's own Buttons, never list commands.
            if event.keyCode == UInt16(kVK_Tab) || event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_Space) { return false }
            return true
        }
        guard let settingsModel else { return false }
        if settingsModel.maintaining { return true }
        guard settingsModel.recordingShortcut,
              event.type == .keyDown || event.type == .flagsChanged else { return false }
        if event.keyCode == UInt16(kVK_Escape) { settingsModel.recordingShortcut = false; return true }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        var carbon: UInt32 = 0
        var label = ""
        if flags.contains(.control) { carbon |= UInt32(controlKey); label += "⌃" }
        if flags.contains(.option) { carbon |= UInt32(optionKey); label += "⌥" }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey); label += "⇧" }
        if flags.contains(.command) { carbon |= UInt32(cmdKey); label += "⌘" }
        if event.type == .flagsChanged {
            settingsModel.shortcutPreview = label.isEmpty ? "请按下组合键…" : label + "…"
            return true
        }
        if event.isARepeat { return true }
        let specialNames: [UInt16: String] = [49: "Space", 36: "Return", 48: "Tab", 51: "Delete",
            123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "PageUp", 121: "PageDown",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"]
        let name = specialNames[event.keyCode] ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? "Key \(event.keyCode)"
        settingsModel.shortcutPreview = label + name
        settingsModel.setShortcut(Shortcut(keyCode: UInt32(event.keyCode), modifiers: carbon, label: label + name))
        return true
    }

    var isParked: Bool { panelState.modern && panelState.isParked && !panelState.fileShelfPreview }

    @discardableResult
    private func park(onFocusLoss: Bool = false) -> Bool {
        // Nested editors have no manual parking control. Keep them mounted
        // when the user switches apps on a camera-free display.
        let floating = onFocusLoss && panelState.anchor == .floating && !panelState.fileShelfPreview &&
            !panelState.showingIntro && settingsModel?.maintaining != true && settingsModel?.confirmingClear != true
        guard panelState.isPresented, panelState.canPark || floating, !panelState.isParked,
              !fileDragActive, systemInteractionDepth == 0, !detailTransitionInProgress,
              !clipboardViewModel.confirmingClear, !clipboardViewModel.isClearing,
              fileShelfModel?.busy != true, fileShelfModel?.confirmingClear != true,
              chatModel?.confirmingDelete != true, chatModel?.authorizing != true,
              (panel.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              promptModel?.flushEdit() != false else { return false }
        if panelState.isSettingsOpen {
            if panelState.canSuspendSettings { suspendSettings(true) }
            else {
                guard settingsModel?.allowLeavingPrompt() != false else { return false }
                panelState.closeSettings()
            }
        }
        panel.toolMenu?.dismiss()
        if panelState.insertion != nil { panelState.insertion = nil }
        panelState.putMirrorAway()
        panelState.isParked = true
        startStripMotion()
        panelState.showsKeyboardHints = false
        panel.makeFirstResponder(nil)
        if panel.isKeyWindow { panel.resignKey() }
        return true
    }

    // Subscribe to the display in this input event. Resigning a TextKit
    // editor and processing the resulting updates can otherwise cost several
    // refreshes before the first movement. queueLayout coalesces to this target.
    private func startStripMotion() {
        guard panelState.modern, panelState.isPresented, expansionChangesAnimated,
              !suspendedForDirectorySelection, pullStart == nil, !needsRestyle else { return }
        resizePanel(expanded: panelState.isExpanded, animated: true)
    }

    private func restoreWorkspace() {
        guard isParked else { return }
        if let onRequestResume { onRequestResume() } else { resumeFromStrip() }
    }

    func resumeFromStrip() {
        guard isParked else { return }
        suspendSettings(false)
        panelState.isParked = false
        startStripMotion()
        if panel.isVisible { panel.makeKey() }
        guard !panelState.isSettingsOpen else { return }
        // Restore focus without resetting search scopes, assistant routes or scroll positions.
        switch panelState.selectedTab {
        case .inspiration: inspirationViewModel.requestInputFocus()
        case .inspirationLibrary: inspirationLibraryViewModel.requestListFocus()
        case .globalSearch: globalSearchViewModel.requestInputFocus()
        case .clipboard: clipboardViewModel.requestListFocus()
        case .prompts: promptModel?.requestFocus()
        case .chat: chatModel?.focus()
        case .mirror, .fileShelf: break
        }
    }

    private var searchDestinations: [PanelDestination] {
        guard panelState.modern, globalSearchViewModel.scope == .all,
              globalSearchViewModel.snapshot.isEmpty else { return [] }
        return PanelDestination.matching(globalSearchViewModel.query, order: panelState.preferences.order)
    }

    func openLauncher() {
        requestSelectTab(.globalSearch)
        if panelState.selectedTab == .globalSearch && !panelState.isSettingsOpen && !isInspirationDetailVisible {
            globalSearchViewModel.query = ""
            panelState.launchIndex = 0
            globalSearchViewModel.requestInputFocus()
        }
    }

#if JOTBLOOM_LAB
    func refreshLabScreen() {
        guard let screen = NSScreen.screens.first else { return }
        // Use the same restyle path as moving to another display. Keep the
        // current page, draft, reading size and parked state intact.
        studioDrop.wake.hide(immediately: true)
        studioDrop.dismiss()
        if panelState.preferences.placement != .automatic { panelState.preferences.placement = .automatic }
        displayID = ScreenLocator.identifier(for: screen)
        currentMetrics = ScreenLocator.metrics(for: screen)
        if panelState.isPresented { queueLayout(restyle: true) }
        else { onLayoutChange?() }
    }
#endif

#if JOTBLOOM_LAB || (DEBUG && JOTBLOOM_LOCAL_DEVELOPMENT)
    func chooseLabTab(_ tab: PanelTab, parkAfter: Bool) {
        activities.closeInbox()
        requestSelectTab(tab)
        if parkAfter {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 450_000_000)
                if self?.panelState.selectedTab == tab { _ = self?.park() }
            }
        }
    }
#endif

    func openShelfFromActivity() -> Bool {
        activities.closeInbox()
        requestSelectTab(.fileShelf) { [weak self] in self?.fileShelfModel?.resetFilters() }
        return panelState.selectedTab == .fileShelf
    }

    func reviewRecording(_ clip: MirrorLibrary.Clip) -> Bool {
        activities.closeInbox()
        requestSelectTab(.mirror) { [weak self] in
            self?.mirror.showHistory()
            self?.mirror.play(clip)
        }
        return panelState.selectedTab == .mirror
    }

    func showRecentActivity() {
        if isParked { restoreWorkspace() }
        guard panelState.modern, !fileDragActive, !panelState.fileShelfPreview, panelState.selectedTab != .mirror,
              panel.makeFirstResponder(nil) else { return }
        activities.showInbox()
    }

    @discardableResult
    func openAssistantTasks() -> Bool {
        guard showChat() else { return false }
        panelState.assistantRoute = .tasks
        return true
    }
    @discardableResult
    func openAssistantTask(_ id: String) -> Bool {
        guard showChat() else { return false }
        panelState.openAssistantTask(id: id)
        return true
    }
    func showChat() -> Bool {
        requestSelectTab(.chat)
        let selected = panelState.selectedTab == .chat && !panelState.isSettingsOpen
        if selected { panelState.assistantRoute = .conversation }
        return selected
    }

    private func requestSelectTab(_ tab: PanelTab, onArrival: (() -> Void)? = nil) {
        if isParked { restoreWorkspace() }
        guard !fileDragActive, fileShelfModel?.busy != true, fileShelfModel?.confirmingClear != true else { return }
        if panelState.fileShelfPreview && tab == panelState.selectedTab {
            panelState.fileShelfPreview = false
            onArrival?()
            return
        }
        guard settingsModel?.allowLeavingPrompt() != false, chatModel?.canLeaveChat() != false else { return }
        guard chatModel?.confirmingDelete != true else { return }
        if tab != panelState.selectedTab { chatModel?.cancelAuthorization() }
        guard !clipboardViewModel.confirmingClear, !clipboardViewModel.isClearing else { return }
        guard promptModel?.flushEdit() != false else { return }
        if tab != .prompts, promptModel?.isEditorOpen == true { _ = promptModel?.closeEditor() }
        if panelState.selectedTab == .prompts, tab != .prompts { promptModel?.panelDismissed() }
        guard settingsModel?.maintaining != true else { return }
        guard !detailTransitionInProgress else { return }
        panelState.fileShelfPreview = false
        if panelState.isSettingsOpen { panelState.closeSettings() }

        if isInspirationDetailVisible {
            if panelState.selectedTab == tab {
                if panelState.modern || tab == .globalSearch {
                    returnFromInspirationDetail(onArrival: onArrival)
                } else {
                    inspirationLibraryViewModel.activate()
                }
                return
            }
            detailTransitionInProgress = true
            inspirationLibraryViewModel.flushBeforeTabChange {
                [weak self] succeeded in
                guard let self else { return }
                detailTransitionInProgress = false
                guard succeeded, panelState.isPresented else { return }
                completeTabSelection(tab)
                onArrival?()
            }
            return
        }

        if panelState.selectedTab == tab {
            switch tab {
            case .mirror: break
            case .fileShelf: Task { await fileShelfModel?.refresh() }
            case .inspiration:
                inspirationViewModel.requestInputFocus()
            case .clipboard:
                clipboardViewModel.requestListFocus()
            case .prompts:
                if panelState.modern, promptModel?.isEditorOpen == true {
                    guard promptModel?.closeEditor() != false else { return }
                }
                promptModel?.activate()
            case .chat:
                if panelState.modern { panelState.assistantRoute = .conversation }
                else { panelState.expand() }
                chatModel?.focus()
            case .inspirationLibrary:
                activateInspirationLibraryForCurrentRoute()
            case .globalSearch:
                if !panelState.modern { panelState.expand() }
                globalSearchViewModel.activate()
            }
            onArrival?()
            return
        }
        completeTabSelection(tab)
        onArrival?()
    }

    private func completeTabSelection(_ tab: PanelTab) {
        panelState.select(tab)
        switch tab {
        case .mirror: break
        case .fileShelf: Task { await fileShelfModel?.refresh() }
        case .inspiration:
            inspirationViewModel.refreshRecentInspirations()
            inspirationViewModel.requestInputFocus()
        case .clipboard:
            clipboardViewModel.requestListFocus()
        case .prompts:
            promptModel?.activate()
        case .chat:
            chatModel?.focus()
        case .inspirationLibrary:
            activateInspirationLibraryForCurrentRoute()
        case .globalSearch:
            if inspirationLibraryViewModel.screen == .detail,
               isGlobalSearchDetail {
                inspirationLibraryViewModel.activate()
            } else {
                globalSearchViewModel.activate()
            }
        }
    }

    private func openSelectedLibraryInspiration() {
        guard let identifier = inspirationLibraryViewModel.selectedID else { return }
        openInspirationFromLibrary(identifier: identifier)
    }

    private func activateInspirationLibraryForCurrentRoute() {
        if inspirationLibraryViewModel.screen == .detail,
           isGlobalSearchDetail {
            inspirationLibraryViewModel.activateListPreservingDetail()
        } else {
            inspirationLibraryViewModel.activate()
        }
    }

    private func openInspirationFromLibrary(identifier: Int64) {
        guard !detailTransitionInProgress else { return }
        if inspirationLibraryViewModel.screen == .detail {
            detailTransitionInProgress = true
            inspirationLibraryViewModel.returnToList { [weak self] succeeded in
                guard let self else { return }
                detailTransitionInProgress = false
                guard succeeded else { return }
                panelState.finishInspirationDetail()
                openInspirationFromLibrary(identifier: identifier)
            }
            return
        }
        panelState.beginInspirationDetail(from: .inspirationLibrary)
        // Recents may be outside the current filter or still loading. Use
        // direct-ID lookup as in search, retaining the library origin.
        if !inspirationLibraryViewModel.open(identifier: identifier),
           !(panelState.modern && inspirationLibraryViewModel.openFromSearch(identifier: identifier)) {
            panelState.finishInspirationDetail()
        }
    }

    private func openInspirationFromSearch(identifier: Int64) {
        guard panelState.selectedTab == .globalSearch,
              !detailTransitionInProgress else {
            return
        }
        if inspirationLibraryViewModel.screen == .detail {
            detailTransitionInProgress = true
            inspirationLibraryViewModel.returnToList { [weak self] succeeded in
                guard let self else { return }
                detailTransitionInProgress = false
                guard succeeded else { return }
                panelState.finishInspirationDetail()
                openInspirationFromSearch(identifier: identifier)
            }
            return
        }
        guard panelState.inspirationDetailOrigin == nil else { return }
        let resultID = SearchResultID(
            source: .inspiration,
            recordID: identifier
        )
        panelState.beginInspirationDetail(
            from: .globalSearch(
                resultID: resultID,
                queryRevision: globalSearchViewModel.queryRevision
            )
        )
        if !inspirationLibraryViewModel.openFromSearch(identifier: identifier) {
            panelState.finishInspirationDetail()
        }
    }

    private func returnFromInspirationDetail(onArrival: (() -> Void)? = nil) {
        guard let origin = panelState.inspirationDetailOrigin,
              isInspirationDetailVisible,
              !detailTransitionInProgress else {
            return
        }
        detailTransitionInProgress = true
        inspirationLibraryViewModel.returnToList { [weak self] succeeded in
            guard let self else { return }
            detailTransitionInProgress = false
            guard succeeded else { return }
            panelState.finishInspirationDetail()
            switch origin {
            case .inspirationLibrary:
                inspirationLibraryViewModel.requestListFocus()
            case let .globalSearch(resultID, _):
                globalSearchViewModel.refresh(preferredID: resultID)
                globalSearchViewModel.requestInputFocus()
            }
            if panelState.isPresented { onArrival?() }
        }
    }

    private func handleInspirationDetailLoadFailure(
        identifier: Int64,
        message: String
    ) {
        guard let origin = panelState.inspirationDetailOrigin else { return }
        panelState.finishInspirationDetail()
        detailTransitionInProgress = false
        switch origin {
        case .inspirationLibrary:
            inspirationLibraryViewModel.requestListFocus()
        case let .globalSearch(resultID, _):
            guard resultID.recordID == identifier else { return }
            globalSearchViewModel.reportInspirationOpenFailure(message: message)
            globalSearchViewModel.requestInputFocus()
        }
    }

    private var isGlobalSearchDetail: Bool {
        if case .globalSearch = panelState.inspirationDetailOrigin {
            return true
        }
        return false
    }

    private var isInspirationDetailVisible: Bool {
        guard !panelState.isSettingsOpen, inspirationLibraryViewModel.screen == .detail else { return false }
        switch panelState.inspirationDetailOrigin {
        case .inspirationLibrary:
            return panelState.selectedTab == .inspirationLibrary
        case .globalSearch:
            return panelState.selectedTab == .globalSearch
        case .none:
            return false
        }
    }

    /// Coalesce changes from a single selection (route, expansion, detail,
    /// settings) after @Published has finished assigning all of them.
    private func observePanelLayout() {
        settingsModel?.$showingOnboarding.removeDuplicates().sink { [weak self] intro in
            self?.panelState.showingIntro = intro
        }.store(in: &cancellables)
        panelState.$isParked.combineLatest(panelState.$fileShelfPreview)
            .map { $0 && !$1 }.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.onStripChange?() }
            .store(in: &cancellables)
        panelState.onPull = { [weak self] delta, finished in self?.followPull(delta, finished: finished) }
        panelState.onPark = { [weak self] in self?.park() }
        panelState.onRestore = { [weak self] in self?.restoreWorkspace() }
        panelState.onDragWindow = { [weak self] in self?.moveFloatingPanel($0) }
        panelState.onOpenTasks = { [weak self] in _ = self?.openAssistantTasks() }
        panelState.onDismissPanel = { [weak self] in self?.onRequestHide?() }
        Publishers.MergeMany([
            panelState.$isParked.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            panelState.$fileShelfPreview.removeDuplicates().map { _ in () }.eraseToAnyPublisher()
        ]).sink { [weak self] in
            guard let self, panelState.modern else { return }
            queueLayout()
        }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, panelState.isPresented,
                      let screen = NSScreen.screens.first(where: { ScreenLocator.identifier(for: $0) == self.displayID })
                        ?? ScreenLocator.screenUnderMouse() else { return }
                displayID = ScreenLocator.identifier(for: screen)
                currentMetrics = ScreenLocator.metrics(for: screen)
                queueLayout(restyle: true)
            }.store(in: &cancellables)
    }

    private func queueLayout(restyle: Bool = false) {
        needsRestyle = needsRestyle || restyle
        guard !layoutQueued, (panelState.isPresented && expansionChangesAnimated) || restyle else { return }
        layoutQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            layoutQueued = false
            let change = needsRestyle
            needsRestyle = false
            if change { onLayoutChange?() }
            guard let metrics = currentMetrics, panelState.isPresented, !suspendedForDirectorySelection else { return }
            if change {
                panel.toolMenu?.dismiss()
                pullStart = nil
                studioDrop.dismiss()
                panelState.update(metrics: metrics)
                if !panelState.modern { panelState.pinned = false }
                dragStart = nil
                surfaceMotion.finish()
                configureSurface(metrics)
                modernFrameTarget = nil
            }
            let target = targetFrame(metrics, expanded: panelState.isExpanded)
            if !change, pullStart != nil || modernFrameTarget == target { return }
            resizePanel(expanded: panelState.isExpanded, animated: !change)
        }
    }

    private func layout(_ metrics: ScreenMetrics, expanded: Bool) -> PanelLayout {
        let center = displayID.flatMap { floatingPositions[$0]?.topCenter(in: metrics.frame) }
        return panelState.layout(for: metrics, expanded: expanded, topCenter: center)
    }

    private func targetFrame(_ metrics: ScreenMetrics, expanded: Bool) -> CGRect {
        panelState.modern ? layout(metrics, expanded: expanded).frame
            : PanelGeometry.panelFrame(for: metrics, expanded: expanded)
    }

    private func configureSurface(_ metrics: ScreenMetrics) {
        let layout = layout(metrics, expanded: panelState.isExpanded)
        panelState.updateLayout(layout)
        let style: PanelOutline.Style
        if panelState.modern {
            switch layout.anchor {
            case .notch: style = .attached
            case .island: style = .island
            case .floating: style = .floating
            }
            panelState.prepareStrip(PanelLayout(metrics: metrics, placement: panelState.preferences.placement,
                                               scene: .toolStrip, expanded: panelState.isExpanded).frame.size)
            surfaceMotion.collapsedSize = layout.originSize
        } else {
            style = .classic
            surfaceMotion.collapsedSize = CGSize(width: PanelGeometry.notchWidth(for: metrics),
                                                  height: PanelGeometry.notchHeight(for: metrics))
        }
        surfaceMotion.wrapsIsland = style == .island && panelState.usesCamera
        panel.outlineStyle = style
    }

    /// While held, the bottom edge follows the mouse. Route, focus and
    /// persistence only change on release, including a cancelled gesture.
    private func followPull(_ delta: CGSize, finished: Bool) {
        guard panelState.modern, panelState.isPresented, let metrics = currentMetrics,
              !panelState.fileShelfPreview, !fileDragActive, !suspendedForDirectorySelection,
              systemInteractionDepth == 0, !clipboardViewModel.confirmingClear, fileShelfModel?.confirmingClear != true else {
            if pullStart != nil { pullStart = nil; queueLayout() }
            return
        }

        if finished {
            pullStart = nil
            panelState.finishPull(delta)
            // Route changes are coalesced, including the spring back to the
            // exact starting size if no threshold was crossed.
            queueLayout()
            return
        }
        guard !panelState.reducesMotion else { return }
        let expanded = panelState.isExpanded
        let parked = isParked
        if pullStart == nil {
            guard abs(delta.height) > 2, abs(delta.height) > abs(delta.width) else { return }
            frameAnimationTimer?.invalidate()
            frameAnimationTimer = nil
            if surfaceMotion.isAnimating { surfaceMotion.finish() }
            pullStart = panel.visibleSurface
            alignedPull = nil
            modernFrameTarget = nil
        }
        // One detent per crossing. Small shakes on the threshold are not
        // new gestures and a cancelled drag never changes a route.
        if abs(delta.height) < 12 { alignedPull = nil }
        if let action = panelState.pullAction(delta), action != alignedPull {
            alignedPull = action
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        guard let initial = pullStart else { return }
        let up = delta.height < 0
        let folding = parked || (up && !expanded && panelState.canPark)
        let center = displayID.flatMap { floatingPositions[$0]?.topCenter(in: metrics.frame) }
        let target: CGRect
        if parked || (up && expanded) || (!up && !expanded) {
            target = PanelLayout(metrics: metrics, placement: panelState.preferences.placement,
                                 scene: .collection, expanded: parked ? expanded : !up, floatingTopCenter: center).frame
        } else if folding {
            target = PanelLayout(metrics: metrics, placement: panelState.preferences.placement,
                                 scene: .toolStrip, expanded: false, floatingTopCenter: center).frame
        } else { target = initial }
        if panelState.animatingStrip != folding { panelState.animatingStrip = folding }
        applyStudioFrame(PanelResize.drag(from: initial, to: target, delta: delta.height, strip: folding), toward: target)
    }

    private func applyStudioFrame(_ frame: CGRect, toward target: CGRect) {
        guard frame != panel.visibleSurface else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if surfaceMotion.isAnimating {
            // A reversal of a dismissal already owns a live contour.
            panel.setFrame(frame, display: false)
        } else {
            panel.layoutSurface(frame, toward: target)
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    private func moveFloatingPanel(_ delta: CGSize?) {
        guard panelState.modern, panelState.anchor == .floating, let metrics = currentMetrics,
              let displayID, panelState.isPresented else { return }
        // Deltas use screen coordinates. Resizing after a drag preserves the
        // preferred anchor, even when a tall view temporarily needs clamping.
        if let delta {
            if dragStart == nil {
                frameAnimationTimer?.invalidate()
                frameAnimationTimer = nil
                surfaceMotion.finish()
                dragStart = CGPoint(x: panel.visibleSurface.midX, y: panel.visibleSurface.maxY)
            }
            let origin = dragStart ?? .zero
            let current = layout(metrics, expanded: panelState.isExpanded)
            let position = PanelLayout.clamped(size: current.frame.size,
                topCenter: CGPoint(x: origin.x + delta.width, y: origin.y + delta.height),
                in: current.allowedFrame)
            floatingPositions[displayID] = FloatingPanelPosition(panel: position, display: metrics.frame)
            modernFrameTarget = position
            panel.setFrame(position, display: true)
        } else if dragStart == nil {
            floatingPositions.removeValue(forKey: displayID)
            resizePanel(expanded: panelState.isExpanded, animated: true)
            if isParked { onStripChange?() }
        } else {
            dragStart = nil
            if isParked { onStripChange?() }
        }
    }

    private var usesLibraryResize: Bool {
        panelState.fileShelfPreview || (!panelState.isSettingsOpen && !isInspirationDetailVisible &&
            (panelState.selectedTab == .clipboard || panelState.selectedTab == .inspirationLibrary ||
             panelState.selectedTab == .fileShelf || (panelState.selectedTab == .prompts && promptModel?.isEditorOpen != true)))
    }

    @discardableResult
    private func prepareLibraryResize(expanded: Bool, wasExpanded: Bool) -> Bool {
        guard !panelState.modern, usesLibraryResize, panelState.isPresented, !panelState.reducesMotion,
              let metrics = currentMetrics else { return false }
        let frame = PanelGeometry.panelFrame(for: metrics, expanded: expanded)
        let isShelf = panelState.fileShelfPreview || panelState.selectedTab == .fileShelf
        let inset = panelState.notchHeight + (isShelf ? 80 : 46)
        frameAnimationTimer?.invalidate(); frameAnimationTimer = nil
        panelState.libraryResize = LibraryLayoutTransition(
            fromSize: .init(width: panel.frame.width - 24, height: panel.frame.height - inset),
            toSize: .init(width: frame.width - 24, height: frame.height - inset),
            wasExpanded: wasExpanded, expanded: expanded, previous: panelState.libraryResize)
        return true
    }

    private func resizePanel(expanded: Bool, animated: Bool, wasExpanded: Bool? = nil, transitionPrepared: Bool = false) {
        guard let metrics = currentMetrics else { return }
        let frame = targetFrame(metrics, expanded: expanded)
        let folding = panelState.modern && (isParked || panelState.animatingStrip ||
            (panelState.stripSize != .zero && panel.visibleSurface.height <= panelState.stripSize.height + 1))
        modernFrameTarget = panelState.modern ? frame : nil
        panelState.setViewport(frame.size)
        frameAnimationTimer?.invalidate()
        frameAnimationTimer = nil

        guard animated, panel.isVisible, !panelState.reducesMotion else {
            if panelState.animatingStrip { panelState.animatingStrip = false }
            panelState.libraryResize = nil
            surfaceMotion.finish()
            panel.setFrame(frame, display: true)
            panel.alphaValue = 1
            return
        }

        if panelState.modern {
            // Do not let a presentation spring and a frame animation fight
            // over the mask, e.g. a quick click on minus while opening.
            if surfaceMotion.isAnimating { surfaceMotion.finish() }
            if panelState.libraryResize != nil { panelState.libraryResize = nil }
            guard panel.visibleSurface != frame else {
                panel.settleSurface()
                if panelState.animatingStrip { panelState.animatingStrip = false }
                return
            }
            if panelState.animatingStrip != folding { panelState.animatingStrip = folding }
            if folding {
                animatePanel(to: frame, duration: isParked ? 0.265 : 0.29,
                             curve: isParked ? (0.32, 0.31, 0.29, 1) : (0.28, 0.30, 0.33, 1))
            } else {
                animatePanel(to: frame, duration: 0.265, curve: (0.25, 0.31, 0.27, 1))
            }
            return
        }
        if surfaceMotion.isAnimating { surfaceMotion.animate(opening: true, to: frame.size) }
        let isLibrary = usesLibraryResize
        if isLibrary {
            if !transitionPrepared { prepareLibraryResize(expanded: expanded, wasExpanded: wasExpanded ?? panelState.isExpanded) }
        } else { panelState.libraryResize = nil }
        animatePanel(to: frame, duration: isLibrary ? 0.40 : 0.36, curve: isLibrary ? (0.30, 0.05, 0.25, 1) : (0.22, 1, 0.36, 1))
    }

    /// Interruptible frame interpolation. NSWindow.animator can finish an obsolete frame
    /// after a hide/show; this single owner always starts from the current visual frame.
    private func animatePanel(to target: NSRect, duration: Double,
                              curve: (Double, Double, Double, Double), fadeIn: Bool = false) {
        frameAnimationTimer?.invalidate()
        let initial = panel.visibleSurface
        let initialAlpha = panel.alphaValue
        let modern = panelState.modern
        let folding = modern && panelState.animatingStrip
        // A resize may interrupt presentation (for example, a file hovering over
        // the notch). Continue its fade instead of freezing a transparent window.
        let restoresOpacity = fadeIn || initialAlpha < 1
        let paced = modern && !surfaceMotion.isAnimating
        if paced, !panel.frame.contains(target) {
            panel.layoutSurface(initial, toward: target)
        }
        var timeline = PanelResize.Timeline(duration: duration, refreshRate: panel.screen?.maximumFramesPerSecond ?? 60)
        let start = ProcessInfo.processInfo.systemUptime
        let timer = PanelFrameClock(screen: modern ? panel.screen : nil) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let progress = paced ? timeline.progress(after: elapsed) : min(1, elapsed / duration)
            let eased = Self.cubicProgress(progress, curve: curve)
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * eased }
            if modern {
                let next = PanelResize.frame(from: initial, to: target, progress: eased, strip: folding)
                self.applyStudioFrame(next, toward: target)
            } else {
                self.panel.setFrame(NSRect(x: mix(initial.minX, target.minX), y: mix(initial.minY, target.minY),
                                      width: mix(initial.width, target.width), height: mix(initial.height, target.height)), display: true)
            }
            if self.panelState.libraryResize != nil { self.panelState.libraryResize?.progress = eased }
            if restoresOpacity { self.panel.alphaValue = min(1, mix(initialAlpha, 1)) }
            if progress >= 1 {
                timer.invalidate()
                self.frameAnimationTimer = nil
                if folding { self.panelState.animatingStrip = false }
                if self.panel.frame != target || self.panel.resizingSurface {
                    self.panel.setFrame(target, display: true)
                }
                self.panel.alphaValue = 1
                self.panelState.libraryResize = nil
            }
        }
        frameAnimationTimer = timer
    }

    private static func cubicProgress(_ progress: Double, curve: (Double, Double, Double, Double)) -> Double {
        if progress >= 1 { return 1 }
        func cubic(_ t: Double, _ a: Double, _ b: Double) -> Double {
            3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t
        }
        var low = 0.0, high = 1.0
        for _ in 0..<14 {
            let middle = (low + high) / 2
            if cubic(middle, curve.0, curve.2) < progress { low = middle } else { high = middle }
        }
        return cubic((low + high) / 2, curve.1, curve.3)
    }

    func openAssistantSettings() {
        guard settingsModel?.allowLeavingPrompt() != false, settingsModel?.maintaining != true else { return }
        openSettings()
        if panelState.isSettingsOpen { panelState.settingsSection = "assistant" }
    }

    func openSettings() {
        if isParked { restoreWorkspace() }
#if DEBUG
        if let onDebugSettingsRequest { onDebugSettingsRequest(); return }
#endif
        guard !fileDragActive, fileShelfModel?.busy != true, fileShelfModel?.confirmingClear != true else { return }
        panelState.fileShelfPreview = false
        guard chatModel?.canLeaveChat() != false else { return }
        guard chatModel?.confirmingDelete != true else { return }
        chatModel?.cancelAuthorization()
        guard promptModel?.flushEdit() != false else { return }
        promptModel?.panelDismissed()
        guard !panelState.isSettingsOpen, !detailTransitionInProgress else { return }
        if isInspirationDetailVisible {
            detailTransitionInProgress = true
            inspirationLibraryViewModel.flushBeforeTabChange { [weak self] succeeded in
                guard let self else { return }
                detailTransitionInProgress = false
                guard succeeded, panel.isVisible else { return }
                panel.makeFirstResponder(nil)
                panelState.openSettings()
            }
        } else {
            panel.makeFirstResponder(nil)
            panelState.openSettings()
        }
    }

    private func toggleSettings() {
#if DEBUG
        if let onDebugSettingsRequest { onDebugSettingsRequest(); return }
#endif
        if panelState.isSettingsOpen { closeSettings() } else { openSettings() }
    }

    private func closeSettings() {
        guard settingsModel?.allowLeavingPrompt() != false else { return }
        guard settingsModel?.maintaining != true else { return }
        if panelState.settingsSection == "ai" {
            guard settingsModel?.allowLeavingKeys(.done) != false,
                  settingsModel?.commitModelEdits() != false else { return }
        }
        if panelState.modern && panelState.showingIntro { settingsModel?.finishOnboarding() }
        panelState.closeSettings()
        if isInspirationDetailVisible { inspirationLibraryViewModel.activate() }
        else { completeTabSelection(panelState.selectedTab) }
    }

    /// Classic draws a noninteractive copy and hides the original immediately.
    private func animateDismissalVisual() {
        autoreleasepool { makeDismissalVisual() }
    }

    private func makeDismissalVisual() {
        closingMotion?.finish(); closingMotion = nil
        closingVisual?.close(); closingVisual = nil
        guard panel.isVisible, !panelState.reducesMotion,
              let view = panel.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        // Cache unmasked, full-resolution content; the live mask is transferred separately.
        // Otherwise interrupting an opening would permanently bake its crop into the copy.
        surfaceMotion.withoutMask { view.cacheDisplay(in: view.bounds, to: bitmap) }
        // Snapshot after the cache work: the compositor keeps moving while AppKit draws.
        let current = surfaceMotion.snapshot()
#if DEBUG
        debugCloseSurface = current.size
#endif
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        let ghost = JotBloomPanel(contentRect: panel.frame, styleMask: .borderless, backing: .buffered, defer: false)
        ghost.isReleasedWhenClosed = false
        ghost.isOpaque = false; ghost.hasShadow = false
        ghost.backgroundColor = .clear; ghost.ignoresMouseEvents = true
        ghost.animationBehavior = .none
        ghost.level = panel.level; ghost.collectionBehavior = panel.collectionBehavior
        let imageView = NSImageView(frame: view.bounds)
        imageView.image = image; imageView.imageScaling = .scaleNone
        imageView.wantsLayer = true
        ghost.appearance = panel.appearance
        let material = PanelMaterialView(frame: view.bounds)
        material.addSubview(imageView)
        ghost.contentView = material
        ghost.outlineStyle = panel.outlineStyle
        material.layoutSubtreeIfNeeded()
        ghost.alphaValue = panel.alphaValue
        let motion = material.motion
        motion.collapsedSize = surfaceMotion.collapsedSize
        motion.prepare(from: current)
        closingMotion = motion; closingVisual = ghost
        ghost.orderFrontRegardless()
        motion.attachShadow(ghost.surfaceShadowView)
        motion.animate(opening: false, to: view.bounds.size) { [weak self, weak ghost, weak imageView] in
            ghost?.close()
            imageView?.image = nil
            if self?.closingVisual === ghost {
                self?.closingVisual = nil; self?.closingMotion = nil
            }
        }
    }
}

/// These are the two live layers on either side of the camera. They move
/// with the outline until the regular toolbar is legible. AppKit never needs
/// to capture the window or its background.
@MainActor
final class PanelCameraHandoff {
    let mark: CALayer
    let arrow = CAShapeLayer()
    private var inset: CGFloat = 0
    private var centerY: CGFloat = 0
    private var initialOpacity: CGFloat = 0
    var headerHeight: CGFloat = 51
    var landsOnMark = true
    private var ribbon: (layer: CALayer, top: CGFloat, scale: CGFloat, alpha: Float)?

    func adopt(_ layer: CALayer?, top: CGFloat) {
        guard let layer else { return }
        ribbon = (layer, top - layer.position.y, layer.affineTransform().a, layer.opacity)
    }

    init(mark: CALayer) {
        self.mark = mark
        // Stay in front of the hosting layer until the controls are solid.
        // Otherwise its canvas and the controls both attenuate these glyphs.
        mark.zPosition = 2
        arrow.zPosition = 2
        arrow.bounds = CGRect(x: 0, y: 0, width: 26, height: 26)
        arrow.cornerRadius = 13
        arrow.strokeColor = CGColor(gray: 1, alpha: 0.9)
        arrow.fillColor = nil
        arrow.lineWidth = 2
        arrow.lineCap = .round
        arrow.lineJoin = .round
        arrow.contentsScale = mark.contentsScale
    }

    /// Use the same reveal in both directions, including the last frame
    /// before a closing workspace hands the glyphs back to StudioWake.
    static func glyphOpacity(wing: CGFloat, island: Bool) -> CGFloat {
        guard island else { return min(1, max(0, (wing - 16) / 27)) }
        // Wait until the chevron fits. Finish the fade before the spring
        // settles so its last few pixels cannot pulse the icons.
        let start: CGFloat = 12
        let end = CameraIsland.wingWidth - 2
        let t = min(1, max(0, (wing - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    func preview(on host: CALayer, rect: CGRect, cameraSize: CGSize, light: Bool = false, island: Bool = false) {
        let side = (rect.width - cameraSize.width) / 2
        inset = side / 2 + (island ? 0 : 3)
        centerY = cameraSize.height / 2
        initialOpacity = Self.glyphOpacity(wing: side, island: island)
        place(on: host, rect: rect, progress: 0, content: 0, light: light)
    }

    func place(on host: CALayer, rect: CGRect, progress: CGFloat, content: CGFloat, light: Bool) {
        if mark.superlayer !== host {
            host.addSublayer(mark)
            host.addSublayer(arrow)
        }
        // During the overlap, these layers and the real controls must
        // occupy the *same* pixels. The header lives in the full canvas,
        // while the black edge is still moving through it. Follow the edge
        // only until there is room to land at each final layout coordinate.
        if let ribbon {
            let layer = ribbon.layer
            if layer.superlayer !== host { host.addSublayer(layer) }
            let t = min(1, progress / 0.81)
            let departure = t * t * (3 - 2 * t)
            layer.opacity = ribbon.alpha * Float(1 - departure)
            layer.position = CGPoint(x: rect.midX, y: rect.maxY - ribbon.top + 7 * departure)
            let scale = ribbon.scale * (1 - 0.08 * departure)
            layer.setAffineTransform(.init(scaleX: scale, y: scale))
            if t >= 1 {
                layer.removeFromSuperlayer()
                self.ribbon = nil
            }
        }
        let t = min(1, max(0, progress / 0.83))
        let travel = t * t * (3 - 2 * t)
        let seat = min(1, max(travel, content * 5))
        let dy = centerY + (headerHeight / 2 - centerY) * seat
        let leading = rect.minX, trailing = rect.maxX
        let dx = inset * (1 - seat)
        let markX = leading + dx + max(26, 36.5 - leading) * seat
        let arrowX = trailing - dx - max(26, 35 - leading) * seat
        mark.position = CGPoint(x: markX, y: rect.maxY - dy)
        arrow.position = CGPoint(x: arrowX, y: rect.maxY - dy)
        // The compact activity and hover share an 18 pt mark. The toolbar
        // still receives it at its native 25 pt size.
        let scale = 0.90 + 0.35 * seat
        mark.setAffineTransform(.init(scaleX: scale, y: scale))
        let arrival = initialOpacity + (1 - initialOpacity) * travel
        let dissolve = min(1, max(0, (content - 0.88) / 0.12))
        let strength = arrival * (1 - dissolve * dissolve * (3 - 2 * dissolve))
        // If the chosen launch page has a back button, clear the leaf
        // before that different symbol appears.
        mark.opacity = Float(landsOnMark ? strength : arrival * (1 - travel))
        arrow.opacity = Float(strength)
        guard strength > 0 else { return }
        // Fold through the horizontal handle, never a sideways arrow.
        let fold = 1 - 2 * seat
        let half = 5 + 2 * (1 - fold * fold)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 13 - half, y: 13 + 2 * fold))
        path.addLine(to: CGPoint(x: 13, y: 13 - 2.5 * fold))
        path.addLine(to: CGPoint(x: 13 + half, y: 13 + 2 * fold))
        arrow.path = path
        arrow.strokeColor = light
            ? CGColor(srgbRed: 0.27, green: 0.286, blue: 0.357, alpha: 1)
            : CGColor(gray: 0.96 - 0.21 * seat, alpha: 1)
        arrow.backgroundColor = CGColor(gray: light ? 0 : 1, alpha: 0.10 * seat * (1 - content))
    }

    func detach() {
        mark.removeFromSuperlayer()
        arrow.removeFromSuperlayer()
        ribbon?.layer.removeFromSuperlayer()
    }
}

/// Geometry, content and the camera transition share a single display clock.
/// The classic path retains its original DynamicNotchKit timing.
/// Reference: mrkai77/DynamicNotchKit @ cd0b3e52d537db115ad3a9d89601f20e0bee8d27 (MIT).
@MainActor
private final class PanelSurfaceMotion {
    struct Snapshot {
        var size: CGSize
        var velocity: CGSize = .zero
        var radius: CGFloat = 20
        var radiusVelocity: CGFloat = 0
        var contentOpacity: CGFloat = 1
        var opacityVelocity: CGFloat = 0
        var shoulder: CGFloat = 15
        var shoulderVelocity: CGFloat = 0
        var unfold: CGFloat = 1
        var unfoldVelocity: CGFloat = 0
        var handoff: PanelCameraHandoff?
    }

    private typealias Track = PanelSpring

    var style: PanelOutline.Style = .classic
    var wrapsIsland = false
    var collapsedSize = CGSize(width: 175, height: 32)
    private let body = CAShapeLayer()
    private let movingShadow = CAShapeLayer()
    private weak var host: CAShapeLayer?
    private weak var surface: CALayer?
    private weak var edge: CALayer?
    private weak var shadowView: PanelDropShadowView?
    private var contents: [CALayer] = []
    private var surfaceColor: CGColor = NSColor.black.cgColor
    private var lightShell = false
    private let feather = CAGradientLayer()
    private var handoff: PanelCameraHandoff?

    private var layoutSize: CGSize = .zero
    private var tracks: [Track] = []
    private var timer: PanelFrameClock?
    private var prepared = false
    private var pendingSnapshot: Snapshot?
    private var rendered: Snapshot?
    private var animationStartSize: CGSize?
    private var completion: (() -> Void)?
    private var opening = true
    var isAnimating: Bool { prepared }
#if DEBUG
    var debugRenderedSize: CGSize? { rendered?.size }
    var debugAnimationStartSize: CGSize? { animationStartSize }
    var debugAnchorIsTopCenter: Bool {
        guard let path = body.path else { return !prepared }
        return abs(path.boundingBoxOfPath.midX - layoutSize.width / 2) < 0.001 &&
            abs(path.boundingBoxOfPath.maxY - layoutSize.height) < 0.001
    }
    var debugSurfaceAndMaskAgree: Bool {
        guard let host, surface?.mask === host else { return false }
        if prepared { return body.superlayer === surface && body.path == host.path }
        // finish() removes the moving body and restores a static filled surface.
        // Comparing its detached, last sampled path with the resting mask is stale.
        return body.superlayer == nil && movingShadow.superlayer == nil &&
            host.path == PanelOutline.path(in: CGRect(origin: .zero, size: layoutSize), style: style) &&
            surface?.backgroundColor == surfaceColor
    }
    var debugRenderedLift: CGFloat { 0 }
    var debugTextHasOriginalScale: Bool {
        contents.allSatisfy { abs($0.transform.m11 - 1) < 0.0001 && abs($0.transform.m22 - 1) < 0.0001 }
    }
    var debugTextHasOriginalWidth: Bool { contents.allSatisfy { abs($0.transform.m11 - 1) < 0.0001 } }
    var debugContentScaleY: CGFloat { contents.first?.transform.m22 ?? 1 }
    var debugShoulder: CGFloat { rendered?.shoulder ?? 15 }
    var debugCanvasContainsSurface: Bool {
        guard let path = movingShadow.path, let canvas = shadowView?.bounds else { return !prepared }
        return canvas.insetBy(dx: 1, dy: 1).contains(path.boundingBoxOfPath)
    }
#endif

    init() {
        movingShadow.shadowColor = NSColor.black.cgColor
        feather.startPoint = CGPoint(x: 0.5, y: 0)
        feather.endPoint = CGPoint(x: 0.5, y: 1)
        feather.locations = [0, 0.28, 1]
        feather.zPosition = 1
        movingShadow.shadowOpacity = 0.30
        movingShadow.shadowRadius = 10
        movingShadow.shadowOffset = CGSize(width: 0, height: -4)
    }

    func configure(surface: CALayer, contents: [CALayer], edge: CALayer?, color: CGColor) {
        self.surface = surface; self.contents = contents; self.edge = edge; surfaceColor = color
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB)
        lightShell = (rgb?.redComponent ?? 0) > 0.5
        feather.colors = [color, color, color.copy(alpha: 0) ?? color]
        body.fillColor = color; movingShadow.fillColor = color
        if prepared { installSurface(); render(snapshot()) }
        CATransaction.commit()
    }

    func layout(on host: CALayer, size: CGSize) {
        self.host = host as? CAShapeLayer; layoutSize = size
        if prepared { render(snapshot()) }
    }

    func attachShadow(_ view: PanelDropShadowView?) {
        shadowView = view
        guard prepared, let view else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        view.motionActive = true
        view.layer?.addSublayer(movingShadow)
        render(snapshot())
        CATransaction.commit()
    }

    private func installSurface() {
        guard let surface else { return }
        surface.backgroundColor = nil; edge?.opacity = 0
        if body.superlayer !== surface { surface.insertSublayer(body, at: 0) }
    }

    func prepare(from state: Snapshot?) {
        finish()
        let initial = state ?? Snapshot(size: collapsedSize, radius: 14, contentOpacity: 0, shoulder: 6, unfold: 0)
        prepared = true; pendingSnapshot = initial
        handoff = initial.handoff
        CATransaction.begin(); CATransaction.setDisableActions(true)
        installSurface(); render(initial)
        CATransaction.commit()
    }

    func snapshot() -> Snapshot {
        if let pendingSnapshot { return pendingSnapshot }
        guard prepared, tracks.count == 6 else { return Snapshot(size: layoutSize) }
        let now = CACurrentMediaTime()
        return snapshot(from: tracks.map { $0.sample(at: now) })
    }

    private func snapshot(from values: [(value: CGFloat, velocity: CGFloat)]) -> Snapshot {
        Snapshot(size: CGSize(width: values[0].value, height: values[1].value),
                        velocity: CGSize(width: values[0].velocity, height: values[1].velocity),
                        radius: values[2].value, radiusVelocity: values[2].velocity,
                        contentOpacity: values[3].value, opacityVelocity: values[3].velocity,
                        shoulder: values[4].value, shoulderVelocity: values[4].velocity,
                        unfold: values[5].value, unfoldVelocity: values[5].velocity,
                        handoff: (handoff?.arrow.opacity ?? 0) > 0 || values[3].value < 0.35 ? handoff : nil)
    }

    func animate(opening: Bool, to size: CGSize, landing: Snapshot? = nil,
                 completion: (() -> Void)? = nil) {
        let current = snapshot()
        if let wings = landing?.handoff {
            handoff?.detach()
            handoff = wings
        }
        timer?.invalidate(); self.completion = completion; self.opening = opening
        animationStartSize = current.size; pendingSnapshot = nil
        let target = opening ? Snapshot(size: size) : landing ?? Snapshot(size: collapsedSize, radius: 14,
                                                                          contentOpacity: 0, shoulder: 6, unfold: 0)
        let starts = [current.size.width, current.size.height, current.radius, current.contentOpacity, current.shoulder, current.unfold]
        let ends = [target.size.width, target.size.height, target.radius, target.contentOpacity, target.shoulder, target.unfold]
        let velocities = [current.velocity.width, current.velocity.height, current.radiusVelocity, current.opacityVelocity, current.shoulderVelocity, current.unfoldVelocity]
        let now = CACurrentMediaTime()
        tracks = starts.indices.map { i in
            if i == 5 {
                // Land the mark and chevron before the live controls take over.
                let active = style == .attached || handoff != nil
                let lag = active && !opening && abs(velocities[i]) <= 0.05 ? 0.038 : 0
                return Track(start: active ? starts[i] : ends[i], end: ends[i],
                             velocity: active ? velocities[i] : 0, response: opening ? 0.252 : 0.20,
                             damping: 0.92, began: now + lag)
            }
            if style == .classic {
                return Track(start: starts[i], end: ends[i], velocity: velocities[i],
                             response: opening ? 0.46 : 0.40, damping: opening ? 0.70 : 1, began: now)
            }
            // Open at the shoulders first. The underside catches up, carries
            // a little momentum, then settles. Reverse immediately on re-entry.
            let profile: (response: CGFloat, damping: CGFloat, delay: CFTimeInterval)
            switch (opening, i) {
            case (true, 0):  profile = (0.251, 0.84, 0)
            case (true, 1):  profile = (0.376, 0.762, 0.023)
            case (true, 2):  profile = (0.355, 0.72, 0.007)
            case (true, 3):  profile = (0.313, 0.90, 0.066)
            case (true, _):  profile = (0.33, 0.69, 0)
            case (false, 0): profile = (0.249, 0.90, 0.031)
            case (false, 1): profile = (0.298, 0.85, 0)
            case (false, 2): profile = (0.244, 0.87, 0)
            case (false, 3): profile = (0.198, 0.93, 0)
            case (false, _): profile = (0.29, 0.82, 0.021)
            }
            let delay = abs(velocities[i]) > 0.05 ? 0 : profile.delay
            return Track(start: starts[i], end: ends[i], velocity: velocities[i],
                         response: profile.response, damping: profile.damping, began: now + delay)
        }
        render(current)
        let display = style == .classic ? nil : shadowView?.window?.screen
        let timer = PanelFrameClock(screen: display, classicRate: 120) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = CACurrentMediaTime()
            let samples = self.tracks.map { $0.sample(at: now) }
            self.render(self.snapshot(from: samples))
            let settled = zip(samples, self.tracks).enumerated().allSatisfy { index, pair in
                abs(pair.0.value - pair.1.end) < (index == 3 ? 0.001 : 0.10) &&
                abs(pair.0.velocity) < (index == 3 ? 0.005 : 0.8)
            }
            if settled {
                let done = self.completion; self.completion = nil
                // Remove the outgoing visual before restoring the resting surface.
                done?(); self.finish()
            }
        }
        self.timer = timer
    }

    private func render(_ state: Snapshot) {
        rendered = state
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let rect = CGRect(x: (layoutSize.width - max(1, state.size.width)) / 2,
                          y: layoutSize.height - max(1, state.size.height),
                          width: max(1, state.size.width), height: max(1, state.size.height))
        // Carry the same visible silhouette through the transfer from the
        // hover window. Its transparent input padding is never painted.
        let outline = wrapsIsland ? CameraIsland.silhouette(in: rect, receiverHeight: collapsedSize.height) : rect
        let path = PanelOutline.path(in: outline, radius: state.radius, shoulder: state.shoulder, style: style)
        // The mask has inverse shoulders as well as rounded corners.
        // Reveal live controls only once both glyphs fit inside it.
        let ink = min(1, max(0, (state.contentOpacity - 0.12) / 0.88))
        let clearance = min(1, max(0, (11 - rect.minX) / 10))
        let reveal = min(ink, clearance)
        let opacity = reveal * reveal * (3 - 2 * reveal)
        body.frame = CGRect(origin: .zero, size: layoutSize); body.path = path
        host?.path = path
        if style == .attached || handoff != nil {
            let p = min(1, max(0, state.unfold))
            if let surface {
                handoff?.place(on: surface, rect: rect, progress: p, content: opacity,
                               light: lightShell)
                if !opening, let handoff {
                    let wing = (rect.width - collapsedSize.width) / 2
                    let room = Float(PanelCameraHandoff.glyphOpacity(wing: wing, island: wrapsIsland))
                    handoff.mark.opacity *= room
                    handoff.arrow.opacity *= room
                }
            }
        }
        if let canvas = shadowView?.bounds {
            movingShadow.frame = canvas
            let shadowRect = CGRect(x: canvas.midX - rect.width / 2,
                                    y: canvas.maxY - PanelOutline.canvasPadding - rect.height,
                                    width: rect.width, height: rect.height)
            let shadowOutline = wrapsIsland ? CameraIsland.silhouette(in: shadowRect, receiverHeight: collapsedSize.height) : shadowRect
            movingShadow.path = PanelOutline.path(in: shadowOutline, radius: state.radius, shoulder: state.shoulder, style: style)
            movingShadow.shadowPath = movingShadow.path
        }
        // The physical notch supplies the hidden endpoint; only its final seam fades.
        let height = state.size.height - collapsedSize.height
        let visibility = style == .classic ? min(1, max(0, height / 16))
            : min(1, max(0, height / 8, (state.size.width - collapsedSize.width) / 40))
        host?.opacity = Float(visibility); movingShadow.opacity = Float(visibility)
        // Let full-size text and glass emerge through a soft edge as the
        // bottom catches up. This is one solid-color gradient, never an
        // image of the user's document or another offscreen render.
        if style != .classic, rect.minY > 0, opacity > 0, let surface {
            let depth = min(60, rect.height * 0.44)
            feather.frame = CGRect(x: 0, y: rect.minY, width: layoutSize.width, height: depth)
            feather.opacity = Float(min(1, rect.minY / 21))
            if feather.superlayer !== surface { surface.addSublayer(feather) }
        } else if feather.superlayer != nil { feather.removeFromSuperlayer() }
        setContent(progress: style == .classic ? state.contentOpacity : opacity)
        CATransaction.commit()
    }

    private func setContent(progress: CGFloat) {
        let p = min(1, max(0, progress)), scale = 0.6 + 0.4 * p
        for layer in contents {
            if style != .classic {
                layer.opacity = Float(p)
                // Keep the live header on the same baseline as the two
                // camera glyphs, including when reopening mid-dismissal.
                let offset = style == .attached || handoff != nil ? 0 : (1 - p) * (layer.isGeometryFlipped ? -8 : 8)
                layer.transform = CATransform3DMakeTranslation(0, offset, 0)
                layer.filters = nil
                continue
            }
            layer.opacity = Float(p)
            // Independent top-anchored content transition: no horizontal stretch
            // and no whole-window transform. At rest the text is pixel-native.
            let top = layer.isGeometryFlipped ? layer.bounds.minY : layer.bounds.maxY
            let anchor = layer.bounds.minY + layer.bounds.height * layer.anchorPoint.y
            let translation = (top - anchor) * (1 - scale)
            layer.transform = CATransform3DConcat(CATransform3DMakeScale(1, scale, 1), CATransform3DMakeTranslation(0, translation, 0))
            if p < 0.999, let blur = CIFilter(name: "CIGaussianBlur") {
                blur.setValue(10 * (1 - p), forKey: kCIInputRadiusKey)
                layer.filters = [blur]
            } else { layer.filters = nil }
        }
    }

    func withoutMask(_ bodyAction: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let oldMask = surface?.mask, background = surface?.backgroundColor, oldEdge = edge?.opacity ?? 1
        let values = contents.map { ($0.opacity, $0.transform, $0.filters) }
        surface?.mask = nil; surface?.backgroundColor = nil; edge?.opacity = 0; body.isHidden = true
        for layer in contents { layer.opacity = 1; layer.transform = CATransform3DIdentity; layer.filters = nil }
        bodyAction()
        surface?.mask = oldMask; surface?.backgroundColor = background; edge?.opacity = oldEdge; body.isHidden = false
        for (layer, value) in zip(contents, values) { layer.opacity = value.0; layer.transform = value.1; layer.filters = value.2 }
        CATransaction.commit()
    }

    func finish() {
        timer?.invalidate(); timer = nil; completion = nil
        tracks = []; prepared = false; pendingSnapshot = nil; rendered = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        host?.path = PanelOutline.path(in: CGRect(origin: .zero, size: layoutSize), style: style); host?.opacity = 1
        for layer in contents { layer.opacity = 1; layer.transform = CATransform3DIdentity; layer.filters = nil }
        feather.removeFromSuperlayer()
        handoff?.detach()
        handoff = nil
        body.removeFromSuperlayer(); movingShadow.removeFromSuperlayer()
        surface?.backgroundColor = surfaceColor; edge?.opacity = 1
        shadowView?.motionActive = false; shadowView = nil
        CATransaction.commit()
    }
}

private final class JotBloomPanel: NSPanel, StudioSharingWindow, StudioToolMenuHost {
    weak var toolMenu: StudioToolMenu?
    var menuSurface: NSView? { (contentView as? PanelCanvas)?.surface }

    func share(_ text: String, from anchor: NSView) {
        (delegate as? PanelController)?.presentShare(text, from: anchor)
    }

    var outlineStyle: PanelOutline.Style = .classic {
        didSet {
            ((contentView as? PanelCanvas)?.surface ?? contentView as? PanelMaterialView)?.style = outlineStyle
            surfaceShadowView?.style = outlineStyle
        }
    }
    private var softShadowWindow: NSWindow?
    var surfaceShadowView: PanelDropShadowView? {
        softShadowWindow?.contentView?.wantsLayer = true
        return softShadowWindow?.contentView as? PanelDropShadowView
    }
    override var appearance: NSAppearance? { didSet { softShadowWindow?.appearance = appearance; softShadowWindow?.contentView?.needsDisplay = true } }
    override var alphaValue: CGFloat { didSet { softShadowWindow?.alphaValue = alphaValue } }
    private var surfaceFrame: CGRect?
    var visibleSurface: CGRect { surfaceFrame ?? frame }
    var resizingSurface: Bool { surfaceFrame != nil }

    /// The window server and AppKit can publish frame and layer changes
    /// one refresh apart. During a resize use a stationary envelope. Only
    /// real views move inside it, anchored in screen coordinates. An
    /// interrupted gesture starts at this exact visual position.
    func layoutSurface(_ next: CGRect, toward target: CGRect) {
        guard let canvas = contentView as? PanelCanvas else { return }
        let envelope = frame.union(target).union(next)
        let area = next.offsetBy(dx: -envelope.minX, dy: -envelope.minY)
        surfaceFrame = next
        canvas.area = area
        surfaceShadowView?.surfaceArea = area
        if frame != envelope {
            super.setFrame(envelope, display: false)
            positionShadow(display: false)
        }
        if NSEvent.pressedMouseButtons == 0 {
            let outside = !next.contains(NSEvent.mouseLocation)
            if ignoresMouseEvents != outside { ignoresMouseEvents = outside }
        }
    }

    func settleSurface() {
        if let surfaceFrame { setFrame(surfaceFrame, display: true) }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if surfaceFrame != nil {
            surfaceFrame = nil
            (contentView as? PanelCanvas)?.area = nil
            surfaceShadowView?.surfaceArea = nil
            ignoresMouseEvents = false
        }
        super.setFrame(frameRect, display: flag)
        positionShadow(display: flag)
    }

    private func positionShadow(display: Bool) {
        softShadowWindow?.setFrame(frame.insetBy(dx: -PanelOutline.canvasPadding, dy: -PanelOutline.canvasPadding), display: display)
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        if softShadowWindow == nil {
            let shadow = PanelShadowWindow(contentRect: frame.insetBy(dx: -PanelOutline.canvasPadding, dy: -PanelOutline.canvasPadding), styleMask: .borderless, backing: .buffered, defer: false)
            shadow.isReleasedWhenClosed = false
            shadow.animationBehavior = .none
            shadow.isOpaque = false; shadow.backgroundColor = .clear; shadow.hasShadow = false
            shadow.ignoresMouseEvents = true; shadow.isExcludedFromWindowsMenu = true
            shadow.level = level; shadow.collectionBehavior = collectionBehavior
            shadow.contentView = PanelDropShadowView(frame: .zero)
            softShadowWindow = shadow
            surfaceShadowView?.style = outlineStyle
        }
        // AppKit can detach an ordered-out child; restore the relationship on every show.
        if let shadow = softShadowWindow, shadow.parent !== self { addChildWindow(shadow, ordered: .below) }
        softShadowWindow?.setFrame(frame.insetBy(dx: -PanelOutline.canvasPadding, dy: -PanelOutline.canvasPadding), display: true)
        softShadowWindow?.alphaValue = alphaValue
        softShadowWindow?.appearance = appearance
        softShadowWindow?.order(.below, relativeTo: windowNumber)
    }
    override func orderOut(_ sender: Any?) {
        toolMenu?.dismiss()
        softShadowWindow?.orderOut(nil)
        super.orderOut(sender)
    }
    override func close() {
        toolMenu?.dismiss()
        if let shadow = softShadowWindow { removeChildWindow(shadow); shadow.close(); softShadowWindow = nil }
        super.close()
    }

    var onSettingsKey: ((NSEvent) -> Bool)?
    var onCommandHeld: ((Bool) -> Void)?
    var onKeyboardInteraction: (() -> Void)?
    var onPointerInteraction: (() -> Void)?
    var onEscape: (() -> Void)?
    var onSaveInspiration: (() -> Void)?
    var onDiscuss: (() -> Void)?
    var isChatActive: (() -> Bool)?
    var onNewChat: (() -> Void)?
    var onSaveChatSummary: (() -> Void)?
    var onSaveInspirationDetail: (() -> Void)?
    var onExpand: (() -> Void)?
    var onCollapse: (() -> Void)?
    var isInspirationActive: (() -> Bool)?
    var isClipboardActive: (() -> Bool)?
    var isInspirationLibraryListActive: (() -> Bool)?
    var isInspirationLibraryDetailActive: (() -> Bool)?
    var isGlobalSearchActive: (() -> Bool)?
    var onSelectInspiration: (() -> Void)?
    var onSelectClipboard: (() -> Void)?
    var onSelectInspirationLibrary: (() -> Void)?
    var onSelectGlobalSearch: (() -> Void)?
    var onLauncher: (() -> Bool)?
    var onPark: (() -> Bool)?
    var isStrip: (() -> Bool)?
    var onMoveClipboardSelection: ((Int) -> Void)?
    var onMoveClipboardHorizontalSelection: ((Int) -> Void)?
    var onActivateClipboardSelection: (() -> Void)?
    var onCopyClipboardSelection: (() -> Void)?
    var onDeleteClipboardSelection: (() -> Void)?
    var onUndoClipboardDeletion: (() -> Void)?
    var onMoveInspirationSelection: ((Int) -> Void)?
    var onOpenInspirationSelection: (() -> Void)?
    var onDeleteInspirationSelection: (() -> Void)?
    var onUndoInspirationDeletion: (() -> Void)?
    var onMoveSearchSelection: ((Int) -> Void)?
    var onActivateSearchSelection: (() -> Void)?
    var onCopySearchSelection: (() -> Bool)?
    var onQuit: (() -> Void)?
    var onSettings: (() -> Void)?
    var onSelectSlot: ((Int) -> Bool)?

    override var canBecomeKey: Bool { isStrip?() != true }
    override var canBecomeMain: Bool { false }

#if DEBUG
    var debugHasMarkedText: Bool { hasMarkedText }

    func debugClearMarkedText() {
        (firstResponder as? NSTextInputClient)?.unmarkText()
    }
#endif

    override func sendEvent(_ event: NSEvent) {
        if toolMenu?.handle(event) == true { return }
        if event.type == .flagsChanged {
            onCommandHeld?(event.modifierFlags.contains(.command))
        }
        if (event.type == .keyDown || event.type == .flagsChanged), onSettingsKey?(event) == true { return }
        switch event.type {
        case .keyDown: onKeyboardInteraction?()
        case .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel:
            onPointerInteraction?()
        default: break
        }
        let relevantModifiers = event.modifierFlags.intersection([
            .command,
            .option,
            .control,
            .shift
        ])
        if event.type == .keyDown,
           relevantModifiers.isEmpty,
           !hasMarkedText {
            switch Int(event.keyCode) {
            case kVK_UpArrow:
                if isGlobalSearchActive?() == true {
                    onMoveSearchSelection?(-1)
                    return
                }
                if isClipboardActive?() == true {
                    onMoveClipboardSelection?(-1)
                    return
                }
                if isInspirationLibraryListActive?() == true {
                    onMoveInspirationSelection?(-1)
                    return
                }
            case kVK_DownArrow:
                if isGlobalSearchActive?() == true {
                    onMoveSearchSelection?(1)
                    return
                }
                if isClipboardActive?() == true {
                    onMoveClipboardSelection?(1)
                    return
                }
                if isInspirationLibraryListActive?() == true {
                    onMoveInspirationSelection?(1)
                    return
                }
            case kVK_LeftArrow, kVK_RightArrow:
                if isClipboardActive?() == true {
                    onMoveClipboardHorizontalSelection?(Int(event.keyCode) == kVK_LeftArrow ? -1 : 1)
                    return
                }
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if isGlobalSearchActive?() == true {
                    onActivateSearchSelection?()
                    return
                }
                if isClipboardActive?() == true {
                    // Give focused native/SwiftUI row controls their own activation.
                    // A list responder means Enter still copies the selected record.
                    guard firstResponder is ListKeyboardResponder else { super.sendEvent(event); return }
                    onActivateClipboardSelection?()
                    return
                }
                if isInspirationLibraryListActive?() == true {
                    onOpenInspirationSelection?()
                    return
                }
            default:
                break
            }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, toolMenu?.handle(event) == true { return true }
        if event.type == .keyDown, onSettingsKey?(event) == true { return true }
        if event.type == .keyDown { onKeyboardInteraction?() }
        if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape) {
            if hasMarkedText {
                return super.performKeyEquivalent(with: event)
            }
            onEscape?()
            return true
        }

        let relevantModifiers = event.modifierFlags.intersection([
            .command,
            .option,
            .control,
            .shift
        ])
        if event.type == .keyDown, relevantModifiers == [.command, .shift],
           (event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)),
           isInspirationActive?() == true, !hasMarkedText {
            onDiscuss?(); return true
        }
        guard event.type == .keyDown, relevantModifiers == .command else {
            return super.performKeyEquivalent(with: event)
        }

        switch Int(event.keyCode) {
        case kVK_ANSI_N where isChatActive?() == true:
            onNewChat?(); return true
        case kVK_ANSI_S where isChatActive?() == true:
            onSaveChatSummary?(); return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if isInspirationActive?() == true {
                if hasMarkedText { return super.performKeyEquivalent(with: event) }
                onSaveInspiration?()
                return true
            }
            return super.performKeyEquivalent(with: event)
        case kVK_ANSI_S where isInspirationLibraryDetailActive?() == true:
            onSaveInspirationDetail?()
            return true
        case kVK_DownArrow:
            onExpand?()
            return true
        case kVK_UpArrow:
            onCollapse?()
            return true
        case kVK_ANSI_1:
            return onSelectSlot?(0) ?? false
        case kVK_ANSI_2:
            return onSelectSlot?(1) ?? false
        case kVK_ANSI_3:
            return onSelectSlot?(2) ?? false
        case kVK_ANSI_4:
            return onSelectSlot?(3) ?? false
        case kVK_ANSI_5:
            return onSelectSlot?(4) ?? false
        case kVK_ANSI_6:
            return onSelectSlot?(5) ?? false
        case kVK_ANSI_Comma:
            onSettings?()
            return true
        case kVK_ANSI_M:
            if !hasMarkedText && onPark?() == true { return true }
            return super.performKeyEquivalent(with: event)
        case kVK_ANSI_K:
            if !hasMarkedText && onLauncher?() == true { return true }
            return super.performKeyEquivalent(with: event)
        case kVK_ANSI_F:
            onSelectGlobalSearch?()
            return true
        case kVK_ANSI_C where isClipboardActive?() == true:
            onCopyClipboardSelection?()
            return true
        case kVK_ANSI_C where isGlobalSearchActive?() == true:
            if hasSelectedText {
                return super.performKeyEquivalent(with: event)
            }
            if onCopySearchSelection?() == true {
                return true
            }
            return super.performKeyEquivalent(with: event)
        case kVK_Delete, kVK_ForwardDelete:
            if isClipboardActive?() == true {
                onDeleteClipboardSelection?()
                return true
            }
            if isInspirationLibraryListActive?() == true {
                onDeleteInspirationSelection?()
                return true
            }
        case kVK_ANSI_Z where isClipboardActive?() == true:
            onUndoClipboardDeletion?()
            return true
        case kVK_ANSI_Z where isInspirationLibraryListActive?() == true:
            onUndoInspirationDeletion?()
            return true
        case kVK_ANSI_Q:
            onQuit?()
            return true
        default:
            break
        }

        return super.performKeyEquivalent(with: event)
    }

    private var hasMarkedText: Bool {
        guard let textInputClient = firstResponder as? NSTextInputClient else {
            return false
        }
        return textInputClient.hasMarkedText()
    }

    private var hasSelectedText: Bool {
        guard let textView = firstResponder as? NSTextView else { return false }
        return textView.selectedRange().length > 0
    }
}

/// The same document, views and responders stay attached throughout a
/// morph. With no intermediate area this is an ordinary full-size host.
private final class PanelCanvas: NSView {
    let surface: PanelMaterialView
    var area: CGRect? { didSet { if area != oldValue { needsLayout = true } } }

    init(_ surface: PanelMaterialView) {
        self.surface = surface
        super.init(frame: .zero)
        wantsLayer = true
        autoresizesSubviews = false
        addSubview(surface)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let rect = area ?? bounds
        if surface.frame.size != rect.size { (window as? StudioToolMenuHost)?.toolMenu?.dismiss() }
        if surface.frame != rect { surface.frame = rect }
    }
}

private final class PanelMaterialView: NotchDropView {
    private let outlineMask = CAShapeLayer()
    let motion = PanelSurfaceMotion()
    private let edgeView = PanelEdgeView(frame: .zero)
    var style: PanelOutline.Style = .classic {
        didSet {
            motion.style = style
            edgeView.style = style
            needsLayout = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        edgeView.needsDisplay = true
    }

    override func layout() {
        super.layout()
        wantsLayer = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor(style == .classic ? BloomTheme.surface : StudioPalette.shell).cgColor
        }
        // Explicit geometry also survives AppKit's cached rendering used for dismissal.
        // A cornerRadius + maskedCorners layer was rounded on all corners in that path.
        let path = PanelOutline.path(in: bounds, style: style)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outlineMask.frame = bounds
        outlineMask.path = path
        layer?.cornerRadius = 0
        layer?.mask = outlineMask
        layer?.masksToBounds = true
        if edgeView.superview == nil { addSubview(edgeView) }
        edgeView.frame = bounds
        edgeView.needsDisplay = true
        edgeView.wantsLayer = true
        let contentLayers = subviews.filter { $0 !== edgeView }.compactMap { view -> CALayer? in
            view.wantsLayer = true
            return view.layer
        }
        if let layer, let color = layer.backgroundColor {
            motion.configure(surface: layer, contents: contentLayers, edge: edgeView.layer, color: color)
        }
        motion.layout(on: outlineMask, size: bounds.size)
        CATransaction.commit()
    }
}

/// The resting surface, live mask, shadow and dismissal snapshot share one
/// outline. Only attached windows are allowed to grow inverse shoulders.
private enum PanelOutline {
    static let canvasPadding: CGFloat = 64
    enum Style { case classic, attached, island, floating }
    static func path(in rect: NSRect, radius: CGFloat = 20, shoulder: CGFloat = 15, style: Style = .classic) -> CGPath {
        if style != .classic {
            let ratio: CGFloat = style == .island ? 2.23 : 2.04
            return PanelContour.path(in: rect, attached: style == .attached,
                                     radius: radius * ratio, shoulder: PanelContour.studioShoulder(shoulder))
        }
        let s = max(0, min(shoulder, rect.height * 0.45))
        let r = max(0, min(radius, rect.height - s, rect.width / 2))
        let path = CGMutablePath()
        path.move(to: .init(x: rect.minX - s, y: rect.maxY))
        path.addLine(to: .init(x: rect.maxX + s, y: rect.maxY))
        path.addCurve(to: .init(x: rect.maxX, y: rect.maxY - s),
                      control1: .init(x: rect.maxX + s * 0.36, y: rect.maxY),
                      control2: .init(x: rect.maxX, y: rect.maxY - s * 0.4))
        path.addLine(to: .init(x: rect.maxX, y: rect.minY + r))
        path.addQuadCurve(to: .init(x: rect.maxX - r, y: rect.minY), control: .init(x: rect.maxX, y: rect.minY))
        path.addLine(to: .init(x: rect.minX + r, y: rect.minY))
        path.addQuadCurve(to: .init(x: rect.minX, y: rect.minY + r), control: .init(x: rect.minX, y: rect.minY))
        path.addLine(to: .init(x: rect.minX, y: rect.maxY - s))
        path.addCurve(to: .init(x: rect.minX - s, y: rect.maxY),
                      control1: .init(x: rect.minX, y: rect.maxY - s * 0.4),
                      control2: .init(x: rect.minX - s * 0.36, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private final class PanelEdgeView: NSView {
    var style: PanelOutline.Style = .classic { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.addPath(PanelOutline.path(in: bounds.insetBy(dx: 0.5, dy: 0.5), radius: 19.5, style: style))
        context.setLineWidth(1)
        context.replacePathWithStrokedPath(); context.clip()
        // Bottom and bottom corners retain their rim; the upper edge is fully clear.
        let rim = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.20) : NSColor.black.withAlphaComponent(0.12)
        if style != .classic {
            let top: CGFloat = style == .attached ? 0 : 0.26
            NSGradient(colorsAndLocations: (rim, 0), (rim.withAlphaComponent(0.09), 0.68),
                       (rim.withAlphaComponent(top), 1))?.draw(in: bounds, angle: 90)
            context.restoreGState()
            return
        }
        NSGradient(colorsAndLocations: (rim, 0), (rim, 0.10),
                   (rim.withAlphaComponent(0), 0.96), (rim.withAlphaComponent(0), 1))?.draw(in: bounds, angle: 90)
        context.restoreGState()
    }
}

private final class PanelDropShadowView: NSView {
    var surfaceArea: CGRect? { didSet { if surfaceArea != oldValue { needsDisplay = true } } }
    var style: PanelOutline.Style = .classic { didSet { needsDisplay = true } }
    var motionActive = false {
        didSet { if motionActive != oldValue { needsDisplay = true; displayIfNeeded() } }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard !motionActive, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        // The opaque surface in this noninteractive child also supplies the
        // outward shoulders and spring overshoot outside the input window.
        let pad = PanelOutline.canvasPadding
        let rect = surfaceArea?.offsetBy(dx: pad, dy: pad) ?? bounds.insetBy(dx: pad, dy: pad)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
        shadow.shadowBlurRadius = style == .classic ? 10 : 26
        shadow.shadowOffset = .init(width: 0, height: style == .classic ? -4 : -10)
        shadow.set()
        context.addPath(PanelOutline.path(in: rect, style: style))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            context.setFillColor(NSColor(style == .classic ? BloomTheme.surface : StudioPalette.shell).cgColor)
        }
        context.fillPath()
        context.restoreGState()
    }
}

/// Shadow padding intentionally extends past the screen edge with its parent panel.
final class PanelShadowWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Previous circular reveal, with a rounded selector opening and slightly longer duration.
private final class BloomThemeRevealView: NSView {
    private let oldImage = NSImageView()
    private let circleMask = CAShapeLayer()
    private let controlMask = CAShapeLayer()
    private let origin: NSPoint
    private let controls: NSRect
    private var cleanup: DispatchWorkItem?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    init(frame: NSRect, image: NSImage, origin: NSPoint, controls: NSRect) {
        self.origin = origin; self.controls = controls
        super.init(frame: frame)
        wantsLayer = true
        oldImage.frame = bounds; oldImage.image = image; oldImage.imageScaling = .scaleAxesIndependently
        oldImage.wantsLayer = true; addSubview(oldImage)
        setAccessibilityHidden(true); oldImage.setAccessibilityHidden(true)
        circleMask.frame = bounds
        circleMask.fillRule = .evenOdd; circleMask.path = path(radius: 0.1)
        oldImage.layer?.mask = circleMask
        // Match the control's continuous corner contour instead of exposing a rectangle.
        controlMask.frame = bounds; controlMask.fillRule = .evenOdd
        let holes = CGMutablePath(); holes.addRect(bounds)
        holes.addPath(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .path(in: controls.insetBy(dx: -4, dy: -4)).cgPath)
        controlMask.path = holes; layer?.mask = controlMask
    }
    required init?(coder: NSCoder) { nil }
    private func path(radius: CGFloat) -> CGPath {
        let path = CGMutablePath(); path.addRect(bounds)
        path.addEllipse(in: NSRect(x: origin.x - radius, y: origin.y - radius, width: radius * 2, height: radius * 2))
        return path
    }
#if DEBUG
    var debugRadius: CGFloat {
        let current = circleMask.presentation()?.path ?? circleMask.path!
        var curves = [CGPoint]()
        current.applyWithBlock { element in
            if element.pointee.type == .addCurveToPoint { curves.append(element.pointee.points[2]) }
        }
        return curves.map { hypot($0.x - origin.x, $0.y - origin.y) }.max() ?? 0
    }
    var debugRoundedControlOpening: Bool {
        let corner = NSPoint(x: controls.minX - 3, y: controls.minY - 3)
        return controlMask.path?.contains(corner, using: .evenOdd) == true
            && controlMask.path?.contains(NSPoint(x: controls.midX, y: controls.midY), using: .evenOdd) == false
    }
#endif
    func start(completion: @escaping () -> Void) {
        let radius = [NSPoint(x: 0, y: 0), .init(x: bounds.width, y: 0), .init(x: 0, y: bounds.height), .init(x: bounds.width, y: bounds.height)]
            .map { hypot($0.x - origin.x, $0.y - origin.y) }.max()! + 2
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = path(radius: 0.1); animation.toValue = path(radius: radius)
        let duration = 1.50
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.30, 1)
        circleMask.path = path(radius: radius); circleMask.add(animation, forKey: "reveal")
        let work = DispatchWorkItem(block: completion); cleanup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02, execute: work)
    }
    deinit { cleanup?.cancel() }
}
