import AppIntents
import JotBloomCore

/// Shortcuts presents a fixed menu. An automation can only report an event
/// the user has also enabled in this installation of the app.
enum ShortcutSignal: String, AppEnum {
    case mail, claude, claudeInput = "claude-input", gemini, cursor, comfy, runninghub, failed
    case review, build, figma, feishu

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "动态类型"
    static var caseDisplayRepresentations: [ShortcutSignal: DisplayRepresentation] = [
        .mail: "收到关注的来信", .claude: "Claude Code 有新回复", .claudeInput: "Claude Code 等你输入",
        .gemini: "Gemini CLI 有新回复", .cursor: "Cursor 有新回复", .comfy: "ComfyUI 已生成作品",
        .runninghub: "RunningHub 已生成作品", .failed: "作品生成失败", .review: "GitHub 评审请求",
        .build: "GitHub 构建失败", .figma: "Figma 设计稿有新评论", .feishu: "飞书文档有新回复"
    ]
}

struct NotifyBloomIntent: AppIntent {
    static var title: LocalizedStringResource = "在萌生提示一次"
    static var description = IntentDescription("把选定事件送到萌生。请先在萌生设置中打开这项联动。")
    static var openAppWhenRun = false
    @Parameter(title: "动态") var signal: ShortcutSignal
    static var parameterSummary: some ParameterSummary { Summary("在萌生提示 \(\.$signal)") }

    @MainActor func perform() async throws -> some IntentResult {
        if let event = ActivityRelay(rawValue: signal.rawValue) { StudioConnections.shared.receive(event) }
        return .result()
    }
}
