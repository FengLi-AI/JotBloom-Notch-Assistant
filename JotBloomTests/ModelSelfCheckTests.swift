import XCTest
@testable import JotBloomCore

private actor SelfCheckTransport: ConnectionTransport {
    var requests: [URLRequest] = []
    let replies: [String]
    let status: Int
    let truncated: Int?
    init(_ replies: [String], status: Int = 200, truncated: Int? = nil) {
        self.replies = replies; self.status = status; self.truncated = truncated
    }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let index = requests.count
        requests.append(request)
        let reply = index < replies.count ? replies[index] : "unexpected"
        let body: [String: Any] = ["choices": [["message": ["role": "assistant", "content": reply], "finish_reason": index == truncated ? "length" : "stop"]]]
        return (try JSONSerialization.data(withJSONObject: body), status)
    }
}

final class ModelSelfCheckTests: XCTestCase {
    private let config = ModelConfiguration(baseURL: "https://example.invalid/v1", model: "fixture")
    private var replies: [String] { [
        #"{"intent":"chat","confidence":"high"}"#,
        #"{"intent":"task","confidence":"high"}"#,
        #"{"intent":"note","confidence":"high","noteText":"用旧车票做书签"}"#,
        #"{"intent":"memory","confidence":"high","memoryKind":"preference","memoryText":"我喜欢用列表看摘要"}"#,
        #"{"intent":"task","confidence":"high"}"#,
        #"{"intent":"reminder","confidence":"high","action":"reschedule","reference":"previous"}"#,
        #"{"title":"整理日程","summary":"整理活动安排","deliverable":"日程.txt","requester":"用户","questions":[],"assumptions":[],"keywords":[],"doneCriteria":"生成日程文件","approach":[],"needsWork":true,"needsCodex":false,"needsNetwork":false}"#,
        #"{"tool":"write_result_file","args":{"name":"标记.txt","mode":"create","content":"青竹"}}"#,
        #"{"tool":"read_result_file","args":{"name":"标记.txt"}}"#,
        #"{"tool":"finish","args":{"status":"completed","summary":"文件已核对"}}"#
    ] }

    func testTenFixedRequestsUseSelectedModelAndProduceDetailedGrade() async throws {
        let transport = SelfCheckTransport(replies)
        let report = try await ModelSelfCheck(transport: transport).run(configuration: config, key: "fixture-secret")
        XCTAssertEqual(report.rating, .suitable)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.correctIntents, 6)
        XCTAssertEqual(report.validResponses, 10)
        XCTAssertTrue(report.usablePlan)
        XCTAssertEqual(report.correctActions, 3)
        XCTAssertGreaterThan(report.estimatedTokens, 0)
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 10)
        for request in requests {
            XCTAssertEqual(request.url?.absoluteString, "https://example.invalid/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-secret")
            let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["model"] as? String, "fixture")
            XCTAssertNil(body["tools"])
            let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
            XCTAssertEqual(messages.map { $0["role"] }, ["system","user"])
            XCTAssertFalse(try XCTUnwrap(String(data: XCTUnwrap(request.httpBody), encoding: .utf8)).contains("fixture-secret"))
        }
    }

    func testMalformedChatMissingReminderActionAndWrongToolCannotEarnFullCredit() async throws {
        var samples = replies
        samples[0] = "not JSON"
        samples[5] = #"{"intent":"reminder","confidence":"high"}"#
        samples[8] = #"{"tool":"list_result_files","args":{}}"#
        let result = try await ModelSelfCheck(transport: SelfCheckTransport(samples)).run(configuration: config, key: "fixture")
        XCTAssertEqual(result.correctIntents, 4)
        XCTAssertEqual(result.correctActions, 2)
        XCTAssertEqual(result.validResponses, 8)
        XCTAssertEqual(result.rating, .usable)
        samples[7] = #"{"tool":"write_result_file","args":{}}"#
        let low = try await ModelSelfCheck(transport: SelfCheckTransport(samples)).run(configuration: config, key: "fixture")
        XCTAssertEqual(low.validResponses, 7)
        XCTAssertEqual(low.rating, .unsuitable)
        XCTAssertTrue(low.failures.contains { $0.contains("动作格式有误") })
    }

    func testSlowModelKeepsRatingAndIntentAccuracyHasIndependentThreshold() async throws {
        var samples = replies
        samples[2] = #"{"intent":"chat","confidence":"high"}"#
        var report = try await ModelSelfCheck(transport: SelfCheckTransport(samples)).run(configuration: config, key: "fixture")
        XCTAssertEqual(report.correctIntents, 5)
        report.averageSeconds = 2.4
        XCTAssertEqual(report.rating, .suitable)
        XCTAssertFalse(report.summary.contains("偏慢"))
        report.averageSeconds = 8.1
        XCTAssertEqual(report.rating, .suitable)
        XCTAssertTrue(report.summary.contains("偏慢"))
        samples[1] = samples[0]
        samples[4] = samples[0]
        let low = try await ModelSelfCheck(transport: SelfCheckTransport(samples)).run(configuration: config, key: "fixture")
        XCTAssertEqual(low.correctIntents, 3)
        XCTAssertEqual(low.validResponses, 10)
        XCTAssertEqual(low.rating, .unsuitable)
    }

    func testOneTruncationIsScoredAsAFailedSampleWithoutAbortingTheCheck() async throws {
        let transport = SelfCheckTransport(replies, truncated: 0)
        let result = try await ModelSelfCheck(transport: transport).run(configuration: config, key: "fixture")
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 10)
        XCTAssertEqual(result.validResponses, 9)
        XCTAssertEqual(result.correctIntents, 5)
        XCTAssertEqual(result.correctActions, 3)
        XCTAssertEqual(result.failures, ["解释概念 · 达到输出上限"])
    }

    func testConnectionErrorAbortsWithoutVerdictAndCancelStopsBeforeNextRequest() async throws {
        let denied = SelfCheckTransport([], status: 401)
        do { _ = try await ModelSelfCheck(transport: denied).run(configuration: config, key: "fixture"); XCTFail() }
        catch { XCTAssertEqual(error as? SettingsError, .http(401)) }
        let rejected = await denied.requests.count
        XCTAssertEqual(rejected, 1)
        let cancel = SelfCheckTransport(replies)
        let check = Task {
            try await ModelSelfCheck(transport: cancel).run(configuration: config, key: "fixture") { index, _ in
                if index == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await check.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        let sent = await cancel.requests.count
        XCTAssertEqual(sent, 1)
    }
}
