import Foundation

/// A momentary signal and its inbox entry have distinct lifetimes. Suspending
/// for a drag preserves the time left; focusing a source never means that all
/// of its conversations were read.
public struct NotchNotice: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case reminder, decision, reply, completed, failed, mail, update, document, color, stack, device, recording
        case drive, artwork
        public var priority: Int {
            switch self {
            case .reminder: return 4
            case .decision: return 3
            case .reply, .completed, .failed, .mail, .update, .document, .recording, .drive, .artwork: return 2
            case .color, .stack, .device: return 1
            }
        }
        public var duration: TimeInterval {
            switch self {
            case .reminder: return 6
            case .decision, .update, .failed: return 5
            case .color, .device, .stack: return 2.6
            default: return 3
            }
        }
    }

    public let id: String
    public let kind: Kind
    public let source: String
    public let title: String
    public let primary: String
    public let secondary: String?
    public let detail: String
    public let color: UInt32?
    public let time: Date

    public init(id: String, kind: Kind, source: String, title: String, primary: String, secondary: String? = nil,
                detail: String = "", color: UInt32? = nil, time: Date = Date()) {
        self.id = id
        self.kind = kind
        self.source = source
        self.title = title
        self.primary = primary
        self.secondary = secondary
        self.detail = detail
        self.color = color
        self.time = time
    }
}

public struct MediaIndicator: Equatable, Sendable {
    public let identifier: String
    public let name: String
    public let pid: Int32
    public init(identifier: String, name: String, pid: Int32) {
        self.identifier = identifier
        self.name = name
        self.pid = pid
    }
}

public struct NotchFeed: Sendable {
    public enum Mode: Sendable { case hidden, editing, parked, dragging, suppressed }
    public struct Signal: Equatable, Sendable {
        public var item: NotchNotice?
        public var playing: MediaIndicator?
        public var count: Int
        public var steady: Bool
    }

    private struct Entry: Sendable {
        var notice: NotchNotice
        var ready: TimeInterval
        var remaining: TimeInterval
        var sticky: Bool
        var sourceIDs: Set<String>
        var appeared = false
    }

    private var entries: [Entry] = []
    private var clock: TimeInterval = 0
    private var showing: String?
    private var hovered = false
    private var grace: TimeInterval = 0
    private var playing: MediaIndicator?
    private var muted: MediaIndicator?
    private var foreground: String?
    private var mediaVisible = true
    public private(set) var mode: Mode = .hidden

    public init() {}

    public var inbox: [NotchNotice] {
        entries.reversed().filter { $0.ready <= clock }.map(\.notice)
    }

    public var retainedIDs: Set<String> { Set(entries.map(\.notice.id)) }

    private func eligible(_ entry: Entry) -> Bool {
        entry.ready <= clock && !(foreground.map(entry.sourceIDs.contains) ?? false)
    }

    private var active: Entry? {
        let ready = entries.filter { eligible($0) && $0.remaining > 0 }
        if let highest = ready.map(\.notice.kind.priority).max() {
            return ready.first { $0.notice.kind.priority == highest }
        }
        return entries.last { eligible($0) && $0.sticky }
    }

    public var signal: Signal? {
        guard mode == .hidden else { return nil }
        if let lead = active {
            let count = entries.filter {
                eligible($0) && ($0.remaining > 0 || $0.sticky) && $0.notice.kind.priority == lead.notice.kind.priority
            }.count
            return Signal(item: lead.notice, playing: nil, count: count, steady: lead.remaining <= 0)
        }
        guard let playing, mediaVisible, playing.identifier != foreground, playing != muted else { return nil }
        return Signal(item: nil, playing: playing, count: 1, steady: true)
    }

    public var nextTick: TimeInterval? {
        var deadlines = entries.compactMap { $0.ready > clock ? $0.ready : nil }
        if !hovered, let showing, let entry = entries.first(where: { $0.notice.id == showing }), entry.remaining > 0 {
            deadlines.append(max(clock, grace) + entry.remaining)
        }
        for entry in entries where entry.remaining > 0 && !entry.appeared {
            deadlines.append(entry.ready + 30)
        }
        return deadlines.min()
    }

    public static func delaySinceLeaving(_ elapsed: TimeInterval, threshold: TimeInterval = 2) -> TimeInterval {
        max(0, threshold - max(0, elapsed))
    }

    private mutating func choose() {
        showing = signal?.item?.id
        if let showing, let index = entries.firstIndex(where: { $0.notice.id == showing }) {
            entries[index].appeared = true
        }
    }

