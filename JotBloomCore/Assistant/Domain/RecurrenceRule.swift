import Foundation

public struct RecurrenceRule: Codable, Equatable, Sendable {
    public enum Frequency: String, Codable, CaseIterable, Sendable {
        case daily, weekdays, weekly, monthly
        public var title: String {
            switch self { case .daily: return "每天"; case .weekdays: return "工作日"; case .weekly: return "每周"; case .monthly: return "每月" }
        }
    }
    public var frequency: Frequency
    /// ISO weekday: Monday = 1, Sunday = 7.
    public var weekdays: [Int]?
    public var monthDay: Int?
    public var time: String
    public var endsAt: String?
    public var count: Int?
    public static let dayNames = ["一","二","三","四","五","六","日"]

    public var label: String {
        var prefix = frequency.title
        if frequency == .weekly { prefix += (weekdays ?? []).sorted().compactMap { (1...7).contains($0) ? Self.dayNames[$0 - 1] : nil }.joined(separator: "、") }
        if frequency == .monthly, let monthDay { prefix += "\(monthDay)号" }
        return prefix + " " + time
    }

    func validate(in zone: TimeZone) throws {
        guard time.range(of: #"^([01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) != nil,
              count.map({ $0 > 0 }) ?? true else { throw SettingsError.responseInvalid }
        if frequency == .weekly {
            guard let weekdays, !weekdays.isEmpty, weekdays.allSatisfy((1...7).contains),
                  Set(weekdays).count == weekdays.count else { throw SettingsError.responseInvalid }
        }
        if frequency == .monthly, !(1...31).contains(monthDay ?? 0) { throw SettingsError.responseInvalid }
        if let endsAt, endsAt.count != 10 || AssistantDates.parse(endsAt, timeZone: zone) == nil { throw SettingsError.responseInvalid }
    }

    /// First wall-clock occurrence strictly after the instant. On a DST gap use the first
    /// available minute, and fire only once on a repeated local hour.
    func next(after ms: Int64, zone: TimeZone) -> Int64? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let instant = Date(timeIntervalSince1970: Double(ms) / 1000)
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        let end = endsAt.flatMap { AssistantDates.parse($0, timeZone: zone) }.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        var day = calendar.startOfDay(for: instant)
        for _ in 0...32 {
            if let end, day > end { return nil }
            let weekday = (calendar.component(.weekday, from: day) + 5) % 7 + 1
            let matches: Bool
            switch frequency {
            case .daily: matches = true
            case .weekdays: matches = weekday <= 5
            case .weekly: matches = weekdays?.contains(weekday) == true
            case .monthly:
                let last = calendar.range(of: .day, in: .month, for: day)?.count ?? 31
                matches = calendar.component(.day, from: day) == min(monthDay ?? 1, last)
            }
            if matches, let date = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day,
                                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward),
               calendar.isDate(date, inSameDayAs: day), date > instant { return Int64(date.timeIntervalSince1970 * 1000) }
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = calendar.startOfDay(for: tomorrow)
        }
        return nil
    }
}

public enum RecurrenceChange: Sendable {
    case skip, stop, once(Int64), future(RecurrenceRule)
}
