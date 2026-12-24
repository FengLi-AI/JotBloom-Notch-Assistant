import Foundation

private struct DiscoveryCandidate {
    let kind: DiscoveryKind
    let key: String
    let taskID: String?
    let text: String
}

extension JotBloomStore {
    private static func discoveryCalendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        return calendar
    }

    /// Reads task metadata and one count. Scanning never loads note bodies, task
    /// inputs, briefs, memory, credentials, or any model service.
    private static func discoveryCandidates(_ db: SQLiteConnection, now: Date, calendar: Calendar, settings: DiscoverySettings) throws -> [DiscoveryCandidate] {
        let stamp = Int64(now.timeIntervalSince1970 * 1000)
        let hour: Int64 = 3_600_000
        let row = try db.prepare("""
            SELECT t.id,t.title,t.status,t.due_at_ms,COALESCE(
                (SELECT e.created_at_ms FROM assistant_task_events e WHERE e.task_id=t.id
                 AND (e.kind=t.status OR (t.status='waitingUser' AND e.kind='understandingError'))
                 ORDER BY e.id DESC LIMIT 1),t.updated_at_ms)
            FROM assistant_tasks t WHERE t.status NOT IN ('completed','cancelled','failed','running','queued')
            ORDER BY t.due_at_ms IS NULL, t.due_at_ms,t.created_at_ms,t.id
            """, operation: "check_discovery_task_metadata")
        var values: [DiscoveryCandidate] = []
        while try row.stepRow() {
            let id = row.text(at: 0), title = row.text(at: 1), status = row.text(at: 2), entered = row.int64(at: 4)
            if let due = row.optionalText(at: 3).flatMap(Int64.init), due > stamp, due - stamp <= 24 * hour {
                values.append(.init(kind: .dueSoon, key: "due/\(id)/\(due)", taskID: id, text: "《\(title)》将在\(AssistantDates.text(due))截止。"))
            }
            if ["needsInfo","planReady","waitingUser"].contains(status), stamp - entered >= 4 * hour {
                values.append(.init(kind: .waitingTooLong, key: "wait/\(id)/\(status)/\(entered)", taskID: id, text: "《\(title)》等你处理已超过 4 小时。"))
            }
            if status == "interrupted", stamp - entered >= 24 * hour {
                values.append(.init(kind: .interrupted, key: "interrupted/\(id)/\(entered)", taskID: id, text: "《\(title)》上次中断了，要继续吗？"))
            }
        }
        if !settings.disabled.contains(.weeklyReview), let week = calendar.dateInterval(of: .weekOfYear, for: now),
           let day = calendar.date(byAdding: .day, value: settings.reviewWeekday - 1, to: week.start),
           let review = calendar.date(bySettingHour: settings.reviewMinute / 60, minute: settings.reviewMinute % 60, second: 0, of: day), now >= review {
            let start = Int64(week.start.timeIntervalSince1970 * 1000)
            let count = try db.prepare("SELECT COUNT(*) FROM inspirations WHERE created_at_utc_ms BETWEEN ? AND ?", operation: "count_weekly_inspirations")
            try count.bind(start, at: 1)
            try count.bind(stamp, at: 2)
            if try count.stepRow(), count.int64(at: 0) >= 5 {
                let key = "week/\(calendar.component(.yearForWeekOfYear, from: now))/\(calendar.component(.weekOfYear, from: now))"
                values.append(.init(kind: .weeklyReview, key: key, taskID: nil, text: "这周记了 \(count.int64(at: 0)) 条灵感，要整理一下吗？"))
            }
        }
        return values.filter { !settings.disabled.contains($0.kind) }
    }

    func scanDiscoveries(now: Date, zone: TimeZone, settings: DiscoverySettings) async throws -> (shown: [AssistantDiscovery], important: AssistantDiscovery?) {
        try await performAsync { db in
            try db.transaction {
                let calendar = Self.discoveryCalendar(zone)
                guard !settings.quiet(at: now, calendar: calendar) else { return ([], nil) }
                let candidates = try Self.discoveryCandidates(db, now: now, calendar: calendar, settings: settings)
                let current = Set(candidates.map(\.key))
                let existing = try db.prepare("SELECT id,dedupe_key FROM assistant_discoveries WHERE state='shown'", operation: "active_discovery_keys")
                var obsolete: [String] = []
                while try existing.stepRow() {
                    if !current.contains(existing.text(at: 1)) { obsolete.append(existing.text(at: 0)) }
                }
                for id in obsolete { try Self.closeDiscovery(db, id: id, state: "dismissed") }
                let stamp = Int64(now.timeIntervalSince1970 * 1000)
                let day = calendar.dateComponents([.year, .month, .day], from: now)
                let localDay = String(format: "%04d%02d%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
                let rows = try db.prepare("SELECT COUNT(*) FROM assistant_discoveries WHERE id LIKE ?", operation: "count_daily_discoveries")
                try rows.bind("\(localDay)-%", at: 1)
                _ = try rows.stepRow()
                var used = Int(rows.int64(at: 0))
                var important: AssistantDiscovery?
                for candidate in candidates {
                    let slot = min(3, used + 1)
                    let id = "\(localDay)-\(slot)/" + UUID().uuidString
                    let save = try db.prepare("INSERT OR IGNORE INTO assistant_discoveries(id,kind,dedupe_key,task_id,text,state,created_at_ms) VALUES(?,?,?,?,?,'shown',?)", operation: "record_discovery")
                    try save.bind(id, at: 1)
                    try save.bind(candidate.kind.rawValue, at: 2)
                    try save.bind(candidate.key, at: 3)
                    try save.bind(candidate.taskID, at: 4)
                    try save.bind(candidate.text, at: 5)
                    try save.bind(stamp, at: 6)
                    try save.executeDone()
                    if try db.changesCount() == 1 {
                        if used < 3, candidate.kind == .dueSoon, important == nil {
                            important = .init(id: id, kind: candidate.kind, taskID: candidate.taskID, text: candidate.text)
                        }
                        used += 1
                    }
                }
                let visible = try db.prepare("SELECT id,kind,task_id,text FROM assistant_discoveries WHERE state='shown' ORDER BY created_at_ms, rowid", operation: "visible_discoveries")
                var shown: [AssistantDiscovery] = []
                while try visible.stepRow() {
                    guard let kind = DiscoveryKind(rawValue: visible.text(at: 1)) else { continue }
                    shown.append(.init(id: visible.text(at: 0), kind: kind, taskID: visible.optionalText(at: 2), text: visible.text(at: 3)))
                }
                return (shown, important)
            }
        }
    }

    private static func closeDiscovery(_ db: SQLiteConnection, id: String, state: String) throws {
        let update = try db.prepare("UPDATE assistant_discoveries SET state=? WHERE id=? AND state='shown'", operation: "resolve_discovery")
        try update.bind(state, at: 1)
        try update.bind(id, at: 2)
        try update.executeDone()
    }

    func handleDiscovery(id: String, dismiss: Bool, modelConfigured: Bool, now: Date, zone: TimeZone) async throws -> String? {
        try await performAsync { db in
            try db.transaction {
                let row = try db.prepare("SELECT kind,task_id,created_at_ms FROM assistant_discoveries WHERE id=? AND state='shown'", operation: "open_discovery")
                try row.bind(id, at: 1)
                guard try row.stepRow() else { throw AssistantError.stale }
                try Self.closeDiscovery(db, id: id, state: dismiss ? "dismissed" : "acted")
                if dismiss { return nil }
                if let taskID = row.optionalText(at: 1) { return taskID }
                let calendar = Self.discoveryCalendar(zone)
                let created = Date(timeIntervalSince1970: Double(row.int64(at: 2)) / 1000)
                guard row.text(at: 0) == DiscoveryKind.weeklyReview.rawValue,
                      let week = calendar.dateInterval(of: .weekOfYear, for: created), week.contains(now) else { throw AssistantError.stale }
                let notes = try db.prepare("SELECT id,title FROM inspirations WHERE created_at_utc_ms BETWEEN ? AND ? ORDER BY created_at_utc_ms,id", operation: "weekly_review_selected_notes")
                try notes.bind(Int64(week.start.timeIntervalSince1970 * 1000), at: 1)
                try notes.bind(Int64(now.timeIntervalSince1970 * 1000), at: 2)
                var materials: [AssistantAttachment] = []
                while try notes.stepRow() { materials.append(.init(kind: .inspiration, reference: String(notes.int64(at: 0)), title: notes.text(at: 1))) }
                guard !materials.isEmpty else { throw AssistantError.stale }
                let task = try Self.insertAssistantTask(db, id: UUID().uuidString, input: "整理本周新增的灵感，按主题归类，写一份回顾。", source: .chat, attachments: materials, session: nil, turn: nil, modelConfigured: modelConfigured)
                let link = try db.prepare("UPDATE assistant_discoveries SET task_id=? WHERE id=?", operation: "link_weekly_review")
                try link.bind(task.id, at: 1)
                try link.bind(id, at: 2)
                try link.executeDone()
                return task.id
            }
        }
    }
}
