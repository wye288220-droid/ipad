import XCTest
@testable import ExamPad

private final class V15MockHTTPTransport: HTTPTransport {
    var handler: ((URLRequest) throws -> (Data, HTTPURLResponse))?
    private(set) var capturedRequests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        capturedRequests.append(request)
        if let handler {
            return try handler(request)
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("{\"ok\":true}".utf8), resp)
    }
}

private final class V15MockKeyStore: APIKeyStore {
    var apiKeys: [AIAPIProvider: String] = [:]
    var gatewayToken: String?

    func saveKey(_ key: String, for provider: AIAPIProvider) throws { apiKeys[provider] = key }
    func loadKey(for provider: AIAPIProvider) -> String? { apiKeys[provider] }
    func deleteKey(for provider: AIAPIProvider) throws { apiKeys.removeValue(forKey: provider) }
    func hasKey(for provider: AIAPIProvider) -> Bool { !(apiKeys[provider]?.isEmpty ?? true) }

    func saveGatewayToken(_ token: String) throws { gatewayToken = token }
    func loadGatewayToken() -> String? { gatewayToken }
    func deleteGatewayToken() throws { gatewayToken = nil }
    func hasGatewayToken() -> Bool { !(gatewayToken?.isEmpty ?? true) }
}

final class V15ConnectivityTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
    }

    private func makeTempDir(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exampad_v15_\(name)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    func testDeepLinkRouterAllRoutesAndInvalidScheme() throws {
        XCTAssertEqual(DeepLinkRouter.parse(URL(string: "exampad://continue")!), .continueLast)
        XCTAssertEqual(DeepLinkRouter.parse(URL(string: "EXAMPAD://TODAY")!), .todayTask)
        XCTAssertEqual(DeepLinkRouter.parse(URL(string: "exampad://dashboard")!), .dashboard)
        XCTAssertEqual(DeepLinkRouter.parse(URL(string: "exampad://models")!), .models)
        XCTAssertEqual(
            DeepLinkRouter.parse(URL(string: "exampad://open?paper=abc123&question=q004&chat=1")!),
            .openPaper(paperHash: "abc123", questionId: "q004", openChat: true)
        )
        XCTAssertEqual(
            DeepLinkRouter.parse(URL(string: "exampad://open?paper=xyz&chat=0")!),
            .openPaper(paperHash: "xyz", questionId: nil, openChat: false)
        )

        XCTAssertNil(DeepLinkRouter.parse(URL(string: "https://example.com/continue")!))
        XCTAssertNil(DeepLinkRouter.parse(URL(string: "exampad://unknown_action")!))

        let rebuilt = DeepLinkRouter.buildURL(for: .openPaper(paperHash: "hash1", questionId: "q002", openChat: true))
        XCTAssertEqual(
            DeepLinkRouter.parse(rebuilt),
            .openPaper(paperHash: "hash1", questionId: "q002", openChat: true)
        )
    }

    @MainActor
    func testDeepLinkStateDispatchAndConsume() {
        let suiteName = "exampad.v15.deeplink.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = DeepLinkState(defaults: defaults)
        XCTAssertTrue(state.handleIncomingURL(URL(string: "exampad://today")!))
        XCTAssertEqual(state.consumePendingRoute(), .todayTask)
        XCTAssertNil(state.consumePendingRoute())
        XCTAssertFalse(state.handleIncomingURL(URL(string: "http://evil.invalid/today")!))
    }

    @MainActor
    func testHubSyncServiceSnapshotSanitizationBearerHeaderAndRedaction() async throws {
        let libDir = makeTempDir("lib")
        let memDir = makeTempDir("mem")
        let library = PaperLibrary(baseDirectory: libDir)
        let memoryStore = LearningMemoryStore(directoryURL: memDir)

        let pdfData = MockExamPDFGenerator.generateMockPaperData(title: "v15_sync_demo.pdf")
        let imported = try library.importPaper(pdfData: pdfData, title: "v15_sync_demo.pdf", pageCount: 3)

        let nowMs: Int64 = 1_765_000_000_000
        let snap = SessionSnapshot(
            session: SessionMeta(
                sessionId: "s_v15_test",
                mode: .strictExam,
                answerInputMode: "handwriting_ai",
                startTs: nowMs - 300_000,
                endTs: nowMs,
                timeLimitMs: 7_200_000,
                paperHash: imported.record.paperHash,
                paperTitle: imported.record.paperTitle,
                layoutMap: [],
                strokeStyles: [:]
            ),
            questionIds: ["q001", "q002"],
            events: [
                ExamEvent(eventId: "e1", ts: nowMs - 300_000, activeQuestionId: "q001", payload: .sessionStart(mode: .strictExam, timeLimitMs: 7_200_000)),
                ExamEvent(eventId: "e2", ts: nowMs, activeQuestionId: "q001", payload: .sessionEnd(reason: .manual))
            ],
            flushedAtTs: nowMs,
            updatedAt: nowMs
        )
        try library.saveSessionSnapshot(snap)
        try memoryStore.addLedgerEntry(MistakeLedgerEntry(
            paperHash: imported.record.paperHash,
            paperTitle: imported.record.paperTitle,
            questionLabel: "第 1 题",
            moduleTag: "资料分析",
            errorTags: ["方向看反"],
            durationSec: 45,
            pauseCount: 1,
            eraseCount: 2,
            summary: "年份对比写反",
            takeaway: "先写年份箭头再算比重差"
        ))

        let keyStore = V15MockKeyStore()
        keyStore.gatewayToken = "hub_secret_bearer_token_7788"
        keyStore.apiKeys[.openAICompatible] = "sk-should-never-leak-to-snapshot"

        let transport = V15MockHTTPTransport()
        let suiteName = "exampad.v15.hub.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = HubSyncService(transport: transport, keyStore: keyStore, defaults: defaults)
        var cfg = AIReviewConfig.defaultConfig()
        cfg.gatewayURL = "http://127.0.0.1:8788/"

        let result = await service.syncNow(
            library: library,
            memoryStore: memoryStore,
            config: cfg,
            latestQuestionId: "q001"
        )
        if case .failure(let err) = result {
            XCTFail("Expected sync success, got \(err)")
        }

        XCTAssertEqual(transport.capturedRequests.count, 1)
        let req = try XCTUnwrap(transport.capturedRequests.first)
        XCTAssertEqual(req.url?.absoluteString, "http://127.0.0.1:8788/api/v1/sync")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer hub_secret_bearer_token_7788")

        let bodyData = try XCTUnwrap(req.httpBody)
        let bodyString = String(decoding: bodyData, as: UTF8.self)
        XCTAssertFalse(bodyString.contains("hub_secret_bearer_token_7788"), "Sync snapshot must not leak gateway token")
        XCTAssertFalse(bodyString.contains("sk-should-never-leak-to-snapshot"), "Sync snapshot must not leak API key")

        let decoded = try JSONDecoder().decode(StudySyncSnapshot.self, from: bodyData)
        XCTAssertEqual(decoded.dailyHeatmap28d.count, 28)
        XCTAssertEqual(decoded.mistakes.count, 1)
        XCTAssertEqual(decoded.launchUrls["continue"], "exampad://continue")
        XCTAssertEqual(decoded.launchUrls["today"], "exampad://today")

        // Validate HTTP error secret redaction
        transport.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data("Unauthorized token hub_secret_bearer_token_7788".utf8), resp)
        }
        let failResult = await service.syncNow(library: library, memoryStore: memoryStore, config: cfg)
        if case .failure(let err) = failResult {
            XCTAssertFalse(err.localizedDescription.contains("hub_secret_bearer_token_7788"))
            XCTAssertTrue(err.localizedDescription.contains("***"))
        } else {
            XCTFail("Expected 401 failure")
        }
    }

    func testThinkingPathPromptIncludesUserPathDigestMemoryAndCriteria() {
        let prompt = ExamAnalyticsEngine.buildThinkingPathPrompt(
            userPath: "我先找基期数据看反了年份，后来停笔重算了一次",
            digest: "有效笔迹 4 笔 · 擦除 2 笔 · 热区 1 处",
            questionLabel: "第 3 题（两期比重差）",
            memoryContext: "历史规律：先在年份下标 24 -> 25 箭头"
        )
        XCTAssertTrue(prompt.contains("我先找基期数据看反了年份"))
        XCTAssertTrue(prompt.contains("有效笔迹 4 笔"))
        XCTAssertTrue(prompt.contains("第 3 题（两期比重差）"))
        XCTAssertTrue(prompt.contains("历史规律：先在年份下标 24 -> 25 箭头"))
        XCTAssertTrue(prompt.contains("思路与实际笔迹偏差对照"))
        XCTAssertTrue(prompt.contains("最短正确解题路径"))
        XCTAssertTrue(prompt.contains("一句话避坑规则"))
    }
}
