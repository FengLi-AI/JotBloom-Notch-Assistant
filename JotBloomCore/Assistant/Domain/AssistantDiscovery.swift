import Foundation

public enum DiscoveryKind: String, CaseIterable, Codable, Sendable {
    case waitingTooLong, interrupted, dueSoon, weeklyReview
    public var title: String {
        switch self {
        case .waitingTooLong: return "等我处理的任务"
        case .interrupted: return "中断的任务"
        case .dueSoon: return "即将截止的任务"
        case .weeklyReview: return "每周灵感回顾"
        }
    }
}

public struct DiscoverySettings: Codable, Equatable, Sendable {
    public var disabled = Set<DiscoveryKind>()
    public var glowOnly = false
    public var quietStart = 22 * 60
    public var quietEnd = 9 * 60
    public var reviewWeekday = 5
    public var reviewMinute = 17 * 60
    public init() {}

    func quiet(at date: Date, calendar: Calendar) -> Bool {
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        if quietStart == quietEnd { return false }
        return quietStart < quietEnd ? (quietStart..<quietEnd).contains(minute) : minute >= quietStart || minute < quietEnd
    }
}

public struct AssistantDiscovery: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: DiscoveryKind
    public let taskID: String?
    public let text: String
    /// The third notification for a local day collects all remaining items.
    public var groupID: String { String(id.prefix { $0 != "/" }) }
}
