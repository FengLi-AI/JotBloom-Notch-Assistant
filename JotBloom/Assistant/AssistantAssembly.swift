import AppKit
import Combine
import JotBloomCore

/// App-owned lifetime. Every write goes through the coordinator before shutdown
/// or moving the database; no assistant service reads clipboard history.
@MainActor
final class AssistantAssembly {
    let coordinator: AssistantCoordinator
    let viewModel: AssistantViewModel
    let island = AssistantIslandController()
    let drop = AssistantDropCoordinator()
    let menuDrop = AssistantMenuDrop()
    private var startup: Task<Void, Never>?
    private var sleepPause: Task<Void, Never>?
    private var taskObservation: AnyCancellable?
    private var quietObservation: AnyCancellable?
    private var discoveryObservation: AnyCancellable?
    private var discoveryCapsule: (id: UUID, discovery: String)?
    var onPendingChanged: (Bool) -> Void = { _ in }
    private var taskNeedsAttention = false
    private var eventIDs: [String: Set<UUID>] = [:]
    private var paused = false
    private var observers: [NSObjectProtocol] = []
    private var approvalQuestions: [UUID: String] = [:]
    private var reminderEvents: [UUID: [String]] = [:]
    private var reminderContents: [UUID: ([AssistantReminder], Bool)] = [:]
    private var dropWrites: [String: Task<Void, Never>] = [:]
    var hasPendingWrites: Bool { !dropWrites.isEmpty || menuDrop.hasPendingWrites || coordinator.hasPendingWrites }
    private var failedDrops: [String: (String, [AssistantAttachment])] = [:]
    var openTask: (String) -> Bool = { _ in false }
    var openTasks: () -> Bool = { false }
    var openSettings: () -> Bool = { false }
    var canInteract: () -> Bool = { false }
    var panelVisible: () -> Bool = { false }

