import Foundation

struct PreparedReminderEdit: Sendable {
    let context: ReminderEditContext
    let change: ReminderEdit
}

extension JotBloomStore {
    static func editContext(_ db: SQLiteConnection, turn: ChatTurn, task: AssistantTask) throws -> ReminderEditContext? {
        let pending = try db.prepare("SELECT fire_at_ms FROM assistant_reminders WHERE task_id=? AND state='pending' ORDER BY fire_at_ms LIMIT 2", operation: "chat_edit_reminder_times")
        try pending.bind(task.id, at: 1)
        guard try pending.stepRow() else { return nil }
        let next = pending.int64(at: 0)
        guard try !pending.stepRow() else { return nil }
        return .init(taskID: task.id, revision: task.updatedAt, input: turn.user, requestedAt: turn.timestamp,
                     next: next, rule: task.brief?.recurrence, zone: task.plan?.recurrenceZone.flatMap(TimeZone.init(identifier:)) ?? .current)
    }

    static func rescheduleReminder(_ db: SQLiteConnection, turn: ChatTurn, task: AssistantTask, edit: PreparedReminderEdit?, now: Int64) throws -> String {
        guard let current = try editContext(db, turn: turn, task: task) else {
            return "《\(task.title)》没有唯一待触发的时间可供改期。请在提醒详情查看安排。"
        }
        guard let edit, current == edit.context else { throw AssistantError.stale }
        let prefix: String
        switch edit.change {
        case .clarify:
            return "《\(task.title)》尚未改期。请说明要改到哪天或几点；重复提醒可以只改下一次，也可以调整以后的周期。"
        case .once(let date):
            guard date > now else { return "指定的时间已经过去，提醒仍按原安排执行。" }
            if current.rule != nil {
                try changeSeries(db, id: task.id, change: .once(date), expected: current.next, now: now)
                prefix = "已单独调整下一次提醒。"
            } else {
                try moveSingleReminder(db, task: task, context: current, date: date, now: now)
                prefix = "已调整《\(task.title)》。"
            }
        case .series(let rule):
            guard current.rule != nil else { throw AssistantError.invalidTransition }
            try changeSeries(db, id: task.id, change: .future(rule), expected: current.next, now: now)
            prefix = "已调整重复安排。"
        }
        guard let updated = try assistantTask(task.id, db: db), let saved = try editContext(db, turn: turn, task: updated) else { throw AssistantError.stale }
        let schedule = saved.rule.map { "周期为" + $0.label + "。" } ?? ""
        return prefix + schedule + "下次提醒时间为" + saved.localDateTime(saved.next).replacingOccurrences(of: "T", with: " ") + "（" + saved.zone.identifier + "）。"
    }

    private static func moveSingleReminder(_ db: SQLiteConnection, task: AssistantTask, context: ReminderEditContext, date: Int64, now: Int64) throws {
        guard var plan = task.plan else { throw AssistantError.stale }
        let update = try db.prepare("UPDATE assistant_reminders SET fire_at_ms=?,origin='user' WHERE task_id=? AND state='pending' AND fire_at_ms=?", operation: "move_chat_single_reminder")
        try update.bind(date, at: 1)
        try update.bind(task.id, at: 2)
        try update.bind(context.next, at: 3)
        try update.executeDone()
        guard try db.changesCount() == 1 else { throw AssistantError.stale }
        if let index = plan.reminders.firstIndex(of: context.next) { plan.editReminder(at: index, time: date) }
        else { plan.reminders = []; plan.reminderOrigins = nil; plan.addReminder(date, origin: .user) }
        plan.brief.remindAt = context.localDateTime(date)
        let save = try db.prepare("UPDATE assistant_tasks SET plan_json=?,brief_json=?,updated_at_ms=? WHERE id=?", operation: "save_chat_single_reminder")
        try save.bind(assistantJSON(plan), at: 1)
        try save.bind(assistantJSON(plan.brief), at: 2)
        try save.bind(now, at: 3)
        try save.bind(task.id, at: 4)
        try save.executeDone()
        try appendAssistantEvent(db, taskID: task.id, kind: "reminder", text: "你在对话中将提醒改到" + context.localDateTime(date), time: now)
    }
}
