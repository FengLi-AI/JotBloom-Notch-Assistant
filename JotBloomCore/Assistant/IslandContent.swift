import Foundation

public enum IslandStage: Equatable { case hidden, glow, compact, expanded }
public enum IslandTone: Equatable { case blue, orange, green, red }
public enum IslandPriority: Int, Comparable {
    case received, completed, failed, reminder, blocker
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct IslandAction: Equatable, Identifiable {
    public let id: String
    public let title: String
    public init(_ id: String, _ title: String) { self.id = id; self.title = title }
}

public struct IslandDismissPolicy: Equatable {
    public let seconds: TimeInterval
    public let keepsPending: Bool
    public init(seconds: TimeInterval, keepsPending: Bool) {
        self.seconds = max(0, seconds); self.keepsPending = keepsPending
    }
    public static let received = Self(seconds: 2, keepsPending: false)
    public static let completed = Self(seconds: 6, keepsPending: false)
    public static let reminder = Self(seconds: 8, keepsPending: true)
    public static let blocker = Self(seconds: 10, keepsPending: true)
    public static let failed = Self(seconds: 8, keepsPending: true)
}

/// Presentation only. An action is an intent for the host, never permission to run a tool.
public struct IslandContent: Equatable, Identifiable {
    public let id: UUID
    public let taskID: String?
    public let priority: IslandPriority
    public let tone: IslandTone
    public let compactText: String
    /// External replies have no counterpart in Bloom's task list. Keep the
    /// destination with them, even across suppression and aggregation.
    public enum CodexSource: CaseIterable, Sendable { case desktop, editor, terminal }
    public let codexSource: CodexSource?
    public let completionCount: Int
    public var sourceLabel: String? { codexSource == nil ? nil : "Codex" }
    public let title: String
    public let body: String?
    public let actions: [IslandAction]
    public let policy: IslandDismissPolicy

    public init(id: UUID = UUID(), taskID: String? = nil, priority: IslandPriority,
                tone: IslandTone, compactText: String, title: String, body: String? = nil,
                actions: [IslandAction] = [], policy: IslandDismissPolicy, codexSource: CodexSource? = nil, completionCount: Int = 1) {
        self.id = id; self.taskID = taskID; self.priority = priority; self.tone = tone
        self.compactText = compactText; self.title = title; self.body = body
        self.actions = Array(actions.prefix(2)); self.policy = policy
        self.codexSource = codexSource
        self.completionCount = completionCount
    }

    public static func codex(_ source: CodexSource, canReturn: Bool, id: UUID = UUID(), count: Int = 1) -> Self {
        let host: String
        switch source {
        case .desktop: host = " Codex "
        case .editor: host = "编辑器"
        case .terminal: host = "终端"
        }
        let title = count == 1 ? "Codex 已完成" : "Codex 完成了 \(count) 项任务"
        var actions = [IslandAction("dismiss", "知道了")]
        if source == .desktop && canReturn { actions.append(.init("returnToCodex", "回到 Codex")) }
        return .init(id: id, priority: .completed, tone: .blue, compactText: title, title: title,
                     body: "回复已就绪，可在\(host)中查看。", actions: actions, policy: .completed,
                     codexSource: source, completionCount: count)
    }

    public var compactLabel: String {
        compactText.count > 22 ? String(compactText.prefix(21)) + "…" : compactText
    }
}

public struct IslandBatch: Equatable {
    public var events: [IslandContent]
    public let startedAt: TimeInterval
    public var priority: IslandPriority { events[0].priority }
    fileprivate func accepts(_ event: IslandContent) -> Bool {
        priority == event.priority && events[0].codexSource == event.codexSource
    }

    public var content: IslandContent {
        guard events.count > 1 else { return events[0] }
        if let source = events[0].codexSource {
            let canReturn = events.allSatisfy { $0.actions.contains { $0.id == "returnToCodex" } }
            return .codex(source, canReturn: canReturn, id: events[0].id, count: events.count)
        }
        let first = events[0], label = "\(events.count) 件事有更新"
        return IslandContent(id: first.id, priority: first.priority, tone: first.tone,
                             compactText: label, title: label,
                             body: events.prefix(3).map(\.title).joined(separator: "\n"),
                             actions: [.init("showUpdates", "看一下")],
                             policy: .init(seconds: events.map(\.policy.seconds).max() ?? 8,
                                           keepsPending: events.contains { $0.policy.keepsPending }))
    }
}

/// Deterministic event queue; time is supplied by the host, so suspension and merging are testable.
public struct IslandEventQueue {
    public private(set) var current: IslandBatch?
    public private(set) var waiting: [IslandBatch] = []
    public private(set) var pending: Set<UUID> = []
    public var hasPending: Bool { !pending.isEmpty }
    public init() {}

    public mutating func enqueue(_ content: IslandContent, at time: TimeInterval, presenting: Bool) {
        guard current?.events.contains(where: { $0.id == content.id }) != true,
              !waiting.contains(where: { $0.events.contains { $0.id == content.id } }) else { return }
        if content.policy.keepsPending { pending.insert(content.id) }
        if presenting, var active = current {
            if active.accepts(content), time - active.startedAt <= 10 {
                active.events.append(content); current = active; return
            }
            if content.priority > active.priority {
                waiting.insert(active, at: 0)
                current = IslandBatch(events: [content], startedAt: time)
                return
            }
        } else if presenting {
            current = IslandBatch(events: [content], startedAt: time); return
        }
        if let index = waiting.lastIndex(where: { $0.accepts(content) && time - $0.startedAt <= 10 }) {
            waiting[index].events.append(content)
        } else {
            waiting.append(IslandBatch(events: [content], startedAt: time))
        }
    }

    public mutating func suspend() {
        if let current { waiting.insert(current, at: 0) }
        current = nil
    }

    /// On resume, combine held events only if they share a priority and destination.
    public mutating func resume() {
        var merged: [IslandBatch] = []
        for batch in waiting {
            if let index = merged.firstIndex(where: { $0.accepts(batch.events[0]) }) {
                merged[index].events.append(contentsOf: batch.events)
            } else { merged.append(batch) }
        }
        waiting = merged
        advance()
    }

    public mutating func dismissCurrent(resolved: Bool = false) {
        if resolved, let current { pending.subtract(current.events.map(\.id)) }
        current = nil
    }

    public func codexIDs(for sources: Set<IslandContent.CodexSource>) -> Set<UUID> {
        let events = (current?.events ?? []) + waiting.flatMap(\.events)
        return Set(events.compactMap { event in
            guard let source = event.codexSource, sources.contains(source) else { return nil }
            return event.id
        })
    }

    public mutating func resolve(_ ids: Set<UUID>) {
        pending.subtract(ids)
        if var active = current {
            active.events.removeAll { ids.contains($0.id) }
            current = active.events.isEmpty ? nil : active
        }
        waiting = waiting.compactMap { batch in
            var remaining = batch; remaining.events.removeAll { ids.contains($0.id) }
            return remaining.events.isEmpty ? nil : remaining
        }
    }

    public mutating func advance() {
        guard current == nil, let priority = waiting.map(\.priority).max(),
              let index = waiting.firstIndex(where: { $0.priority == priority }) else { return }
        current = waiting.remove(at: index)
    }
}
