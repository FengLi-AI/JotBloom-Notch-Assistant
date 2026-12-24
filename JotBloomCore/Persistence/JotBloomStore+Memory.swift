import Foundation

struct MemoryReceipt: Codable {
    var texts: [String] = []
    var before: AssistantMemory?
    var after: AssistantMemory?
    var replacement: String?
}

extension JotBloomStore {
    static func memorySettings(_ db: SQLiteConnection) throws -> (paused: Bool, chat: Bool) {
        let q = try db.prepare("SELECT paused,chat FROM assistant_memory_settings WHERE id=1", operation: "memory_settings")
        guard try q.stepRow() else { throw MemoryIssue.stale }
        return (q.int64(at: 0) != 0,q.int64(at: 1) != 0)
    }
    static func requireMemory(_ db: SQLiteConnection) throws {
        if try memorySettings(db).paused { throw MemoryIssue.paused }
    }
    static func memories(_ db: SQLiteConnection) throws -> [AssistantMemory] {
        try requireMemory(db)
        let q = try db.prepare("SELECT id,kind,text,source,state,source_task_id,created_at_ms,updated_at_ms,last_used_at_ms FROM assistant_memories ORDER BY updated_at_ms DESC,id", operation: "read_memories")
        var result: [AssistantMemory] = []
        while try q.stepRow() {
            guard let kind = MemoryKind(rawValue: q.text(at: 1)), let source = MemorySource(rawValue: q.text(at: 3)) else { throw MemoryIssue.stale }
            result.append(.init(id: q.text(at: 0),kind: kind,text: q.text(at: 2),source: source,ended: q.text(at: 4) == "ended",
                                taskID: q.isNull(at: 5) ? nil : q.text(at: 5),created: q.int64(at: 6),revision: q.int64(at: 7),
                                lastUsed: q.isNull(at: 8) ? nil : q.int64(at: 8)))
        }
        return result
    }
    static func saveMemory(_ db: SQLiteConnection, text: String, kind: MemoryKind, source: MemorySource,
                           previous: AssistantMemory? = nil, ended: Bool = false, taskID: String? = nil) throws -> AssistantMemory {
        let all = try memories(db)
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !SensitiveTextDetector.matches(cleaned) else { throw MemoryIssue.sensitive }
        guard (1...200).contains(cleaned.count) else { throw MemoryIssue.length }
        if let previous {
            guard all.contains(where: { $0.id == previous.id && $0.revision == previous.revision }) else { throw MemoryIssue.stale }
        } else if all.count >= 500 { throw MemoryIssue.capacity }
        let now = chatNow()
        let row = AssistantMemory(id: previous?.id ?? UUID().uuidString,kind: kind,text: cleaned,source: source,ended: kind == .project && ended,
                                  taskID: taskID,created: previous?.created ?? now,revision: max(now,(previous?.revision ?? 0) + 1),
                                  lastUsed: all.first { $0.id == previous?.id }?.lastUsed)
        try writeMemory(db,row)
        return row
    }
    static func writeMemory(_ db: SQLiteConnection,_ value: AssistantMemory) throws {
        let q = try db.prepare("INSERT OR REPLACE INTO assistant_memories(id,kind,text,source,state,source_task_id,created_at_ms,updated_at_ms,last_used_at_ms) VALUES(?,?,?,?,?,?,?,?,?)", operation: "write_memory")
        for (index,field) in [value.id,value.kind.rawValue,value.text,value.source.rawValue,value.ended ? "ended" : "active",value.taskID].enumerated() {
            try q.bind(field, at: Int32(index + 1))
        }
        try q.bind(value.created, at: 7); try q.bind(value.revision, at: 8); try q.bindOptionalInteger(value.lastUsed, at: 9); try q.executeDone()
    }
    static func removeMemory(_ db: SQLiteConnection,_ value: AssistantMemory) throws {
        try requireMemory(db)
        let q = try db.prepare("DELETE FROM assistant_memories WHERE id=? AND updated_at_ms=?", operation: "remove_memory")
        try q.bind(value.id, at: 1); try q.bind(value.revision, at: 2); try q.executeDone()
        guard try db.changesCount() == 1 else { throw MemoryIssue.stale }
    }
    static func recordTurn(_ db: SQLiteConnection, id: Int64, kind: String, payload: MemoryReceipt) throws {
        let q = try db.prepare("INSERT OR REPLACE INTO assistant_memory_turns(message_id,attempt_token,kind,payload) SELECT id,attempt_token,?,? FROM chat_messages WHERE id=?", operation: "memory_turn")
        try q.bind(kind, at: 1); try q.bind(assistantJSON(payload), at: 2); try q.bind(id, at: 3); try q.executeDone()
    }
    static func receipt(_ db: SQLiteConnection,id: Int64) throws -> (String,MemoryReceipt)? {
        try requireMemory(db)
        let q = try db.prepare("""
            SELECT mt.kind,mt.payload FROM assistant_memory_turns mt JOIN chat_messages a ON mt.message_id=a.id
            AND mt.attempt_token=a.attempt_token WHERE mt.message_id=? AND (mt.kind!='used' OR a.memory_context=1)
            """, operation: "memory_turn_details")
        try q.bind(id, at: 1)
        guard try q.stepRow() else { return nil }
        return (q.text(at: 0),try JSONDecoder().decode(MemoryReceipt.self, from: Data(q.text(at: 1).utf8)))
    }
    func choices(query: String, previous: [MemoryChoice]) throws -> [MemoryChoice] {
        try performSync { db in
            guard try !Self.memorySettings(db).paused else { return [] }
            return try MemoryLanguage.ranked(Self.memories(db),query: query,chat: false).map { row in
                MemoryChoice(id: row.id, revision: row.revision, selected: previous.first { $0.id == row.id }?.selected ?? true)
            }
        }
    }
    static func confirmMemories(_ db: SQLiteConnection, task: AssistantTask, choices: [MemoryChoice]) throws {
        guard !choices.isEmpty, try !memorySettings(db).paused else { return }
        let all = try memories(db)
        for choice in choices.prefix(5) where choice.selected {
            guard task.plan?.memoryChoices?.contains(where: { $0.id == choice.id && $0.revision == choice.revision }) == true,
                  let row = all.first(where: { $0.id == choice.id && $0.revision == choice.revision && !$0.ended }) else { continue }
            let q = try db.prepare("INSERT OR IGNORE INTO assistant_task_memories(task_id,memory_id,text_snapshot) VALUES(?,?,?)", operation: "confirm_memory")
            try q.bind(task.id, at: 1); try q.bind(row.id, at: 2); try q.bind(row.text, at: 3); try q.executeDone()
        }
    }
    static func touchMemory(_ db: SQLiteConnection,id: String) throws {
        let q = try db.prepare("UPDATE assistant_memories SET last_used_at_ms=? WHERE id=?", operation: "use_memory")
        try q.bind(chatNow(), at: 1); try q.bind(id, at: 2); try q.executeDone()
    }
    func taskMemoryBlock(id: String,recordUse: Bool = true) throws -> String {
        try performSync { db in
            guard try !Self.memorySettings(db).paused else { return "" }
            return try db.transaction {
                let q = try db.prepare("SELECT m.id,t.text_snapshot FROM assistant_task_memories t JOIN assistant_memories m ON m.id=t.memory_id AND m.text=t.text_snapshot WHERE t.task_id=? AND t.selected=1 AND m.state='active' ORDER BY t.rowid", operation: "authorized_task_memories")
                try q.bind(id, at: 1); var texts: [String] = []
                while try q.stepRow() {
                    texts.append(q.text(at: 1))
                    guard recordUse else { continue }
                    try Self.touchMemory(db,id: q.text(at: 0))
                    let sent = try db.prepare("UPDATE assistant_task_memories SET sent_at_ms=COALESCE(sent_at_ms,?) WHERE task_id=? AND memory_id=?", operation: "record_memory_dispatch")
                    try sent.bind(Self.chatNow(), at: 1); try sent.bind(id, at: 2); try sent.bind(q.text(at: 0), at: 3); try sent.executeDone()
                }
                return MemoryLanguage.block(texts)
            }
        }
    }
    func chatMessages(turn: ChatTurn,strict: Bool,systemPrompt: String) throws -> [[String:String]] {
        try performSync { db in
            try db.transaction {
                let settings = try Self.memorySettings(db)
                let use = !strict && !settings.paused && settings.chat
                let rows = use ? try MemoryLanguage.ranked(Self.memories(db),query: turn.user,chat: true) : []
                let texts = rows.map(\.text)
                let messages = try ChatContext.messages(history: Self.chatHistory(db,permitting: texts),input: turn.user,
                                                        systemPrompt: systemPrompt + MemoryLanguage.block(texts))
                let marker = try db.prepare("UPDATE chat_messages SET memory_context=? WHERE id=? AND attempt_token=?",operation: "mark_memory_chat")
                try marker.bind(Int64(rows.isEmpty ? 0 : 1), at: 1); try marker.bind(turn.id, at: 2); try marker.bind(turn.attempt, at: 3)
                try marker.executeDone()
                guard try db.changesCount() == 1 else { throw ChatError.stale }
                if !rows.isEmpty {
                    for row in rows { try Self.touchMemory(db,id: row.id) }
                    try Self.recordTurn(db,id: turn.id,kind: "used",payload: .init(texts: texts))
                }
                return messages
            }
        }
    }
}
