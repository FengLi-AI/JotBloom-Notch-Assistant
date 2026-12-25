import Foundation

extension JotBloomStore {
    public func assistantReminders() async throws -> [AssistantReminder] {
        try await performAsync { db in
            let row = try db.prepare("SELECT r.id,r.task_id,t.title,r.fire_at_ms,r.state,r.origin,s.state FROM assistant_reminders r JOIN assistant_tasks t ON t.id=r.task_id LEFT JOIN assistant_recurrences s ON s.task_id=r.task_id WHERE (t.status NOT IN ('completed','cancelled','failed') OR (t.status='completed' AND s.state='finished')) AND r.state IN ('pending','delivered','missed') ORDER BY r.fire_at_ms,r.id", operation: "assistant_reminders")
            var values: [AssistantReminder] = []
            while try row.stepRow() { values.append(.init(id: row.text(at: 0), taskID: row.text(at: 1), title: row.text(at: 2), fireAt: row.int64(at: 3), state: row.text(at: 4), origin: AssistantReminderOrigin(rawValue: row.text(at: 5)) ?? .auto, recurring: row.optionalText(at: 6) != nil, endsSeries: row.text(at: 6) == "finished")) }; return values
        }
    }
    func deliverAssistantReminders(now: Int64, missed: Bool) async throws -> [AssistantReminder] {
        try await deliverReminderBatch(now: now, missed: missed).delivered
    }

