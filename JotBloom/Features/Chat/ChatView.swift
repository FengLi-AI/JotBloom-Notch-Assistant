import AppKit
import JotBloomCore
import SwiftUI

private struct ChatFrames: PreferenceKey {
    static var defaultValue: [Int64: CGRect] = [:]
    static func reduce(value: inout [Int64: CGRect], nextValue: () -> [Int64: CGRect]) { value.merge(nextValue(), uniquingKeysWith: { _, new in new }) }
}
private final class ChatScrollReference: ObservableObject { weak var scroll: NSScrollView? }

/// A whole page of fewer than 51 turns is cheap to lay out exactly.
/// With a 99 pt viewport even a single answer can be several screens tall.
/// Estimating those heights can otherwise leave empty space below the last
/// turn after scrolling back up. Keep earlier, paginated history lazy.
private struct TranscriptStack<Content: View>: View {
    let measured: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        if measured {
            VStack(alignment: .leading, spacing: 14, content: content)
        } else {
            LazyVStack(alignment: .leading, spacing: 14, content: content)
        }
    }
}

struct ChatView: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.isStudio) private var studio
    @State var composerHovered = false
    @State private var restoring = true
    @State private var pendingRestoration: (id: Int64, offset: Double)?
    @State private var lastFrames: [Int64: CGRect] = [:]
    @State private var copied: Int64?
    @State private var renaming: String?
    @State private var sessionName = ""
    @StateObject private var scrollReference = ChatScrollReference()
    var onCopy: (String) -> Bool
    var studioPanel: PanelViewState?
    var assistantModel: AssistantViewModel?
    var assistantTasks: [String: AssistantTask] = [:]
    var assistantLinks: [String: AssistantTaskLink] = [:]
    var savingTurns: Set<String> = []
    var taskEntryTitle = "任务"
    var taskNeedsAttention = false
    var showingTasks = false
    var onTaskList: (() -> Void)?
    var onConvert: ((ChatTurn) -> Void)?
    var onOpenTask: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 4 : 8) {
            if studio { studioActions } else {
            HStack {
                Text("助手").font(BloomTypography.font(17, role: .label))
                if !model.showingHistory && onTaskList == nil {
                    Text(model.sessions.first(where: \.isCurrent)?.title ?? "新对话")
                        .font(BloomTypography.font(11)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).lineLimit(1)
                }
                Spacer()
                if let onTaskList {
                    Button(action: onTaskList) {
                        HStack(spacing: 4) {
                            if taskNeedsAttention { Circle().fill(IslandTheme.statusOrange).frame(width: 6, height: 6) }
                            Text(showingTasks ? "返回对话" : taskEntryTitle)
                        }.frame(minWidth: 100)
                    }.disabled(!model.canLeaveAssistantConversation)
                }
                Button(model.showingHistory ? "返回对话" : "历史对话") { if showingTasks { onTaskList?() }; model.toggleHistory() }
                    .disabled(!model.canManageSessions)
                Button("新对话") { if showingTasks { onTaskList?() }; model.requestNew() }.disabled(!model.canManageSessions)
                Button { if showingTasks { onTaskList?() }; model.summarize() } label: { BloomActionLabel(title: model.summarizing ? "正在整理…" : "整理成灵感", symbol: "sparkles") }.buttonStyle(BloomButtonStyle(ai: true)).disabled(!model.canSummarize)
            }.buttonStyle(BloomButtonStyle()).frame(height: 32)
            if !model.configured {
                HStack {
                    Text("配置 AI 接口后可开始对话").font(BloomTypography.font(12))
                    Button("前往 AI 设置") { model.onOpenSettings?() }.buttonStyle(.plain).foregroundStyle(studio ? StudioPalette.signal : BloomTheme.blue)
                }
            }
            }
            if showingTasks, let assistantModel {
                if studio, let studioPanel { ActivityListLink(center: studioPanel.activities) }
                // Both placeholders belong to the viewport, outside the list.
                // A lazy scroll stack only proposes its intrinsic content height.
                if studio, assistantModel.coordinator.ready,
                   assistantModel.coordinator.discoveries.isEmpty,
                   !assistantModel.tasks.contains(where: { assistantModel.coordinator.group(for: $0) != nil }) {
                    StudioEmpty(symbol: "checklist", title: "还没有任务",
                                detail: "在对话里附上资料，或在回答下方点「当任务办」。",
                                button: "回到对话") { onTaskList?() }
                } else {
                    TaskListView(model: assistantModel, onOpen: { onOpenTask?($0) })
                }
            } else if model.summaryPreview {
                summaryEditor
            } else if model.showingHistory {
                if studio && model.sessions.isEmpty {
                    if !model.ready {
                        StudioReading(label: "正在读取历史对话")
                    } else {
                        StudioEmpty(symbol: "clock", title: "还没有历史对话",
                                    detail: "发出第一条消息后，对话会保存在这里。", button: "回到对话") {
                            model.toggleHistory()
                        }
                    }
                } else { historyList }
            } else {
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    StudioScroll {
                        TranscriptStack(measured: studio && model.turns.count <= 50) {
                            if model.hasMore { Button(model.loadingMore ? "正在加载…" : "加载更早消息") { model.loadMore() }.disabled(model.loadingMore) }
                            if model.turns.isEmpty && studio && model.ready {
                                studioStart
                            } else if model.turns.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(model.ready ? "有事交给我，或者随便聊聊" : "正在读取当前对话…")
                                        .foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                                    if model.ready {
                                        ForEach(["RAG 和微调有什么区别？", "周五前帮我整理一版竞品方案", "帮我记一下：下周约设计评审"], id: \.self) { example in
                                            Button(example) { model.draft = example; model.focus() }.buttonStyle(BloomButtonStyle())
                                        }
                                    }
                                }.padding(.vertical, 20)
                                if !model.ready { Button("重新读取") { Task { await model.start() } } }
                            }
                            ForEach(model.turns) { turn in
                                turnView(turn)
                                    .id(turn.id)
                                    .background(GeometryReader { frame in Color.clear.preference(key: ChatFrames.self, value: [turn.id: frame.frame(in: .named("chat-scroll"))]) })
                            }
                            Color.clear.frame(height: 1).id("bottom")
                                .background(GeometryReader { frame in Color.clear.preference(key: ChatFrames.self, value: [-1: frame.frame(in: .named("chat-scroll"))]) })
                        }.padding(.vertical, 6)
                        .background(ChatScrollMemory(model: model, onUserScroll: { nearBottom in
                            if model.followingLatest != nearBottom { model.followingLatest = nearBottom }
                        }, onAttach: { scrollReference.scroll = $0 }))
                    }
                    .coordinateSpace(name: "chat-scroll")
                    .onPreferenceChange(ChatFrames.self) { frames in
                        lastFrames = frames
#if DEBUG
                        model.debugVisibleOffsets = frames.mapValues { Double($0.minY) }
#endif
                        if let target = pendingRestoration, let frame = frames[target.id], let scroll = scrollReference.scroll {
                            let delta = frame.minY - target.offset
                            if abs(delta) > 0.5 {
                                scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + delta))
                                scroll.reflectScrolledClipView(scroll.contentView)
                                return
                            }
                            pendingRestoration = nil; restoring = false
                        }
                        guard !restoring else { return }
                        if let first = frames.filter({ $0.key != -1 && $0.value.maxY > 0 }).min(by: { $0.value.minY < $1.value.minY }) {
                            model.scrollAnchor = first.key; model.scrollAnchorOffset = first.value.minY
                        }
                    }
                    .onAppear {
                        DispatchQueue.main.async {
                            if model.followingLatest && (!studio || !model.turns.isEmpty) { proxy.scrollTo("bottom", anchor: .bottom) }
                            else if model.scrollOffset == nil, let id = model.scrollAnchor { proxy.scrollTo(id, anchor: .top) }
                            DispatchQueue.main.async { restoring = false }
                        }
                    }
                    .onChange(of: geometry.size) { _ in
                        // Resizing the workspace or growing a multi-line draft
                        // changes the viewport without changing a single turn.
                        guard studio, model.followingLatest, !model.turns.isEmpty else { return }
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onChange(of: model.turns.last?.answer) { _ in if model.followingLatest && (!studio || !model.turns.isEmpty) { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: model.turns.last?.id) { _ in if model.followingLatest && (!studio || !model.turns.isEmpty) { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: model.turns.first?.id) { _ in
                        guard let anchor = model.prependAnchor else { return }
                        model.prependAnchor = nil; restoring = true
                        DispatchQueue.main.async {
                            proxy.scrollTo(anchor.id, anchor: .top)
                            // Arm correction after ScrollViewReader has applied its own scroll.
                            // Otherwise an old matching frame can finish restoration prematurely.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                pendingRestoration = anchor
                                if let frame = lastFrames[anchor.id], let scroll = scrollReference.scroll {
                                    let delta = frame.minY - anchor.offset
                                    if abs(delta) > 0.5 {
                                        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + delta))
                                        scroll.reflectScrolledClipView(scroll.contentView)
                                    } else {
                                        pendingRestoration = nil; restoring = false
                                    }
                                }
                            }
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !model.followingLatest, !model.turns.isEmpty {
                            Button("回到最新") { model.followingLatest = true; proxy.scrollTo("bottom", anchor: .bottom) }
                                .buttonStyle(BloomButtonStyle()).padding(4)
                        }
                    }
                }
            }
            .id(model.currentSession)
            }
            if let feedback = model.feedback {
                HStack {
                    Text(feedback).font(BloomTypography.font(11)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).lineLimit(2)
                    if model.needsStorageRetry { Button("重试保存") { model.retryStorage() }.disabled(model.busy) }
                    if model.needsCredentialHelp {
                        Button("前往 AI 设置") { model.onOpenSettings?() }
                            .buttonStyle(BloomButtonStyle()).disabled(model.busy)
                    }
                }
            }
            if model.summaryOversized {
                Button("仅整理最近 3 个完成轮次") { model.summarize(recentOnly: true) }.buttonStyle(BloomButtonStyle()).disabled(!model.canSummarize)
            }
            if !showingTasks && !model.showingHistory && !model.summaryPreview {
            if studio { studioComposer } else {
            Text("消息及必要上下文会发送到设置的模型服务，可能产生费用；未完成轮次不会加入后续上下文。")
                .font(BloomTypography.font(10)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).lineLimit(2)
            ComposerAttachmentRow(attachments: model.attachments, onRemove: model.removeAttachment).disabled(model.busy)
            HStack(alignment: .bottom, spacing: 8) {
                ChatComposer(text: $model.draft, focusRequest: model.focusRequest, enabled: model.ready && !model.switching && !model.summarizing, onSend: model.send,
                             onFiles: model.busy ? nil : { model.addAttachments($0.map(AssistantAttachment.file)) },
                             onHover: { composerHovered = $0 })
                    .overlay(alignment: .topLeading) {
                        if composerHovered || model.draft.isEmpty {
                            Text(composerHovered ? "松手放进输入框" : model.attachments.isEmpty ? "有事交给我，或者随便聊聊…" : "补一句要求，也可以直接发送")
                                .font(BloomTypography.font(13)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                                .padding(.horizontal, 10).padding(.top, 8)
                                .background(composerHovered ? BloomTheme.well : .clear).allowsHitTesting(false)
                        }
                    }
                    .frame(height: 60).modifier(BloomSurface(color: BloomTheme.well, radius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(composerHovered ? BloomTheme.blue : .clear, lineWidth: 1.5))
                if model.busy {
                    Button(model.authorizing ? "取消" : "停止") { model.stop() }.buttonStyle(BloomButtonStyle())
                } else {
                    Button("发送") { model.send() }.buttonStyle(BloomButtonStyle(primary: true)).disabled(!model.canSend)
                }
            }.padding(.trailing, 42)
            }
            }
        }
        .padding(.horizontal, 16).padding(.top, studio ? 2 : 12).padding(.bottom, studio ? 12 : 16)
        .foregroundStyle(studio ? StudioPalette.text : BloomTheme.text)
        .onDisappear { model.confirmingDelete = false }
        .confirmationDialog("删除这条对话？", isPresented: $model.confirmingDelete) {
            Button("删除对话", role: .destructive) { model.deleteConversation() }
            Button("取消", role: .cancel) {}
        } message: { Text("“\(model.deletionTarget?.title ?? "此对话")”及其未发送草稿将被删除，不能恢复；已关联的任务、其他对话、灵感库和提示词库不受影响。") }
    }

    private var historyList: some View {
        StudioScroll {
            LazyVStack(spacing: 8) {
                if model.sessions.isEmpty { Text("还没有历史对话。空白的新对话不会保存为记录。").foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).padding(16) }
                ForEach(model.sessions) { session in
                    HStack(spacing: 10) {
                        if renaming == session.id {
                            TextField("对话名称（1–80 字）", text: $sessionName)
                                .textFieldStyle(.plain).onSubmit { saveName(session) }
                            Button("保存") { saveName(session) }
                                .disabled(sessionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sessionName.count > 80)
                            Button("取消") { renaming = nil }
                        } else {
                            Button { model.selectSession(session) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(session.title).font(BloomTypography.font(13, role: .label)).lineLimit(1)
                                        Text(SavedTime.text(session.timestamp)).font(BloomTypography.font(10)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                                    }
                                    Spacer()
                                    if session.isCurrent { Text("当前").font(BloomTypography.font(11)).foregroundStyle(studio ? StudioPalette.signal : BloomTheme.blue) }
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            BloomIconButton(title: "重命名对话", symbol: "pencil") { sessionName = session.title; renaming = session.id }
                            BloomIconButton(title: "删除对话", symbol: "trash", destructive: true) { model.requestDelete(session) }
                                .padding(.leading, 8)
                        }
                    }.buttonStyle(BloomButtonStyle())
                        .padding(12).modifier(BloomSurface(color: session.isCurrent ? BloomTheme.selected : BloomTheme.well, radius: 18))
                        .disabled(!model.canManageSessions)
                }
            }.padding(.vertical, 6).padding(.bottom, studio ? 5 : 32)
        }
    }
    private var summaryEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("整理预览 · 确认后才保存").font(BloomTypography.font(13, role: .label))
            TextField("灵感标题", text: $model.summaryTitle).textFieldStyle(.plain).padding(12)
                .modifier(BloomSurface(color: BloomTheme.well)).accessibilityLabel("整理后的灵感标题")
            TextEditor(text: $model.summaryBody).font(BloomTypography.font(14)).scrollContentBackground(.hidden)
                .padding(10).modifier(BloomSurface(color: BloomTheme.well)).accessibilityLabel("整理后的灵感正文")
            HStack {
                Spacer()
                Button("放弃预览") { model.discardSummary() }
                Button("保存灵感") { model.saveSummary() }.buttonStyle(BloomButtonStyle(primary: true))
            }.buttonStyle(BloomButtonStyle()).padding(.trailing, studio ? 0 : 42)
        }.disabled(model.busy)
    }
    private func saveName(_ session: ChatSession) {
        guard !sessionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, sessionName.count <= 80 else { return }
        let name = sessionName
        Task { if await model.renameSession(session, title: name) { renaming = nil } }
    }

    private func turnView(_ turn: ChatTurn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 40)
                Text(turn.user).font(BloomTypography.font(studio ? 14.5 : 13)).lineSpacing(studio ? 3 : 0).textSelection(.enabled)
                    .padding(12).modifier(BloomSurface(color: BloomTheme.userBubble, radius: 16))
            }
            HStack {
                Text(SavedTime.text(turn.timestamp)).font(BloomTypography.font(10)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                Spacer()
            }
            if assistantLinks[turn.token] == nil || turn.answer != "已转为任务。" {
            Text(turn.answer.isEmpty && turn.status.isActive ? "正在等待回复…" : turn.answer)
                .font(BloomTypography.font(studio ? 14.5 : 13)).lineSpacing(studio ? 5 : 3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let assistantModel { ChatMemoryDetail(memory: assistantModel.coordinator.memory,turn: turn,interaction: model.onSystemInteraction) }
            if let assistantModel, ReminderCommand.choiceAction(turn.errorCode) != nil {
                let available = assistantModel.tasks.filter { $0.status == .scheduled }
                if !available.isEmpty {
                    Menu("选择提醒") {
                        ForEach(available) { task in
                            Button([task.title, task.brief?.recurrence?.label, task.plan?.reminders.first.map(AssistantDates.text)].compactMap { $0 }.joined(separator: " · ")) {
                                model.chooseReminder(task, for: turn, coordinator: assistantModel.coordinator)
                            }
                        }
                    }.disabled(model.busy)
                } else { Text("目前没有已安排的提醒。").font(.caption) }
            }
            if turn.errorCode != "localReminder", let link = assistantLinks[turn.token] {
                if let id = link.taskID, let task = assistantTasks[id] {
                    if let assistantModel, task.scope == nil && ([.needsInfo, .planReady, .scheduled, .understanding, .interrupted].contains(task.status) || task.errorCode != nil) {
                        AssistantTaskActionView(model: assistantModel, task: task, onSettings: { model.onOpenSettings?() }).id(task.updatedAt)
                    }
                    TaskTurnCardView(task: task, onOpen: { onOpenTask?(id) })
                } else { Text("这件事已删除").font(BloomTypography.font(12)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted) }
            }
            HStack(spacing: 12) {
                if model.savedNote?.turn == turn.token { Button("撤销") { model.undoNote() }.disabled(model.busy) }
                if !turn.answer.isEmpty && (assistantLinks[turn.token] == nil || turn.answer != "已转为任务。") {
                    Button(copied == turn.id ? "已复制" : "复制回答") {
                        copied = onCopy(turn.answer) ? turn.id : nil
                    }.help("复制完整回答，不收起面板")
                }
                if turn.status == .complete, assistantLinks[turn.token] == nil, let onConvert {
                    Button(savingTurns.contains(turn.token) ? "正在保存…" : "当任务办") { onConvert(turn) }
                        .disabled(savingTurns.contains(turn.token))
                }
                if !turn.status.isActive && turn.status != .complete {
                    Text(statusLabel(turn.status)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                    if model.turns.last?.id == turn.id { Button("重试") { model.retry() }.disabled(!model.canRetry) }
                }
            }.font(BloomTypography.font(11, role: .label)).buttonStyle(.plain).foregroundStyle(studio ? StudioPalette.signal : BloomTheme.blue)
        }
    }
    private func statusLabel(_ status: ChatStatus) -> String {
        switch status {
        case .stopped: return "已停止"
        case .interrupted: return "已中断"
        case .length: return "达到长度上限"
        default: return "回复未完成"
        }
    }
}
