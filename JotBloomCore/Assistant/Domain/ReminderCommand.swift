import Foundation

public struct ReminderCommand: Equatable, Sendable {
    public enum Action: String, Sendable { case cancel, skip, reschedule }
    public enum Target: Equatable, Sendable { case previous, named(String), choose }
    public let action: Action
    public let target: Target

    /// Unambiguous direct controls also work offline. Other phrasing goes through
    /// the semantic intent router; reminder IDs are always resolved locally.
    static func direct(_ input: String) -> Self? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！!.")))
        let reference = #"(?:这个|这条|那个|那条|刚才的|刚刚的|上一个|上一条)提醒"#
        let prefix = #"^(?:请|麻烦)?(?:帮我|给我)?(?:把|将)?"#
        if text.range(of: prefix + "(?:(?:取消|撤销|关掉|停止)" + reference + "|" + reference + "(?:取消|撤销|关掉|停止))(?:吧|了)?$", options: .regularExpression) != nil {
            return .init(action: .cancel, target: .previous)
        }
        if text.range(of: prefix + #"(?:跳过|取消)(?:这一次|这次)(?:的?提醒)?(?:吧)?$"#, options: .regularExpression) != nil {
            return .init(action: .skip, target: .previous)
        }
        return nil
    }

    var choiceCode: String {
        switch action {
        case .cancel: return "chooseCancelReminder"
        case .skip: return "chooseSkipReminder"
        case .reschedule: return "chooseEditReminder"
        }
    }
    public static func choiceAction(_ code: String?) -> Action? {
        switch code {
        case "chooseCancelReminder": return .cancel
        case "chooseSkipReminder": return .skip
        case "chooseEditReminder": return .reschedule
        default: return nil
        }
    }
    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive,.diacriticInsensitive,.widthInsensitive], locale: nil)
            .components(separatedBy: .whitespacesAndNewlines.union(.punctuationCharacters)).joined()
    }
}
