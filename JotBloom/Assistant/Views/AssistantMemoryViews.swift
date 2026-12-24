import JotBloomCore
import SwiftUI

struct MemorySettingsButton: View {
    @ObservedObject var memory: AssistantMemoryController
    var interaction: ((Bool) -> Void)?
    @State private var open = false
    var body: some View {
        Button("管理记忆") { interaction?(true); open = true }
            .buttonStyle(BloomButtonStyle())
            .sheet(isPresented: $open, onDismiss: { interaction?(false) }) {
                MemorySettingsView(memory: memory)
            }
    }
}

private struct MemorySettingsView: View {
    @ObservedObject var memory: AssistantMemoryController
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var editor = false
    @State private var editing: AssistantMemory?
    @State private var kind: MemoryKind = .preference
    @State private var content = ""
    @State private var ended = false
    @State private var clear = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("记忆").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Toggle("暂停记忆", isOn: Binding(get: { memory.paused },set: { memory.configure(paused: $0,chat: memory.chatEnabled); editor = false }))
            Toggle("聊天时使用记忆", isOn: Binding(get: { memory.chatEnabled },set: { memory.configure(paused: memory.paused,chat: $0) })).disabled(memory.paused)
            if !memory.paused {
                HStack {
                    TextField("搜索记忆",text: $search)
                    Button("添加记忆") { edit(nil) }
                }
                if editor {
                    Picker("类型",selection: $kind) { ForEach(MemoryKind.allCases,id: \.self) { Text($0.title).tag($0) } }
                    TextField("记忆内容",text: $content,axis: .vertical)
                    if kind == .project { Toggle("项目已结束",isOn: $ended) }
                    HStack {
                        Text("\(content.count)/200").foregroundStyle(.secondary)
                        Spacer()
                        Button("取消") { editor = false }
                        Button("保存") {
                            memory.save(content,kind: kind,editing: editing,ended: ended)
                            if memory.feedback == nil { editor = false }
                        }
                    }
                }
                ScrollView {
                    VStack(alignment: .leading,spacing: 10) {
                        ForEach(MemoryKind.allCases,id: \.self) { type in
                            let rows = memory.rows.filter { $0.kind == type && (search.isEmpty || $0.text.localizedCaseInsensitiveContains(search)) }
                            if !rows.isEmpty {
                                Text(type.title).font(.headline)
                                ForEach(rows) { row in
                                    VStack(alignment: .leading,spacing: 4) {
                                        Text(row.text).textSelection(.enabled)
                                        Text(metadata(row)).font(.caption).foregroundStyle(.secondary)
                                        HStack {
                                            Button("修改") { edit(row) }
                                            Button("删除") { memory.remove(row); if editing?.id == row.id { editor = false } }
                                        }.buttonStyle(.link)
                                    }
                                    Divider()
                                }
                            }
                        }
                        if memory.rows.isEmpty { Text("还没有记忆。").foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity,alignment: .leading)
                }
                HStack {
                    if memory.deleted != nil { Button("撤销删除") { memory.undoDelete() } }
                    Spacer()
                    Button("全部清空",role: .destructive) { clear = true }
                }
            } else { Text("已暂停读取和保存记忆。").foregroundStyle(.secondary); Spacer() }
            if let error = memory.feedback { Text(error).foregroundStyle(.red) }
        }.padding(20).frame(minWidth: 340,minHeight: 380)
        .onAppear { memory.refresh() }
        .alert("清空全部记忆？",isPresented: $clear) {
            Button("取消",role: .cancel) {}
            Button("清空",role: .destructive) { memory.clear(); editor = false }
        } message: { Text("全部记忆和记忆提议会从本地记忆库移除，清空后无法撤销。") }
    }
    private func metadata(_ row: AssistantMemory) -> String {
        let last = row.lastUsed.map { "最后使用 " + SavedTime.text($0) } ?? "尚未使用"
        return [row.source.title,last,row.ended ? "已结束" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private func edit(_ row: AssistantMemory?) {
        editing = row; kind = row?.kind ?? .preference; content = row?.text ?? ""; ended = row?.ended ?? false; editor = true
    }
}

struct PlanMemoryChoices: View {
    @ObservedObject var memory: AssistantMemoryController
    @Binding var plan: AssistantPlan
    var body: some View {
        let choices = plan.memoryChoices ?? []
        let visible = memory.paused ? [] : choices.compactMap { choice in
            memory.rows.first { $0.id == choice.id && $0.revision == choice.revision && !$0.ended }
        }
        let selected = visible.filter { row in choices.contains { $0.id == row.id && $0.selected } }
        if !plan.brief.approach.isEmpty || !selected.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("打算这样做（中途可以调整）").font(BloomTypography.font(12, role: .label))
                ForEach(Array(plan.brief.approach.enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(step)").foregroundStyle(BloomTheme.muted)
                }
                ForEach(selected) { row in Text("按你的习惯：" + row.text).foregroundStyle(BloomTheme.muted) }
            }
        }
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("用到的记忆").font(BloomTypography.font(12, role: .label))
                ForEach(visible) { row in
                    Toggle(row.text, isOn: Binding(get: {
                        plan.memoryChoices?.first { $0.id == row.id }?.selected == true
                    }, set: { selected in
                        if let index = plan.memoryChoices?.firstIndex(where: { $0.id == row.id }) {
                            plan.memoryChoices?[index].selected = selected
                        }
                    }))
                }
            }
        }
    }
}