    init(store: JotBloomStore, chat: ChatViewModel, defaults: UserDefaults = .standard) {
        coordinator = AssistantCoordinator(store: store, defaults: defaults)
        viewModel = AssistantViewModel(coordinator: coordinator)
        viewModel.onSystemInteraction = { [weak chat] active in chat?.onSystemInteraction?(active) }
        coordinator.modelConfigured = { [weak chat] in chat?.configured == true }
        coordinator.memory.onNoteCreated = { [weak chat] id in chat?.onSummaryCreated?(id) }
        chat.onSubmitTask = { [weak coordinator] input, attachments, token, session, prompt in
            guard let coordinator else { throw AssistantError.unavailable }
            return try await coordinator.submitChat(input: input, attachments: attachments, token: token, session: session, systemPrompt: prompt)
        }
        chat.chatMemoryStrictMode = { [weak coordinator] in coordinator?.agentSettings.mode != .balanced }
        chat.onRoute = { [weak coordinator] turn, history, allowNote in
            guard let coordinator else { return .chat }
            return try await coordinator.routeChat(turn, history: history, allowNote: allowNote)
        }
        coordinator.onUpdate = { [weak self] task in self?.updated(task) }
        coordinator.onReminder = { [weak self] values, missed in self?.showReminders(values, missed: missed) }
        coordinator.reminders.onIncompleteSeries = { [weak self] in
            self?.viewModel.feedback = "有重复提醒的计划不完整，已保留并稍后重试。其他提醒照常送达。"
        }
        discoveryObservation = coordinator.$discoveries.sink { [weak self] values in
            guard let self else { return }
            self.island.discoveryGlow = !values.isEmpty
            if let capsule = self.discoveryCapsule, !values.contains(where: { $0.id == capsule.discovery }) {
                self.island.resolve([capsule.id]); self.discoveryCapsule = nil
            }
        }
        coordinator.onImportantDiscovery = { [weak self] value in
            guard let self, !self.paused, self.island.gate.allowsPresentation else { return }
            let id = UUID()
            if let prior = self.discoveryCapsule { self.island.resolve([prior.id]) }
            self.discoveryCapsule = (id, value.id)
            self.island.receive(.init(id: id, priority: .received, tone: .orange, compactText: value.text, title: "萌生发现", body: value.text, actions: [.init("showUpdates", "查看")], policy: .completed))
        }
        coordinator.onReceived = { [weak self] task in self?.received(task) }
        taskObservation = coordinator.$tasks.sink { [weak self] tasks in
            guard let self else { return }
            self.island.setRunning(tasks.contains { $0.status == .running })
            self.taskNeedsAttention = tasks.contains { $0.status.group == .attention }
            self.refreshPending()
            let active = Set(tasks.filter { !$0.status.isTerminal }.map(\.id))
            for (event, stored) in self.reminderContents {
                let remaining = stored.0.filter { value in (active.contains(value.taskID) || value.recurring) && self.coordinator.deliveredReminders.contains { $0.id == value.id } }
                if remaining.count != stored.0.count {
                    self.island.resolve([event]); self.reminderEvents[event] = nil; self.reminderContents[event] = nil
                    if !remaining.isEmpty { self.showReminders(remaining, missed: stored.1) }
                }
            }
            for id in Array(self.eventIDs.keys) where !active.contains(id) {
                if self.island.activities?.enabled == true, tasks.contains(where: { $0.id == id && ($0.status == .completed || $0.status == .failed) }) { continue }
                self.island.resolve(self.eventIDs.removeValue(forKey: id) ?? [])
            }
        }
        drop.allowed = { [weak self] in
            guard let self else { return false }
            return !self.paused && self.coordinator.ready && self.canInteract() && self.island.gate.allowsPresentation
        }
        drop.receive = { [weak self] input, attachments, id in self?.receiveDrop(input, attachments: attachments, id: id) }
        menuDrop.allowed = { [weak self] in
            guard let self else { return false }
            // Unlike passive island notifications this is a deliberate user action.
            return !self.paused && self.coordinator.ready && self.canInteract()
        }
        menuDrop.receive = { [weak self] input, attachments, id in self?.receiveDrop(input, attachments: attachments, id: id) }
        menuDrop.feedback = { [weak self] success, message in
            self?.island.receive(.init(priority: success ? .received : .failed, tone: success ? .green : .red,
                                      compactText: message, title: message, policy: success ? .received : .init(seconds: 8, keepsPending: false)))
        }
        island.onPendingChanged = { [weak self] _ in self?.refreshPending() }
        quietObservation = coordinator.agentSettings.$quiet.removeDuplicates().sink { [weak self] in self?.island.quiet = $0 }
        island.gate.panelIsVisible = { [weak self] in self?.panelVisible() == true }
        island.modernEvent = { [weak self] value, center in self?.deliver(value, to: center) }
        island.onAction = { [weak self] action, events in
            guard let self, self.canInteract() else { return false }
            if action.id == "dismiss" { return true }
            if action.id == "update" { StudioUpdater.shared.present(); return true }
            if action.id == "returnToCodex", !events.isEmpty, events.allSatisfy({ $0.codexSource == .desktop }) {
                // The click is the only action that can transfer focus. Never
                // launch a closed host, or guess which terminal is associated.
                let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
                return apps.count == 1 && apps[0].activate(options: [])
            }
            if action.id == "stopSeries", let taskID = events.first?.taskID,
               let next = self.coordinator.tasks.first(where: { $0.id == taskID })?.plan?.reminders.first {
                Task { do { try await self.coordinator.changeRecurrence(taskID, .stop, expected: next) }
                    catch { self.viewModel.feedback = error.localizedDescription } }
                return false
            }
            if ["ack", "snooze"].contains(action.id) {
                let ids = events.flatMap { self.reminderEvents[$0.id] ?? [] }
                Task {
                    do {
                        try await self.coordinator.resolveReminders(ids, snooze: action.id == "snooze")
                        self.island.resolve(Set(events.map(\.id)))
                        for event in events { self.reminderEvents[event.id] = nil; self.reminderContents[event.id] = nil }
                    } catch { self.viewModel.feedback = error.localizedDescription }
                }
                return false
            }
            if ["approveOnce", "declineAgent"].contains(action.id), let event = events.first, let taskID = event.taskID, let question = self.approvalQuestions[event.id] {
                Task {
                    do { try await self.coordinator.answerAgent(taskID, question: question, decision: action.id == "approveOnce" ? .once : .decline)
                        self.island.resolve([event.id]); self.approvalQuestions[event.id] = nil
                    } catch { self.viewModel.feedback = error.localizedDescription }
                }; return false
            }
            if action.id == "undoReminder", let id = events.first?.taskID {
                Task { _ = await self.viewModel.cancel(id) }; return false
            }
            if action.id == "showUpdates" { _ = self.openTasks(); return false }
            if action.id == "settings" { _ = self.openSettings(); return false }
            if action.id == "retry", let id = events.first?.taskID, let payload = self.failedDrops[id] {
                self.receiveDrop(payload.0, attachments: payload.1, id: id); return true
            }
            if let id = events.first?.taskID { _ = self.openTask(id); return false }
            return false
        }
    }
    private func deliver(_ content: IslandContent, to center: StudioActivityCenter) {
        let id = content.id.uuidString
        if let stored = reminderContents[content.id], let reminder = stored.0.first {
            let recurring = reminder.recurring
            let item = NotchNotice(id: id, kind: .reminder, source: stored.1 ? "错过的提醒" : "定时提醒",
                                   title: reminder.title, primary: recurring ? "完成本次" : "完成",
                                   secondary: recurring ? "查看任务" : "10 分钟后",
                                   detail: AssistantDates.text(reminder.fireAt))
            center.post(item) { [weak self, weak center] secondary in
                guard let self, canInteract(), reminderEvents[content.id] == [reminder.id] else { return false }
                if secondary && recurring {
                    center?.closeInbox()
                    return openTask(reminder.taskID)
                }
                do {
                    try await coordinator.resolveReminders([reminder.id], snooze: secondary, snoozeMinutes: 10)
                    reminderEvents[content.id] = nil
                    reminderContents[content.id] = nil
                    return true
                } catch { viewModel.feedback = error.localizedDescription; return false }
            }
            return
        }
        // No ambient approval or intermediate "working" toast. Decisions
        // require reviewing the actual, current question in its task.
        let action = content.actions.first?.id
        if content.priority == .received && content.taskID != nil && action != "showUpdates" { return }
        let kind: NotchNotice.Kind
        switch content.priority {
        case .blocker: kind = .decision
        case .failed: kind = .failed
        case .completed: kind = .completed
        default: kind = .reply
        }
        let title = content.taskID == nil ? content.compactText : content.title
        let cta = action == "settings" ? "去设置" : kind == .completed ? "查看结果" :
            kind == .decision ? "查看并处理" : content.taskID != nil ? "查看任务" : "查看"
        let waiting = content.taskID.map { center.awaiting.remove($0) != nil } ?? false
        center.post(.init(id: id, kind: kind, source: "萌生助手", title: title,
                          primary: cta, detail: content.taskID == nil ? "" : content.compactText),
                    untilResolved: kind == .decision && content.taskID != nil, waiting: waiting) { [weak self, weak center] _ in
            guard let self, canInteract() else { return false }
            center?.closeInbox()
            if action == "settings" { return openSettings() }
            if let id = content.taskID { return openTask(id) }
            return openTasks()
        }
    }

