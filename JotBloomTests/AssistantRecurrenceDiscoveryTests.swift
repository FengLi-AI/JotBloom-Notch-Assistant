import XCTest
@testable import JotBloomCore

final class AssistantRecurrenceDiscoveryTests: XCTestCase {
    private var root: URL!
    private var store: JotBloomStore!
    private let zone = TimeZone(identifier: "Asia/Shanghai")!
    override func setUpWithError() throws {
        root = try TestTemporaryDirectory.make()
        store = try JotBloomStore(dataDirectoryURL: root)
    }
    override func tearDownWithError() throws { store.close(); TestTemporaryDirectory.remove(root) }

    private func ms(_ text: String) -> Int64 { AssistantDates.parse(text, timeZone: zone)! }
    private func date(_ text: String) -> Date { Date(timeIntervalSince1970: Double(ms(text)) / 1000) }

    func testCalendarBoundariesDSTAndCreationTimeZone() throws {
        let monthly = RecurrenceRule(frequency: .monthly, monthDay: 31, time: "17:00")
        XCTAssertEqual(monthly.next(after: ms("2028-01-31T17:00"), zone: zone), ms("2028-02-29T17:00"))
        XCTAssertEqual(monthly.next(after: ms("2026-03-31T17:00"), zone: zone), ms("2026-04-30T17:00"))
        let weekdays = RecurrenceRule(frequency: .weekdays, time: "09:00")
        XCTAssertEqual(weekdays.next(after: ms("2026-11-20T09:00"), zone: zone), ms("2026-11-23T09:00"))
        let weekly = RecurrenceRule(frequency: .weekly, weekdays: [3,5], time: "17:00", endsAt: "2026-11-27")
        XCTAssertEqual(weekly.next(after: ms("2026-11-25T17:00"), zone: zone), ms("2026-11-27T17:00"))
        XCTAssertNil(weekly.next(after: ms("2026-11-27T17:00"), zone: zone))
        let ny = TimeZone(identifier: "America/New_York")!
        let spring = RecurrenceRule(frequency: .daily, time: "02:30")
        XCTAssertEqual(spring.next(after: ms("2026-03-08T12:00"), zone: ny), ms("2026-03-08T15:00"))
        let fall = RecurrenceRule(frequency: .daily, time: "01:30")
        let first = try XCTUnwrap(fall.next(after: ms("2026-11-01T12:00"), zone: ny))
        XCTAssertEqual(first, ms("2026-11-01T13:30"))
        XCTAssertEqual(fall.next(after: first, zone: ny), ms("2026-11-02T14:30"))
        XCTAssertThrowsError(try RecurrenceRule(frequency: .weekly, weekdays: [0], time: "17:00").validate(in: zone))
    }

    private func schedule(_ rule: RecurrenceRule, first: Int64) async throws -> String {
        let task = try await store.createAssistantTask(id: UUID().uuidString, input: "每周五下午5点提醒我写周报", source: .chat, attachments: [])
        try await store.beginAssistantUnderstanding(id: task.id, answer: nil, adjustment: nil)
        let brief = TaskBrief(title: "周报", summary: "提醒写周报", deliverable: "提醒", requester: "用户", questions: [], assumptions: [], keywords: [], doneCriteria: "", approach: [], needsWork: false, needsCodex: false, needsNetwork: false, recurrence: rule)
        let plan = AssistantPlan(brief: brief, reminders: [first], recurrenceZone: zone.identifier, materials: [], outputDirectory: root.path)
        try await store.saveAssistantUnderstanding(id: task.id, brief: brief, plan: plan, directReminder: true)
        return task.id
    }

    @MainActor func testIncompleteSeriesCannotBlockOtherRemindersAndRecoveryDoesNotDuplicate() async throws {
        struct Clock: AssistantClock { var now: Date }
        let first = ms("2026-11-06T17:00")
        let broken = try await schedule(.init(frequency: .daily, time: "17:00", count: 2), first: first)
        let working = try await schedule(.init(frequency: .daily, time: "17:00"), first: first)
        let plan = try await store.assistantTask(id: broken)?.plan
        let original = try JotBloomStore.assistantJSON(XCTUnwrap(plan))
        func setPlan(_ json: String?) throws {
            try store.performSync { db in
                let update = try db.prepare("UPDATE assistant_tasks SET plan_json=? WHERE id=?", operation: "test_series_plan")
                try update.bind(json, at: 1)
                try update.bind(broken, at: 2)
                try update.executeDone()
            }
        }
        try setPlan(nil)
        let scheduler = ReminderScheduler(store: store, clock: Clock(now: date("2026-11-06T17:01")))
        defer { scheduler.stop() }
        var warnings = 0, delivered: [String] = []
        scheduler.onIncompleteSeries = { warnings += 1 }
        scheduler.onDue = { values, _ in delivered.append(contentsOf: values.map(\.taskID)) }
        await scheduler.start()
        await scheduler.refresh()
        XCTAssertEqual(warnings, 1)
        XCTAssertEqual(delivered, [working])
        let before = try await store.assistantReminders()
        XCTAssertEqual(before.filter { $0.taskID == broken && $0.state == "pending" }.map(\.fireAt), [first])
        try setPlan(original)
        await scheduler.refresh()
        await scheduler.refresh(missed: true)
        XCTAssertEqual(delivered, [working, broken])
        let after = try await store.assistantReminders()
        XCTAssertEqual(after.filter { $0.state == "pending" }.map(\.fireAt), Array(repeating: ms("2026-11-07T17:00"), count: 2))
    }

