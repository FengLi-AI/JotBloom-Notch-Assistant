import XCTest
@testable import JotBloomCore

@MainActor
final class AssistantMemoryTests: XCTestCase {
    private var root: URL!
    private var store: JotBloomStore!
    private var coordinator: AssistantCoordinator!
    private var memory: AssistantMemoryController { coordinator.memory }
    override func setUp() async throws {
        root = try TestTemporaryDirectory.make()
        store = try JotBloomStore(dataDirectoryURL: root)
        coordinator = AssistantCoordinator(store: store)
        await coordinator.start()
    }
    override func tearDown() async throws {
        await coordinator.pauseAndDrain()
        store.close(); TestTemporaryDirectory.remove(root)
    }
    private func say(_ text: String) async throws -> ChatTurn {
        let turn = try await store.submitChat(text,token: UUID().uuidString,source: .aiChat)
        let result = try await coordinator.routeChat(turn,history: [],allowNote: true)
        guard case .handled(let receipt,_) = result else { throw ChatError.empty }
        return receipt
    }
    func testSensitiveDetectionAndOneOffFallback() async throws {
        let samples = ["sk-" + String(repeating: "x",count: 22),"我的密码：合成样例","密码Test1234","11010519491231002X","4111 1111 1111 1111"]
        for text in samples {
            XCTAssertTrue(SensitiveTextDetector.matches(text))
            let receipt = try await say("记住 " + text)
            XCTAssertEqual(receipt.answer,MemoryIssue.sensitive.rawValue)
        }
        XCTAssertFalse(SensitiveTextDetector.matches("联系电话 13800138000"))
        XCTAssertFalse(SensitiveTextDetector.matches("110105194912310029"))
        let short = try await say("记住下周约设计评审")
        XCTAssertEqual(short.answer,"已存进灵感。")
        let long = try await say("记住我喜欢" + String(repeating: "字",count: 201))
        XCTAssertEqual(long.answer,"这段太长，先存进灵感了。")
        XCTAssertTrue(memory.rows.isEmpty)
        let low = IntentResultValidator.parse(#"{"intent":"memory","confidence":"low"}"#,input: "记住这件事",allowNote: true)
        XCTAssertEqual(low,.note("记住这件事"))
    }
    func testUpdateUndoConvertReviewAndLocalOnlyHistory() async throws {
        let initial = try await say("记住我喜欢详细的回答")
        let old = try XCTUnwrap(memory.rows.first)
        let update = try await say("以后回答改简短点")
        XCTAssertEqual(update.answer,"已更新记忆。")
        XCTAssertEqual(memory.rows.map(\.id),[old.id])
        memory.act(.undo,on: update)
        XCTAssertEqual(memory.rows.map(\.text),[old.text])
        let review = try await say("你记得我什么？")
        XCTAssertEqual(memory.detail(review)?.texts,[old.text])
        let history = try await store.chatContext(); XCTAssertTrue(history.isEmpty)
        var createdID: Int64?
        memory.onNoteCreated = { createdID = $0 }
        memory.act(.note,on: initial)
        XCTAssertNotNil(createdID)
        XCTAssertTrue(memory.rows.isEmpty)
        let note = try store.performSync { db in
            let row = try db.prepare("SELECT body FROM inspirations",operation: "converted_note")
            return try row.stepRow() ? row.text(at: 0) : ""
        }
        XCTAssertEqual(note,old.text)
    }
    func testAmbiguousChangeWaitsForConsentAndNegativeRequestDoesNotSave() async throws {
        _ = try await say("记住我喜欢详细的回答")
        let previous = try XCTUnwrap(memory.rows.first)
        let ambiguous = try await say("以后回答尽量不要太简短")
        XCTAssertEqual(memory.detail(ambiguous)?.kind,"conflict")
        XCTAssertEqual(memory.rows.first,previous)
        memory.act(.keep,on: ambiguous)
        XCTAssertEqual(memory.rows.first,previous)
        XCTAssertNil(MemoryLanguage.localIntent("以后不要记住我喜欢什么"))
        XCTAssertEqual(IntentResultValidator.parse(#"{"intent":"memory","confidence":"high","memoryKind":"preference"}"#,
                                                   input: "不要记住我的偏好",allowNote: true),.chat)
    }
    func testQuotasEndedProjectPauseAndClear() async throws {
        for n in 1...5 { memory.save("基本偏好\(n)",kind: .preference,editing: nil,ended: false) }
        for n in 1...3 { memory.save("萌生项目\(n)",kind: .project,editing: nil,ended: false) }
        memory.save("萌生已经结束",kind: .project,editing: nil,ended: true)
        let task = try store.choices(query: "萌生",previous: [])
        XCTAssertEqual(task.count,5)
        let selected = memory.rows.filter { row in task.contains { $0.id == row.id } }
        XCTAssertEqual(selected.filter { $0.kind == .project }.count,3)
        XCTAssertFalse(selected.contains { $0.ended })
        let chat = try await store.submitChat("萌生",token: UUID().uuidString,source: .aiChat)
        func memoryPrompt(strict: Bool) throws -> String {
            try XCTUnwrap(store.chatMessages(turn: chat,strict: strict,systemPrompt: "").first?["content"])
        }
        let block = try memoryPrompt(strict: false)
        XCTAssertTrue(block.contains("萌生项目")); XCTAssertFalse(block.contains("已经结束"))
        XCTAssertEqual(memory.detail(chat)?.texts.count,3)
        XCTAssertFalse(try memoryPrompt(strict: true).contains("<user_memory>"))
        XCTAssertNil(memory.detail(chat),"A retry without memory must not claim the previous attempt's usage.")
        memory.configure(paused: false,chat: false)
        XCTAssertFalse(try memoryPrompt(strict: false).contains("<user_memory>"))
        var completed = chat; completed.status = .complete
        try await store.updateChat(completed)
        memory.configure(paused: true,chat: true)
        XCTAssertTrue(memory.rows.isEmpty); XCTAssertNil(memory.detail(chat))
        XCTAssertTrue(try store.choices(query: "萌生",previous: []).isEmpty)
        let paused = try await say("记住我喜欢简短的回答")
        XCTAssertEqual(paused.answer,MemoryIssue.paused.rawValue)
        memory.save("禁止保存",kind: .aboutMe,editing: nil,ended: false)
        XCTAssertEqual(memory.feedback,MemoryIssue.paused.rawValue)
        memory.configure(paused: false,chat: true); XCTAssertEqual(memory.rows.count,9)
        let row = try XCTUnwrap(memory.rows.first)
        memory.remove(row); XCTAssertEqual(memory.rows.count,8)
        memory.undoDelete(); XCTAssertEqual(memory.rows.count,9)
        memory.clear(); XCTAssertTrue(memory.rows.isEmpty); XCTAssertNil(memory.deleted)
        XCTAssertEqual(memory.detail(chat)?.texts,[])
    }
    func testTwoWeeklyReportsRequireAcceptanceAndRespectRejection() async throws {
        func report(_ id: String,edit: String = "请把周报改成三段式") async throws {
            _ = try await store.createAssistantTask(id: id,input: "写周报",source: .notchText,attachments: [])
            try store.performSync { db in
                try JotBloomStore.recordAdjustment(db,id: id,text: edit)
                let row = try db.prepare("UPDATE assistant_tasks SET title='写周报',status='completed' WHERE id=?",operation: "complete_weekly_report")
                try row.bind(id, at: 1); try row.executeDone()
            }
        }
        try await report("one"); XCTAssertNil(try store.suggestionEvidence(id: "one"))
        try await report("two")
        let evidence = try XCTUnwrap(store.suggestionEvidence(id: "two")); XCTAssertTrue(evidence.contains("此前任务"))
        XCTAssertNil(try store.suggestionEvidence(id: "two"))
        try store.offerSuggestion(id: "two",text: "周报用三段式"); memory.refresh()
        XCTAssertTrue(memory.rows.isEmpty)
        memory.resolve("two",accept: false)
        try await report("three"); XCTAssertNil(try store.suggestionEvidence(id: "three"))
        try store.offerSuggestion(id: "three",text: "周报按三个段落来写。"); memory.refresh()
        XCTAssertNil(memory.suggestions["three"])
        try await report("four",edit: "周报先写本周结果"); _ = try store.suggestionEvidence(id: "four")
        try store.offerSuggestion(id: "four",text: "周报先写本周结果"); memory.refresh()
        memory.resolve("four",accept: true)
        XCTAssertEqual(memory.rows.first?.source,.acceptedSuggestion)
        XCTAssertEqual(try store.choices(query: "写一份周报",previous: []).first?.id,memory.rows.first?.id)
    }
    func testTwoCompletedTasksOfferOneSuggestionThenNextPlanUsesIt() async throws {
        coordinator.modelConfigured = { true }
        coordinator.understand = { input in
            let summary = input.answers.isEmpty ? "写周报" : "按修改要求写周报"
            return TaskBrief(title: "写周报",summary: summary,deliverable: "周报",requester: "用户",questions: [],assumptions: [],
                             keywords: ["周报"],doneCriteria: "交付周报",approach: [],needsWork: true,needsCodex: false,needsNetwork: false)
        }
        coordinator.executionModel = { context in
            if context.contains("步骤 1：") { return #"{"tool":"finish","args":{"status":"completed","summary":"已交付周报"}}"# }
            return #"{"tool":"write_result_file","args":{"name":"周报.md","mode":"create","content":"OUTPUT_BODY_CANARY"}}"#
        }
        var evidence: [String] = []
        coordinator.suggestMemory = { text in evidence.append(text); return "周报用三段式" }
        func wait(_ predicate: () -> Bool) async throws {
            for _ in 0..<300 {
                if predicate() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw AssistantError.unavailable
        }
        for n in 1...2 {
            let task = try await coordinator.receive(input: "写第\(n)份周报",source: .notchText)
            func plan() -> AssistantPlan? { coordinator.tasks.first { $0.id == task.id }?.plan }
            try await wait { plan() != nil && !self.coordinator.hasPendingWrites }
            coordinator.retry(task.id,adjustment: "请把周报改成三段式")
            try await wait { plan()?.brief.summary == "按修改要求写周报" && !self.coordinator.hasPendingWrites }
            var card = try XCTUnwrap(plan()); card.outputDirectory = root.appendingPathComponent("report\(n)").path
            try await coordinator.confirm(id: task.id,plan: card)
            try await wait { self.coordinator.tasks.contains { $0.id == task.id && $0.status == .completed } && !self.coordinator.hasPendingWrites }
            XCTAssertTrue(FileManager.default.fileExists(atPath: card.outputDirectory + "/周报.md"))
            if n == 1 { XCTAssertTrue(memory.suggestions.isEmpty) }
            else {
                try await wait { self.memory.suggestions[task.id] != nil }
                XCTAssertTrue(memory.rows.isEmpty)
                memory.resolve(task.id,accept: true)
            }
        }
        XCTAssertEqual(evidence.count,1)
        XCTAssertFalse(evidence.joined().contains("OUTPUT_BODY_CANARY"))
        let next = try await coordinator.receive(input: "再写一份周报",source: .notchText)
        try await wait { self.coordinator.tasks.first { $0.id == next.id }?.plan != nil }
        let selected = coordinator.tasks.first { $0.id == next.id }?.plan?.memoryChoices?.first
        XCTAssertEqual(selected?.id,memory.rows.first?.id)
        XCTAssertEqual(selected?.selected,true)
    }
    func testMemoryCapacityAndDirectoryMigrationPreservePauseAndContents() throws {
        memory.save("合成迁移样例",kind: .project,editing: nil,ended: true)
        try store.performSync { db in
            try db.execute("""
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<499)
                INSERT INTO assistant_memories(id,kind,text,source,created_at_ms,updated_at_ms)
                  SELECT 'row-'||i,'aboutMe','样例'||i,'manual',i,i FROM n;
                """,operation: "capacity_fixture")
            XCTAssertThrowsError(try JotBloomStore.saveMemory(db,text: "第501条",kind: .aboutMe,source: .manual))
        }
        memory.configure(paused: true,chat: false)
        let parent = try TestTemporaryDirectory.make(); defer { TestTemporaryDirectory.remove(parent) }
        let target = try DataDirectoryMigration().migrate(store: store,parent: parent,location: DataLocationStore(controlDirectory: root))
        let moved = try JotBloomStore(dataDirectoryURL: target); defer { moved.close() }
        let controller = AssistantMemoryController(store: moved)
        XCTAssertTrue(controller.paused); XCTAssertFalse(controller.chatEnabled)
        controller.configure(paused: false,chat: false)
        XCTAssertEqual(controller.rows.count,500)
        XCTAssertEqual(controller.rows.first { $0.text == "合成迁移样例" }?.ended,true)
    }
    func testExplicitPreferenceToPlanAndBothOutboundRequests() async throws {
        let original = try await say("以后写方案都先给我一页纸大纲")
        XCTAssertEqual(original.answer,"已记住。")
        let hidden = "未勾选的私有代号 REDACTED_CANARY"
        memory.save(hidden,kind: .preference,editing: nil,ended: false)
        let checked = try XCTUnwrap(memory.rows.first { $0.kind == .practice })
        let unchecked = try XCTUnwrap(memory.rows.first { $0.text == hidden })
        var understandingInput: UnderstandingInput?
        coordinator.modelConfigured = { true }
        coordinator.understand = { input in
            understandingInput = input
            return TaskBrief(title: "竞品方案",summary: "写竞品方案",deliverable: "方案",requester: "用户",questions: [],assumptions: [],keywords: ["方案"],doneCriteria: "交付方案",approach: ["起草方案"],needsWork: true,needsCodex: false,needsNetwork: false)
        }
        coordinator.routeIntent = { _,previous,_ in
            XCTAssertNil(previous,"Local memory conversations must stay out of the routing request.")
            return .task
        }
        let taskTurn = try await store.submitChat("写一版竞品方案",token: UUID().uuidString,source: .aiChat)
        _ = try await coordinator.routeChat(taskTurn,history: store.chatContext(),allowNote: true)
        let task = try XCTUnwrap(coordinator.tasks.first { $0.chatTurn == taskTurn.token })
        for _ in 0..<200 {
            if coordinator.tasks.first(where: { $0.id == task.id })?.plan != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let input = try XCTUnwrap(understandingInput)
        XCTAssertFalse(input.text.contains(checked.text))
        for turn in input.history {
            XCTAssertFalse(turn.user.contains(checked.text)); XCTAssertFalse(turn.answer.contains(checked.text))
        }
        var plan = try XCTUnwrap(coordinator.tasks.first(where: { $0.id == task.id })?.plan)
        XCTAssertEqual(Set(plan.memoryChoices?.map(\.id) ?? []),Set([checked.id,unchecked.id]))
        XCTAssertFalse(try JotBloomStore.assistantJSON(plan).contains(hidden))
        XCTAssertEqual(try store.taskMemoryBlock(id: task.id),"")
        let index = try XCTUnwrap(plan.memoryChoices?.firstIndex { $0.id == unchecked.id })
        plan.memoryChoices?[index].selected = false
        plan.outputDirectory = root.appendingPathComponent("files").path; plan.allowCodex = true
        try await store.confirmAssistantPlan(id: task.id,plan: plan,now: 1)
        let connector = FixtureAgentConnector()
        let agent = AgentTaskService(store: store,connector: connector)
        await agent.configure(changed: { _ in },owned: { _ in }); await agent.configurePath("fixture")
        await connector.setAutoFinish()
        let capture = MemoryRuntimeFixture()
        await TaskRuntime(store: store,model: { await capture.step($0) },agent: agent).run(id: task.id)
        let modelRequests = await capture.contexts, agentRequests = await connector.prompts()
        XCTAssertFalse(modelRequests.isEmpty); XCTAssertEqual(agentRequests.count,1)
        for request in modelRequests + agentRequests {
            XCTAssertTrue(request.contains(checked.text))
            XCTAssertFalse(request.contains(hidden))
        }
        let done = try await store.assistantTask(id: task.id)
        XCTAssertEqual(done?.status,.completed)
        await agent.shutdown()
        memory.configure(paused: true,chat: true)
        XCTAssertEqual(try store.taskMemoryBlock(id: task.id),"")
    }
}
private actor MemoryRuntimeFixture {
    var contexts: [String] = []
    func step(_ text: String) -> String {
        contexts.append(text)
        if contexts.count == 1 { return #"{"tool":"delegate_to_codex","args":{"instructions":"写方案到 result.md"}}"# }
        return #"{"tool":"finish","args":{"status":"completed","summary":"已交付 result.md"}}"#
    }
}
