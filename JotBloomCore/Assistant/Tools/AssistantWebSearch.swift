import Foundation

public enum AssistantSearchEngine: String, CaseIterable, Codable, Sendable {
    case bocha, tavily

    public var title: String { self == .bocha ? "博查" : "Tavily" }

    var endpoint: URL {
        switch self {
        case .bocha: return URL(string: "https://api.bochaai.com/v1/web-search")!
        case .tavily: return URL(string: "https://api.tavily.com/search")!
        }
    }
}

public struct AssistantSearchHit: Equatable, Sendable {
    public let title: String
    public let url: String
    public let snippet: String
}

enum SearchQueryValidator {
    static func validate(_ input: String) throws -> String {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 60, !query.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ExecutionError.invalid("请使用 1 到 60 字的单行搜索词。")
        }
        guard !SensitiveTextDetector.matches(query) else { throw ExecutionError.denied("搜索词含敏感凭据或号码，已阻止外发。") }
        return query
    }
}

struct SearchSetupRequired: LocalizedError {
    let message: String
    var dispatched = false
    var errorDescription: String? { message }
}

public struct AssistantWebSearch: Sendable {
    public let engine: AssistantSearchEngine
    let credentials: any CredentialStoring
    private let transport: any ConnectionTransport

    public init(engine: AssistantSearchEngine, credentials: any CredentialStoring,
                transport: any ConnectionTransport = URLSessionConnectionTransport(timeout: 15)) {
        self.engine = engine
        self.credentials = credentials
        self.transport = transport
    }

    public func search(_ input: String) async throws -> [AssistantSearchHit] {
        let query = try SearchQueryValidator.validate(input)
        let key: String?
        do { key = try await credentials.readWithoutInteraction(.main) }
        catch is CancellationError { throw CancellationError() }
        catch { throw SearchSetupRequired(message: "请在设置 → 助手 → 联网搜索中重新授权或保存\(engine.title)的搜索 Key。") }
        guard let key, !key.isEmpty, key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw SearchSetupRequired(message: "请在设置 → 助手 → 联网搜索中保存\(engine.title)的搜索 Key，随后继续此任务。")
        }
        var request = URLRequest(url: engine.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any]
        switch engine {
        case .bocha: body = ["query": query, "count": 8, "summary": false]
        case .tavily: body = ["query": query, "max_results": 8, "search_depth": "basic", "include_answer": false, "include_raw_content": false]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        try Task.checkCancellation()
        let (data,status) = try await transport.send(request)
        try check(status)
        guard let response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ExecutionError.unreadable("\(engine.title)返回了无法识别的搜索结果。")
        }
        let rows: [[String: Any]]?
        switch engine {
        case .bocha:
            if let code = response["code"], let status = Int(String(describing: code)), status != 200 {
                try check(status, businessCode: true)
            }
            let payload = response["data"] as? [String: Any] ?? response
            rows = (payload["webPages"] as? [String: Any])?["value"] as? [[String: Any]]
        case .tavily: rows = response["results"] as? [[String: Any]]
        }
        guard let rows else { throw ExecutionError.unreadable("\(engine.title)返回了无法识别的搜索结果。") }
        var seen = Set<String>()
        return Array(rows.compactMap { row -> AssistantSearchHit? in
            guard let url = row["url"] as? String, (try? SafeWebAddress.validate(url)) != nil,
                  seen.insert(url).inserted else { return nil }
            let title = row[engine == .bocha ? "name" : "title"] as? String ?? url
            let snippet = row[engine == .bocha ? "snippet" : "content"] as? String ?? ""
            return AssistantSearchHit(title: String(title.prefix(120)), url: url, snippet: String(snippet.prefix(360)))
        }.prefix(8))
    }

    private func check(_ status: Int, businessCode: Bool = false) throws {
        let detail = businessCode ? "服务代码 \(status)" : "HTTP \(status)"
        switch status {
        case 200..<300: return
        case 401, 403: throw SearchSetupRequired(message: "\(engine.title)拒绝了搜索请求（\(detail)）。请检查搜索 Key 和账户访问权限后继续。", dispatched: true)
        case 429, 432, 433: throw SearchSetupRequired(message: "\(engine.title)的频率或额度受限（\(detail)）。请稍后重试或检查搜索账户额度。", dispatched: true)
        default: throw ExecutionError.unreadable("\(engine.title)搜索失败（\(detail)）。")
        }
    }
}
