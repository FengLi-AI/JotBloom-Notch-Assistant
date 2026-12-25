import XCTest
@testable import JotBloomCore

@MainActor
final class ChatTests: XCTestCase {
    private var directory: URL!
    private var store: JotBloomStore!
    override func setUp() async throws { directory = try TestTemporaryDirectory.make(); store = try JotBloomStore(dataDirectoryURL: directory) }
    override func tearDown() async throws { store.close(); TestTemporaryDirectory.remove(directory) }
    private func completed(_ text: String = "问题") async throws -> ChatTurn {
        var row = try await store.submitChat(text, token: UUID().uuidString, source: .aiChat)
        row.answer = "完整回答"; row.status = .complete; try await store.updateChat(row); return row
    }
    private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<400 { if predicate() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("Timed out waiting for isolated fixture"); throw ChatError.busy
    }
    func testAtomicSubmissionClearsOnlySourceAndIsIdempotent() async throws {
        try store.persistDraftSynchronously(kind: .inspiration, content: "灵感草稿", updatedAtUTCms: 1)
        try store.persistDraftSynchronously(kind: .aiChat, content: "聊天草稿", updatedAtUTCms: 1)
        let row = try await store.submitChat("灵感草稿", token: "once", source: .inspiration)
        let duplicate = try await store.submitChat("灵感草稿", token: "once", source: .inspiration)
        let page = try await store.chatPage()
        XCTAssertEqual(row, duplicate); XCTAssertEqual(page.turns.count, 1)
        XCTAssertNil(try store.loadDraftSynchronously(kind: .inspiration))
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "聊天草稿")
        do { _ = try await store.submitChat("重复并发", token: "second", source: .aiChat); XCTFail() } catch { XCTAssertEqual(error as? ChatError, .busy) }
    }
    func testRecoveryKeepsPartialAndNeverAddsItToContext() async throws {
        _ = try await completed()
        var partial = try await store.submitChat("第二问", token: "partial", source: .aiChat)
        partial.answer = "已收到一半"; partial.status = .streaming; try await store.updateChat(partial)
        store.close(); store = try JotBloomStore(dataDirectoryURL: directory)
        let page = try await store.chatPage(recover: true), context = try await store.chatContext()
        XCTAssertEqual(page.turns.last?.status, .interrupted); XCTAssertEqual(page.turns.last?.answer, "已收到一半")
        XCTAssertEqual(context.count, 1)
    }
    func testRetryReusesTurnAndRejectsLateOldAttempt() async throws {
        var row = try await store.submitChat("问题", token: "one", source: .aiChat)
        row.answer = "旧片段"; row.status = .stopped; try await store.updateChat(row)
        var retry = try await store.retryChat(row)
        XCTAssertEqual(retry.id, row.id); XCTAssertEqual(retry.answer, "旧片段"); XCTAssertNotEqual(retry.attempt, row.attempt)
        row.status = .complete
        do { try await store.updateChat(row); XCTFail() } catch { XCTAssertEqual(error as? ChatError, .stale) }
        retry.answer = "新完整回答"; retry.status = .complete; try await store.updateChat(retry)
        let page = try await store.chatPage(); XCTAssertEqual(page.turns.count, 1); XCTAssertEqual(page.turns[0].answer, retry.answer)
    }
    func testNewConversationArchivesChatAndRejectsOldWrite() async throws {
        let row = try await completed()
        try store.persistDraftSynchronously(kind: .inspiration, content: "保留", updatedAtUTCms: 1)
        try store.persistDraftSynchronously(kind: .aiChat, content: "清空", updatedAtUTCms: 1)
        try await store.newChat()
        let page = try await store.chatPage(); XCTAssertTrue(page.turns.isEmpty)
        XCTAssertNil(try store.loadDraftSynchronously(kind: .aiChat)); XCTAssertEqual(try store.loadDraftSynchronously(kind: .inspiration)?.content, "保留")
        do { try await store.updateChat(row); XCTFail() } catch { XCTAssertEqual(error as? ChatError, .stale) }
        try await store.selectChat(row.session)
        let restored = try await store.chatPage()
        XCTAssertEqual(restored.turns, [row])
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "清空")
    }
    func testChatPagesFiftyWithoutOverlap() async throws {
        for index in 0..<103 { _ = try await completed("问题\(index)") }
        let first = try await store.chatPage(), second = try await store.chatPage(before: first.turns.first!.id)
        let third = try await store.chatPage(before: second.turns.first!.id)
        XCTAssertEqual(first.turns.count, 50); XCTAssertEqual(second.turns.count, 50); XCTAssertEqual(third.turns.count, 3)
        XCTAssertTrue(first.hasMore); XCTAssertFalse(third.hasMore)
        XCTAssertEqual(Set((first.turns + second.turns + third.turns).map(\.id)).count, 103)
    }
    func testV4UpgradeHasRecoverableBackupAndRejectsFuture() throws {
        let oldDirectory = directory.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
        let url = oldDirectory.appendingPathComponent(DataDirectoryResolver.databaseFileName)
        let db = try SQLiteConnection(databaseURL: url)
        try DatabaseMigrator.createVersionTwo(db); try DatabaseMigrator.migrateVersionTwoToThree(db)
        try DatabaseMigrator.migrateVersionThreeToFour(db)
        try db.execute("INSERT INTO drafts(kind,content,updated_at_utc_ms) VALUES('ai_chat','升级前草稿',1)", operation: "fixture")
        db.close()
        let upgraded = try JotBloomStore(dataDirectoryURL: oldDirectory); defer { upgraded.close() }
        XCTAssertEqual(try upgraded.schemaVersionSynchronously(), DatabaseMigrator.currentVersion)
        XCTAssertEqual(try upgraded.loadDraftSynchronously(kind: .aiChat)?.content, "升级前草稿")
        let backup = try SQLiteConnection(databaseURL: url.appendingPathExtension("bak-v4"), readOnly: true); defer { backup.close() }
        XCTAssertEqual(try backup.userVersion(), 4)
    }
    func testRequestBudgetKeepsThreeAndUsesMainChatOptions() throws {
        let row = ChatTurn(id: 1, session: "s", token: "t", attempt: "a", user: String(repeating: "字", count: 1100), answer: "答", timestamp: 1, status: .complete)
        let messages = try ChatContext.messages(history: Array(repeating: row, count: 10), input: "问题")
        XCTAssertGreaterThanOrEqual(messages.count, 8); XCTAssertLessThan(messages.count, 22)
        XCTAssertThrowsError(try ChatContext.messages(history: Array(repeating: row, count: 3), input: String(repeating: "字", count: 8000)))
        let request = try ChatContext.request(configuration: ModelConfiguration(baseURL: "https://api.deepseek.com", model: "deepseek-v4-flash"), key: "fixture-not-a-key", messages: messages)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertEqual(json["stream"] as? Bool, true); XCTAssertEqual(json["max_tokens"] as? Int, 2048)
        XCTAssertEqual(json["temperature"] as? Double, 0.8); XCTAssertEqual((json["thinking"] as? [String: String])?["type"], "disabled")
        let flash = try ChatContext.request(configuration: .init(baseURL: "https://api.deepseek.com/v1", model: "deepseek-flash"), key: "fixture", messages: messages)
        let flashJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(flash.httpBody)) as? [String: Any])
        XCTAssertEqual((flashJSON["thinking"] as? [String: String])?["type"], "disabled")
        XCTAssertEqual(flashJSON["max_tokens"] as? Int, 2048)
        let other = try ChatContext.request(configuration: ModelConfiguration(baseURL: "https://example.com/v1", model: "deepseek-v4-flash"), key: "fixture", messages: messages)
        let otherJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: other.httpBody!) as? [String: Any]); XCTAssertNil(otherJSON["thinking"])
    }
    func testChatCreatesWeeklyReminderThenSkipsAndCancelsOriginalWithoutNewTask() async throws {
        let coordinator = AssistantCoordinator(store: store)
        let keys = ChatCredentialsFixture(key: "fixture")
        let chatTransport = ChatTransportFixture(mode: .success)
        let chat = ChatViewModel(store: store, credentials: keys, configuration: {
            .init(baseURL: "https://example.invalid/v1", model: "fixture")
        }, transport: chatTransport)
        coordinator.modelConfigured = { true }
        var understandingCalls = 0
        coordinator.understand = { _ in
            understandingCalls += 1
            return .init(title: "周报提醒", summary: "提醒写周报", deliverable: "提醒", requester: "用户", questions: [], assumptions: [], keywords: [], doneCriteria: "", approach: [], needsWork: false, needsCodex: false, needsNetwork: false, recurrence: .init(frequency: .weekly, weekdays: [5], time: "17:00"))
        }
        coordinator.routeIntent = { text, _, allow in
            if text.contains("免了") {
                return IntentResultValidator.parse(#"{"intent":"reminder","confidence":"high","action":"skip","reference":"named","subject":"周报"}"#, input: text, allowNote: allow)
            }
            return .task
        }
        chat.onRoute = { try await coordinator.routeChat($0, history: $1, allowNote: $2) }
        await coordinator.start()
        await chat.start()
        func send(_ text: String) async throws {
            chat.draft = text; chat.send()
            try await wait { !chat.busy }
        }
        try await send("每周五下午5点提醒我写周报")
        try await wait { coordinator.tasks.first?.status == .scheduled }
        let original = try XCTUnwrap(coordinator.tasks.first)
        let first = try XCTUnwrap(original.plan?.reminders.first)
        try await send("这礼拜的周报提醒就免了，下礼拜照旧。")
        let next = try XCTUnwrap(coordinator.tasks.first?.plan?.reminders.first)
        XCTAssertGreaterThan(next, first)
        XCTAssertEqual(coordinator.tasks.first?.status, .scheduled)
        await keys.remove(.main)
        try await send("取消这个提醒。")
        try await send("把刚才的提醒关掉吧")
        let tasks = try await store.assistantTasks()
        XCTAssertEqual(tasks.map(\.id), [original.id])
        XCTAssertEqual(tasks.first?.status, .cancelled)
        XCTAssertEqual(understandingCalls, 1)
        XCTAssertTrue(chat.turns.suffix(2).allSatisfy { $0.errorCode == "localReminder" && $0.status == .complete })
        let context = try await store.chatContext()
        XCTAssertFalse(context.contains { $0.errorCode == "localReminder" })
        let calls = await chatTransport.calls
        XCTAssertEqual(calls, 0)
        await coordinator.pauseAndDrain()
        store.close(); store = try JotBloomStore(dataDirectoryURL: directory)
        let future = try await store.deliverAssistantReminders(now: next + 86_400_000, missed: true)
        XCTAssertTrue(future.isEmpty)
        let outstanding = try await store.assistantReminders()
        XCTAssertTrue(outstanding.isEmpty)
        let probe = try store.performSync { db in
            let row = try db.prepare("SELECT state,next_fire_at_ms FROM assistant_recurrences WHERE task_id=?", operation: "verify_original_series_stopped")
            try row.bind(original.id, at: 1)
            return try row.stepRow() && row.text(at: 0) == "stopped" && row.isNull(at: 1)
        }
        XCTAssertTrue(probe)
    }

    func testChatEditsSeriesThenOnlyNextOccurrenceAndRetriesFailedInference() async throws {
        let coordinator = AssistantCoordinator(store: store)
        let chat = ChatViewModel(store: store, credentials: ChatCredentialsFixture(key: "fixture"),
                                 configuration: { .init(baseURL: "https://example.invalid/v1", model: "fixture") },
                                 transport: ChatTransportFixture(mode: .success))
        coordinator.modelConfigured = { true }
        coordinator.understand = { _ in
            .init(title: "周报", summary: "提醒", deliverable: "提醒", requester: "用户", questions: [], assumptions: [], keywords: [],
                  doneCriteria: "", approach: [], needsWork: false, needsCodex: false, needsNetwork: false,
                  recurrence: .init(frequency: .weekly, weekdays: [5], time: "17:00", count: 8))
        }
        coordinator.routeIntent = { text, _, allow in
            if text == "每周五提醒我写周报" { return .task }
            return IntentResultValidator.parse(#"{"intent":"reminder","confidence":"high","action":"reschedule","reference":"previous"}"#, input: text, allowNote: allow)
        }
        var calls = 0
        coordinator.interpretReminderEdit = { context in
            calls += 1
            if calls == 1 { throw SettingsError.timeout }
            let output = calls == 2 ? #"{"scope":"series","weekdays":[4]}"# : #"{"scope":"once","time":"15:00"}"#
            return try ReminderEditService.parse(output, context: context)
        }
        chat.onRoute = { try await coordinator.routeChat($0, history: $1, allowNote: $2) }
        await coordinator.start()
        await chat.start()
        func send(_ text: String) async throws {
            chat.draft = text
            chat.send()
            try await wait { !chat.busy }
        }
        try await send("每周五提醒我写周报")
        try await wait { coordinator.tasks.first?.status == .scheduled }
        let id = try XCTUnwrap(coordinator.tasks.first?.id)
        try await send("以后周报都挪到周四，时间照旧")
        XCTAssertEqual(chat.turns.last?.errorCode, "routingFailed")
        XCTAssertEqual(coordinator.tasks.first?.brief?.recurrence?.weekdays, [5])
        chat.retry()
        try await wait { !chat.busy }
        XCTAssertEqual(chat.turns.count, 2)
        XCTAssertEqual(chat.turns.last?.errorCode, "localReminder")
        XCTAssertTrue(chat.turns.last?.answer.contains("每周四 17:00") == true)
        let revised = try await store.assistantReminders()
        XCTAssertEqual(revised.map(\.taskID), [id])
        let regular = try XCTUnwrap(revised.first?.fireAt)
        let zone = try XCTUnwrap(coordinator.tasks.first?.plan?.recurrenceZone.flatMap(TimeZone.init(identifier:)))
        let rule = try XCTUnwrap(coordinator.tasks.first?.brief?.recurrence)
        XCTAssertEqual(rule.weekdays, [4])
        XCTAssertEqual(rule.count, 8)
        try await send("只把下一次提前到下午三点")
        let exceptions = try await store.assistantReminders()
        let exception = try XCTUnwrap(exceptions.first)
        XCTAssertEqual(exception.fireAt, regular - 7_200_000)
        XCTAssertEqual(coordinator.tasks.map(\.id), [id])
        XCTAssertEqual(coordinator.tasks.first?.brief?.recurrence, rule)
        XCTAssertTrue(chat.turns.last?.answer.contains("15:00") == true)
        let delivered = try await store.deliverAssistantReminders(now: exception.fireAt, missed: false)
        XCTAssertEqual(delivered.map(\.fireAt), [exception.fireAt])
        let after = try await store.assistantReminders()
        XCTAssertEqual(after.filter { $0.state == "pending" }.map(\.fireAt), rule.next(after: regular, zone: zone).map { [$0] })
        await coordinator.pauseAndDrain()
    }

    func testAmbiguousEditWaitsForChoiceAndRejectsConcurrentChange() async throws {
        let coordinator = AssistantCoordinator(store: store)
        await coordinator.start()
        coordinator.modelConfigured = { true }
        coordinator.understand = { input in
            .init(title: input.text, summary: input.text, deliverable: "提醒", requester: "用户", remindAt: "2099-01-05T17:00",
                  questions: [], assumptions: [], keywords: [], doneCriteria: "", approach: [], needsWork: false, needsCodex: false, needsNetwork: false)
        }
        let first = try await coordinator.receive(input: "项目周报", source: .notchText)
        let second = try await coordinator.receive(input: "团队周报", source: .notchText)
        try await wait { coordinator.tasks.filter { $0.status == .scheduled }.count == 2 }
        coordinator.routeIntent = { _, _, _ in .reminder(.init(action: .reschedule, target: .named("周报"))) }
        var calls = 0
        coordinator.interpretReminderEdit = { context in
            calls += 1
            return try ReminderEditService.parse(#"{"scope":"once","time":"16:00"}"#, context: context)
        }
        let turn = try await store.submitChat("把周报提前一小时", token: UUID().uuidString, source: .aiChat)
        guard case .handled(let chooser, _) = try await coordinator.routeChat(turn, history: [], allowNote: true) else { return XCTFail() }
        XCTAssertEqual(chooser.errorCode, "chooseEditReminder")
        XCTAssertEqual(calls, 0)
        let target = try XCTUnwrap(coordinator.tasks.first { $0.id == second.id })
        let original = try XCTUnwrap(target.plan?.reminders.first)
        let command = ReminderCommand(action: .reschedule, target: .named("团队周报"))
        let snapshot = try await store.reminderEditContext(turn: chooser, command: command, selection: target)
        let context = try XCTUnwrap(snapshot)
        if case .clarify = try ReminderEditService.parse(#"{"scope":"once","date":"2099-02-31"}"#, context: context) {} else { XCTFail("invalid date") }
        if case .clarify = try ReminderEditService.parse(#"{"scope":"series","time":"15:00"}"#, context: context) {} else { XCTFail("one-off cannot change series") }
        if case .clarify = try ReminderEditService.parse(#"{"scope":"once","time":"14:00","count":5}"#, context: context) {} else { XCTFail("unsupported field cannot be silently dropped") }
        let receipt = try await coordinator.chooseChatReminder(turn: chooser, task: target)
        XCTAssertTrue(receipt.answer.contains("16:00"))
        XCTAssertEqual(calls, 1)
        let racingTurn = try await store.submitChat("把团队周报挪到中午", token: UUID().uuidString, source: .aiChat)
        let stale = ReminderEditContext(taskID: context.taskID, revision: context.revision, input: racingTurn.user, requestedAt: racingTurn.timestamp,
                                        next: context.next, rule: context.rule, zone: context.zone)
        do {
            _ = try await store.commitAssistantRoute(turn: racingTurn, intent: .reminder(command), edit: .init(context: stale, change: .once(original - 18_000_000)))
            XCTFail("stale update")
        } catch { XCTAssertEqual(error as? AssistantError, .stale) }
        let alarms = try await store.assistantReminders()
        XCTAssertEqual(alarms.filter { $0.taskID == second.id }.map(\.fireAt), [original - 3_600_000])
        XCTAssertEqual(alarms.filter { $0.taskID == first.id }.map(\.fireAt), [original])
        await coordinator.pauseAndDrain()
    }

    func testRepeatingCancelAfterLegacyMisroutedPlanCancelsOriginalOneOff() async throws {
        let coordinator = AssistantCoordinator(store: store)
        await coordinator.start()
        coordinator.modelConfigured = { true }
        coordinator.routeIntent = { _,_,_ in .task }
        coordinator.understand = { input in
            .init(title: "每周五写周报提醒", summary: input.text, deliverable: "提醒", requester: "用户", remindAt: "2099-11-27T17:00", questions: [], assumptions: [], keywords: [], doneCriteria: "", approach: [], needsWork: false, needsCodex: false, needsNetwork: false)
        }
        let first = try await store.submitChat("每周五下午5点提醒我写周报", token: UUID().uuidString, source: .aiChat)
        _ = try await coordinator.routeChat(first, history: [], allowNote: true)
        try await wait { coordinator.tasks.first?.status == .scheduled }
        let old = try await store.submitChat("取消这个提醒。", token: UUID().uuidString, source: .aiChat)
        _ = try await store.commitAssistantRoute(turn: old, intent: .task)
        let retry = try await store.submitChat("取消这个提醒。", token: UUID().uuidString, source: .aiChat)
        guard case .handled(let receipt, _) = try await coordinator.routeChat(retry, history: [], allowNote: true) else { return XCTFail("missing receipt") }
        XCTAssertTrue(receipt.answer.contains("已取消"))
        XCTAssertEqual(coordinator.tasks.count, 2)
        XCTAssertEqual(coordinator.tasks.first { $0.id == first.token }?.status, .cancelled)
        XCTAssertEqual(coordinator.tasks.first { $0.id == old.token }?.status, .received)
        let pending = try await coordinator.pendingReminders()
        XCTAssertTrue(pending.isEmpty)
        await coordinator.pauseAndDrain()
    }

    func testNamedAmbiguityExplicitChoiceAndNoCrossSessionPronoun() async throws {
        let coordinator = AssistantCoordinator(store: store)
        await coordinator.start()
        coordinator.modelConfigured = { true }
        coordinator.understand = { input in
            .init(title: input.text, summary: input.text, deliverable: "提醒", requester: "用户", remindAt: "2099-01-05T17:00", questions: [], assumptions: [], keywords: [], doneCriteria: "", approach: [], needsWork: false, needsCodex: false, needsNetwork: false)
        }
        let first = try await coordinator.receive(input: "项目周报", source: .notchText)
        let second = try await coordinator.receive(input: "团队周报", source: .notchText)
        try await wait { coordinator.tasks.filter { $0.status == .scheduled }.count == 2 }
        coordinator.routeIntent = { input, _, allow in
            IntentResultValidator.parse(#"{"intent":"reminder","confidence":"high","action":"cancel","reference":"named","subject":"周报"}"#, input: input, allowNote: allow)
        }
        func turn(_ input: String) async throws -> ChatTurn {
            let row = try await store.submitChat(input, token: UUID().uuidString, source: .aiChat)
            guard case .handled(let receipt, _) = try await coordinator.routeChat(row, history: [], allowNote: true) else { throw ChatError.stale }
            return receipt
        }
        let generic = try await turn("取消这个提醒。")
        XCTAssertEqual(generic.errorCode, "chooseCancelReminder")
        let unclear = try await turn("把周报提醒撤了吧")
        XCTAssertEqual(unclear.errorCode, "chooseCancelReminder")
        XCTAssertEqual(coordinator.tasks.filter { $0.status == .scheduled }.count, 2)
        let chosen = try XCTUnwrap(coordinator.tasks.first { $0.id == first.id })
        let done = try await coordinator.chooseChatReminder(turn: unclear, task: chosen)
        XCTAssertEqual(done.errorCode, "localReminder")
        XCTAssertEqual(coordinator.tasks.first { $0.id == second.id }?.status, .scheduled)
        XCTAssertEqual(coordinator.tasks.first { $0.id == first.id }?.status, .cancelled)
        do { _ = try await coordinator.chooseChatReminder(turn: unclear, task: chosen); XCTFail("already resolved") } catch {}
        let repeatCommand = try await turn("取消这个提醒。")
        XCTAssertTrue(repeatCommand.answer.contains("已结束"))
        let alerts = try await store.assistantReminders()
        XCTAssertEqual(alerts.map(\.taskID), [second.id])
        XCTAssertNil(ReminderCommand.direct("不要取消这个提醒。"))
        XCTAssertNil(ReminderCommand.direct("提醒我明天取消这个提醒。"))
        let importResult = IntentResultValidator.parse(#"{"intent":"reminder","confidence":"high","action":"cancel","reference":"previous"}"#, input: "取消这个提醒。", allowNote: false)
        XCTAssertEqual(importResult, .chat)
        for discussion in ["不要取消这个提醒。", "如何取消这条提醒？", "解释一下“取消这个提醒”。"] {
            XCTAssertEqual(IntentResultValidator.parse(#"{"intent":"reminder","confidence":"high","action":"cancel","reference":"previous"}"#, input: discussion, allowNote: true), .chat)
        }
        await coordinator.pauseAndDrain()
    }

    func testLocalMemoryNeedsNoKeyAndStrictChatCannotReplayPreviousMemory() async throws {
        let coordinator = AssistantCoordinator(store: store)
        await coordinator.start()
        let credentials = ChatCredentialsFixture(key: nil)
        let transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store,credentials: credentials,configuration: {
            ModelConfiguration(baseURL: "https://example.invalid/v1",model: "fixture")
        },transport: transport)
        model.onRoute = { try await coordinator.routeChat($0,history: $1,allowNote: $2) }
        var strict = false
        model.chatMemoryStrictMode = { strict }
        await model.start()
        model.draft = "记住我喜欢 CANARY_MEMORY 简短的回答"; model.send(); try await wait { !model.busy }
        let reads = await credentials.reads, calls = await transport.calls
        XCTAssertEqual(reads,0); XCTAssertEqual(calls,0)
        XCTAssertEqual(coordinator.memory.rows.count,1)
        await credentials.write("fixture",slot: .main)
        for text in ["聊点什么","继续聊","严格模式新话题"] {
            strict = text == "严格模式新话题"
            model.draft = text; model.send(); try await wait { !model.busy }
        }
        let bodies = await transport.bodies
        XCTAssertEqual(bodies.count,3)
        guard bodies.count == 3 else { return }
        XCTAssertTrue(bodies[0].contains("CANARY_MEMORY"))
        XCTAssertTrue(bodies[1].contains("第一段第二段"))
        XCTAssertFalse(bodies[2].contains("CANARY_MEMORY"))
        XCTAssertFalse(bodies[2].contains("第一段第二段"))
        await coordinator.pauseAndDrain()
    }
    func testQuoteKeepsBothDraftsAndNeverSendsAnything() async throws {
        try store.persistDraftSynchronously(kind: .inspiration, content: "保留整篇速记", updatedAtUTCms: 1)
        let credentials = ChatCredentialsFixture(key: nil)
        let transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store, credentials: credentials,
            configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        XCTAssertFalse(model.stageQuote("尚未准备就绪"))
        await model.start()
        model.draft = "我还想问\n"
        XCTAssertFalse(model.stageQuote("  \n "))
        XCTAssertEqual(model.draft, "我还想问\n")
        XCTAssertTrue(model.stageQuote("风🌲\r\n海浪"))
        XCTAssertTrue(model.stageQuote("风🌲\n海浪"))
        let expected = "我还想问\n“风🌲\n海浪”\n"
        XCTAssertEqual(model.draft, expected)
        try model.flushDraft()
        let restored = try await store.loadDraft(kind: .aiChat)
        XCTAssertEqual(restored?.content, expected)
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .inspiration)?.content, "保留整篇速记")
        let reads = await credentials.reads, requests = await transport.calls
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(requests, 0)
        XCTAssertTrue(model.turns.isEmpty)
    }

    func testNoKeyBrowseDoesNotReadAndFailedSendRetainsDraft() async throws {
        let credentials = ChatCredentialsFixture(key: nil)
        let transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store, credentials: credentials, configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        await model.start(); model.focus()
        let browsed = await credentials.reads; XCTAssertEqual(browsed, 0)
        model.draft = "保留草稿"; model.send(); try await wait { !model.busy }
        XCTAssertEqual(model.draft, "保留草稿"); XCTAssertTrue(model.turns.isEmpty)
        let requests = await transport.calls; XCTAssertEqual(requests, 0)
    }
    func testSendStreamsAndPreservesNewDraft() async throws {
        let transport = ChatTransportFixture(mode: .slowSuccess)
        let model = ChatViewModel(store: store, credentials: ChatCredentialsFixture(key: "fixture"), configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        await model.start(); model.draft = "已发送"; model.send()
        try await wait { model.turns.last?.answer == "第一段" }
        XCTAssertTrue(model.busy)
        XCTAssertFalse(model.stageQuote("另一段文字"))
        model.draft = "下一条草稿"
        try await wait { !model.busy }
        XCTAssertEqual(model.turns.last?.answer, "第一段第二段"); XCTAssertEqual(model.turns.last?.status, .complete)
        XCTAssertEqual(model.draft, "下一条草稿"); try model.flushDraft()
        let restored = try await store.chatPage(); XCTAssertEqual(restored.turns.last?.answer, "第一段第二段")
    }
    func testStopFlushesPartialAndRetryReplacesWithoutDuplicateUser() async throws {
        let transport = ChatTransportFixture(mode: .slowSuccess)
        let model = ChatViewModel(store: store, credentials: ChatCredentialsFixture(key: "fixture"), configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        await model.start(); model.draft = "问题"; model.send(); try await wait { model.turns.last?.answer == "第一段" }
        model.stop(); try await wait { !model.busy }
        XCTAssertEqual(model.turns.last?.status, .stopped)
        var page = try await store.chatPage(); XCTAssertEqual(page.turns.last?.answer, "第一段")
        model.retry(); try await wait { !model.busy }
        page = try await store.chatPage(); XCTAssertEqual(page.turns.count, 1); XCTAssertEqual(page.turns.last?.answer, "第一段第二段")
    }
    func testNetworkRetriesOnlyBeforePartialAndNeverOnAuthenticationFailure() async throws {
        for mode in [ChatTransportFixture.Mode.failFirst, .partialFailure, .unauthorized] {
            try await store.newChat()
            let transport = ChatTransportFixture(mode: mode)
            let model = ChatViewModel(store: store, credentials: ChatCredentialsFixture(key: "fixture"), configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
            await model.start(); model.draft = "问题"; model.send(); try await wait { !model.busy }
            let calls = await transport.calls
            XCTAssertEqual(calls, mode == .failFirst ? 2 : 1)
            XCTAssertEqual(model.turns.last?.status, mode == .failFirst ? .complete : .failed)
            if mode == .partialFailure { XCTAssertEqual(model.turns.last?.answer, "第一段") }
        }
    }
    func testStorageFailureKeepsInputAndDoesNotRequestNetwork() async throws {
        let transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store, credentials: ChatCredentialsFixture(key: "fixture"), configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        await model.start(); store.close(); model.draft = "尚未保存"; model.send(); try await wait { !model.busy }
        XCTAssertEqual(model.draft, "尚未保存"); XCTAssertTrue(model.turns.isEmpty)
        let calls = await transport.calls; XCTAssertEqual(calls, 0)
    }
    func testLateAuthorizationAfterCancelNeverCommitsOrSends() async throws {
        let credentials = ChatDelayedCredentials(), transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store, credentials: credentials, configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        var protections: [Bool] = []; model.onSystemInteraction = { protections.append($0) }
        await model.start(); model.draft = "授权取消保留"; model.send(); try await wait { model.authorizing }
        model.cancelAuthorization(); await credentials.resolve(); try await wait { !model.busy }
        XCTAssertEqual(model.draft, "授权取消保留"); XCTAssertTrue(model.turns.isEmpty); XCTAssertEqual(protections, [true, false])
        let calls = await transport.calls; XCTAssertEqual(calls, 0)
    }
    func testDeniedDailySendsKeepDraftAndNeverFallBackToAuthorization() async throws {
        let credentials = ChatDeniedCredentials(), transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store, credentials: credentials, configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        await model.start(); model.draft = "保留我的输入"
        for _ in 0..<3 { model.send(); try await wait { !model.busy } }
        XCTAssertEqual(model.draft, "保留我的输入"); XCTAssertTrue(model.turns.isEmpty); XCTAssertTrue(model.needsCredentialHelp)
        let interactive = await credentials.interactiveCalls, calls = await transport.calls
        XCTAssertEqual(interactive, 0); XCTAssertEqual(calls, 0)
    }
    func testDeniedSummaryKeepsHistoryAndNeverRequestsAuthorization() async throws {
        _ = try await completed()
        let credentials = ChatDeniedCredentials(), transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store, credentials: credentials, configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        await model.start(); model.summarize(); try await wait { !model.busy }
        XCTAssertEqual(model.turns.count, 1); XCTAssertFalse(model.summaryPreview); XCTAssertTrue(model.needsCredentialHelp)
        let interactive = await credentials.interactiveCalls, calls = await transport.calls
        XCTAssertEqual(interactive, 0); XCTAssertEqual(calls, 0)
    }
    func testFinalStorageFailureIsVisibleAndRetrySavesCompletedAnswerAtomically() async throws {
        let transport = ChatTransportFixture(mode: .slowSuccess)
        let model = ChatViewModel(store: store, credentials: ChatCredentialsFixture(key: "fixture"), configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        await model.start(); model.draft = "保存失败测试"; model.send(); try await wait { model.turns.last?.answer == "第一段" }
        let db = try SQLiteConnection(databaseURL: directory.appendingPathComponent(DataDirectoryResolver.databaseFileName)); defer { db.close() }
        try db.execute("CREATE TRIGGER fixture_fail_chat_touch BEFORE UPDATE ON chat_sessions BEGIN SELECT RAISE(ABORT,'fixture'); END", operation: "fixture_fail")
        try await wait { !model.busy }
        XCTAssertTrue(model.needsStorageRetry); XCTAssertNotNil(model.feedback); XCTAssertFalse(model.canSend)
        XCTAssertEqual(model.turns.last?.status, .complete); XCTAssertEqual(model.turns.last?.answer, "第一段第二段")
        let rolledBack = try await store.chatPage(); XCTAssertEqual(rolledBack.turns.last?.status, .waiting)
        try db.execute("DROP TRIGGER fixture_fail_chat_touch", operation: "fixture_recover")
        model.retryStorage(); try await wait { !model.busy }
        XCTAssertFalse(model.needsStorageRetry)
        let persisted = try await store.chatPage(); XCTAssertEqual(persisted.turns.last?.status, .complete); XCTAssertEqual(persisted.turns.last?.answer, "第一段第二段")
        let calls = await transport.calls; XCTAssertEqual(calls, 1)
    }
    func testABAWhileAuthorizingKeepsNewVersionOfSameDraft() async throws {
        let credentials = ChatDelayedCredentials(), transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store, credentials: credentials, configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: transport)
        await model.start(); model.draft = "A"; model.send(); try await wait { model.authorizing }
        model.draft = "B"; model.draft = "A"; await credentials.resolve(); try await wait { !model.busy }
        XCTAssertEqual(model.draft, "A"); XCTAssertEqual(model.turns.count, 1); try model.flushDraft()
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "A")
    }
    func testV5UpgradeRetainsMessagesDraftAndBackup() async throws {
        let root = try TestTemporaryDirectory.make(); defer { TestTemporaryDirectory.remove(root) }
        let url = root.appendingPathComponent(DataDirectoryResolver.databaseFileName)
        let db = try SQLiteConnection(databaseURL: url)
        try DatabaseMigrator.createVersionTwo(db)
        try DatabaseMigrator.migrateVersionTwoToThree(db)
        try DatabaseMigrator.migrateVersionThreeToFour(db)
        try DatabaseMigrator.migrateVersionFourToFive(db)
        try db.execute("""
            INSERT INTO chat_sessions(id,slot,token,updated_at_utc_ms) VALUES(9,1,'old-session',100);
            INSERT INTO chat_messages(id,session_id,role,content,created_at_utc_ms,turn_token,attempt_token,state)
            VALUES(40,9,'user','原问题',99,'turn','attempt','complete'),(41,9,'assistant','原完整回答',100,'turn','attempt','complete');
            INSERT INTO drafts(kind,content,updated_at_utc_ms) VALUES('ai_chat','旧草稿',101);
            """, operation: "v5_fixture")
        db.close()
        let upgraded = try JotBloomStore(dataDirectoryURL: root); defer { upgraded.close() }
        let page = try await upgraded.chatPage()
        XCTAssertEqual(try upgraded.schemaVersionSynchronously(), DatabaseMigrator.currentVersion)
        XCTAssertEqual(page.turns.first?.id, 41); XCTAssertEqual(page.turns.first?.session, "old-session")
        XCTAssertEqual(page.turns.first?.answer, "原完整回答")
        XCTAssertEqual(try upgraded.loadDraftSynchronously(kind: .aiChat)?.content, "旧草稿")
        let backup = try SQLiteConnection(databaseURL: URL(fileURLWithPath: url.path + ".bak-v5"), readOnly: true, createIfMissing: false)
        defer { backup.close() }; XCTAssertEqual(try backup.userVersion(), 5)
        try await upgraded.newChat(); try await upgraded.selectChat("old-session")
        let restored = try await upgraded.chatPage()
        XCTAssertEqual(restored.turns, page.turns)
        XCTAssertEqual(try upgraded.loadDraftSynchronously(kind: .aiChat)?.content, "旧草稿")
    }

    func testSessionsIsolateContextDraftsAndPersistSelection() async throws {
        let a = try await completed("A 的问题")
        try store.persistDraftSynchronously(kind: .aiChat, content: "A 草稿", updatedAtUTCms: 1)
        try await store.newChat()
        let b = try await completed("B 的问题")
        try store.persistDraftSynchronously(kind: .aiChat, content: "B 草稿", updatedAtUTCms: 2)
        var context = try await store.chatContext(); XCTAssertEqual(context.map(\.user), ["B 的问题"])
        try await store.selectChat(a.session)
        context = try await store.chatContext(); XCTAssertEqual(context.map(\.user), ["A 的问题"])
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "A 草稿")
        store.close(); store = try JotBloomStore(dataDirectoryURL: directory)
        var sessions = try await store.chatSessions(); XCTAssertEqual(sessions.first(where: \.isCurrent)?.id, a.session)
        try await store.selectChat(b.session)
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "B 草稿")
        sessions = try await store.chatSessions(); XCTAssertEqual(sessions.count, 2)
    }

    func testNewEmptyChatIsReusedButDraftOnlySessionIsPreserved() async throws {
        _ = try await store.chatPage()
        let first = try await store.chatSessions()
        let identity = try await store.currentChatIdentity()
        try await store.newChat(); try await store.newChat()
        var sessions = try await store.chatSessions(); XCTAssertEqual(sessions, first)
        try store.persistDraftSynchronously(kind: .aiChat, content: "只写了草稿", updatedAtUTCms: 1)
        try await store.newChat()
        sessions = try await store.chatSessions(); XCTAssertEqual(sessions.count, 1)
        try await store.selectChat(identity)
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "只写了草稿")
    }

    func testRenameAndDeleteOnlyTargetWithRecentDraftRestored() async throws {
        let a = try await completed("A")
        try store.persistDraftSynchronously(kind: .aiChat, content: "A 待发送", updatedAtUTCms: 1)
        try await store.newChat(); let b = try await completed("B")
        let initial = try await store.chatSessions()
        try await store.renameChat(a.session, title: "我的旧对话")
        let renamed = try await store.chatSessions()
        XCTAssertEqual(renamed.first(where: { $0.id == a.session })?.title, "我的旧对话")
        XCTAssertEqual(renamed.map(\.timestamp), initial.map(\.timestamp))
        try await store.deleteChat(b.session)
        let page = try await store.chatPage(); XCTAssertEqual(page.turns.map(\.user), ["A"])
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "A 待发送")
        try await store.deleteChat(a.session)
        let empty = try await store.chatPage(); XCTAssertTrue(empty.turns.isEmpty)
        let sessions = try await store.chatSessions(); XCTAssertTrue(sessions.isEmpty)
    }

    func testSwitchFailureRollsBackSessionAndBothDrafts() async throws {
        let a = try await completed("A")
        try store.persistDraftSynchronously(kind: .aiChat, content: "A 草稿", updatedAtUTCms: 1)
        try await store.newChat(); _ = try await completed("B")
        try store.persistDraftSynchronously(kind: .aiChat, content: "B 草稿", updatedAtUTCms: 2)
        let db = try SQLiteConnection(databaseURL: directory.appendingPathComponent(DataDirectoryResolver.databaseFileName)); defer { db.close() }
        try db.execute("CREATE TRIGGER fail_switch BEFORE UPDATE OF slot ON chat_sessions WHEN NEW.slot=1 BEGIN SELECT RAISE(ABORT,'fixture'); END", operation: "switch_failure")
        do { try await store.selectChat(a.session); XCTFail() } catch {}
        let page = try await store.chatPage(); XCTAssertEqual(page.turns.first?.user, "B")
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "B 草稿")
        try db.execute("DROP TRIGGER fail_switch", operation: "recover_switch")
        try await store.selectChat(a.session)
        XCTAssertEqual(try store.loadDraftSynchronously(kind: .aiChat)?.content, "A 草稿")
    }

    func testActiveChatBlocksSwitchDeleteAndNewUntilStopped() async throws {
        let a = try await completed("A")
        try await store.newChat()
        var b = try await store.submitChat("B", token: "b", source: .aiChat)
        do { try await store.selectChat(a.session); XCTFail() } catch { XCTAssertEqual(error as? ChatError, .busy) }
        do { try await store.deleteChat(a.session); XCTFail() } catch { XCTAssertEqual(error as? ChatError, .busy) }
        do { try await store.newChat(); XCTFail() } catch { XCTAssertEqual(error as? ChatError, .busy) }
        b.status = .stopped; try await store.updateChat(b)
        try await store.selectChat(a.session)
        do { _ = try await store.retryChat(b); XCTFail() } catch { XCTAssertEqual(error as? ChatError, .stale) }
        try await store.selectChat(b.session)
        let retry = try await store.retryChat(b); XCTAssertEqual(retry.session, b.session)
    }

    func testViewModelNewAndHistoryDoNotRequestAIAndDeleteRequiresConfirmation() async throws {
        _ = try await completed("保留的对话")
        let transport = ChatTransportFixture(mode: .success)
        let model = ChatViewModel(store: store, credentials: ChatCredentialsFixture(key: nil), configuration: { ModelConfiguration() }, transport: transport)
        await model.start(); let a = try XCTUnwrap(model.sessions.first(where: \.isCurrent))
        model.draft = "A 新草稿"; model.requestNew(); try await wait { !model.busy }
        XCTAssertTrue(model.turns.isEmpty); XCTAssertEqual(model.sessions.count, 1)
        model.draft = "B 草稿"; model.selectSession(a); try await wait { !model.busy }
        XCTAssertEqual(model.draft, "A 新草稿"); XCTAssertEqual(model.turns.count, 1)
        model.requestDelete(a); XCTAssertTrue(model.confirmingDelete)
        model.confirmingDelete = false
        var sessions = try await store.chatSessions(); XCTAssertEqual(sessions.count, 2)
        model.requestDelete(a); model.deleteConversation(); try await wait { !model.busy }
        sessions = try await store.chatSessions(); XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(model.draft, "B 草稿")
        let calls = await transport.calls; XCTAssertEqual(calls, 0)
    }

    func testMaintenanceStopsAndMigrationPreservesChatRowsAndDraft() async throws {
        let model = ChatViewModel(store: store, credentials: ChatCredentialsFixture(key: "fixture"), configuration: { ModelConfiguration(baseURL: "https://example.com/v1", model: "fixture") }, transport: ChatTransportFixture(mode: .slowSuccess))
        await model.start(); model.draft = "迁移测试"; model.send(); try await wait { model.turns.last?.answer == "第一段" }
        model.draft = "尚未发送"; let ready = await model.prepareForMaintenance(); XCTAssertTrue(ready)
        let parent = directory.appendingPathComponent("../chat-migration-" + UUID().uuidString).standardizedFileURL
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true); defer { TestTemporaryDirectory.remove(parent) }
        let target = try DataDirectoryMigration().migrate(store: store, parent: parent, location: DataLocationStore(controlDirectory: directory))
        let migrated = try JotBloomStore(dataDirectoryURL: target); defer { migrated.close() }
        let page = try await migrated.chatPage(); XCTAssertEqual(page.turns.last?.status, .stopped); XCTAssertEqual(page.turns.last?.answer, "第一段")
        XCTAssertEqual(try migrated.loadDraftSynchronously(kind: .aiChat)?.content, "尚未发送")
        XCTAssertEqual(try migrated.migrationRecordCounts(), try store.migrationRecordCounts())
    }
}

private actor ChatDeniedCredentials: CredentialStoring {
    var interactiveCalls = 0
    func readWithoutInteraction(_ slot: ModelSlot) async throws -> String? { throw SettingsError.credentialDenied }
    func read(_ slot: ModelSlot) async throws -> String? { interactiveCalls += 1; return "fixture" }
    func authorize(_ slot: ModelSlot) async throws -> String? { interactiveCalls += 1; return "fixture" }
    func write(_ secret: String, slot: ModelSlot) {}
    func remove(_ slot: ModelSlot) {}
}
private actor ChatDelayedCredentials: CredentialStoring {
    var pending: CheckedContinuation<String?, Never>?
    func readWithoutInteraction(_ slot: ModelSlot) async throws -> String? { await withCheckedContinuation { pending = $0 } }
    func read(_ slot: ModelSlot) async -> String? { await withCheckedContinuation { pending = $0 } }
    func resolve() { pending?.resume(returning: "fixture"); pending = nil }
    func write(_ secret: String, slot: ModelSlot) {}
    func remove(_ slot: ModelSlot) {}
}

private actor ChatCredentialsFixture: CredentialStoring {
    var reads = 0
    var key: String?
    init(key: String?) { self.key = key }
    func read(_ slot: ModelSlot) -> String? { reads += 1; return key }
    func readWithoutInteraction(_ slot: ModelSlot) -> String? { reads += 1; return key }
    func write(_ secret: String, slot: ModelSlot) { key = secret }
    func remove(_ slot: ModelSlot) { key = nil }
}
private actor ChatTransportFixture: ChatStreamingTransport {
    enum Mode { case success, slowSuccess, failFirst, partialFailure, unauthorized }
    let mode: Mode
    var calls = 0
    var bodies: [String] = []
    init(mode: Mode) { self.mode = mode }
    func stream(_ request: URLRequest, onText: @escaping @Sendable (String) async throws -> Void) async throws -> ChatStatus {
        calls += 1
        bodies.append(String(decoding: request.httpBody ?? Data(),as: UTF8.self))
        if mode == .failFirst && calls == 1 { throw URLError(.networkConnectionLost) }
        if mode == .unauthorized { throw SettingsError.http(401) }
        try await onText("第一段")
        if mode == .partialFailure { throw URLError(.networkConnectionLost) }
        if mode == .slowSuccess { try await Task.sleep(nanoseconds: 150_000_000) }
        try await onText("第二段"); return .complete
    }
}
