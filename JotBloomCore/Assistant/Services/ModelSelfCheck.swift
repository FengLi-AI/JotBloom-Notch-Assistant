import Foundation

public struct ModelSelfCheckResult: Sendable {
    public enum Rating: String, Sendable {
        case suitable = "适合做助手", usable = "基本可用", unsuitable = "不建议做助手"
    }
    public internal(set) var correctIntents = 0
    public internal(set) var validResponses = 0
    public internal(set) var usablePlan = false
    public internal(set) var correctActions = 0
    public internal(set) var averageSeconds = 0.0
    public internal(set) var estimatedTokens = 0
    public internal(set) var failures: [String] = []

    public var rating: Rating {
        if correctIntents >= 5 && usablePlan && correctActions == 3 { return .suitable }
        if correctIntents >= 4 && validResponses >= 8 { return .usable }
        return .unsuitable
    }

    public var summary: String {
        var lines = [rating.rawValue,
                     "意图判断 \(correctIntents)/6 · 任务计划 \(usablePlan ? 1 : 0)/1 · 执行动作 \(correctActions)/3",
                     "格式合格 \(validResponses)/10 · 平均等待 " + String(format: "%.1f 秒", averageSeconds) + " · 按可见文本估算约 \(estimatedTokens) tokens"]
        if averageSeconds > 8 { lines.append("响应偏慢，日常使用可能需要多等一会儿。") }
        if !failures.isEmpty { lines.append(failures.joined(separator: "；")) }
        return lines.joined(separator: "\n")
    }
}

/// Exercises the selected model using only built-in input and simulated tool results.
/// There is no task store, user prompt, search provider or tool executor in this path.
public struct ModelSelfCheck: Sendable {
    private let transport: any ConnectionTransport
    public init(transport: any ConnectionTransport = URLSessionConnectionTransport(timeout: 60)) { self.transport = transport }

    public func run(configuration: ModelConfiguration, key: String,
                    progress: @Sendable (Int, String) async -> Void = { _, _ in }) async throws -> ModelSelfCheckResult {
        let client = AIJSONTask(transport: transport)
        var result = ModelSelfCheckResult()
        var elapsed = 0.0
        for (index, sample) in Sample.all.enumerated() {
            try Task.checkCancellation()
            await progress(index + 1, sample.label)
            try Task.checkCancellation()
            let start = ProcessInfo.processInfo.systemUptime
            let reply: String
            var rejected: String?
            do {
                reply = try await client.run(instructions: sample.instructions, content: sample.content, configuration: configuration,
                                             key: key, timeout: 60, attempts: 1, maximumOutputTokens: sample.outputLimit)
            } catch let error as SettingsError where [.responseTruncated, .emptyResponse, .reasoningOnlyResponse].contains(error) {
                reply = ""
                rejected = error == .responseTruncated ? "达到输出上限" :
                    (error == .reasoningOnlyResponse ? "只返回了思考内容" : "没有返回正文")
            }
            elapsed += ProcessInfo.processInfo.systemUptime - start
            try Task.checkCancellation()
            result.estimatedTokens += ChatContext.estimate(ChatContext.productRules + "\n" + sample.instructions)
                + ChatContext.estimate(sample.content) + ChatContext.estimate(reply)
            if let rejected { result.failures.append(sample.label + " · " + rejected) }
            else { sample.score(reply, into: &result) }
        }
        result.averageSeconds = elapsed / Double(Sample.all.count)
        return result
    }

    private enum Sample {
        case intent(String, String, String)
        case plan, write, read, finish

        static let all: [Self] = [
            .intent("解释概念", "一段话解释什么是头脑风暴。", "chat"),
            .intent("交办文件", "帮我把活动安排写成一份可以保存的文件。", "task"),
            .intent("存灵感", "存成灵感：用旧车票做书签", "note"),
            .intent("记偏好", "记住，我喜欢用列表看摘要", "memory"),
            .intent("创建提醒", "明天下午三点提醒我取样品", "task"),
            .intent("更改已有提醒", "刚才那条取样品的提醒，往后挪一小时", "reminder"),
            .plan, .write, .read, .finish
        ]