    func deliverReminderBatch(now: Int64, missed: Bool) async throws -> (delivered: [AssistantReminder], deferred: Set<String>) {
        try await performAsync { db in
            try db.transaction {
                let row = try db.prepare("SELECT r.id,r.task_id,t.title,r.fire_at_ms,r.origin FROM assistant_reminders r JOIN assistant_tasks t ON t.id=r.task_id WHERE r.state='pending' AND r.fire_at_ms<=? AND t.status NOT IN ('completed','cancelled','failed') ORDER BY r.fire_at_ms", operation: "due_assistant_reminders")
                try row.bind(now, at: 1); var result: [AssistantReminder] = []
                while try row.stepRow() { result.append(.init(id: row.text(at: 0), taskID: row.text(at: 1), title: row.text(at: 2), fireAt: row.int64(at: 3), state: missed ? "missed" : "delivered", origin: AssistantReminderOrigin(rawValue: row.text(at: 4)) ?? .auto)) }
                var delivered: [AssistantReminder] = []
                var deferred: Set<String> = []
                for pending in result {
                    var reminder = pending
                    // A broken series must not undo unrelated reminders due at the same time.
                    // Roll back only that series. Database errors still fail the entire transaction.
                    try db.execute("SAVEPOINT reminder_series", operation: "isolate_series")
                    do {
                        if let occurrence = try Self.advanceSeries(db, id: pending.taskID, actual: pending.fireAt, until: now) {
                            reminder = .init(id: pending.id, taskID: pending.taskID, title: pending.title, fireAt: occurrence.latest,
                                             state: pending.state, origin: pending.origin, recurring: true, endsSeries: occurrence.finished)
                        }
                    } catch AssistantError.missing, AssistantError.invalidTransition, SettingsError.responseInvalid, is DecodingError {
                        try db.execute("ROLLBACK TO reminder_series", operation: "undo_incomplete_series")
                        deferred.insert(pending.id)
                    }
                    try db.execute("RELEASE reminder_series", operation: "release_series")
                    if deferred.contains(pending.id) { continue }
                    let update = try db.prepare("UPDATE assistant_reminders SET state=?,delivered_at_ms=?,fire_at_ms=? WHERE id=? AND state='pending'", operation: "deliver_assistant_reminder")
                    try update.bind(reminder.state, at: 1); try update.bind(now, at: 2); try update.bind(reminder.fireAt, at: 3); try update.bind(reminder.id, at: 4); try update.executeDone()
                    try Self.appendAssistantEvent(db, taskID: reminder.taskID, kind: "reminder", text: (missed ? "错过提醒：" : "到点提醒：") + AssistantDates.text(reminder.fireAt), time: now)
                    delivered.append(reminder)
                }
                return (delivered, deferred)
            }
        }
    }
    func resolveAssistantReminders(ids: [String], snooze: Bool, now: Int64, snoozeMinutes: Int = 60) async throws {
        guard [10, 60].contains(snoozeMinutes) else { throw AssistantError.invalidTransition }
        try await performAsync { db in
            try db.transaction {
                var tasks: Set<String> = []
                for id in Set(ids) {
                    let row = try db.prepare("SELECT task_id FROM assistant_reminders WHERE id=? AND state IN ('missed','delivered')", operation: "resolve_reminder_read")
                    try row.bind(id, at: 1); guard try row.stepRow() else { continue }
                    let taskID = row.text(at: 0); tasks.insert(taskID)
                    if snooze {
                        let series = try db.prepare("SELECT 1 FROM assistant_recurrences WHERE task_id=?", operation: "check_series_snooze")
                        try series.bind(taskID, at: 1)
                        if try series.stepRow() { throw AssistantError.invalidTransition }
                    }
                    let update = try db.prepare("UPDATE assistant_reminders SET state=?,fire_at_ms=CASE WHEN ? THEN ? ELSE fire_at_ms END,origin=CASE WHEN ? THEN 'user' ELSE origin END,delivered_at_ms=CASE WHEN ? THEN NULL ELSE delivered_at_ms END WHERE id=?", operation: "resolve_reminder")
                    try update.bind(snooze ? "pending" : "acknowledged", at: 1); try update.bind(Int64(snooze ? 1 : 0), at: 2)
                    try update.bind(now + Int64(snoozeMinutes) * 60_000, at: 3); try update.bind(Int64(snooze ? 1 : 0), at: 4); try update.bind(Int64(snooze ? 1 : 0), at: 5); try update.bind(id, at: 6); try update.executeDone()
                }
                for id in tasks {
                    let pending = try db.prepare("SELECT id FROM assistant_reminders WHERE task_id=? AND state IN ('pending','delivered','missed') LIMIT 1", operation: "remaining_reminders")
                    try pending.bind(id, at: 1)
                    if try !pending.stepRow() {
                        let complete = try db.prepare("UPDATE assistant_tasks SET status='completed',completed_at_ms=?,updated_at_ms=? WHERE id=? AND status='scheduled'", operation: "complete_reminder_task")
                        try complete.bind(now, at: 1); try complete.bind(now, at: 2); try complete.bind(id, at: 3); try complete.executeDone()
                    }
                    try Self.appendAssistantEvent(db, taskID: id, kind: "reminderResolved", text: snooze ? (snoozeMinutes == 60 ? "已推迟 1 小时。" : "已推迟 10 分钟。") : "已处理本次提醒。", time: now)
                }
            }
        }
    }
    /// Chat receipt and routed mutation commit together; no duplicate user row or partial note/task.
    func commitAssistantRoute(turn: ChatTurn, intent: AssistantIntent, edit: PreparedReminderEdit? = nil) async throws -> AssistantChatResult {
        try await performAsync { db in
            try db.transaction {
                let check = try db.prepare("SELECT state,attempt_token FROM chat_messages WHERE id=?", operation: "route_current_turn")
                try check.bind(turn.id, at: 1)
                guard try check.stepRow(), check.text(at: 0) == "waiting", check.text(at: 1) == turn.attempt else { throw ChatError.stale }
                var row = turn; var noteID: Int64?
                switch intent {
                case .chat: return .chat
                case .incompleteReminder:
                    throw ExecutionError.invalid("模型识别到你要管理提醒，但未能确定具体操作。提醒尚未更改，可以重试。")
                case .reminder(let command):
                    try Self.routeReminder(db, turn: &row, command: command, edit: edit)
                case .task:
                    _ = try Self.insertAssistantTask(db, id: turn.token, input: turn.user, source: .chat, attachments: [], session: turn.session, turn: turn.token, modelConfigured: true)
                    row.answer = "已转为任务。"
                case .note(let text):
                    if MemoryLanguage.explicit(turn.user) { row.errorCode = "localMemory" }
                    if MemoryLanguage.explicit(turn.user), try Self.memorySettings(db).paused {
                        row.answer = MemoryIssue.paused.rawValue
                    } else {
                        noteID = try Self.insertMemoryNote(db,text: text,token: turn.token)
                        row.answer = text.count > 200 && MemoryLanguage.explicit(turn.user) ? "这段太长，先存进灵感了。" : "已存进灵感。"
                    }
                case .reviewMemory, .memory, .memoryMessage:
                    row.answer = try Self.applyMemoryIntent(db,turn: turn,intent: intent)
                    row.errorCode = "localMemory"
                }
                row.status = .complete
                let finish = try db.prepare("UPDATE chat_messages SET state='complete',content=?,error_code=? WHERE id=? AND attempt_token=?", operation: "assistant_routed_receipt")
                try finish.bind(row.answer, at: 1); try finish.bind(row.errorCode, at: 2); try finish.bind(row.id, at: 3); try finish.bind(row.attempt, at: 4); try finish.executeDone()
                return .handled(row, noteID: noteID)
            }
        }
    }
    func undoAssistantNote(id: Int64, turn: String) async throws {
        try await performAsync { db in
            try db.transaction {
                let row = try db.prepare("DELETE FROM inspirations WHERE id=? AND lifecycle_token=? AND content_revision=0", operation: "undo_assistant_note")
                try row.bind(id, at: 1); try row.bind(turn, at: 2); try row.executeDone()
                guard try db.changesCount() == 1 else { throw AssistantError.stale }
                let receipt = try db.prepare("UPDATE chat_messages SET content='已撤销保存灵感。' WHERE turn_token=? AND role='assistant'", operation: "undo_note_receipt")
                try receipt.bind(turn, at: 1); try receipt.executeDone()
            }
        }
    }
}
