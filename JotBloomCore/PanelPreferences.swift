import Foundation

/// Stable navigation identities; reserved features never become valid default routes.
public enum PanelSlot: String, Codable, CaseIterable, Sendable {
    case inspiration, clipboard, prompts, inspirationLibrary, chat, fileShelf, globalSearch

    public static var navigationSlots: [Self] {
        [.inspiration, .inspirationLibrary, .clipboard, .prompts, .fileShelf, .chat]
    }

    public var isAvailable: Bool { true }
    public var title: String {
        switch self {
        case .inspiration: return "灵感"
        case .clipboard: return "剪贴板"
        case .prompts: return "提示词"
        case .inspirationLibrary: return "灵感库"
        case .chat: return "助手"
        case .fileShelf: return "中转站"
        case .globalSearch: return "搜索"
        }
    }
    public var symbol: String {
        switch self {
        case .inspiration: return "leaf"
        case .clipboard: return "doc.on.clipboard"
        case .prompts: return "text.badge.star"
        case .inspirationLibrary: return "square.stack.3d.up"
        case .chat: return "checklist"
        case .fileShelf: return "folder"
        case .globalSearch: return "magnifyingglass"
        }
    }
}

public enum PanelAppearance: String, CaseIterable {
    case dark, light
}

/// Local wall-clock hours, independent of system appearance and location.
/// The next change is a calendar match so daylight saving transitions and
/// time zone changes cannot accumulate drift.
public struct PanelDaylight: Equatable, Sendable {
    public let morning: Int
    public let evening: Int

    public init(morning: Int = 6, evening: Int = 18) {
        self.morning = (0..<12).contains(morning) ? morning : 6
        self.evening = (12..<24).contains(evening) ? evening : 18
    }

    public func appearance(hour: Int) -> PanelAppearance {
        (morning..<evening).contains(hour) ? .light : .dark
    }

    public func nextChange(after date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        [morning, evening].compactMap { hour in
            calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: 0, second: 0),
                              matchingPolicy: .nextTime, repeatedTimePolicy: .first)
        }.min()
    }
}

/// The edition controls presentation only. Tab order, default action,
/// appearance and reduced motion are shared across both editions.
public enum PanelEdition: String, CaseIterable {
    case modern, classic
}

public enum PanelPlacement: String, CaseIterable {
    case automatic, belowIsland, floating
}

public struct PanelPreferences: Equatable {
    public private(set) var order: [PanelSlot]
    public var defaultSlot: PanelSlot {
        didSet { if !defaultSlot.isAvailable { defaultSlot = .inspiration } }
    }
    /// Keep the user's three preferred positions separate from the visible
    /// choices. A temporary change of home must not overwrite their order.
    public private(set) var customPullSlots: [PanelSlot]?
    public var pullSlots: [PanelSlot] {
        Self.shortcuts(excluding: defaultSlot, preferred: customPullSlots)
    }

    static func shortcuts(excluding home: PanelSlot, preferred: [PanelSlot]?) -> [PanelSlot] {
        let usual: [PanelSlot] = [.fileShelf, .inspiration, .clipboard, .prompts]
        let candidates = usual.filter { $0 != home && $0.isAvailable }
        guard var chosen = preferred, chosen.count == 3, Set(chosen).count == 3,
              chosen.allSatisfy(\.isAvailable) else { return Array(candidates.prefix(3)) }
        if let conflict = chosen.firstIndex(of: home),
           let replacement = candidates.first(where: { !chosen.contains($0) }) {
            chosen[conflict] = replacement
        }
        return chosen
    }

    public mutating func setPullSlot(_ slot: PanelSlot, at index: Int) {
        let visible = pullSlots
        guard visible.indices.contains(index), slot != defaultSlot, slot.isAvailable,
              slot != visible[index] else { return }
        // Explicit edits always start from what is on screen. Otherwise a
        // hidden home conflict could unexpectedly move a second tile.
        var chosen = visible
        if let other = chosen.firstIndex(of: slot) { chosen.swapAt(index, other) }
        else { chosen[index] = slot }
        customPullSlots = chosen
    }

    public mutating func resetPullSlots() { customPullSlots = nil }
    /// Clock changes do not overwrite the last manual appearance.
    public var appearance: PanelAppearance { didSet { usesDaylight = false } }
    public var usesDaylight: Bool
    public var daylight: PanelDaylight

    public func resolvedAppearance(at hour: Int) -> PanelAppearance {
        edition == .modern && usesDaylight ? daylight.appearance(hour: hour) : appearance
    }
    public var edition: PanelEdition
    public var placement: PanelPlacement
    public var reduceMotion: Bool

