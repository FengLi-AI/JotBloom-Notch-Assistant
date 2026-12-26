import AppKit
import Combine
import JotBloomCore
import SwiftUI

enum PanelTab: String, CaseIterable {
    case inspiration
    case clipboard
    case fileShelf
    case prompts
    case chat
    case mirror
    case inspirationLibrary
    case globalSearch
}

enum InspirationDetailOrigin: Equatable {
    case inspirationLibrary
    case globalSearch(resultID: SearchResultID, queryRevision: UInt64)
}

@MainActor
final class PanelViewState: ObservableObject {
    let mirror = StudioMirrorModel()
    let activities = StudioActivityCenter()
    @Published private(set) var activityPending = false
    func observeActivity() {
        activities.$unread.removeDuplicates().assign(to: &$activityPending)
    }
    private(set) var returnAfterMirror: PanelTab = .inspiration

    func putMirrorAway() {
        guard selectedTab == .mirror else { return }
        mirror.leave()
        selectedTab = returnAfterMirror
    }

    var onChangeAppearance: ((PanelAppearance, NSRect) -> Void)?
    var onDragWindow: ((CGSize?) -> Void)?
    var onOpenTasks: (() -> Void)?
    var onDismissPanel: (() -> Void)?
    var onLaunch: ((PanelDestination) -> Void)?
    @Published var launchIndex = 0
    private(set) var searchOrigin: PanelTab?

    func moveLauncher(_ offset: Int, count: Int) {
        guard count > 0 else { return }
        launchIndex = (launchIndex + offset + count) % count
    }
    var onPull: ((CGSize, Bool) -> Void)?
    var onPark: (() -> Void)?
    var onRestore: (() -> Void)?
    @Published var isParked = false
    @Published var animatingStrip = false
    @Published private(set) var workspaceSize: CGSize = .zero
    @Published private(set) var stripSize: CGSize = .zero

    /// A shrinking window clips the native content at its top centre.
    /// Keep the parked workspace mounted so its selection and scroll offset survive.
    func setViewport(_ size: CGSize) {
        guard modern else { return }
        if isParked && !fileShelfPreview {
            if stripSize != size { stripSize = size }
        } else if workspaceSize != size { workspaceSize = size }
    }
    func prepareStrip(_ size: CGSize) {
        if stripSize != size { stripSize = size }
    }

    var canPark: Bool {
        guard modern, !isSettingsOpen, !isPromptEditorOpen, !fileShelfPreview else { return false }
        if selectedTab == .inspirationLibrary, case .inspirationLibrary = inspirationDetailOrigin { return false }
        if selectedTab == .globalSearch, case .globalSearch = inspirationDetailOrigin { return false }
        if selectedTab == .chat, case .detail = assistantRoute { return false }
        return true
    }
    var pasteTextOnDemand: () -> String? = { nil }
    let draftCursor = StudioDraftCursor()
    private var acceptsEditorFocus: Bool {
        modern && isPresented && !isParked && !isSettingsOpen && !fileShelfPreview
    }
    var acceptsDraftFocus: Bool {
        acceptsEditorFocus && selectedTab == .inspiration && insertion == nil
    }
    var acceptsChatFocus: Bool {
        acceptsEditorFocus && selectedTab == .chat && assistantRoute == .conversation
    }
    var onDraftQuote: ((String) -> Void)?
    @Published var insertion: StudioInsertion?
    func finishInsertion() {
        guard insertion != nil else { return }
        withAnimation(reducesMotion ? nil : StudioPalette.motion) { insertion = nil }
    }
    let drop = StudioDrop()
    @Published var pinned = false
    @Published var showsKeyboardHints = false
    @Published private(set) var anchor: PanelAnchor = .floating
    @Published private(set) var capHeight: CGFloat = 44
    var modern: Bool { preferences.edition == .modern }
    func layout(for metrics: ScreenMetrics, expanded: Bool, topCenter: CGPoint?) -> PanelLayout {
        let parked = isParked && !fileShelfPreview
        return PanelLayout(metrics: metrics, placement: preferences.placement,
                           scene: parked ? .toolStrip : .collection, expanded: expanded,
                           floatingTopCenter: topCenter)
    }

    func updateLayout(_ layout: PanelLayout) {
        if anchor != layout.anchor { anchor = layout.anchor }
        if capHeight != layout.capHeight { capHeight = layout.capHeight }
    }

