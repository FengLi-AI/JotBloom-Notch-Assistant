import AppKit
import JotBloomCore
import SwiftUI

extension ChatView {
    private var disabledTabs: Set<Int> {
        var tabs = Set<Int>()
        if !model.canManageSessions { tabs.insert(onTaskList == nil ? 1 : 2) }
        if !model.canLeaveAssistantConversation, onTaskList != nil { tabs.insert(1) }
        if model.showingHistory && !model.canManageSessions {
            tabs.insert(0)
            if onTaskList != nil { tabs.insert(1) }
        }
        return tabs
    }

    var studioActions: some View {
        let tasks = onTaskList != nil
        let current = showingTasks ? 1 : model.showingHistory ? (tasks ? 2 : 1) : 0
        return HStack(spacing: 3) {
            StudioPicker(labels: tasks ? ["对话", "任务", "历史"] : ["对话", "历史"], current: current,
                         symbols: tasks ? ["bubble.left", "checklist", "clock"] : ["bubble.left", "clock"],
                         unavailable: disabledTabs, attention: tasks && taskNeedsAttention ? 1 : nil,
                         attentionLabel: taskEntryTitle) { index in
                if index == 0 {
                    if showingTasks { onTaskList?() }
                    else if model.showingHistory { model.toggleHistory() }
                    else { model.focus() }
                } else if tasks && index == 1 {
                    if !showingTasks { onTaskList?() }
                } else if !model.showingHistory {
                    if showingTasks { onTaskList?() }
                    model.toggleHistory(useCachedSessions: true)
                }
            }
            .frame(width: tasks ? 251 : 168)
            Spacer(minLength: 0)
            if !showingTasks && !model.showingHistory && (model.canSummarize || model.summarizing) {
                StudioTool(title: model.summarizing ? "正在整理…" : "整理成灵感 · ⌘S",
                           symbol: "square.stack.3d.up") { model.summarize() }
                    .disabled(!model.canSummarize)
            }
            StudioTool(title: "新对话 · ⌘N", symbol: "plus.bubble") {
                if showingTasks { onTaskList?() }
                model.requestNew()
            }.disabled(!model.canManageSessions)
        }
    }

