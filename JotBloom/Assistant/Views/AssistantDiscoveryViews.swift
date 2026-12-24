import JotBloomCore
import SwiftUI

struct DiscoveryListSection: View {
    @ObservedObject var model: AssistantViewModel
    let onOpen: (String) -> Void
    @State private var working = false

    var body: some View {
        let items = model.coordinator.discoveries
        let groups = Dictionary(grouping: items, by: \.groupID)
        if !groups.isEmpty {
            Text("萌生发现 \(groups.count)").font(BloomTypography.font(12, role: .label))
            ForEach(groups.keys.sorted(), id: \.self) { key in
                if let values = groups[key], let first = values.first {
                    if values.count > 1 {
                        DisclosureGroup("还有 \(values.count) 件事值得看看") {
                            ForEach(values) { row($0) }
                        }
                    } else { row(first) }
                }
            }.disabled(working)
        }
    }

    private func row(_ value: AssistantDiscovery) -> some View {
        HStack {
            Text(value.text).frame(maxWidth: .infinity, alignment: .leading)
            Button(value.kind == .weeklyReview ? "整理一下" : "看看") { handle(value) }
            Menu {
                Button("忽略这次") { handle(value, dismiss: true) }
                Button("不再提醒这类") {
                    model.coordinator.agentSettings.discovery.disabled.insert(value.kind)
                    handle(value, dismiss: true)
                }
            } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("发现选项") }
            .menuStyle(.borderlessButton).fixedSize()
        }.font(BloomTypography.font(12)).padding(8)
    }

    private func handle(_ value: AssistantDiscovery, dismiss: Bool = false) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do { if let id = try await model.coordinator.actOnDiscovery(value, dismiss: dismiss) { onOpen(id) } }
            catch { model.feedback = error.localizedDescription }
        }
    }
}

struct RecurringReminderView: View {
    @ObservedObject var model: AssistantViewModel
    let task: AssistantTask
    let next: Int64
    @State private var rule: RecurrenceRule
    @State private var once: Date
    @State private var editing: EditMode?
    @State private var working = false
    private enum EditMode { case once, future }

    init(model: AssistantViewModel, task: AssistantTask, rule: RecurrenceRule, next: Int64) {
        self.model = model; self.task = task; self.next = next
        _rule = State(initialValue: rule)
        _once = State(initialValue: Date(timeIntervalSince1970: Double(next) / 1000))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已设好 · " + (task.brief?.recurrence?.label ?? "")).bloomLinkTone()
            Text("下一次 " + AssistantDates.text(next))
            if let zone = task.plan?.recurrenceZone { Text("重复规则使用 " + zone).font(.caption).foregroundStyle(BloomTheme.muted) }
            if let end = task.brief?.recurrence?.endsAt { Text("截至 " + end) }
            if let count = task.brief?.recurrence?.count { Text("共 \(count) 次") }
            HStack {
                Menu("修改提醒") {
                    Button("只改这一次") { editing = .once }
                    Button("以后都改") { editing = .future }
                }.fixedSize()
                Button("跳过这次") {
                    let alerts = model.coordinator.deliveredReminders.filter { $0.taskID == task.id }.map(\.id)
                    if alerts.isEmpty { change(.skip) } else {
                        Task { do { try await model.coordinator.resolveReminders(alerts, snooze: false) }
                               catch { model.feedback = error.localizedDescription } }
                    }
                }
                Button("停止重复") { change(.stop) }
            }
            if editing == .once {
                DatePicker("提醒时间", selection: $once, in: Date()..., displayedComponents: [.date,.hourAndMinute])
                Button("保存这一次") { change(.once(Int64(once.timeIntervalSince1970 * 1000))) }
            } else if editing == .future {
                Picker("重复", selection: $rule.frequency) {
                    ForEach(RecurrenceRule.Frequency.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if rule.frequency == .weekly {
                    HStack {
                        ForEach(1...7, id: \.self) { day in
                            let selected = (rule.weekdays ?? []).contains(day)
                            Button(RecurrenceRule.dayNames[day - 1]) {
                                var days = Set(rule.weekdays ?? [])
                                if selected { days.remove(day) } else { days.insert(day) }
                                rule.weekdays = days.sorted()
                            }.buttonStyle(AssistantChoiceStyle(selected: selected))
                        }
                    }
                }
                if rule.frequency == .monthly {
                    Stepper("每月 \(rule.monthDay ?? 1) 号", value: Binding(get: { rule.monthDay ?? 1 }, set: { rule.monthDay = $0 }), in: 1...31)
                }
                TextField("提醒时间（如 17:00）", text: $rule.time).textFieldStyle(.roundedBorder)
                TextField("结束日期（可选，如 2027-06-30）", text: Binding(get: { rule.endsAt ?? "" }, set: { rule.endsAt = $0.isEmpty ? nil : $0 })).textFieldStyle(.roundedBorder)
                Toggle("限定提醒次数", isOn: Binding(get: { rule.count != nil }, set: { rule.count = $0 ? 1 : nil }))
                if rule.count != nil {
                    TextField("提醒次数", value: $rule.count, format: .number).textFieldStyle(.roundedBorder)
                }
                HStack {
                    Button("保存重复规则") {
                        if rule.frequency == .monthly, rule.monthDay == nil { rule.monthDay = 1 }
                        change(.future(rule))
                    }
                    Button("取消") { editing = nil }
                }
            }
        }.disabled(working)
    }

    private func change(_ change: RecurrenceChange) {
        working = true
        Task {
            defer { working = false }
            do { try await model.coordinator.changeRecurrence(task.id, change, expected: next); editing = nil }
            catch { model.feedback = error.localizedDescription }
        }
    }
}