    /// A manually selected island is also an explicit request to leave the
    /// camera untouched, even on models unknown to the current SDK.
    public var reservesSystemIsland: Bool { edition == .modern && placement == .belowIsland }
    public var effectivePlacement: PanelPlacement { edition == .modern ? placement : .automatic }

    public init(order: [PanelSlot] = PanelSlot.navigationSlots,
                defaultSlot: PanelSlot = .inspiration, reduceMotion: Bool = false,
                appearance: PanelAppearance? = nil,
                edition: PanelEdition = .modern, placement: PanelPlacement = .automatic,
                usesDaylight: Bool = false, daylight: PanelDaylight = .init(),
                customPullSlots: [PanelSlot]? = nil) {
        var seen = Set<PanelSlot>()
        // Existing orders placed search among the six tabs. Replace that slot once.
        let migrated = order.contains(.fileShelf) ? order.filter { $0 != .globalSearch } : order.map { $0 == .globalSearch ? .fileShelf : $0 }
        self.order = (migrated + PanelSlot.navigationSlots).filter { seen.insert($0).inserted }
        self.defaultSlot = defaultSlot.isAvailable ? defaultSlot : .inspiration
        if let slots = customPullSlots, slots.count == 3, Set(slots).count == 3, slots.allSatisfy(\.isAvailable) {
            self.customPullSlots = slots
        }
        self.reduceMotion = reduceMotion
        self.appearance = appearance ?? .dark
        self.usesDaylight = usesDaylight
        self.daylight = daylight
        self.edition = edition
        self.placement = placement
    }

    public mutating func move(_ slot: PanelSlot, by distance: Int) {
        guard let from = order.firstIndex(of: slot), order.indices.contains(from + distance) else { return }
        order.swapAt(from, from + distance)
    }
}

public struct PanelPreferencesStore {
    private let defaults: UserDefaults
    private let key = "jotbloom.panel.preferences.v1"
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> PanelPreferences {
        let record = defaults.dictionary(forKey: key) ?? [:]
        var order = (record["order"] as? [String] ?? []).compactMap(PanelSlot.init(rawValue:))
        // Migrate the former default only; saved custom arrangements keep their order.
        let oldDefault: [PanelSlot] = [.inspiration, .clipboard, .prompts, .inspirationLibrary, .chat, .fileShelf]
        if (record["navigationOrderVersion"] as? Int ?? 1) < 2,
           PanelPreferences(order: order).order == oldDefault {
            order = PanelSlot.navigationSlots
        }
        return PanelPreferences(
            order: order,
            defaultSlot: (record["default"] as? String).flatMap(PanelSlot.init(rawValue:)) ?? .inspiration,
            reduceMotion: record["reduceMotion"] as? Bool ?? false,
            appearance: (record["appearance"] as? String).flatMap(PanelAppearance.init(rawValue:)),
            edition: (record["edition"] as? String).flatMap(PanelEdition.init(rawValue:)) ?? .modern,
            placement: (record["placement"] as? String).flatMap(PanelPlacement.init(rawValue:)) ?? .automatic,
            usesDaylight: record["usesDaylight"] as? Bool ?? false,
            daylight: PanelDaylight(morning: record["morning"] as? Int ?? 6, evening: record["evening"] as? Int ?? 18),
            customPullSlots: (record["pullSlots"] as? [String]).flatMap {
                $0.count == 3 ? $0.compactMap(PanelSlot.init(rawValue:)) : nil
            }
        )
    }

    public func save(_ preferences: PanelPreferences) {
        defaults.set(["order": preferences.order.map(\.rawValue),
                      "pullSlots": preferences.customPullSlots?.map(\.rawValue) ?? [],
                      "navigationOrderVersion": 2,
                      "default": preferences.defaultSlot.rawValue,
                      "reduceMotion": preferences.reduceMotion,
                      "edition": preferences.edition.rawValue,
                      "placement": preferences.placement.rawValue,
                      "usesDaylight": preferences.usesDaylight,
                      "morning": preferences.daylight.morning,
                      "evening": preferences.daylight.evening,
                      "appearance": preferences.appearance.rawValue], forKey: key)
    }
}

/// Search destinations only navigate. A search hit never enables monitoring,
/// changes the user's preferences or sends text to an external service.
public struct PanelDestination: Equatable, Identifiable, Sendable {
    public enum Target: Equatable, Sendable {
        case tool(PanelSlot)
        case tasks
        case mirror
        case settings(String)
    }
    public let title: String
    public let symbol: String
    public let detail: String
    public let target: Target
    private let aliases: [String]
    public var id: String { title }