    public mutating func advance(to time: TimeInterval) {
        guard time >= clock else { return }
        if let showing, !hovered, let i = entries.firstIndex(where: { $0.notice.id == showing }) {
            let used = max(0, time - max(clock, grace))
            entries[i].remaining = max(0, entries[i].remaining - used)
            if entries[i].remaining < 0.002 { entries[i].remaining = 0 }
        }
        clock = time
        for i in entries.indices where !entries[i].appeared && time >= entries[i].ready + 30 {
            entries[i].remaining = 0
        }
        entries.removeAll { $0.remaining <= 0 && $0.notice.kind.priority == 1 }
        choose()
    }

    public mutating func receive(_ notice: NotchNotice, at time: TimeInterval, delay: TimeInterval = 0,
                                 untilResolved: Bool = false, waiting: Bool = false, sourceIDs: Set<String> = []) {
        advance(to: time)
        entries.removeAll { $0.notice.id == notice.id }
        guard !(foreground.map(sourceIDs.contains) ?? false) else { choose(); return }
        let lifetime = mode == .suppressed ? 0 : max(waiting ? 5 : 0, notice.kind.duration)
        entries.append(Entry(notice: notice, ready: time + max(0, delay), remaining: lifetime,
                             sticky: untilResolved, sourceIDs: sourceIDs))
        if entries.count > 32 {
            let oldest = entries.firstIndex { !$0.sticky && $0.notice.kind != .reminder } ?? 0
            entries.remove(at: oldest)
        }
        choose()
    }

    /// Hide the cue without resolving a task or losing a reminder.
    public mutating func shelve(_ id: String, at time: TimeInterval) {
        advance(to: time)
        guard let index = entries.firstIndex(where: { $0.notice.id == id }) else { return }
        entries[index].remaining = 0
        entries[index].sticky = false
        advance(to: time)
    }

    /// Retire the previous preview without dismissing a pending decision,
    /// dropping its inbox history or consuming another source's timer.
    public mutating func finishCues(prefix: String, at time: TimeInterval) {
        guard !prefix.isEmpty else { return }
        advance(to: time)
        entries.removeAll { $0.notice.id.hasPrefix(prefix) && $0.ready > time }
        for index in entries.indices where entries[index].notice.id.hasPrefix(prefix) {
            entries[index].remaining = 0
        }
        advance(to: time)
    }

    public mutating func withdraw(_ id: String, at time: TimeInterval) {
        advance(to: time)
        entries.removeAll { $0.notice.id == id }
        choose()
    }

    public mutating func setMode(_ mode: Mode, at time: TimeInterval) {
        advance(to: time)
        self.mode = mode
        if mode != .hidden { hovered = false; grace = 0 }
        if mode == .suppressed {
            for index in entries.indices { entries[index].remaining = 0 }
        }
        choose()
    }

    public mutating func hover(_ value: Bool, at time: TimeInterval) {
        guard value != hovered else { return }
        advance(to: time)
        hovered = value
        grace = value ? 0 : time + 1
    }

    public mutating func setFrontmost(_ identifier: String?, at time: TimeInterval) {
        guard foreground != identifier else { advance(to: time); return }
        // A return during the initial delay cancels the cue even if the
        // run loop woke up late. Already-delivered items remain accessible.
        if let identifier {
            entries.removeAll { !$0.appeared && $0.sourceIDs.contains(identifier) }
            for i in entries.indices where entries[i].sourceIDs.contains(identifier) {
                entries[i].remaining = 0
            }
        }
        foreground = identifier
        advance(to: time)
    }

    public mutating func setPlayer(_ player: MediaIndicator?, at time: TimeInterval) {
        advance(to: time)
        if player != playing { muted = nil }
        playing = player
    }

    public mutating func setMediaVisible(_ value: Bool) { mediaVisible = value }
    public mutating func hidePlayer() { muted = playing }
}

public enum ClipboardColor {
    /// Only a single literal can trigger the color affordance.
    public static func value(_ text: String) -> UInt32? {
        guard text.utf8.count < 32 else { return nil }
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("#"), s.count == 7 || s.count == 4,
              s.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let digits = s.count == 4 ? s.dropFirst().map { String(repeating: $0, count: 2) }.joined() : String(s.dropFirst())
        return UInt32(digits, radix: 16)
    }
    public static func rgb(_ color: UInt32) -> String {
        "rgb(\((color >> 16) & 255), \((color >> 8) & 255), \(color & 255))"
    }
}
