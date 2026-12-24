import Foundation

extension DatabaseMigrator {
    static let versionThirteenTables = ["assistant_memories", "assistant_memory_settings", "assistant_memory_rejections",
                                        "assistant_task_memories", "assistant_memory_suggestions", "assistant_memory_adjustments",
                                        "assistant_memory_turns", "assistant_discoveries", "assistant_recurrences"]

    static func migrateVersionTwelveToThirteen(_ db: SQLiteConnection) throws {
        try db.transaction {
            try db.execute("""
                CREATE TABLE assistant_memories(
                  id TEXT PRIMARY KEY NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('aboutMe','preference','project','person','practice')),
                  text TEXT NOT NULL CHECK(length(text) BETWEEN 1 AND 200),
                  source TEXT NOT NULL CHECK(source IN ('userSaid','acceptedSuggestion','manual')),
                  state TEXT NOT NULL DEFAULT 'active' CHECK(state IN ('active','ended')), source_task_id TEXT,
                  created_at_ms INTEGER NOT NULL, updated_at_ms INTEGER NOT NULL, last_used_at_ms INTEGER);
                CREATE INDEX assistant_memories_kind ON assistant_memories(kind,state);
                CREATE TABLE assistant_memory_settings(id INTEGER PRIMARY KEY CHECK(id=1),paused INTEGER NOT NULL,chat INTEGER NOT NULL);
                INSERT INTO assistant_memory_settings VALUES(1,0,1);
                CREATE TABLE assistant_memory_rejections(fingerprint TEXT PRIMARY KEY NOT NULL,created_at_ms INTEGER NOT NULL);
                CREATE TABLE assistant_task_memories(task_id TEXT NOT NULL REFERENCES assistant_tasks(id) ON DELETE CASCADE,
                  memory_id TEXT NOT NULL,selected INTEGER NOT NULL DEFAULT 1,text_snapshot TEXT NOT NULL,sent_at_ms INTEGER,
                  PRIMARY KEY(task_id,memory_id));
                CREATE TABLE assistant_memory_suggestions(task_id TEXT PRIMARY KEY REFERENCES assistant_tasks(id) ON DELETE CASCADE,
                  text TEXT NOT NULL,fingerprint TEXT NOT NULL,evidence_key TEXT NOT NULL,status TEXT NOT NULL);
                CREATE TABLE assistant_memory_adjustments(id INTEGER PRIMARY KEY,task_id TEXT NOT NULL REFERENCES assistant_tasks(id) ON DELETE CASCADE,text TEXT NOT NULL);
                ALTER TABLE chat_messages ADD COLUMN memory_context INTEGER NOT NULL DEFAULT 0;
                CREATE TABLE assistant_memory_turns(message_id INTEGER PRIMARY KEY REFERENCES chat_messages(id) ON DELETE CASCADE,
                  attempt_token TEXT NOT NULL,kind TEXT NOT NULL, payload TEXT NOT NULL);
                CREATE TABLE assistant_discoveries(id TEXT PRIMARY KEY NOT NULL,kind TEXT NOT NULL,dedupe_key TEXT NOT NULL UNIQUE,
                  task_id TEXT,text TEXT NOT NULL,state TEXT NOT NULL,created_at_ms INTEGER NOT NULL);
                CREATE TABLE assistant_recurrences(id TEXT PRIMARY KEY NOT NULL,task_id TEXT NOT NULL REFERENCES assistant_tasks(id) ON DELETE CASCADE,
                  rule_json TEXT NOT NULL,time_zone TEXT NOT NULL,next_fire_at_ms INTEGER,remaining_count INTEGER,ends_at_ms INTEGER,state TEXT NOT NULL);
                PRAGMA user_version=13;
                """, operation: "migrate_v13_local_memory")
            try validateVersionThirteen(db)
        }
    }
    static func validateVersionThirteen(_ db: SQLiteConnection) throws {
        try validateVersionTwelve(db)
        for query in ["SELECT kind,text,state,source,updated_at_ms,last_used_at_ms FROM assistant_memories",
                      "SELECT paused,chat FROM assistant_memory_settings","SELECT fingerprint FROM assistant_memory_rejections",
                      "SELECT selected,text_snapshot,sent_at_ms FROM assistant_task_memories","SELECT fingerprint,evidence_key,status FROM assistant_memory_suggestions",
                      "SELECT task_id,text FROM assistant_memory_adjustments","SELECT attempt_token,kind,payload FROM assistant_memory_turns",
                      "SELECT memory_context FROM chat_messages","SELECT dedupe_key FROM assistant_discoveries","SELECT next_fire_at_ms FROM assistant_recurrences"] {
            _ = try db.prepare(query + " LIMIT 0", operation: "validate_local_memory")
        }
    }
}