    private init(_ target: Target, _ title: String, _ symbol: String, _ detail: String, _ terms: String) {
        self.title = title
        self.target = target
        self.symbol = symbol
        self.detail = detail
        self.aliases = terms.split(separator: " ").map(String.init)
    }

    private static let shortcuts = [
        Self(.tasks, "任务与提醒", "checklist", "查看进度和待处理事项", "任务 提醒 待办 定时 闹钟 todo reminder task"),
        Self(.settings("clipboard"), "剪贴板记录", "clipboard", "监听、保留时间和隐私", "记录 监听 复制历史 剪贴板监听 剪切板 粘贴板 clipboard"),
        Self(.settings("general"), "通用设置", "slider.horizontal.3", "主题、位置和快捷键", "设置 偏好 外观 颜色模式 自动 日出日落 白天 夜间 深色 浅色 新版 经典版 主题 快捷键 展开位置 刘海 灵动岛 悬浮 菜单栏 默认打开 首页 下滑 下拉 快捷入口 手势 settings dark light"),
        Self(.settings("tabs"), "工具顺序", "rectangle.3.group", "调整「萌生」菜单的顺序", "标签 侧栏 导航 排序 tab"),
        Self(.settings("extensions"), "提醒与联动", "bell", "拖入文字、Codex 后台完成提醒", "拖入 收录 拖入收录 通知 联动 codex codex提醒 codex完成提醒"),
        Self(.settings("ai"), "AI 接口", "slider.horizontal.3", "模型、地址和密钥", "api key apikey ai接口 模型配置 ai设置 大模型 服务商"),
        Self(.settings("storage"), "存储与隐私", "externaldrive", "数据位置和本地维护", "数据 数据库 隐私 磁盘 文件位置 storage"),
        Self(.settings("assistant"), "助手设置", "checkmark.bubble", "助手的行为和权限", "助手权限 授权 助手设置")
    ]
    private static let searchable = [
        Self(.tool(.inspiration), "速记", "square.and.pencil", "继续写草稿", "记录 新建 笔记 写作 草稿 灵感输入 note"),
        Self(.tool(.inspirationLibrary), "灵感库", "rectangle.stack", "查看和整理灵感", "分类 收藏 文章 作品 产品 idea library"),
        Self(.tool(.clipboard), "剪贴板", "clipboard", "取用最近复制的内容", "粘贴板 剪切板 历史 复制 clipboard"),
        Self(.tool(.prompts), "提示词", "text.quote", "打开提示词库", "常用 模板 prompt 提示词库"),
        Self(.tool(.fileShelf), "中转站", "tray", "暂存和取用文件", "文件中转站 暂存 拖放 文件夹 图片 shelf"),
        Self(.tool(.chat), "助手", "sparkles", "回到对话", "ai助手 聊天 历史 对话 chat"),
        Self(.mirror, "镜子", "camera", "照镜子、录像或回看", "镜子 化妆镜 摄像头 镜头 录像 录制 自拍 mirror camera"),
        Self(.settings("systemPrompt"), "系统提示词", "text.bubble", "编辑新对话的默认指令", "系统指令 人设 systemprompt"),
        Self(.settings("about"), "关于萌生", "info.circle", "查看应用信息", "版本 about jotbloom")
    ] + shortcuts

    public static func matching(_ query: String, order: [PanelSlot] = PanelSlot.navigationSlots) -> [Self] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty {
            // Use the same order as the tool menu. Search itself is never
            // one of its own destinations.
            let tools = order.compactMap { slot in searchable.first { $0.target == .tool(slot) } }
            let frequent: [Target] = [.tasks, .settings("general"), .settings("clipboard"), .settings("extensions")]
            return tools + frequent.compactMap { target in shortcuts.first { $0.target == target } }
        }
        let joined = terms.joined()
        guard joined.count <= 60 else { return [] }
        return searchable.compactMap { item -> (Self, Int)? in
            let name = item.title.lowercased().replacingOccurrences(of: " ", with: "")
            if name == joined { return (item, 0) }
            if item.aliases.contains(joined) { return (item, 1) }
            if name.contains(joined) { return (item, 2) }
            let all = ([name, item.detail.lowercased()] + item.aliases).joined(separator: " ")
            return terms.allSatisfy { all.contains($0) } ? (item, 3) : nil
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }
}