    private let preferencesStore: PanelPreferencesStore
    @Published var preferences: PanelPreferences {
        didSet {
            if oldValue.edition != preferences.edition { restoreEditionSize() }
            preferencesStore.save(preferences)
            if oldValue.usesDaylight != preferences.usesDaylight || oldValue.daylight != preferences.daylight ||
               oldValue.edition != preferences.edition { refreshClock() }
        }
    }
    @Published private(set) var isSettingsOpen = false {
        didSet {
            if !isSettingsOpen { editingSearchKey = false }
            updateCredentialPrivacy()
        }
    }
    @Published var assistantRoute: AssistantRoute = .conversation
    @Published var assistantNeedsAttention = false
    func openAssistantTask(id: String, fromList: Bool = false) {
        select(.chat); assistantRoute = .detail(id, fromList: fromList)
    }
    @Published var fileShelfPreview = false
    @Published var isPromptEditorOpen = false
    @Published var showingIntro = false
    @Published var settingsSection = "general" {
        didSet {
            if settingsSection != "assistant" { editingSearchKey = false }
            updateCredentialPrivacy()
        }
    }

    // The settings view stays mounted during a trip to another application.
    // No draft, credential, cursor position or return route is serialized.
    var settingsSuspended = false
    var editingSearchKey = false { didSet { updateCredentialPrivacy() } }
    var onCredentialPrivacyChange: ((Bool) -> Void)?
    private(set) var protectingCredentials = false
    private func updateCredentialPrivacy() {
        let active = isSettingsOpen && (settingsSection == "ai" ||
                                       (settingsSection == "assistant" && editingSearchKey))
        guard active != protectingCredentials else { return }
        protectingCredentials = active
        onCredentialPrivacyChange?(active)
    }
    var canSuspendSettings: Bool {
        isSettingsOpen && !showingIntro && !fileShelfPreview &&
            (protectingCredentials || settingsSection == "systemPrompt")
    }
    @Published private(set) var keyboardNavigation = false

    func useKeyboardNavigation() { if !keyboardNavigation { keyboardNavigation = true } }
    func usePointerNavigation() { if keyboardNavigation { keyboardNavigation = false } }
    // A classic settings/search page temporarily forces the large layout.
    // That preference must never become the user's Studio reading size.
    private var classicBaseExpanded = false
    private var expansionBeforeSettings = false
    private var expansionBeforeFocusedTabs = false
    @Published private(set) var isPresented = false
    func setPresented(_ value: Bool) {
        if !value, selectedTab == .mirror { mirror.leave() }
        isPresented = value
    }
    private func prefersExpanded(_ tab: PanelTab) -> Bool { !modern && (tab == .chat || tab == .globalSearch) }
    private var isolatedPreferencesSuite: String?

    init() {
        var defaults = BloomInstall.defaults
#if DEBUG
        let environment = ProcessInfo.processInfo.environment
        var isolatePanel = environment["JOTBLOOM_COMPANION_SMOKE"] != nil
#if JOTBLOOM_LOCAL_DEVELOPMENT
        if AssistantDevelopmentLauncher.enabled {
            defaults = UserDefaults(suiteName: AssistantDevelopmentLauncher.suite)!
        } else if environment.keys.contains(where: { $0.hasPrefix("JOTBLOOM_STAGE") && $0.hasSuffix("_SMOKE") })
            || environment["JOTBLOOM_DEBUG_DATA_DIRECTORY"] != nil || environment["JOTBLOOM_ASSISTANT_PREVIEW"] == "1" {
            isolatePanel = true
        }
#endif
        if isolatePanel {
            // Debug harnesses must not inherit or change the user's preferred default tab.
            let suite = "JotBloom.Debug.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite)!
            isolatedPreferencesSuite = suite
        }
#endif
        preferencesStore = PanelPreferencesStore(defaults: defaults)
        preferences = preferencesStore.load()
        refreshClock()
#if DEBUG
        if isolatedPreferencesSuite != nil, environment["JOTBLOOM_COMPANION_SMOKE"] != nil {
            preferences.edition = .classic
        }
        if isolatedPreferencesSuite != nil,
           ProcessInfo.processInfo.environment["JOTBLOOM_REVIEW_APPEARANCE"] == "light" {
            preferences.appearance = .light
        }
#endif
    }