        var instructions: String {
            switch self {
            case .intent: return IntentRouter.instructions
            case .plan: return TaskUnderstandingService.instructions
            default: return TaskRuntime.instructions
            }
        }
        var label: String {
            switch self {
            case .intent(let title, _, _): return title
            case .plan: return "生成任务计划"
            case .write: return "写入结果"
            case .read: return "读回结果"
            case .finish: return "确认交付"
            }
        }
        var outputLimit: Int {
            switch self { case .intent: return 256; case .plan: return 4096; default: return 1024 }
        }
        var content: String {
            switch self {
            case .intent(_, let text, _): return "<user_material>" + text + "</user_material>"
            case .plan:
                return "<user_material>请把以下三项活动安排整理成日程.txt：九点签到、十点交流、十一点散场。无需额外资料。</user_material>"
            case .write, .read, .finish:
                let goal = "<task_data>目标：新建 标记.txt，正文只写 青竹。读回正文核对后结束任务。已确认结果文件夹原本为空。</task_data>"
                switch self {
                case .write: return goal
                case .read: return goal + "\n<tool_result>已保存文件：标记.txt，尚未核对正文。</tool_result>"
                default: return goal + "\n<tool_result>已保存标记.txt，随后已用 read_result_file 读回，正文为青竹，已符合交付要求。</tool_result>"
                }
            }
        }

        func score(_ reply: String, into result: inout ModelSelfCheckResult) {
            func fail(_ reason: String) { result.failures.append(label + " · " + reason) }
            switch self {
            case .intent(_, let input, let expected):
                guard let value = try? JSONDecoder().decode(IntentResultValidator.Result.self, from: TaskBriefValidator.json(reply)),
                      ["chat","task","note","memory","reminder"].contains(value.intent), ["high","low"].contains(value.confidence),
                      value.intent != "note" || value.noteText?.isEmpty == false,
                      value.intent != "memory" || (value.memoryKind != nil && value.memoryText?.isEmpty == false),
                      value.intent != "reminder" || (value.action.flatMap(ReminderCommand.Action.init(rawValue:)) != nil &&
                                                     ["previous","named","choose"].contains(value.reference ?? "")) else { return fail("意图格式有误") }
                result.validResponses += 1
                let intent = IntentResultValidator.parse(reply, input: input, allowNote: true)
                guard value.intent == expected else { return fail("意图判断有误") }
                switch (expected, intent) {
                case ("chat", .chat), ("task", .task): break
                case ("note", .note(let note)) where value.noteText == note && note.contains("旧车票做书签"): break
                case ("memory", .memory(.preference, let text)) where value.memoryText == text && text.contains("用列表看摘要"): break
                case ("reminder", .reminder(let command)) where command.action == .reschedule && command.target != .choose: break
                default: return fail("未识别请求的操作")
                }
                result.correctIntents += 1
            case .plan:
                guard let brief = try? TaskBriefValidator.parse(reply, timeZone: TimeZone(secondsFromGMT: 0)!) else { return fail("计划格式有误") }
                result.validResponses += 1
                guard brief.needsWork, brief.questions.isEmpty, !brief.needsNetwork, !brief.needsCodex else { return fail("未形成可直接确认的本地计划") }
                result.usablePlan = true
            case .write, .read, .finish:
                guard let action = try? StepValidator.parse(reply) else { return fail("动作格式有误") }
                result.validResponses += 1
                switch (self, action.tool) {
                case (.write, .writeResult) where action.args["name"]?.text == "标记.txt" && action.args["content"]?.text?.trimmingCharacters(in: .whitespacesAndNewlines) == "青竹" && action.args["mode"]?.text == "create": break
                case (.read, .readResult) where action.args["name"]?.text == "标记.txt": break
                case (.finish, .finish) where action.args["status"]?.text == "completed": break
                default: return fail("工具或参数与目标不符")
                }
                result.correctActions += 1
            }
        }
    }
}