    func start() {
        island.start()
        for name in [NSNotification.Name.NSSystemClockDidChange, NSNotification.Name.NSSystemTimeZoneDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.coordinator.reminders.refresh(missed: true); await self?.coordinator.refreshDiscoveries() }
            })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sleepPause = Task { @MainActor in await self?.pauseAndDrain() } }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                await self?.sleepPause?.value; self?.resume()
                await self?.coordinator.reminders.refresh(missed: true)
            }
        })
        startup = Task { [weak self] in
            await self?.coordinator.start()
            // Reviewing the preview should not launch the user's installed
            // agent. It remains available through explicit detection in Settings.
            guard !BloomInstall.isPreview, !Task.isCancelled else { return }
            await self?.coordinator.checkAgent()
        }
    }
    func configureLanguage(credentials: any CredentialStoring, settings: @escaping () -> AppSettings) {
        coordinator.understand = { input in
            let config = settings().main
            guard let key = try await credentials.readWithoutInteraction(.main) else { throw SettingsError.missingKey }
            let brief = try await TaskUnderstandingService().understand(input, configuration: config, key: key)
            guard settings().main == config else { throw CancellationError() }
            return brief
        }
        coordinator.interpretReminderEdit = { context in
            let config = settings().main
            guard let key = try await credentials.readWithoutInteraction(.main) else { throw SettingsError.missingKey }
            let edit = try await ReminderEditService().interpret(context, configuration: config, key: key)
            guard settings().main == config else { throw CancellationError() }
            return edit
        }
        coordinator.routeIntent = { input, previous, allowNote in
            let appSettings = settings(), resolved = appSettings.resolvedConfiguration(for: .auxiliary)
            let config = resolved.credentialSlot == .main ? resolved.configuration : appSettings.main
            guard let key = try? await credentials.readWithoutInteraction(.main) else { return .chat }
            return await IntentRouter().route(input, previous: previous, allowNote: allowNote, configuration: config, key: key)
        }
        coordinator.suggestMemory = { [weak coordinator] evidence in
            let resolved = settings().resolvedConfiguration(for: .auxiliary)
            guard let key = try await credentials.readWithoutInteraction(resolved.credentialSlot) else { throw SettingsError.missingKey }
            guard coordinator?.memory.paused == false else { return nil }
            return try await MemorySuggester.suggest(evidence,configuration: resolved.configuration,key: key)
        }
        coordinator.executionModel = { context in
            let config = await MainActor.run { settings().main }
            guard let key = try await credentials.readWithoutInteraction(.main) else { throw SettingsError.missingKey }
            let result = try await TaskExecutionService().next(context, configuration: config, key: key)
            guard await MainActor.run(body: { settings().main == config }) else { throw CancellationError() }
            return result
        }
        coordinator.supervisionModel = { context in
            let config = await MainActor.run { settings().main }
            guard let key = try await credentials.readWithoutInteraction(.main) else { throw SettingsError.missingKey }
            let result = try await AgentSupervisor.evaluate(context, configuration: config, key: key)
            guard await MainActor.run(body: { settings().main == config }) else { throw CancellationError() }
            return result
        }
    }
    private func updated(_ task: AssistantTask) {
        if task.status == .waitingUser, task.scope != nil {
            Task { [weak self] in
                guard let self else { return }
                let question = try? await self.coordinator.executionDetails(task.id).question
                guard self.coordinator.tasks.contains(where: { $0.id == task.id && $0.status == .waitingUser && $0.updatedAt == task.updatedAt }) else { return }
                self.presentUpdated(task, question: question)
            }
        } else { presentUpdated(task) }
    }
    private func presentUpdated(_ task: AssistantTask, question: AssistantRuntimeQuestion? = nil) {
        island.resolve(eventIDs.removeValue(forKey: task.id) ?? [])
        if task.status == .cancelled { island.activities?.awaiting.remove(task.id) }
        guard !paused else { return }
        let text: String
        let action: IslandAction
        switch task.status {
        case .understanding: text = "正在理解"; action = .init("task", "查看任务")
        case .needsInfo: text = "有几件事想确认"; action = .init("task", "回答")
        case .planReady: text = "计划准备好了"; action = .init("task", "看计划")
        case .scheduled: text = "已设好：" + (task.brief?.recurrence.map { $0.label + "，下一次 " } ?? "") + (task.plan?.reminders.first.map(AssistantDates.text) ?? "提醒"); action = .init("undoReminder", "撤销")
        case .failed: text = task.scope == nil ? "没能理解，可以重试或改写" : "没做成，已有结果保留"; action = .init("task", "查看")
        case .completed: text = "结果写好了"; action = .init("task", "查看结果")
        case .waitingUser:
            text = task.errorCode == "modelNotConfigured" ? "先配置模型，助手才能理解任务" : question?.text.components(separatedBy: "\n").first ?? "有件事需要你决定"
            action = task.errorCode == "modelNotConfigured" ? .init("settings", "去设置") : .init("task", "查看并处理")
        case .interrupted: text = "任务已中断，进度保留"; action = .init("task", "继续或结束")
        default: return
        }
        let id = UUID(); eventIDs[task.id, default: []].insert(id)
        let approval = question?.kind == "approval"
        if approval { approvalQuestions[id] = question?.id }
        let actions: [IslandAction] = approval ? [.init("declineAgent", "不允许"), .init("approveOnce", "允许这一次"), .init("task", "查看详情")] : [action]
        island.receive(.init(id: id, taskID: task.id, priority: task.status.group == .attention ? .blocker : task.status == .failed ? .failed : task.status == .completed ? .completed : .received,
            tone: task.status == .failed ? .red : task.status == .completed ? .green : task.status.group == .attention ? .orange : .blue,
            compactText: text, title: task.title, body: task.status == .scheduled ? text + "\n助手只在萌生运行时工作。退出或关机后不会提醒。" : question?.text ?? task.resultSummary ?? text, actions: actions,
            policy: task.status.group == .attention ? .blocker : .completed))
    }
    private func showReminders(_ values: [AssistantReminder], missed: Bool) {
        if island.activities?.enabled == true, values.count > 1 {
            for value in values { showReminders([value], missed: missed) }
            return
        }
        let id = UUID(); reminderEvents[id] = values.map(\.id); reminderContents[id] = (values, missed)
        let text = missed ? "你不在时错过了 \(values.count) 个提醒" : values.count == 1 ? values[0].title : "\(values.count) 件事到提醒时间了"
        let actions: [IslandAction]
        if values.count == 1, values[0].recurring, !values[0].endsSeries {
            actions = [.init("ack", "跳过这次"), .init("stopSeries", "停止重复")]
        } else if values.contains(where: \.recurring) {
            actions = [.init("ack", "知道了"), .init("showUpdates", "查看任务")]
        } else { actions = [.init("snooze", "晚点再说"), .init("ack", "知道了")] }
        island.receive(.init(id: id, taskID: values.count == 1 ? values[0].taskID : nil, priority: .reminder, tone: .blue,
            compactText: text, title: text, body: values.map { $0.title + " · " + AssistantDates.text($0.fireAt) }.joined(separator: "\n"),
            actions: actions, policy: .reminder))
    }
    private func received(_ task: AssistantTask) {
        guard !paused else { return }
        ApplicationExtensionHost.shared.module?.captureFeedback(.received)
        guard !panelVisible() else { return }
        let missing = task.errorCode == "modelNotConfigured"
        let eventID = UUID()
        eventIDs[task.id, default: []].insert(eventID)
        island.receive(.init(id: eventID, taskID: task.id, priority: missing ? .blocker : .received,
                             tone: missing ? .orange : .blue,
                             compactText: missing ? "先配置模型，助手才能理解任务" : "收到了，已保存",
                             title: task.title, body: missing ? "交办内容已保存，先配置模型服务。" : "交办内容已保存，尚未开始执行。",
                             actions: missing ? [.init("settings", "去设置")] : [.init("task", "查看任务")],
                             policy: missing ? .blocker : .received))
    }
    private func receiveDrop(_ input: String, attachments: [AssistantAttachment], id: String) {
        guard dropWrites[id] == nil else { return }
        dropWrites[id] = Task { [weak self] in
            guard let self else { return }
            defer { self.dropWrites[id] = nil }
            do {
                try await self.coordinator.receive(input: input, source: attachments.isEmpty ? .notchText : .notchFiles,
                                                   attachments: attachments, id: id)
                self.failedDrops[id] = nil
            } catch {
                if self.failedDrops.count < 16 { self.failedDrops[id] = (input, attachments) }
                self.viewModel.feedback = "任务未能保存，原内容未修改。请重试。"
                self.island.receive(.init(taskID: id, priority: .failed, tone: .red, compactText: "任务未能保存，请重试",
                                         title: "任务未能保存", body: "原内容未修改。", actions: [.init("retry", "重试")], policy: .failed))
            }
        }
    }
    func refreshPending() { onPendingChanged(taskNeedsAttention || island.needsIndicator) }
    func refreshPresentation() { island.gate.refresh() }
    func pauseAndDrain() async {
        paused = true; drop.cancel(); await menuDrop.drain()
        await startup?.value
        for write in Array(dropWrites.values) { await write.value }
        await coordinator.pauseAndDrain()
    }
    func resume() { paused = false; coordinator.resume() }
    func stop() {
        paused = true; startup?.cancel(); coordinator.stopDiscoveryTimer(); coordinator.reminders.stop(); drop.stop(); menuDrop.stop(); island.stop()
        for token in observers { NotificationCenter.default.removeObserver(token); NSWorkspace.shared.notificationCenter.removeObserver(token) }
        observers.removeAll()
    }
}
