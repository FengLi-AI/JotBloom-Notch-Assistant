import AppKit
import Combine
import JotBloomCore

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published private(set) var value: AppSettings
    @Published var feedback: String?
    @Published var systemPromptDraft: String = ""
    var hasUnsavedSystemPrompt: Bool { systemPromptDraft != value.chatSystemPrompt }
    func allowLeavingPrompt() -> Bool {
        if hasUnsavedSystemPrompt { feedback = "系统提示词尚未保存，请先保存修改或放弃修改。"; return false }
        return true
    }
    func saveSystemPrompt() {
        let text = systemPromptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 2000 else { feedback = "系统提示词请输入 1–2000 个字符。"; return }
        value.chatSystemPrompt = text; systemPromptDraft = text; persist()
        feedback = "已保存，新会话生效；现有会话保持原设置。"
    }
    func restoreDefaultSystemPrompt() { systemPromptDraft = ChatContext.system; feedback = "已填入默认内容，点击保存修改后生效。" }
    func discardSystemPrompt() { systemPromptDraft = value.chatSystemPrompt; feedback = "已放弃未保存的修改。" }
    func setInspirationAI(_ enabled: Bool) {
        value.inspirationAIEnabled = enabled; persist(); onAIConfigurationChanged?()
        feedback = enabled ? "已开启。仅处理之后新保存的灵感，不上传历史记录。" : "已关闭灵感 AI 整理，本地保存不受影响。"
    }
    @Published private(set) var busy = false
    @Published private(set) var maintaining = false
    @Published private(set) var migrating = false
    @Published private(set) var choosingDirectory = false
    var blocksPanelInteraction: Bool { maintaining || choosingDirectory || confirmingClear }
    @Published var recordingShortcut = false {
        didSet {
            guard oldValue != recordingShortcut else { return }
            shortcutPreview = ""
            onShortcutRecordingChanged?(recordingShortcut)
        }
    }
    @Published var shortcutPreview = ""
    var onShortcutRecordingChanged: ((Bool) -> Void)?
    func toggleShortcutRecording() {
        guard !busy else { return }
        feedback = nil
        recordingShortcut.toggle()
    }
    @Published var showingOnboarding = false
    @Published var onboardingStep = 0
    @Published private(set) var loginEnabled = false
    @Published private(set) var loginStatus = ""
    @Published private(set) var usage: ClipboardUsage?
    @Published private(set) var dataDirectory: URL
    @Published var mainURL: String
    @Published var mainModel: String
    @Published var auxiliaryURL: String
    @Published var auxiliaryModel: String
    enum KeyExit { case done, section(String) }
    @Published var keyExit: KeyExit?
    @Published var keyInputs: [ModelSlot: String] = [:]
    var pendingKeys: [ModelSlot] {
        ModelSlot.allCases.filter { !(keyInputs[$0] ?? "").isEmpty }
    }
    func allowLeavingKeys(_ target: KeyExit) -> Bool {
        guard !pendingKeys.isEmpty else { return true }
        keyExit = target
        return false
    }
    @Published private(set) var keyMasks: [ModelSlot: String] = [:]
    @Published private(set) var connectionStatus: [ModelSlot: String] = [:]
    @Published private(set) var testing: Set<ModelSlot> = []
    @Published private(set) var readingCredential = false
    @Published private(set) var credentialHelp: Set<ModelSlot> = []
    private var recoveryTask: Task<Void, Never>?
    private let persistence: AppSettingsStore
    private let credentials: any CredentialStoring
    private let login: any LoginItemServicing
    private let tester: ConnectionTester
    private var connectionTasks: [ModelSlot: Task<Void, Never>] = [:]
    private var revision = 0
    private var systemObserver: NSObjectProtocol?
    private var migrationTask: Task<URL, Error>?
    var onMonitoring: ((Bool) async throws -> Void)?
    var onRetention: ((ClipboardRetentionPolicy) async throws -> Void)?
    var onClear: (([ClipboardItem]) async throws -> Bool)?
    var onClearSnapshot: (() async throws -> [ClipboardItem])?
    @Published private(set) var clearSnapshot: [ClipboardItem] = []
    @Published var confirmingClear = false
    var onRetryCleanup: (() async throws -> Void)?
    var onUsage: (() async throws -> ClipboardUsage)?
    var onMigrate: ((URL, @escaping @Sendable (String) -> Void) async throws -> URL)?
    var onShortcut: ((Shortcut) -> Bool)?
    var onMenuVisibility: ((Bool) -> Bool)?
    var onSystemInteraction: ((Bool) -> Void)?
    var onDirectorySelection: ((Bool) -> Void)?
    var onAIConfigurationChanged: (() -> Void)?
    var onMainAIConfigurationReady: (() -> Void)?
    var onMainAIConfigurationChanged: (() -> Void)?

    init(persistence: AppSettingsStore, credentials: any CredentialStoring, login: any LoginItemServicing,
         dataDirectory: URL, tester: ConnectionTester = ConnectionTester()) {
        self.persistence = persistence; self.credentials = credentials; self.login = login
        self.dataDirectory = dataDirectory; self.tester = tester
        let value = persistence.load(); self.value = value
        systemPromptDraft = value.chatSystemPrompt
        mainURL = value.main.baseURL; mainModel = value.main.model
        auxiliaryURL = value.auxiliary.baseURL; auxiliaryModel = value.auxiliary.model
        refreshLogin()
        systemObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshLogin() }
        }
    }
    deinit {
        recoveryTask?.cancel()
        if let systemObserver { NSWorkspace.shared.notificationCenter.removeObserver(systemObserver) }
        for task in connectionTasks.values { task.cancel() }
    }
    private func persist() { persistence.save(value) }
    func refreshLogin() { loginEnabled = login.enabled; loginStatus = login.statusText }
    func setLogin(_ enabled: Bool) {
        run { [self] in
            defer { refreshLogin() }
            try await login.setEnabled(enabled)
        }
    }
    func setFileShelfEnabled(_ enabled: Bool) { value.fileShelfEnabled = enabled; persist() }
    func setMenuVisible(_ visible: Bool) {
        guard !busy else { return }
        guard onMenuVisibility?(visible) == true else { feedback = "唤起快捷键不可用，暂时不能隐藏菜单栏入口。"; return }
        value.showMenuBarIcon = visible; persist()
        feedback = visible ? "菜单栏入口已显示。" : "菜单栏入口已隐藏，可用 \(value.shortcut.label) 呼出后进入设置。"
    }
    func restoreMenuPreference() { value.showMenuBarIcon = true; persist() }
    @discardableResult
    func setShortcut(_ shortcut: Shortcut) -> Bool {
        guard !busy else { return false }
        guard shortcut.isValid else { feedback = SettingsError.invalidShortcut.localizedDescription; return false }
        guard onShortcut?(shortcut) == true else { feedback = "这个快捷键无法注册，原快捷键仍保留。"; return false }
        recordingShortcut = false
        value.shortcut = shortcut; persist(); feedback = "唤起快捷键已改为 \(shortcut.label)"
        return true
    }
    func restoreDefaultShortcut() {
        guard !busy else { return }
        recordingShortcut = false
        let shortcut = BloomInstall.isPreview ? BloomInstall.previewShortcut : .standard
        if setShortcut(shortcut) { feedback = "已恢复默认快捷键：\(shortcut.label)" }
    }
    func setMonitoring(_ enabled: Bool) {
        run { [self] in
            guard let onMonitoring else { throw SettingsError.maintenance }
            try await onMonitoring(enabled)
            value.monitoringEnabled = enabled; persist()
            feedback = enabled ? "监听已开启，只记录接下来新复制的内容。" : "监听已暂停，已有历史不受影响。"
        }
    }
    func setRetention(count: Int? = nil, days: Int? = nil, bytes: Int64? = nil) {
        var candidate = value
        if let count, AppSettings.countOptions.contains(count) { candidate.maximumCount = count }
        if let days, AppSettings.dayOptions.contains(days) { candidate.maximumDays = days }
        if let bytes, AppSettings.byteOptions.contains(bytes) { candidate.maximumBytes = bytes }
        run { [self] in
            guard let onRetention else { throw SettingsError.maintenance }
            // The new policy is authoritative even if cleanup fails. Expose retry, never show the old limit as active.
            value = candidate; persist()
            try await onRetention(candidate.retentionPolicy)
            await refreshUsage(); feedback = "保留规则已生效，超限历史已清理。"
        }
    }
    func refreshUsage() async {
        do { usage = try await onUsage?() } catch { feedback = "暂时无法读取磁盘用量，请重试。" }
    }
    func prepareClearHistory() {
        run { [self] in
            guard let onClearSnapshot else { throw SettingsError.maintenance }
            clearSnapshot = try await onClearSnapshot()
            confirmingClear = true
        }
    }
    var clearConfirmationMessage: String {
        "将清除本次确认范围内的 \(clearSnapshot.count) 条历史及其图片，不可撤销。之后新增或重新采集的记录保留。已另存的灵感、提示词、草稿及系统当前剪贴板不受影响；监听开关保持不变。"
    }
    func clearHistory() {
        let snapshot = clearSnapshot
        run(maintenance: true) { [self] in
            guard let onClear else { throw SettingsError.maintenance }
            let complete = try await onClear(snapshot)
            await refreshUsage()
            feedback = complete ? "已清理确认范围内未变化的历史；灵感、提示词和监听设置不变。" : "记录已清理，部分图片清理失败，可重试文件清理。"
        }
    }
    func retryCleanup() {
        run { [self] in
            guard let onRetryCleanup else { throw SettingsError.maintenance }
            try await onRetryCleanup(); await refreshUsage(); feedback = "文件清理已完成。"
        }
    }
    func migrate(to parent: URL) {
        run(maintenance: true) { [self] in
            guard let onMigrate else { throw SettingsError.maintenance }
            migrating = true
            let task = Task { try await onMigrate(parent) { [weak self] message in Task { @MainActor in self?.feedback = message } } }
            migrationTask = task
            defer { migrationTask = nil; migrating = false }
            dataDirectory = try await task.value
            feedback = "保存位置已切换；旧位置保留迁移前副本，新内容仅写新位置。"
        }
    }
    func cancelMigration() { migrationTask?.cancel() }
    @discardableResult
    func beginDirectorySelection() -> Bool {
        guard !busy, !choosingDirectory else { return false }
        choosingDirectory = true
        onSystemInteraction?(true)
        onDirectorySelection?(true)
        return true
    }
    func endDirectorySelection() {
        guard choosingDirectory else { return }
        choosingDirectory = false
        onDirectorySelection?(false)
        onSystemInteraction?(false)
    }
    func reopenOnboarding() { onboardingStep = 0; showingOnboarding = true }
    func finishOnboarding() { value.onboardingSeen = true; persist(); showingOnboarding = false }
    func markExistingUser() { value.onboardingSeen = true; persist() }

    func configurationEdited() {
        if keyExit != nil { keyExit = nil }
        if mainURL != value.main.baseURL || mainModel != value.main.model { onMainAIConfigurationChanged?() }
        onAIConfigurationChanged?(); cancelTests(); connectionStatus.removeAll()
    }
    func previewConfiguration(for slot: ModelSlot) -> (configuration: ModelConfiguration, credentialSlot: ModelSlot) {
        var preview = value
        preview.main = ModelConfiguration(baseURL: mainURL, model: mainModel)
        preview.auxiliary = ModelConfiguration(baseURL: auxiliaryURL, model: auxiliaryModel)
        return preview.resolvedConfiguration(for: slot)
    }
    func setAuxiliaryUsesMain(_ shared: Bool) {
        guard !busy else { return }
        guard !shared || (pendingKeys.contains(.auxiliary) == false && changedServer(.auxiliary) == nil) else {
            feedback = "请先保存或还原辅助模型的修改。"
            return
        }
        value.auxiliaryUsesMain = shared; persist(); configurationEdited()
    }
    private func modelDraft(_ slot: ModelSlot) throws -> ModelConfiguration {
        let url = (slot == .main ? mainURL : auxiliaryURL).trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (slot == .main ? mainModel : auxiliaryModel).trimmingCharacters(in: .whitespacesAndNewlines)
        return ModelConfiguration(baseURL: url.isEmpty ? "" : try ModelEndpoint.normalize(url), model: model)
    }
    func changedServer(_ slot: ModelSlot) -> String? {
        persistence.changedServer(slot == .main ? mainURL : auxiliaryURL, slot: slot)
    }
    private var serverWarning: String { "接口服务器已变更。请保存新密钥，或确认沿用原密钥。" }

    func restoreProvider(_ slot: ModelSlot) {
        if slot == .main { mainURL = value.main.baseURL; mainModel = value.main.model }
        else { auxiliaryURL = value.auxiliary.baseURL; auxiliaryModel = value.auxiliary.model }
        keyInputs.removeValue(forKey: slot)
        configurationEdited()
        if feedback == serverWarning { feedback = nil }
    }

    func discardKeyDrafts() {
        for slot in ModelSlot.allCases where changedServer(slot) != nil { restoreProvider(slot) }
        keyInputs.removeAll()
        keyExit = nil
    }

    func reuseKey(_ slot: ModelSlot, for server: String) {
        guard !busy, !readingCredential, testing.isEmpty, !pendingKeys.contains(slot),
              changedServer(slot) == server, let draft = try? modelDraft(slot) else { return }
        configurationEdited()
        applyModel(draft, slot: slot)
        feedback = "已确认在 \(server) 沿用原密钥。"
    }

    private func applyModel(_ draft: ModelConfiguration, slot: ModelSlot, keyChanged: Bool = false) {
        let previous = slot == .main ? value.main : value.auxiliary
        if slot == .main { mainURL = draft.baseURL; mainModel = draft.model }
        else { auxiliaryURL = draft.baseURL; auxiliaryModel = draft.model }
        guard previous != draft || keyChanged else { return }
        onAIConfigurationChanged?()
        if slot == .main { onMainAIConfigurationChanged?(); value.main = draft }
        else { value.auxiliary = draft }
        persist()
        if slot == .main { onMainAIConfigurationReady?() }
    }

    // Moving the insertion point (including switching applications) is not
    // consent to send a previously saved credential to a different server.
    func commitOnBlur() {
        guard !busy, ModelSlot.allCases.allSatisfy({ changedServer($0) == nil }) else { return }
        _ = commitModelEdits()
    }
    @discardableResult
    func commitModelEdits() -> Bool {
        do {
            let main = try modelDraft(.main), auxiliary = try modelDraft(.auxiliary)
            guard ModelSlot.allCases.allSatisfy({ changedServer($0) == nil }) else {
                feedback = serverWarning
                return false
            }
            applyModel(main, slot: .main)
            applyModel(auxiliary, slot: .auxiliary)
            if feedback == serverWarning { feedback = nil }
            return true
        } catch { feedback = error.localizedDescription; return false }
    }
    // This is only session-local display information, never a reason to read Keychain.
    // On launch an existing key is unknown, not absent. Read only on explicit use.
    func keyDisplayStatus(_ slot: ModelSlot) -> String {
        pendingKeys.contains(slot) ? "新密钥尚未保存" : (keyMasks[slot] ?? "未读取（使用时检查）")
    }
    func saveKey(_ slot: ModelSlot) { saveKeys([slot]) }

    func saveKeys(_ slots: [ModelSlot], then finish: (() -> Void)? = nil) {
        guard !busy, !readingCredential, testing.isEmpty else { return }
        let edits = slots.compactMap { slot -> (ModelSlot, String)? in
            guard let secret = keyInputs[slot], !secret.isEmpty else { return nil }
            return (slot, secret)
        }
        guard !edits.isEmpty else { return }
        guard edits.allSatisfy({ $0.1.rangeOfCharacter(from: .whitespacesAndNewlines) == nil }) else {
            feedback = "密钥中含有空格或换行，请检查后再保存。"
            return
        }
        let configurations: [(ModelSlot, String, ModelConfiguration)]
        do {
            configurations = try edits.map { ($0.0, $0.1, try modelDraft($0.0)) }
        } catch { feedback = error.localizedDescription; return }
        run { [self] in
            for (slot, secret, configuration) in configurations {
                onAIConfigurationChanged?()
                // Keep the old server out of background work while its Keychain
                // entry is being replaced. A failed write keeps the old pair.
                let previous = value
                if changedServer(slot) != nil {
                    if slot == .main { onMainAIConfigurationChanged?(); value.main = .init() }
                    else { value.auxiliary = .init() }
                }
                do { try await credentials.write(secret, slot: slot) }
                catch {
                    if slot == .main { value.main = previous.main }
                    else { value.auxiliary = previous.auxiliary }
                    throw error
                }
                applyModel(configuration, slot: slot, keyChanged: true)
                keyMasks[slot] = ModelEndpoint.maskedKey(secret)
                if keyInputs[slot] == secret { keyInputs[slot] = "" }
                configurationEdited()
            }
            feedback = BloomInstall.isPreview ? "密钥已更新，退出体验版后清除。" : "密钥已保存到系统钥匙串。"
            if pendingKeys.isEmpty { finish?() }
        }
    }
    func removeKey(_ slot: ModelSlot) {
        guard !readingCredential, testing.isEmpty else { return }
        run { [self] in
            onAIConfigurationChanged?()
            try await credentials.remove(slot)
            if slot == .main { onMainAIConfigurationChanged?() }
            keyInputs[slot] = ""; keyMasks[slot] = "未配置"; configurationEdited(); feedback = "密钥已移除，本地功能仍可用。"
        }
    }
    // Never called by connection testing, navigation or model requests.
    func recoverKeyAccess(_ slot: ModelSlot) {
        guard !busy, !readingCredential, testing.isEmpty, commitModelEdits() else { return }
        let credentialSlot = value.resolvedConfiguration(for: slot).credentialSlot
        let expected = revision
        busy = true; readingCredential = true
        feedback = "正在处理旧密钥访问；此操作不会调用模型。"
        let protection = onSystemInteraction
        protection?(true)
        recoveryTask = Task { [weak self] in
            defer {
                self?.busy = false; self?.readingCredential = false; self?.recoveryTask = nil
                protection?(false)
            }
            do {
                guard let self else { return }
                let key = try await credentials.authorize(credentialSlot)
                try Task.checkCancellation()
                guard revision == expected else { return }
                guard let key else { throw SettingsError.missingKey }
                keyMasks[credentialSlot] = ModelEndpoint.maskedKey(key)
                credentialHelp.remove(slot)
                feedback = "密钥访问已恢复。请主动测试连接或返回对话重新发送，本次未调用模型。"
                connectionStatus[slot] = "密钥访问已恢复，尚未测试连接。"
            } catch {
                guard let self, !Task.isCancelled, revision == expected else { return }
                credentialHelp.insert(slot)
                feedback = (error as? SettingsError)?.localizedDescription ?? "密钥访问未恢复，原有配置保留。"
            }
        }
    }
    func testConnection(_ slot: ModelSlot, checkCapability: Bool = false) {
        guard !busy, !readingCredential, testing.isEmpty else { return }
        // A capability probe only inspects the selected model. Saving settings
        // here could resume unrelated tasks waiting for a new model configuration.
        var effective = previewConfiguration(for: slot)
        let input = keyInputs[effective.credentialSlot] ?? ""
        let testingDraft = !input.isEmpty
        if !testingDraft {
            if changedServer(effective.credentialSlot) != nil {
                connectionStatus[slot] = serverWarning
                return
            }
            if !checkCapability {
                guard commitModelEdits() else { return }
                effective = value.resolvedConfiguration(for: slot)
            }
        }
        // Reject incomplete configuration before asking the system for credentials.
        do {
            guard input.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                connectionStatus[slot] = "新密钥含有空格或换行，请检查后再测试。"
                return
            }
            _ = try ModelEndpoint.normalize(effective.configuration.baseURL)
            guard !effective.configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SettingsError.missingModel }
        } catch {
            connectionStatus[slot] = error.localizedDescription
            return
        }
        let expected = revision
        testing.insert(slot); connectionStatus[slot] = checkCapability ? "正在准备助手自检…" : "正在测试连接…"
        // Authorization and the ensuing network request form one protected UI operation.
        // Hold the guard until the result/error is published, not only until Keychain returns.
        let systemInteraction = onSystemInteraction
        systemInteraction?(true)
        connectionTasks[slot] = Task { [weak self, tester] in
            defer { systemInteraction?(false) }
            do {
                guard let self else { return }
                let key: String
                if testingDraft { key = input }
                else if let saved = try await readTestCredential(effective.credentialSlot) { key = saved }
                else { throw SettingsError.missingKey }
                try Task.checkCancellation()
                let summary: String
                if checkCapability {
                    let report = try await ModelSelfCheck().run(configuration: effective.configuration, key: key) { [weak self] index, label in
                        await self?.showSelfCheckProgress(slot: slot, revision: expected, index: index, label: label)
                    }
                    summary = report.summary
                } else {
                    let result = try await tester.test(configuration: effective.configuration, key: key)
                    summary = "连接成功 · \(Int(result.elapsedMilliseconds))ms · \(result.attempts) 次请求"
                        + (result.totalTokens.map { " · \($0) tokens" } ?? " · 服务未提供用量")
                }
                guard revision == expected, !Task.isCancelled else { return }
                connectionStatus[slot] = summary + (testingDraft ? " · 新密钥尚未保存" : "")
                credentialHelp.remove(slot)
                if !testingDraft, !checkCapability, effective.credentialSlot == .main { onMainAIConfigurationReady?() }
            } catch {
                guard let self, revision == expected, !Task.isCancelled else { return }
                let reason = (error as? SettingsError)?.localizedDescription ?? "连接失败，请检查网络和接口配置。"
                connectionStatus[slot] = (checkCapability ? "自检未完成。" : "") + reason
                if let error = error as? SettingsError, error.isCredentialIssue { credentialHelp.insert(slot) }
            }
            self?.testing.remove(slot); self?.connectionTasks.removeValue(forKey: slot)
        }
    }
    private func showSelfCheckProgress(slot: ModelSlot, revision expected: Int, index: Int, label: String) {
        guard revision == expected, !Task.isCancelled else { return }
        connectionStatus[slot] = "检查中 · \(index)/10 · \(label)"
    }

    func cancelTests() {
        revision += 1
        if let recoveryTask { recoveryTask.cancel(); feedback = "已取消恢复，原有密钥保持不变。" }
        for task in connectionTasks.values { task.cancel() }
        for slot in testing { connectionStatus[slot] = "测试已取消" }
        connectionTasks.removeAll(); testing.removeAll()
    }
    private func readTestCredential(_ slot: ModelSlot) async throws -> String? {
        try Task.checkCancellation()
        readingCredential = true
        onSystemInteraction?(true)
        defer { readingCredential = false; onSystemInteraction?(false) }
        let key = try await credentials.readWithoutInteraction(slot)
        // A Keychain system dialog may outlive cancellation or leaving this page.
        // Its late result must not update the UI or start a network request.
        try Task.checkCancellation()
        keyMasks[slot] = key.map(ModelEndpoint.maskedKey) ?? "未配置"
        return key
    }
    func leaveSettings() {
        cancelTests(); discardKeyDrafts(); recordingShortcut = false
        _ = commitModelEdits()
    }
    private func run(maintenance: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; maintaining = maintenance; feedback = nil
        onSystemInteraction?(true)
        Task { [self] in
            defer { busy = false; maintaining = false; onSystemInteraction?(false) }
            do { try await action() }
            catch is CancellationError { feedback = "操作已取消，原数据保留。" }
            catch { feedback = (error as? LocalizedError)?.errorDescription ?? "操作未完成，请检查磁盘、权限或系统状态后重试。" }
        }
    }
}
