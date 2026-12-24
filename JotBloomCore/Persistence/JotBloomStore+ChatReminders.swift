import Foundation

extension JotBloomStore {
    /// Bind pronouns to this conversation. Older clients recorded a control as a
    /// separate task; follow consecutive control turns back to the original reminder.
    /// Preserve terminal targets too: repeating a cancellation must not find a
    /// different, still active reminder after the first one has stopped.
    private static func previousReminderTask(_ db: SQLiteConnection, turn: ChatTurn) throws -> AssistantTask? {
        let row = try db.prepare("""
            SELECT l.task_id FROM chat_messages a JOIN chat_sessions s ON s.id=a.session_id
            LEFT JOIN assistant_task_links l ON l.chat_turn_token=a.turn_token AND l.chat_session_token=s.token
            WHERE s.token=? AND a.role='assistant' AND a.id<? ORDER BY a.id DESC LIMIT 8
            """, operation: "previous_chat_reminder")
        try row.bind(turn.session, at: 1)
        try row.bind(turn.id, at: 2)
        while try row.stepRow() {
            guard let id = row.optionalText(at: 0), let task = try assistantTask(id, db: db) else { return nil }
            if task.status == .scheduled || task.brief?.needsWork == false { return task }
            if ReminderCommand.direct(task.rawInput) == nil { return nil }
        }
        return nil
    }

    private static func matchesReminder(_ task: AssistantTask, subject: String) -> Bool {
        let needle = ReminderCommand.normalized(subject)
        guard !needle.isEmpty else { return false }
        return [task.title, task.rawInput, task.brief?.recurrence?.label ?? ""].contains {
            ReminderCommand.normalized($0).contains(needle)
        }
    }

    private static func reminderTarget(_ db: SQLiteConnection, turn: ChatTurn, command: ReminderCommand) throws -> AssistantTask? {
        let previous = try previousReminderTask(db, turn: turn)
        let target: AssistantTask?
        switch command.target {
        case .previous:
            target = previous
        case .named(let subject):
            let rows = try db.prepare("SELECT id FROM assistant_tasks WHERE status='scheduled' ORDER BY created_at_ms DESC", operation: "named_scheduled_reminders")
            var matches: [AssistantTask] = []
            while matches.count < 2, try rows.stepRow() {
                if let task = try assistantTask(rows.text(at: 0), db: db), matchesReminder(task, subject: subject) { matches.append(task) }
            }
            if matches.isEmpty, let previous, previous.status.isTerminal, previous.brief?.needsWork == false, matchesReminder(previous, subject: subject) {
                target = previous
            } else { target = matches.count == 1 ? matches.first : nil }
        case .choose: target = nil
        }
        return target
    }

    func reminderEditContext(turn: ChatTurn, command: ReminderCommand, selection: AssistantTask?) async throws -> ReminderEditContext? {
        try await performAsync { db in
            let target: AssistantTask?
            if let selection {
                target = try Self.assistantTask(selection.id, db: db)
                guard target?.updatedAt == selection.updatedAt else { throw AssistantError.stale }
            } else {
                target = try Self.reminderTarget(db, turn: turn, command: command)
            }
            guard let target, target.status == .scheduled else { return nil }
            return try Self.editContext(db, turn: turn, task: target)
        }
    }

    static func routeReminder(_ db: SQLiteConnection, turn: inout ChatTurn, command: ReminderCommand, edit: PreparedReminderEdit?) throws {
        let target = try reminderTarget(db, turn: turn, command: command)
        turn.errorCode = "localReminder"
        if let target, target.status == .scheduled {
            try applyReminderCommand(db, turn: &turn, task: target, action: command.action, edit: edit)
            return
        }
        if let target, target.status.isTerminal, target.brief?.needsWork == false {
            turn.answer = "《\(target.title)》已结束，后续没有安排提醒。"
            try linkReminderTurn(db, turn: turn, task: target)
            return
        }
        let active = try db.prepare("SELECT 1 FROM assistant_tasks WHERE status='scheduled' LIMIT 1", operation: "has_scheduled_reminder")
        if try active.stepRow() {
            turn.errorCode = command.choiceCode
            let verb: String
            switch command.action {
            case .cancel: verb = "取消"
            case .skip: verb = "跳过这一次"
            case .reschedule: verb = "改期"
            }
            turn.answer = "要对哪条提醒执行“\(verb)”？请选择下面的提醒。"
        } else {
            turn.answer = "目前没有已安排的提醒。"
        }
    }