    func testLateDeliveryMergeFinalCountRestartAndAck() async throws {
        let friday = ms("2026-11-06T17:00")
        let id = try await schedule(.init(frequency: .weekly, weekdays: [5], time: "17:00", count: 4), first: friday)
        _ = try await store.deliverAssistantReminders(now: friday, missed: false)
        store.close()
        store = try JotBloomStore(dataDirectoryURL: root)
        let late = try await store.deliverAssistantReminders(now: ms("2026-11-22T09:00"), missed: true)
        XCTAssertEqual(late.map(\.fireAt), [ms("2026-11-20T17:00")])
        let remaining = try await store.assistantReminders()
        XCTAssertEqual(remaining.filter { $0.state == "pending" }.map(\.fireAt), [ms("2026-11-27T17:00")])
        XCTAssertEqual(remaining.filter { $0.state != "pending" }.map(\.id), late.map(\.id))
        let final = try await store.deliverAssistantReminders(now: ms("2026-12-11T17:00"), missed: true)
        XCTAssertTrue(final.first?.endsSeries == true)
        XCTAssertEqual(final.map(\.fireAt), [ms("2026-11-27T17:00")])
        let completed = try await store.assistantTask(id: id)
        XCTAssertEqual(completed?.status, .completed)
        let finalNotice = try await store.assistantReminders()
        XCTAssertEqual(finalNotice.map(\.id), final.map(\.id))
        try await store.resolveAssistantReminders(ids: final.map(\.id), snooze: false, now: ms("2026-12-11T17:01"))
        let resolved = try await store.assistantReminders()
        XCTAssertTrue(resolved.isEmpty)
    }

    func testEditOneEarlierSkipChangeRuleStopAndStaleClick() async throws {
        let now = ms("2026-11-23T09:00"), friday = ms("2026-11-27T17:00"), thursday = ms("2026-11-26T17:00")
        let id = try await schedule(.init(frequency: .weekly, weekdays: [5], time: "17:00"), first: friday)
        try await store.changeSeries(id: id, change: .once(thursday), expected: friday, now: now)
        do { try await store.changeSeries(id: id, change: .stop, expected: friday, now: now); XCTFail("stale edit") } catch {}
        _ = try await store.deliverAssistantReminders(now: thursday, missed: false)
        let afterOne = try await store.assistantReminders()
        let following = ms("2026-12-04T17:00")
        XCTAssertEqual(afterOne.filter { $0.state == "pending" }.map(\.fireAt), [following])
        try await store.changeSeries(id: id, change: .skip, expected: following, now: thursday)
        let skipped = try await store.assistantReminders()
        XCTAssertEqual(skipped.map(\.fireAt), [ms("2026-12-11T17:00")])
        try await store.changeSeries(id: id, change: .future(.init(frequency: .daily, time: "18:00")), expected: skipped[0].fireAt, now: thursday)
        let changed = try await store.assistantReminders()
        XCTAssertEqual(changed.map(\.fireAt), [ms("2026-11-26T18:00")])
        try await store.changeSeries(id: id, change: .stop, expected: changed[0].fireAt, now: thursday)
        let stopped = try await store.assistantReminders()
        XCTAssertTrue(stopped.isEmpty)
    }

    private func seedTask(_ status: String, due: Int64? = nil) async throws -> String {
        let task = try await store.createAssistantTask(id: UUID().uuidString, input: "测试任务", source: .chat, attachments: [])
        try store.performSync { db in
            let row = try db.prepare("UPDATE assistant_tasks SET status=?,updated_at_ms=?,due_at_ms=? WHERE id=?", operation: "seed_discovery")
            try row.bind(status, at: 1)
            try row.bind(ms("2026-11-25T09:00"), at: 2)
            try row.bind(due.map(String.init), at: 3)
            try row.bind(task.id, at: 4)
            try row.executeDone()
        }
        return task.id
    }

