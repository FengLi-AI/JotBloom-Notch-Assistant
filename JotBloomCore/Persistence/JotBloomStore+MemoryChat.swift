import Foundation

extension JotBloomStore {
    static func applyMemoryIntent(_ db: SQLiteConnection,turn: ChatTurn,intent: AssistantIntent) throws -> String {
        if case .memoryMessage(let text) = intent { return text }
        guard try !memorySettings(db).paused else { return MemoryIssue.paused.rawValue }
        let rows = try memories(db)
        if case .reviewMemory = intent {
            try recordTurn(db,id: turn.id,kind: "review",payload: .init())
            return rows.isEmpty ? "目前还没有记忆。" : "我记得这些关于你的事。"
        }
        guard case .memory(let kind,let text) = intent else { throw MemoryIssue.stale }
        let related = rows.filter { $0.kind == kind && !$0.ended }
        if related.contains(where: { $0.text == text }) { return "这条记忆已经保存过了。" }
        let replacements = related.filter { old in
            let subjects = ["回答","报告","周报","邮件","标题","方案","摘要","总结"]
            let oldSubjects = Set(subjects.filter(old.text.contains))
            let newSubjects = Set(subjects.filter(text.contains))
            guard oldSubjects == newSubjects || (newSubjects.isEmpty && text.contains("改") && related.count == 1) else { return false }
            let pairs = [(["简短","简洁","精简","短一点"],["详细","详尽","展开"])]
            return pairs.contains { left,right in
                (left.contains(where: text.contains) && right.contains(where: old.text.contains)) ||
                (right.contains(where: text.contains) && left.contains(where: old.text.contains))
            }
        }
        let similar = related.filter { MemoryLanguage.words($0.text).intersection(MemoryLanguage.words(text)).count >= 3 }
        let previous = replacements.count == 1 ? replacements.first.flatMap { old in
            ["不喜欢","不要","不再","除非","有时"].contains { text.contains($0) || old.text.contains($0) } ? nil : old
        } : nil
        if previous == nil, let possible = replacements.first ?? similar.first {
            try recordTurn(db,id: turn.id,kind: "conflict",payload: .init(before: possible,replacement: text))
            return "要用这次的说法替换下面这条记忆吗？"
        }
        do {
            let value = try saveMemory(db,text: text,kind: kind,source: .userSaid,previous: previous)
            try recordTurn(db,id: turn.id,kind: "saved",payload: .init(before: previous,after: value))
            return previous == nil ? "已记住。" : "已更新记忆。"
        } catch let error as MemoryIssue { return error.localizedDescription }
    }
    static func insertMemoryNote(_ db: SQLiteConnection,text: String,token: String) throws -> Int64 {
        let note = try db.prepare("INSERT INTO inspirations(title,body,category,category_source,created_at_utc_ms,updated_at_utc_ms,source,origin_kind,sort_order,lifecycle_token) VALUES(?,?,'idea','fallback',?,?,'manual','manual',(SELECT COALESCE(MAX(sort_order),0)+1 FROM inspirations),?)", operation: "assistant_note")
        try note.bind(String(text.prefix(30)), at: 1); try note.bind(text, at: 2); try note.bind(chatNow(), at: 3); try note.bind(chatNow(), at: 4); try note.bind(token, at: 5); try note.executeDone()
        let id = try db.lastInsertRowID()
        let identity = try db.prepare("UPDATE inspirations SET lifecycle_token=? WHERE id=?", operation: "assistant_note_identity")
        try identity.bind(token, at: 1); try identity.bind(id, at: 2); try identity.executeDone()
        return id
    }
    func memoryTurnAction(turn: ChatTurn,action: MemoryTurnAction) throws -> Int64? {
        try performSync { db in
            try db.transaction {
                guard let (kind,receipt) = try Self.receipt(db,id: turn.id) else { throw MemoryIssue.stale }
                var noteID: Int64?
                switch action {
                case .replace, .keep:
                    guard kind == "conflict", let previous = receipt.before, let text = receipt.replacement else { throw MemoryIssue.stale }
                    if action == .replace {
                        let updated = try Self.saveMemory(db,text: text,kind: previous.kind,source: .userSaid,previous: previous)
                        try Self.recordTurn(db,id: turn.id,kind: "saved",payload: .init(before: previous,after: updated))
                    } else { try Self.recordTurn(db,id: turn.id,kind: "kept",payload: .init()) }
                case .undo, .note:
                    guard kind == "saved", let saved = receipt.after else { throw MemoryIssue.stale }
                    try Self.removeMemory(db,saved)
                    if let previous = receipt.before { try Self.writeMemory(db,previous) }
                    if action == .note { noteID = try Self.insertMemoryNote(db,text: saved.text,token: turn.token) }
                    try Self.recordTurn(db,id: turn.id,kind: action == .note ? "converted" : "undone",payload: .init())
                }
                return noteID
            }
        }
    }
    // Receipts are local UI. The filters also exclude replies generated with memory
    // so later understanding, chat and material reads cannot replay them implicitly.
    static let externalReceiptFilter = " AND COALESCE(a.error_code,'') NOT IN ('localMemory','localReminder','chooseCancelReminder','chooseSkipReminder','chooseEditReminder')"
    static let externalChatFilter = externalReceiptFilter + " AND a.memory_context=0"
}
public enum MemoryTurnAction { case undo, note, replace, keep }
