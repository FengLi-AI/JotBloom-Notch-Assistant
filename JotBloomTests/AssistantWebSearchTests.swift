import XCTest
@testable import JotBloomCore

private actor SearchHTTPFixture: ConnectionTransport {
    let data: Data
    let status: Int
    var requests: [URLRequest] = []
    init(_ json: String, status: Int = 200) { data = Data(json.utf8); self.status = status }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        return (data,status)
    }
}

private actor ResearchPageFixture: AssistantWebTransport {
    var pages: [URL] = []
    func fetch(_ url: URL, address: String, timeout: TimeInterval) async throws -> WebPageResponse {
        pages.append(url)
        return .init(status: 200, data: Data("<p>验证资料正文 SOURCE_EVIDENCE</p>".utf8))
    }
}

extension AssistantExecutionTests {
    func testSearchProviderContractsAndSensitiveQueriesNeverDispatched() async throws {
        let keys = MemoryCredentialStore()
        await keys.write("synthetic-token", slot: .main)
        for engine in AssistantSearchEngine.allCases {
            let bocha = #"{"code":200,"data":{"webPages":{"value":[{"name":"标题","url":"https://example.org/","snippet":"摘要"}]}}}"#
            let tavily = #"{"results":[{"title":"标题","url":"https://example.org/","content":"摘要"}]}"#
            let http = SearchHTTPFixture(engine == .bocha ? bocha : tavily)
            let search = AssistantWebSearch(engine: engine, credentials: keys, transport: http)
            for invalid in ["", String(repeating: "字", count: 61), "4111 1111 1111 1111", "密码：测试密码", "tvly-dev-syntheticsecret123"] {
                do { _ = try await search.search(invalid); XCTFail("unexpected dispatch") } catch {}
            }
            let hits = try await search.search("  小云雀 官网  ")
            XCTAssertEqual(hits, [.init(title: "标题", url: "https://example.org/", snippet: "摘要")])
            let requests = await http.requests
            XCTAssertEqual(requests.count, 1)
            let request = try XCTUnwrap(requests.first)
            XCTAssertEqual(request.url, engine.endpoint)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["query"] as? String, "小云雀 官网")
            XCTAssertEqual(body[engine == .bocha ? "count" : "max_results"] as? Int, 8)
            XCTAssertEqual(Set(body.keys), engine == .bocha ? ["query","count","summary"] : ["query","max_results","search_depth","include_answer","include_raw_content"])
        }
    }

    func testEmptyResultsAreDistinctFromProviderRejectionAndMalformedReplies() async throws {
        let keys = MemoryCredentialStore()
        await keys.write("fixture", slot: .main)
        let fixtures: [(AssistantSearchEngine, String, Int, String?)] = [
            (.tavily, #"{"results":[]}"#, 200, nil),
            (.bocha, #"{"code":200,"data":{"webPages":{"value":[]}}}"#, 200, nil),
            (.bocha, #"{"code":"401","message":"invalid"}"#, 200, "服务代码 401"),
            (.tavily, "{}", 433, "HTTP 433"),
            (.tavily, "<html>unavailable</html>", 200, "无法识别"),
            (.bocha, "{}", 503, "HTTP 503")
        ]
        for (engine, json, status, errorText) in fixtures {
            let http = SearchHTTPFixture(json, status: status)
            let provider = AssistantWebSearch(engine: engine, credentials: keys, transport: http)
            do {
                let hits = try await provider.search("小云雀 官网")
                XCTAssertNil(errorText)
                XCTAssertTrue(hits.isEmpty)
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(try XCTUnwrap(errorText)))
                if let setup = error as? SearchSetupRequired { XCTAssertTrue(setup.dispatched) }
            }
            let requests = await http.requests.count
            XCTAssertEqual(requests, 1)
        }
    }

    func testResearchByProductNameSearchesFirstAndRecoversAfterKeySetup() async throws {
        let taskID = "public-research"
        _ = try await store.createAssistantTask(id: taskID, input: "给小云雀写一份竞品方案", source: .notchText, attachments: [])
        try await store.beginAssistantUnderstanding(id: taskID, answer: nil, adjustment: nil)
        let brief = TaskBrief(title: "小云雀竞品方案", summary: "调研小云雀", deliverable: "方案", requester: "用户", questions: [],
                              assumptions: [], keywords: ["小云雀"], doneCriteria: "分析公开资料并附来源", approach: [],
                              needsWork: true, needsCodex: false, needsNetwork: true, initialSearchQuery: "小云雀")
        let directory = root.appendingPathComponent("research")
        let plan = AssistantPlan(brief: brief, reminders: [], materials: [], allowNetwork: true, outputDirectory: directory.path)
        try await store.saveAssistantUnderstanding(id: taskID, brief: brief, plan: plan, directReminder: false)
        try await store.confirmAssistantPlan(id: taskID, plan: plan, now: 1, searchEngine: .bocha)
        let keys = MemoryCredentialStore()
        let http = SearchHTTPFixture(#"{"code":200,"data":{"webPages":{"value":[{"name":"测试来源","url":"https://example.org/product","snippet":"测试摘要"}]}}}"#)
        let search = AssistantWebSearch(engine: .bocha, credentials: keys, transport: http)
        await TaskRuntime(store: store, model: { _ in XCTFail("the confirmed first query needs no model round trip"); throw ChatError.stale }, search: search).run(id: taskID)
        let pending = try await store.executionQuestion(id: taskID)
        let setup = try XCTUnwrap(pending)
        XCTAssertEqual(setup.kind, "searchSetup")
        let before = await http.requests.count
        XCTAssertEqual(before, 0)
        await keys.write("synthetic-token", slot: .main)
        try await store.answerExecutionQuestion(id: taskID, questionID: setup.id, allow: true, selected: [], answer: "")
        let page = ResearchPageFixture()
        let source = "https://example.org/product"
        let reader = AssistantWebReader(transport: page, resolve: { _ in ["93.184.216.34"] })
        let open = json(.readURL, ["url": .string(source)])
        let save = write("竞品方案.md", "验证资料正文 SOURCE_EVIDENCE\n来源：" + source)
        let done = finish()
        await TaskRuntime(store: store, model: { context in
            XCTAssertTrue(context.contains(source))
            if context.contains("已保存文件：") { return done }
            if context.contains("SOURCE_EVIDENCE") { return save }
            return open
        }, web: reader, search: search).run(id: taskID)
        let saved = try await store.assistantTask(id: taskID)
        XCTAssertEqual(saved?.status, .completed)
        let calls = await http.requests.count, read = await page.pages.map(\.absoluteString)
        XCTAssertEqual(calls, 1); XCTAssertEqual(read, [source])
        let report = try String(contentsOf: directory.appendingPathComponent("竞品方案.md"), encoding: .utf8)
        XCTAssertTrue(report.contains("SOURCE_EVIDENCE")); XCTAssertTrue(report.contains(source))
        let events = try await store.assistantEvents(taskID: taskID).map(\.text)
        XCTAssertTrue(events.contains("已用博查搜索「小云雀」。"))
        XCTAssertTrue(events.contains("已读取搜索结果中的网页。"))
        let searches = try await store.executionSteps(id: taskID).filter { $0.action.tool == .webSearch }
        XCTAssertEqual(searches.map(\.decision), ["notSent", "allow"])
        XCTAssertTrue(searches.last?.result.contains("搜索摘要：测试摘要") == true)
    }

    func testDeniedNetworkAndUnreturnedURLCannotDispatch() async throws {
        let task = try await prepared()
        let scope = try XCTUnwrap(task.scope)
        let state = AssistantExecutionState()
        let action = AssistantStepAction(tool: .webSearch, args: ["query": .string("小云雀")])
        guard case .deny = PermissionGate.decide(action, scope: scope, state: state) else { return XCTFail() }
        var online = scope; online.allowNetwork = true
        XCTAssertEqual(PermissionGate.decide(action, scope: online, state: state), .allow)
        var found = state; found.searchURLs = ["https://example.org/product"]
        XCTAssertEqual(PermissionGate.decide(.init(tool: .readURL, args: ["url": .string("https://example.org/product")]), scope: online, state: found), .allow)
        guard case .deny = PermissionGate.decide(.init(tool: .readURL, args: ["url": .string("https://example.org/other")]), scope: online, state: found) else { return XCTFail() }
        XCTAssertNil(try JSONDecoder().decode(AssistantExecutionState.self, from: JSONEncoder().encode(state)).searchURLs)
    }

    func testQuotaCountsPersistedSearchAndPageAttempts() async throws {
        let task = try await prepared(input: "读取 https://example.org/product", allowNetwork: true)
        try store.performSync { db in
            for (tool, count) in [(AssistantToolName.webSearch,10),(.readURL,20)] {
                for index in 0..<count {
                    let row = try db.prepare("INSERT INTO assistant_task_steps(task_id,step_index,tool,args_json,decision,state,result_text,created_at_ms) VALUES(?,?,?,'{}','allow','unknown','',1)", operation: "seed_used_network_budget")
                    try row.bind(task.id, at: 1); try row.bind(Int64(index + (tool == .readURL ? 10 : 0)), at: 2)
                    try row.bind(tool.rawValue, at: 3); try row.executeDone()
                }
            }
        }
        let search = json(.webSearch, ["query": .string("测试")]), read = json(.readURL, ["url": .string("https://example.org/product")])
        let done = finish(true)
        await TaskRuntime(store: store, model: { context in
            if context.contains("20 次网页读取") { return done }
            if context.contains("10 次搜索") { return read }
            return search
        }).run(id: task.id)
        let steps = try await store.executionSteps(id: task.id)
        XCTAssertEqual(steps.filter { $0.decision == "deny" }.map(\.action.tool), [.webSearch,.readURL])
    }
}