    var studioStart: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.attachments.isEmpty && model.draft.isEmpty {
                Text("要从哪里开始？").font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(StudioPalette.text)
            }
            HStack(spacing: 8) {
                if model.attachments.isEmpty && !model.draft.isEmpty {
                    suggestion("text.alignleft", "提炼要点", "提炼其中最值得保留的要点。")
                    suggestion("wand.and.stars", "帮我润色", "保留原意和语气，帮我润色这段话。")
                    suggestion("checklist", "下一步", "根据这些想法，列出可以马上尝试的下一步。")
                } else if model.attachments.isEmpty {
                    suggestion("list.bullet.indent", "理清思路", "帮我把这段想法拆成几个可执行的步骤。")
                    suggestion("calendar.badge.clock", "安排提醒", "明天下午三点提醒我确认评审时间。")
                    suggestion("doc.text.magnifyingglass", "整理资料", "把访谈里的问题按场景归类，并保留用户原话。")
                } else {
                    suggestion("text.alignleft", "提炼摘要", "提炼这份资料的核心结论，标出依据。")
                    suggestion("checklist", "列出待办", "整理待办事项、负责人和截止时间，缺失的标为待确认。")
                    suggestion("bubble.left.and.bubble.right", "准备讨论", "根据资料给出下次讨论最值得问的三个问题。")
                }
            }
        }
        .padding(.horizontal, 5).padding(.top, model.draft.isEmpty ? 3 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func suggestion(_ icon: String, _ title: String, _ message: String) -> some View {
        Button {
            if !model.draft.isEmpty && !model.draft.hasSuffix("\n") { model.draft += "\n" }
            model.draft += message
            model.focus()
        } label: {
            HStack(spacing: 8) {
                StudioGlyph(icon, 15).foregroundStyle(StudioPalette.signal).frame(width: 18)
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(StudioPalette.text)

            }
            .padding(.horizontal, 14).frame(height: model.draft.isEmpty ? 34 : 29)
            .background(StudioPalette.well, in: Capsule())
        }
        .buttonStyle(StudioPress(radius: 11)).disabled(model.busy)
        .help(message).accessibilityHint("加入输入框，确认后再发送")
    }

    var studioComposer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !model.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(model.attachments) { item in
                            HStack(spacing: 4) {
                                StudioGlyph(item.kind == .file ? "doc" : "lightbulb", 13)
                                    .foregroundStyle(StudioPalette.signal)
                                Text(item.title).font(.system(size: 12.5)).lineLimit(1)
                                    .truncationMode(.middle).frame(maxWidth: 160)
                                StudioTool(title: "移除" + item.title, symbol: "xmark", size: 25) {
                                    model.removeAttachment(item.id)
                                }
                                .disabled(model.busy)
                            }
                            .padding(.leading, 10).padding(.trailing, 3)
                            .frame(height: 29)
                            .background(StudioPalette.selection, in: Capsule())
                        }
                    }
                }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .bottom, spacing: 3) {
                StudioTool(title: "附加文件", symbol: "paperclip", size: 34, action: attachFiles)
                    .disabled(!model.ready || model.busy)
                ChatComposer(text: $model.draft, focusRequest: model.focusRequest,
                             enabled: model.ready && !model.switching && !model.summarizing, onSend: model.send,
                             onFiles: model.busy ? nil : { model.addAttachments($0.map(AssistantAttachment.file)) },
                             onHover: { composerHovered = $0 },
                             compact: !model.attachments.isEmpty || model.feedback != nil,
                             placeholder: composerHovered ? nil :
                                (model.attachments.isEmpty ? "输入消息，或拖入文件…" : "补充要求，或直接发送"),
                             session: model.currentSession,
                             acceptsFocus: { [weak studioPanel, weak model] in
                                 guard let model, studioPanel?.acceptsChatFocus == true else { return false }
                                 return !model.showingHistory && !model.summaryPreview && !model.confirmingDelete
                             })
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .topLeading) {
                        if composerHovered {
                            Text("松开加入资料")
                                .font(.system(size: 15)).foregroundStyle(StudioPalette.tertiary)
                                .padding(.horizontal, 10)
                                .frame(maxWidth: .infinity, minHeight: 34, maxHeight: .infinity, alignment: .center)
                                .background(StudioPalette.well)
                                .allowsHitTesting(false)
                        }
                    }
                if !model.draft.isEmpty {
                    StudioTool(title: "插入换行", symbol: "return", size: 34) {
                        if let editor = NSApp.keyWindow?.firstResponder as? ChatTextView {
                            if !editor.hasMarkedText() { editor.insertNewline(nil) }
                        } else { model.draft += "\n"; model.focus() }
                    }.disabled(model.busy || !model.ready)
                }
                if model.busy {
                    StudioTool(title: model.authorizing ? "取消" : "停止", symbol: "stop.fill",
                               active: true, size: 34) { model.stop() }
                } else if !model.configured {
                    Button { model.onOpenSettings?() } label: {
                        HStack(spacing: 5) {
                            StudioGlyph("slider.horizontal.3", 13)
                            Text("连接模型").font(.system(size: 12.5, weight: .semibold))
                        }.padding(.horizontal, 12).frame(height: 34)
                            .foregroundStyle(StudioPalette.signal).background(StudioPalette.selection, in: Capsule())
                    }.buttonStyle(StudioPress(radius: 17)).help("发送前先设置 AI 接口")
                } else {
                    Button { model.send() } label: {
                        StudioGlyph("arrow.up", 16.5, weight: .bold).frame(width: 34, height: 34)
                            .modifier(StudioActionSurface(shape: Circle(), active: model.canSend))
                    }.buttonStyle(StudioPress(radius: 17)).disabled(!model.canSend).help("发送")
                        .accessibilityLabel("发送")
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 6)
            .background(StudioPalette.well, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(composerHovered ? StudioPalette.signal : StudioPalette.line.opacity(0.65),
                                  lineWidth: composerHovered ? 1.5 : 0.7)
                    .allowsHitTesting(false)
            }
            Text("发送时，消息和必要上下文会发给所选模型，可能产生费用。")
                .font(.system(size: 11)).foregroundStyle(StudioPalette.tertiary)
                .lineLimit(2).padding(.horizontal, 7)
        }
    }

    private func attachFiles() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        picker.prompt = "添加到对话"
        let session = model.currentSession
        let protect = assistantModel?.onSystemInteraction
        protect?(true)
        picker.begin { response in
            defer { protect?(false) }
            guard response == .OK, session == model.currentSession else { return }
            model.addAttachments(picker.urls.map(AssistantAttachment.file))
            model.focus()
        }
    }
}