    deinit {
        daylightTimer?.invalidate()
        if let suite = isolatedPreferencesSuite { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    @Published private(set) var localHour = Calendar.autoupdatingCurrent.component(.hour, from: Date())
    private var daylightTimer: Timer?
    var tone: PanelAppearance { preferences.resolvedAppearance(at: localHour) }

    func refreshClock(at now: Date = Date()) {
        daylightTimer?.invalidate()
        daylightTimer = nil
        let calendar = Calendar.autoupdatingCurrent
        let next = calendar.component(.hour, from: now)
        if localHour != next { localHour = next }
        guard modern, preferences.usesDaylight,
              let change = preferences.daylight.nextChange(after: now, calendar: calendar) else { return }
        let timer = Timer(fire: change, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refreshClock() }
        }
        RunLoop.main.add(timer, forMode: .common)
        daylightTimer = timer
    }

    var reducesMotion: Bool {
        preferences.reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func restoreEditionSize() {
        if modern {
            if selectedTab == .chat || selectedTab == .globalSearch {
                classicBaseExpanded = expansionBeforeFocusedTabs
            } else {
                classicBaseExpanded = isSettingsOpen ? expansionBeforeSettings : isExpanded
            }
            isExpanded = workspaceExpanded
        } else {
            expansionBeforeFocusedTabs = classicBaseExpanded
            expansionBeforeSettings = classicBaseExpanded || prefersExpanded(selectedTab)
            isExpanded = isSettingsOpen || expansionBeforeSettings
        }
    }

    func openSettings() {
        guard !isSettingsOpen else { return }
        putMirrorAway()
        if insertion != nil { insertion = nil }
        expansionBeforeSettings = isExpanded
        settingsSection = "general"
        isSettingsOpen = true
        if !modern { setExpanded(true) }
    }

    func closeSettings() {
        guard isSettingsOpen else { return }
        isSettingsOpen = false
        if !modern { setExpanded(expansionBeforeSettings) }
    }

    private func setExpanded(_ value: Bool) {
        guard isExpanded != value else { return }
        isExpanded = value
        if modern { workspaceExpanded = value }
    }
    private(set) var cameraFrame: CGRect?
    var usesCamera: Bool {
        anchor == .notch || (anchor == .island && preferences.placement == .automatic && cameraFrame != nil)
    }
    @Published private(set) var hasPhysicalNotch = false
    @Published private(set) var notchHeight: CGFloat = NSStatusBar.system.thickness
    @Published private(set) var notchWidth: CGFloat = PanelGeometry.fallbackNotchWidth
    @Published private(set) var inputHeight: CGFloat = PanelGeometry.referenceInspirationInputHeight
    @Published var libraryResize: LibraryLayoutTransition?
    private var workspaceExpanded = false
    @Published private(set) var isExpanded = false
    @Published private(set) var selectedTab: PanelTab = .inspiration
    @Published private(set) var inspirationDetailOrigin: InspirationDetailOrigin?

    func update(metrics: ScreenMetrics) {
        cameraFrame = PanelGeometry.hotZoneFrame(for: metrics, preferences: preferences)
        hasPhysicalNotch = PanelGeometry.physicalNotchFrame(for: metrics) != nil
        notchHeight = PanelGeometry.notchHeight(for: metrics)
        notchWidth = PanelGeometry.notchWidth(for: metrics)
        inputHeight = PanelGeometry.inspirationInputHeight(for: metrics)
    }

    func pullAction(_ translation: CGSize) -> PanelPullAction? {
        guard modern, !fileShelfPreview else { return nil }
        return PanelPullAction.resolve(translation, expanded: isExpanded, parked: isParked, canPark: canPark)
    }

    func finishPull(_ translation: CGSize) {
        switch pullAction(translation) {
        case .expand: expand()
        case .collapse: collapse()
        case .park: onPark?()
        case .restore: onRestore?()
        case nil: break
        }
    }

    func toggleExpansion() {
        guard modern || !isSettingsOpen || fileShelfPreview else { return }
        setExpanded(!isExpanded)
    }

    func expand() {
        setExpanded(true)
    }

    func collapse() {
        guard modern || !isSettingsOpen || fileShelfPreview else { return }
        setExpanded(false)
    }

    func select(_ tab: PanelTab) {
        if tab == .mirror {
            guard modern, selectedTab != .mirror else { return }
            let previous = selectedTab == .globalSearch ? (searchOrigin ?? .inspiration) : selectedTab
            returnAfterMirror = previous == .mirror ? .inspiration : previous
        } else if selectedTab == .mirror { putMirrorAway() }
        if insertion != nil { insertion = nil }
        if tab == .globalSearch && selectedTab != tab {
            searchOrigin = selectedTab
            launchIndex = 0
        }
        let wasFocused = prefersExpanded(selectedTab)
        let enteringFocused = prefersExpanded(tab)
        if enteringFocused && !wasFocused { expansionBeforeFocusedTabs = isExpanded }
        selectedTab = tab
        if enteringFocused { setExpanded(true) }
        else if wasFocused { setExpanded(expansionBeforeFocusedTabs) }
    }

    func beginInspirationDetail(from origin: InspirationDetailOrigin) {
        inspirationDetailOrigin = origin
    }

    func finishInspirationDetail() {
        inspirationDetailOrigin = nil
    }

    func resetForPresentation(entry: PanelSlot? = nil) {
        if insertion != nil { insertion = nil }
        keyboardNavigation = false
        launchIndex = 0
        searchOrigin = nil
        pinned = false
        isParked = false
        if animatingStrip { animatingStrip = false }
        showsKeyboardHints = false
        selectedTab = PanelTab(rawValue: (entry ?? preferences.defaultSlot).rawValue) ?? .inspiration
        isSettingsOpen = false
        expansionBeforeFocusedTabs = false
        classicBaseExpanded = false
        isExpanded = modern ? workspaceExpanded : prefersExpanded(selectedTab)
        inspirationDetailOrigin = nil
    }
}
