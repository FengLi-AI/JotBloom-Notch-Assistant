import Combine
import Foundation

@MainActor
public final class AssistantMemoryController: ObservableObject {
    @Published public private(set) var rows: [AssistantMemory] = []
    @Published public private(set) var paused = false
    @Published public private(set) var chatEnabled = true
    @Published public private(set) var suggestions: [String:String] = [:]
    @Published public private(set) var deleted: AssistantMemory?
    @Published public private(set) var revision = 0
    @Published public var feedback: String?
    public var onNoteCreated: ((Int64) -> Void)?
    private(set) var generation = 0
    private let store: JotBloomStore
    init(store: JotBloomStore) {
        self.store = store
        refresh()
    }
    public func refresh() {
        do {
            let state = try store.performSync { db in
                let settings = try JotBloomStore.memorySettings(db)
                let records = settings.paused ? [] : try JotBloomStore.memories(db)
                var offers: [String:String] = [:]
                if !settings.paused {
                    let q = try db.prepare("SELECT task_id,text FROM assistant_memory_suggestions WHERE status='offered'", operation: "visible_memory_suggestions")
                    while try q.stepRow() { offers[q.text(at: 0)] = q.text(at: 1) }
                }
                return (settings,records,offers)
            }
            paused = state.0.paused; chatEnabled = state.0.chat; rows = state.1; suggestions = state.2
            if paused { deleted = nil }
            revision += 1
        } catch { rows = []; suggestions = [:]; paused = true; feedback = error.localizedDescription }
    }
    private func change(_ action: () throws -> Void) {
        do { try action(); feedback = nil; refresh() } catch { feedback = error.localizedDescription }
    }
    public func configure(paused: Bool,chat: Bool) {
        change {
            try store.performSync { db in
                let row = try db.prepare("UPDATE assistant_memory_settings SET paused=?,chat=? WHERE id=1", operation: "configure_memory")
                try row.bind(Int64(paused ? 1 : 0), at: 1); try row.bind(Int64(chat ? 1 : 0), at: 2); try row.executeDone()
            }
            if paused != self.paused { generation += 1 }
        }
    }
    public func save(_ text: String,kind: MemoryKind,editing: AssistantMemory?,ended: Bool) {
        change {
            _ = try store.performSync { db in
                try JotBloomStore.saveMemory(db,text: text,kind: kind,source: editing?.source ?? .manual,
                                             previous: editing,ended: ended,taskID: editing?.taskID)
            }
        }
    }
    public func remove(_ row: AssistantMemory) {
        change {
            try store.performSync { try JotBloomStore.removeMemory($0,row) }; deleted = row
        }
    }
    public func undoDelete() {
        guard let deleted else { return }
        change {
            try store.performSync { db in
                let rows = try JotBloomStore.memories(db)
                guard rows.count < 500 else { throw MemoryIssue.capacity }
                guard !rows.contains(where: { $0.id == deleted.id }) else { throw MemoryIssue.stale }
                try JotBloomStore.writeMemory(db,deleted)
            }
            self.deleted = nil
        }
    }
    public func clear() {
        change {
            try store.performSync { db in
                try JotBloomStore.requireMemory(db)
                try db.transaction {
                    try db.execute("""
                        DELETE FROM assistant_memories;
                        DELETE FROM assistant_task_memories;
                        DELETE FROM assistant_memory_suggestions;
                        DELETE FROM assistant_memory_rejections;
                        DELETE FROM assistant_memory_adjustments;
                        UPDATE assistant_memory_turns SET kind='cleared',payload='{"texts":[]}';
                        """, operation: "clear_all_memory")
                }
            }
            deleted = nil; generation += 1
        }
    }
    public func detail(_ turn: ChatTurn) -> (kind: String,texts: [String])? {
        guard !paused else { return nil }
        guard let (kind,payload) = try? store.performSync({ try JotBloomStore.receipt($0,id: turn.id) }) else { return nil }
        switch kind {
        case "used": return (kind,payload.texts)
        case "review": return (kind,rows.map(\.text))
        case "conflict": return (kind,[payload.before?.text,payload.replacement].compactMap { $0 })
        case "saved": return (kind,[payload.after?.text].compactMap { $0 })
        default: return (kind,[])
        }
    }
    public func act(_ action: MemoryTurnAction,on turn: ChatTurn) {
        change {
            if let id = try store.memoryTurnAction(turn: turn,action: action) { onNoteCreated?(id) }
        }
    }
    public func resolve(_ id: String,accept: Bool) {
        change { try store.resolveSuggestion(id: id,accept: accept) }
    }
}
