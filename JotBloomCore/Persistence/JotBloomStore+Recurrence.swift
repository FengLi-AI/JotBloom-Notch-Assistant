import Foundation

extension JotBloomStore {
    private struct Series {
        var rule: RecurrenceRule
        let zone: TimeZone
        let anchor: Int64
        var remaining: Int?
    }

    private static func activeSeries(_ db: SQLiteConnection, id: String) throws -> Series? {
        let row = try db.prepare("SELECT rule_json,time_zone,next_fire_at_ms,remaining_count FROM assistant_recurrences WHERE task_id=? AND state='active'", operation: "read_active_series")
        try row.bind(id, at: 1)
        guard try row.stepRow() else { return nil }
        guard let zone = TimeZone(identifier: row.text(at: 1)) else { throw SettingsError.responseInvalid }
        let rule = try JSONDecoder().decode(RecurrenceRule.self, from: Data(row.text(at: 0).utf8))
        try rule.validate(in: zone)
        return Series(rule: rule, zone: zone, anchor: row.int64(at: 2), remaining: row.optionalText(at: 3).flatMap(Int.init))
    }

    static func startSeries(_ db: SQLiteConnection, id: String, rule: RecurrenceRule, first: Int64, zone: TimeZone) throws {
        try rule.validate(in: zone)
        let row = try db.prepare("INSERT INTO assistant_recurrences(id,task_id,rule_json,time_zone,next_fire_at_ms,remaining_count,ends_at_ms,state) VALUES(?,?,?,?,?,?,?,'active')", operation: "start_reminder_series")
        try row.bind(id, at: 1)
        try row.bind(id, at: 2)
        try row.bind(assistantJSON(rule), at: 3)
        try row.bind(zone.identifier, at: 4)
        try row.bind(first, at: 5)
        try row.bind(rule.count.map(String.init), at: 6)
        try row.bind(rule.endsAt.flatMap { AssistantDates.parse($0, timeZone: zone) }.map(String.init), at: 7)
        try row.executeDone()
        try insertAssistantReminders(db, id: id, times: [first], origins: [String(first): .explicit])
    }

    /// Consume the pending occurrence and any missed nominal occurrences in a single
    /// transaction. Store only the latest notification and the single next occurrence.
    static func advanceSeries(_ db: SQLiteConnection, id: String, actual: Int64, until now: Int64) throws -> (latest: Int64, finished: Bool)? {
        guard let series = try activeSeries(db, id: id) else { return nil }
        var remaining = series.remaining
        var latest = actual
        var cursor = max(series.anchor, actual)
        var next: Int64?
        while true {
            remaining = remaining.map { $0 - 1 }
            guard remaining != 0, let following = series.rule.next(after: cursor, zone: series.zone) else { break }
            if following > now { next = following; break }
            latest = following
            cursor = following
        }
        try updateSeries(db, id: id, next: next, remaining: remaining, rule: series.rule, zone: series.zone, now: now)
        // A newer delivery supersedes an older unanswered occurrence of the same series.
        let old = try db.prepare("UPDATE assistant_reminders SET state='acknowledged' WHERE task_id=? AND state IN ('missed','delivered')", operation: "merge_old_occurrences")
        try old.bind(id, at: 1)
        try old.executeDone()
        return (latest, next == nil)
    }

    private static func updateSeries(_ db: SQLiteConnection, id: String, next: Int64?, remaining: Int?, rule: RecurrenceRule, zone: TimeZone, now: Int64, stopped: Bool = false) throws {
        let update = try db.prepare("UPDATE assistant_recurrences SET rule_json=?,next_fire_at_ms=?,remaining_count=?,ends_at_ms=?,state=? WHERE task_id=?", operation: "advance_reminder_series")
        try update.bind(assistantJSON(rule), at: 1)
        try update.bind(next.map(String.init), at: 2)
        try update.bind(remaining.map(String.init), at: 3)
        try update.bind(rule.endsAt.flatMap { AssistantDates.parse($0, timeZone: zone) }.map(String.init), at: 4)
        try update.bind(next != nil ? "active" : stopped ? "stopped" : "finished", at: 5)
        try update.bind(id, at: 6)
        try update.executeDone()
        guard var plan = try assistantTask(id, db: db)?.plan else { throw AssistantError.missing }
        plan.brief.recurrence = rule
        plan.reminders = next.map { [$0] } ?? []
        let task = try db.prepare("UPDATE assistant_tasks SET plan_json=?,brief_json=?,updated_at_ms=?,status=?,completed_at_ms=? WHERE id=? AND status='scheduled'", operation: "update_scheduled_series")
        try task.bind(assistantJSON(plan), at: 1)
        try task.bind(assistantJSON(plan.brief), at: 2)
        try task.bind(now, at: 3)
        try task.bind(next == nil ? "completed" : "scheduled", at: 4)
        try task.bind(next == nil ? String(now) : nil, at: 5)
        try task.bind(id, at: 6)
        try task.executeDone()
        guard try db.changesCount() == 1 else { throw AssistantError.invalidTransition }
        if let next { try insertAssistantReminders(db, id: id, times: [next], origins: [String(next): .explicit]) }
    }