    private static func linkReminderTurn(_ db: SQLiteConnection, turn: ChatTurn, task: AssistantTask) throws {
        let link = try db.prepare("INSERT INTO assistant_task_links(chat_turn_token,chat_session_token,task_id,title_snapshot) VALUES(?,?,?,?)", operation: "link_chat_reminder_action")
        try link.bind(turn.token, at: 1)
        try link.bind(turn.session, at: 2)
        try link.bind(task.id, at: 3)
        try link.bind(task.title, at: 4)
        try link.executeDone()
    }

    private static func applyReminderCommand(_ db: SQLiteConnection, turn: inout ChatTurn, task: AssistantTask, action: ReminderCommand.Action, edit: PreparedReminderEdit?) throws {
        guard task.status == .scheduled else { throw AssistantError.stale }
        let now = chatNow()
        switch action {
        case .reschedule:
            turn.answer = try rescheduleReminder(db, turn: turn, task: task, edit: edit, now: now)
        case .cancel:
            try transitionAssistantTask(db, id: task.id, event: .cancelled, text: "你在对话中取消了这条提醒。")
            turn.answer = "已取消《\(task.title)》，以后不会再提醒。"
        case .skip:
            let row = try db.prepare("""
                SELECT id,fire_at_ms,state FROM assistant_reminders WHERE task_id=? AND state IN ('delivered','missed','pending')
                ORDER BY state='pending', fire_at_ms,id LIMIT 1
                """, operation: "next_chat_reminder_occurrence")
            try row.bind(task.id, at: 1)
            guard try row.stepRow() else { throw AssistantError.stale }
            let occurrence = row.int64(at: 1)
            if task.brief?.recurrence != nil && row.text(at: 2) == "pending" {
                try changeSeries(db, id: task.id, change: .skip, expected: occurrence, now: now)
            } else {
                let skip = try db.prepare("UPDATE assistant_reminders SET state='acknowledged' WHERE id=?", operation: "skip_reminder_from_chat")
                try skip.bind(row.text(at: 0), at: 1)
                try skip.executeDone()
                let pending = try db.prepare("SELECT 1 FROM assistant_reminders WHERE task_id=? AND state IN ('pending','missed','delivered') LIMIT 1", operation: "remaining_chat_occurrences")
                try pending.bind(task.id, at: 1)
                if try !pending.stepRow() { try transitionAssistantTask(db, id: task.id, event: .completed, text: "已跳过最后一次提醒。") }
                else { try appendAssistantEvent(db, taskID: task.id, kind: "reminderResolved", text: "你在对话中跳过了这一次提醒。", time: now) }
            }
            turn.answer = "已跳过《\(task.title)》在 \(AssistantDates.text(occurrence)) 的这一次提醒。"
        }
        turn.errorCode = "localReminder"
        try linkReminderTurn(db, turn: turn, task: task)
    }

    func chooseChatReminder(turn: ChatTurn, taskID: String, expectedUpdate: Int64, edit: PreparedReminderEdit? = nil) async throws -> ChatTurn {
        try await performAsync { db in
            try db.transaction {
                let row = try db.prepare("""
                    SELECT a.error_code FROM chat_messages a JOIN chat_sessions s ON s.id=a.session_id
                    WHERE a.id=? AND a.turn_token=? AND a.attempt_token=? AND a.state='complete' AND s.token=? AND s.slot=1
                    """, operation: "check_reminder_choice")
                try row.bind(turn.id, at: 1); try row.bind(turn.token, at: 2)
                try row.bind(turn.attempt, at: 3); try row.bind(turn.session, at: 4)
                guard try row.stepRow(), let action = ReminderCommand.choiceAction(row.optionalText(at: 0)),
                      let task = try Self.assistantTask(taskID, db: db), task.updatedAt == expectedUpdate else { throw AssistantError.stale }
                var receipt = turn
                try Self.applyReminderCommand(db, turn: &receipt, task: task, action: action, edit: edit)
                let update = try db.prepare("UPDATE chat_messages SET content=?,error_code=? WHERE id=?", operation: "finish_reminder_choice")
                try update.bind(receipt.answer, at: 1); try update.bind(receipt.errorCode, at: 2)
                try update.bind(turn.id, at: 3); try update.executeDone()
                return receipt
            }
        }
    }
}