struct ChatMemoryDetail: View {
    @ObservedObject var memory: AssistantMemoryController
    let turn: ChatTurn
    var interaction: ((Bool) -> Void)?
    @State private var detail: (kind: String,texts: [String])?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !memory.paused, let detail { receipt(detail) }
        }
        .onAppear(perform: refresh)
        .onChange(of: turn.status) { _ in refresh() }
        .onChange(of: memory.revision) { _ in refresh() }
    }
    private func refresh() {
        detail = turn.status == .complete || turn.status == .length ? memory.detail(turn) : nil
    }
    private func receipt(_ detail: (kind: String,texts: [String])) -> some View {
            VStack(alignment: .leading,spacing: 5) {
                switch detail.kind {
                case "used":
                    DisclosureGroup("用了 \(detail.texts.count) 条记忆") { lines(detail.texts) }
                case "review":
                    lines(detail.texts)
                    MemorySettingsButton(memory: memory,interaction: interaction)
                case "saved":
                    lines(detail.texts)
                    HStack { Button("撤销") { memory.act(.undo,on: turn) }; Button("改存成灵感") { memory.act(.note,on: turn) } }
                case "conflict":
                    lines(detail.texts)
                    HStack { Button("替换旧记忆") { memory.act(.replace,on: turn) }; Button("保留原记忆") { memory.act(.keep,on: turn) } }
                case "undone": Text("已撤销记忆。")
                case "converted": Text("已改存成灵感。")
                case "kept": Text("已保留原记忆。")
                default: EmptyView()
                }
                if let error = memory.feedback, ["saved","conflict"].contains(detail.kind) { Text(error).foregroundStyle(.red) }
            }.font(.caption).buttonStyle(.link)
    }
    private func lines(_ texts: [String]) -> some View {
        ForEach(Array(texts.enumerated()),id: \.offset) { _,text in Text(text).textSelection(.enabled) }
    }
}
struct TaskMemorySuggestion: View {
    @ObservedObject var memory: AssistantMemoryController
    let taskID: String
    var body: some View {
        if let text = memory.suggestions[taskID], !memory.paused {
            VStack(alignment: .leading,spacing: 8) {
                Text("要记住“\(text)”吗？")
                HStack {
                    Button("记住") { memory.resolve(taskID,accept: true) }
                    Button("不用") { memory.resolve(taskID,accept: false) }
                }
                if let error = memory.feedback { Text(error).foregroundStyle(.red) }
            }
        }
    }
}