    func changeSeries(id: String, change: RecurrenceChange, expected: Int64, now: Int64) async throws {
        try await performAsync { db in
            try db.transaction {
                try Self.changeSeries(db, id: id, change: change, expected: expected, now: now)
            }
        }
    }

    static func changeSeries(_ db: SQLiteConnection, id: String, change: RecurrenceChange, expected: Int64, now: Int64) throws {
        guard let series = try Self.activeSeries(db, id: id) else { throw AssistantError.invalidTransition }
        let row = try db.prepare("SELECT fire_at_ms FROM assistant_reminders WHERE task_id=? AND state='pending'", operation: "check_pending_occurrence")
        try row.bind(id, at: 1)
        guard try row.stepRow(), row.int64(at: 0) == expected else { throw AssistantError.stale }
        let cancel = try db.prepare("UPDATE assistant_reminders SET state='cancelled' WHERE task_id=? AND state='pending'", operation: "replace_pending_occurrence")
        try cancel.bind(id, at: 1)
        try cancel.executeDone()
        let message: String
        switch change {
        case .once(let date):
            guard date > now, var plan = try Self.assistantTask(id, db: db)?.plan else { throw AssistantError.invalidTransition }
            if let end = series.rule.endsAt, let limit = AssistantDates.parse(end, timeZone: series.zone) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = series.zone
                let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(date) / 1000))
                guard Int64(day.timeIntervalSince1970 * 1000) <= limit else { throw ExecutionError.invalid("这次提醒超出了重复规则的结束日期。") }
            }
            try Self.insertAssistantReminders(db, id: id, times: [date], origins: [String(date): .user])
            plan.reminders = [date]
            let touch = try db.prepare("UPDATE assistant_tasks SET plan_json=?,updated_at_ms=? WHERE id=? AND status='scheduled'", operation: "move_one_occurrence")
            try touch.bind(Self.assistantJSON(plan), at: 1)
            try touch.bind(now, at: 2)
            try touch.bind(id, at: 3)
            try touch.executeDone()
            guard try db.changesCount() == 1 else { throw AssistantError.invalidTransition }
            message = "只改这一次，改到" + AssistantDates.text(date)
        case .future(let rule):
            try rule.validate(in: series.zone)
            guard let next = rule.next(after: now, zone: series.zone) else { throw AssistantError.invalidTransition }
            let remaining = rule.count == series.rule.count ? series.remaining : rule.count
            try Self.updateSeries(db, id: id, next: next, remaining: remaining, rule: rule, zone: series.zone, now: now)
            message = "以后按" + rule.label + "提醒。"
        case .skip:
            _ = try Self.advanceSeries(db, id: id, actual: expected, until: now)
            message = "已跳过这次提醒。"
        case .stop:
            try Self.updateSeries(db, id: id, next: nil, remaining: series.remaining, rule: series.rule, zone: series.zone, now: now, stopped: true)
            let clear = try db.prepare("UPDATE assistant_reminders SET state='acknowledged' WHERE task_id=? AND state IN ('missed','delivered')", operation: "close_series_alerts")
            try clear.bind(id, at: 1)
            try clear.executeDone()
            message = "已停止重复。"
        }
        try Self.appendAssistantEvent(db, taskID: id, kind: "recurrence", text: message, time: now)
    }
}