    func testLocalDiscoveryThresholdsQuietDedupDailyGroupingAndDismissal() async throws {
        _ = try await seedTask("waitingUser")
        _ = try await seedTask("interrupted")
        let dueID = try await seedTask("planReady", due: ms("2026-11-26T20:00"))
        _ = try await seedTask("running", due: ms("2026-11-26T20:00"))
        _ = try await seedTask("queued", due: ms("2026-11-26T20:00"))
        let settings = DiscoverySettings()
        let early = try await store.scanDiscoveries(now: date("2026-11-25T12:59"), zone: zone, settings: settings)
        XCTAssertTrue(early.shown.isEmpty)
        let quiet = try await store.scanDiscoveries(now: date("2026-11-25T22:00"), zone: zone, settings: settings)
        XCTAssertTrue(quiet.shown.isEmpty)
        let day = date("2026-11-26T09:00")
        let first = try await store.scanDiscoveries(now: day, zone: zone, settings: settings)
        XCTAssertEqual(first.shown.count, 4)
        XCTAssertEqual(Set(first.shown.map(\.groupID)).count, 3)
        XCTAssertEqual(Set(first.shown.map(\.kind)), [.waitingTooLong,.interrupted,.dueSoon])
        let important = try XCTUnwrap(first.important)
        XCTAssertEqual(important.taskID, dueID)
        let again = try await store.scanDiscoveries(now: day, zone: zone, settings: settings)
        XCTAssertNil(again.important)
        XCTAssertEqual(again.shown, first.shown)
        _ = try await store.handleDiscovery(id: important.id, dismiss: true, modelConfigured: false, now: day, zone: zone)
        var disabled = settings
        disabled.disabled.insert(.waitingTooLong)
        let filtered = try await store.scanDiscoveries(now: day, zone: zone, settings: disabled)
        XCTAssertEqual(filtered.shown.map(\.kind), [.interrupted])
    }

    @MainActor func testWeeklyCountOnlyUntilUserClickAndPlanWaitsForStart() async throws {
        let now = Date()
        let instant = Int64(now.timeIntervalSince1970 * 1000)
        let suite = "JotBloomTests.discovery." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = AssistantCoordinator(store: store, defaults: defaults)
        var settings = DiscoverySettings()
        settings.quietStart = 0; settings.quietEnd = 0
        settings.reviewWeekday = 1; settings.reviewMinute = 0
        coordinator.agentSettings.discovery = settings
        try store.performSync { db in
            for n in 0..<6 {
                let id = try JotBloomStore.insertMemoryNote(db, text: "合成灵感 \(n)", token: UUID().uuidString)
                let when = try db.prepare("UPDATE inspirations SET created_at_utc_ms=? WHERE id=?", operation: "weekly_test_times")
                try when.bind(n == 5 ? instant - 9 * 86_400_000 : instant, at: 1)
                try when.bind(id, at: 2)
                try when.executeDone()
            }
        }
        var calls = 0
        coordinator.modelConfigured = { true }
        coordinator.understand = { input in
            calls += 1
            XCTAssertTrue(input.weeklyReview)
            return .init(title: "每周回顾", summary: "按主题归类", deliverable: "回顾", requester: "用户", questions: [], assumptions: [], keywords: [], doneCriteria: "整理所选灵感", approach: [], needsWork: true, needsCodex: false, needsNetwork: false)
        }
        coordinator.executionModel = { _ in XCTFail("weekly discovery must wait for Start"); throw ChatError.stale }
        await coordinator.start()
        let discovery = try XCTUnwrap(coordinator.discoveries.first)
        XCTAssertEqual(discovery.kind, .weeklyReview)
        XCTAssertTrue(discovery.text.contains("5 条"))
        XCTAssertTrue(coordinator.tasks.isEmpty)
        XCTAssertEqual(calls, 0)
        let opened = try await coordinator.actOnDiscovery(discovery)
        let id = try XCTUnwrap(opened)
        for _ in 0..<200 where !coordinator.tasks.contains(where: { $0.id == id && $0.status == .planReady }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let saved = try await store.assistantTask(id: id)
        XCTAssertEqual(saved?.status, .planReady)
        XCTAssertNil(saved?.scope)
        XCTAssertEqual(saved?.plan?.materials.count, 5)
        XCTAssertFalse(saved?.plan?.autoFind ?? true)
        XCTAssertTrue(coordinator.discoveries.isEmpty)
        XCTAssertEqual(calls, 1)
        await coordinator.pauseAndDrain()
    }
}
