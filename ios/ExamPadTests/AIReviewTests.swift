import XCTest
import UIKit
@testable import ExamPad

private final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    var handler: ((URLRequest) throws -> (Data, HTTPURLResponse))?
    private(set) var lastRequest: URLRequest?

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lastRequest = request
        guard let handler else {
            throw URLError(.badServerResponse)
        }
        return try handler(request)
    }
}

private final class InMemoryAPIKeyStore: APIKeyStore, @unchecked Sendable {
    private var storage: [AIAPIProvider: String] = [:]
    private var gatewayToken: String?

    func saveKey(_ key: String, for provider: AIAPIProvider) throws {
        storage[provider] = key
    }

    func loadKey(for provider: AIAPIProvider) -> String? {
        storage[provider]
    }

    func deleteKey(for provider: AIAPIProvider) throws {
        storage.removeValue(forKey: provider)
    }

    func hasKey(for provider: AIAPIProvider) -> Bool {
        !(storage[provider] ?? "").isEmpty
    }

    func saveGatewayToken(_ token: String) throws {
        gatewayToken = token
    }

    func loadGatewayToken() -> String? {
        gatewayToken
    }

    func deleteGatewayToken() throws {
        gatewayToken = nil
    }

    func hasGatewayToken() -> Bool {
        !(gatewayToken ?? "").isEmpty
    }
}

final class AIReviewTests: XCTestCase {
    private func makeClock(wallStart: Int64 = 1_770_000_000_000, monoStart: Int64 = 10_000) -> (
        wall: () -> Int64,
        mono: () -> Int64,
        advance: (Int64) -> Void
    ) {
        var w = wallStart
        var m = monoStart
        return (
            wall: { w },
            mono: { m },
            advance: { d in
                w += d
                m += d
            }
        )
    }

    // 1. 端侧行为分析引擎：多段耗时（排除 rollback）、长停笔、反复擦除热区聚类与答案改选
    @MainActor
    func testAnalyticsEngineMultiSegmentPausesHotspotsAndRevisions() throws {
        let clock = makeClock()
        let store = SessionStore(
            mode: .strictExam,
            layoutMap: [
                LayoutBlock(blockId: "b_001", source: "pdf_page", pageIndex: 1, canvasRect: [600, 40, 794, 1123], role: "question")
            ],
            questionIds: ["q001", "q002"],
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )

        _ = store.start() // t = 0
        clock.advance(10_000) // +10s on q001
        let st1 = store.addStroke(
            samples: [
                StrokeSample(ts: clock.wall(), x: 660, y: 200),
                StrokeSample(ts: clock.wall() + 20, x: 700, y: 220)
            ],
            style: PenSlot.fine.defaultStyle()
        )
        XCTAssertTrue(st1.isOK)

        // 先写一个将要被擦掉的两笔（同区域反复擦除热区）
        clock.advance(2_000)
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 740, y: 260), StrokeSample(ts: clock.wall() + 15, x: 765, y: 270)],
            style: PenSlot.bold.defaultStyle(boldColorHex: "#dc2626")
        )
        _ = store.eraseAtRect([735, 255, 770, 275])

        clock.advance(3_000)
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 745, y: 268), StrokeSample(ts: clock.wall() + 15, x: 775, y: 280)],
            style: PenSlot.fine.defaultStyle()
        )
        _ = store.eraseAtRect([740, 260, 780, 285])

        // 切至 q002（正常切换，累计 q001 第一段 15s）
        _ = store.switchToQuestion("q002", isRollback: false)
        clock.advance(5_000)
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 680, y: 400), StrokeSample(ts: clock.wall() + 10, x: 710, y: 410)],
            style: PenSlot.fine.defaultStyle()
        )

        // 触发回退标记（isRollback = true，不切分耗时归属）
        _ = store.switchToQuestion("q002", isRollback: true)

        // 停笔 35 秒（超过 30s 阈值），再落一笔 -> 记为长停笔卡点
        clock.advance(35_000)
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 720, y: 420), StrokeSample(ts: clock.wall() + 10, x: 750, y: 430)],
            style: PenSlot.fine.defaultStyle()
        )

        // 再画一笔后立即 undo（验证 undoCount 与 isUndone 排除）
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall() + 200, x: 800, y: 500)],
            style: PenSlot.fine.defaultStyle()
        )
        XCTAssertTrue(store.undo().isOK)

        // 回头重看 q001 并改选答案 A -> B（累计 q001 第二段 8s -> 共 23s，2 段）
        _ = store.switchToQuestion("q001", isRollback: false)
        _ = store.selectAnswer(.A)
        clock.advance(8_000)
        _ = store.selectAnswer(.B)
        _ = store.end(reason: .manual)

        let full = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: "模拟联考卷.pdf",
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            scope: .fullSession,
            pauseThresholdSec: 30
        )

        XCTAssertEqual(full.totalDurationMs, 63_000)
        XCTAssertEqual(full.questionDurations["q001"], 23_000)
        XCTAssertEqual(full.questionDurations["q002"], 40_000)
        XCTAssertEqual(full.questionDurationList.first(where: { $0.questionId == "q001" })?.segmentCount, 2)
        XCTAssertEqual(full.questionDurationList.first(where: { $0.questionId == "q002" })?.segmentCount, 1)
        XCTAssertEqual(full.activeStrokeCount, 3)
        XCTAssertEqual(full.erasedStrokeCount, 2)
        XCTAssertEqual(full.undoCount, 1)
        XCTAssertEqual(full.longPauses.count, 1)
        XCTAssertEqual(full.longPauses.first?.questionId, "q002")
        XCTAssertEqual(full.eraseHotspots.count, 1)
        XCTAssertEqual(full.eraseHotspots.first?.count, 2)
        XCTAssertEqual(full.answerRevisions.count, 2)
        XCTAssertEqual(full.finalAnswers["q001"], .B)
        XCTAssertTrue(full.prompt.contains("核心题型"))
        XCTAssertTrue(full.prompt.contains("母题特征与通用解法"))
        XCTAssertTrue(full.prompt.contains("思路与笔迹共性误区"))
        XCTAssertTrue(full.prompt.contains("同题型复测建议"))

        // 单题范围聚焦验证
        let q1Only = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: "模拟联考卷.pdf",
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            scope: .singleQuestion("q001"),
            pauseThresholdSec: 30
        )
        XCTAssertEqual(q1Only.totalDurationMs, 23_000)
        XCTAssertEqual(q1Only.activeStrokeCount, 1)
        XCTAssertEqual(q1Only.erasedStrokeCount, 2)
        XCTAssertEqual(q1Only.longPauses.count, 0)
    }

    // 2. 时间着色矢量叠加图渲染：空笔迹兜底首页 + 蓝紫红渐变有效 JPEG
    @MainActor
    func testStrokeOverlayRendererProducesValidJPEG() throws {
        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        guard let paper = PDFStripRenderer.loadPaper(pdfData: pdfData, title: "叠加测试.pdf") else {
            XCTFail("加载模拟 PDF 失败")
            return
        }

        // 无笔迹时默认渲染第 1 页用于预览与联调
        let emptySummary = ExamAnalyticsEngine.analyze(
            sessionId: "s_empty",
            paperTitle: paper.paperTitle,
            mode: .practice,
            events: [],
            layoutMap: paper.layoutMap,
            strokeStyles: [:],
            questionIds: ["q001"]
        )
        let emptyPages = StrokeOverlayRenderer.renderOverlayPages(paper: paper, summary: emptySummary)
        XCTAssertEqual(emptyPages.count, 1)
        XCTAssertEqual(emptyPages[0].pageIndex, 1)
        XCTAssertGreaterThan(emptyPages[0].jpegData.count, 2000)
        XCTAssertEqual([emptyPages[0].jpegData[0], emptyPages[0].jpegData[1]], [0xFF, 0xD8])

        // 含笔迹与擦除热区时渲染验证
        let store = SessionStore(layoutMap: paper.layoutMap)
        _ = store.addStroke(
            samples: [StrokeSample(ts: 1000, x: 650, y: 120), StrokeSample(ts: 1050, x: 750, y: 160)],
            style: PenSlot.fine.defaultStyle()
        )
        _ = store.addStroke(
            samples: [StrokeSample(ts: 1200, x: 660, y: 200), StrokeSample(ts: 1250, x: 720, y: 220)],
            style: PenSlot.bold.defaultStyle()
        )
        _ = store.eraseAtRect([655, 195, 725, 225])
        _ = store.addStroke(
            samples: [StrokeSample(ts: 1300, x: 662, y: 204), StrokeSample(ts: 1350, x: 724, y: 222)],
            style: PenSlot.fine.defaultStyle()
        )
        _ = store.eraseAtRect([658, 198, 728, 226])

        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: paper.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds
        )
        let pages = StrokeOverlayRenderer.renderOverlayPages(paper: paper, summary: summary)
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].activeStrokeCount, 1)
        XCTAssertEqual(pages[0].erasedStrokeCount, 2)
        XCTAssertEqual(pages[0].hotspotCount, 1)
        XCTAssertLessThanOrEqual(max(pages[0].image.size.width, pages[0].image.size.height), 1500.0)
    }

    // 3. AIReviewService 离线测试（OpenAI 兼容 / Gemini x-goog-api-key 无 URL 泄露 / 错误脱敏）
    func testAIReviewServiceOpenAIAndGeminiRequestsParsingAndRedaction() async throws {
        let transport = MockHTTPTransport()
        let keyStore = InMemoryAPIKeyStore()
        let service = AIReviewService(transport: transport, keyStore: keyStore)
        let sampleJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

        // OpenAI 兼容协议测试
        let openAIConfig = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .openAICompatible,
            baseURL: "https://example.invalid/v1/",
            model: "gpt-4o"
        )
        transport.handler = { req in
            let respJson: [String: Any] = [
                "choices": [["message": ["content": "### 卡点还原\n计算截位偏大"]]]
            ]
            let data = try JSONSerialization.data(withJSONObject: respJson)
            let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (data, http)
        }

        let openAIText = try await service.analyzeWithAPI(
            config: openAIConfig,
            apiKey: "sk-test-secret-1234",
            prompt: "请分析",
            jpegImages: [sampleJpeg]
        )
        XCTAssertTrue(openAIText.contains("卡点还原"))
        XCTAssertEqual(transport.lastRequest?.url?.absoluteString, "https://example.invalid/v1/chat/completions")
        XCTAssertEqual(transport.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-secret-1234")

        // Gemini 原生协议测试（Key 严格在 x-goog-api-key 请求头，绝不进入 URL）
        let geminiConfig = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash"
        )
        transport.handler = { req in
            let respJson: [String: Any] = [
                "candidates": [["content": ["parts": [["text": "OK-Gemini-诊断"]]]]]
            ]
            let data = try JSONSerialization.data(withJSONObject: respJson)
            let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (data, http)
        }

        let geminiText = try await service.analyzeWithAPI(
            config: geminiConfig,
            apiKey: "AIza-secret-9999",
            prompt: "请分析",
            jpegImages: [sampleJpeg]
        )
        XCTAssertEqual(geminiText, "OK-Gemini-诊断")
        let reqURL = transport.lastRequest?.url?.absoluteString ?? ""
        XCTAssertEqual(reqURL, "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        XCTAssertFalse(reqURL.contains("AIza-secret-9999"))
        XCTAssertFalse(reqURL.contains("key="))
        XCTAssertEqual(transport.lastRequest?.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-secret-9999")

        // 错误信息脱敏测试
        transport.handler = { req in
            let errBody = #"{"error":{"message":"Invalid key sk-test-secret-1234 provided"}}"#
            let http = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data(errBody.utf8), http)
        }
        do {
            _ = try await service.testConnection(config: openAIConfig, apiKey: "sk-test-secret-1234")
            XCTFail("应抛出 401 错误")
        } catch {
            let desc = error.localizedDescription
            XCTAssertFalse(desc.contains("sk-test-secret-1234"))
            XCTAssertTrue(desc.contains("***"))
        }

        // baseURL 误填 ?key= 查询参数导致构建 URL 报错时的兜底脱敏校验
        let badBaseConfig = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .geminiNative,
            baseURL: "ftp://bad.host/v1beta?key=querySecret999",
            model: "gemini-2.5-flash"
        )
        do {
            _ = try await service.testConnection(config: badBaseConfig, apiKey: "AIza-secret-9999")
            XCTFail("应抛出 invalidEndpointURL 错误")
        } catch {
            let desc = error.localizedDescription
            XCTAssertFalse(desc.contains("querySecret999"))
            XCTAssertFalse(desc.contains("AIza-secret-9999"))
            XCTAssertTrue(desc.contains("?key=***"))
        }
    }

    // 4. AIReportStore 本地持久化读写删 + AIReviewConfig 非敏感持久化校验
    @MainActor
    func testAIReportStoreAndConfigPersistence() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exampad_reports_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = AIReportStore(directoryURL: tmpDir)
        XCTAssertTrue(store.reports.isEmpty)

        let r1 = AIReportRecord(
            id: "rep_01",
            createdAt: 1000,
            sessionId: "s_1",
            paperTitle: "样卷A.pdf",
            scopeLabel: "整场复盘",
            sourceMode: .subscriptionShare,
            modelLabel: "官方 App 订阅导入",
            promptSnapshot: "p1",
            markdownReport: "报告1"
        )
        let r2 = AIReportRecord(
            id: "rep_02",
            createdAt: 2000,
            sessionId: "s_2",
            paperTitle: "样卷B.pdf",
            scopeLabel: "单题 Q002",
            sourceMode: .apiDirect,
            modelLabel: "gpt-4o",
            promptSnapshot: "p2",
            markdownReport: "报告2"
        )
        try store.saveReport(r1)
        try store.saveReport(r2)

        let reloaded = AIReportStore(directoryURL: tmpDir)
        XCTAssertEqual(reloaded.reports.count, 2)
        XCTAssertEqual(reloaded.reports.first?.id, "rep_02")

        try reloaded.deleteReport(id: "rep_01")
        XCTAssertEqual(reloaded.reports.map(\.id), ["rep_02"])

        let suite = "exampad_aiconfig_test_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let cfg = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash",
            gatewayURL: "http://192.168.0.2:8788",
            cliBackend: .codex,
            pauseThresholdSec: 45
        )
        cfg.save(to: defaults)
        let loadedCfg = AIReviewConfig.loadSaved(defaults: defaults)
        XCTAssertEqual(loadedCfg, cfg)
    }

    // 5. v1.3 无缝去页码与像素紧裁单测
    @MainActor
    func testSeamlessTrimRemovesPageNumbersAndShrinksHeight() throws {
        let suite = "exampad_seamless_test_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(SeamlessMergeSettings.isEnabled(defaults: defaults))
        SeamlessMergeSettings.setEnabled(false, defaults: defaults)
        XCTAssertFalse(SeamlessMergeSettings.isEnabled(defaults: defaults))
        SeamlessMergeSettings.setEnabled(true, defaults: defaults)
        XCTAssertTrue(SeamlessMergeSettings.isEnabled(defaults: defaults))

        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        guard let seamlessPaper = PDFStripRenderer.loadPaper(pdfData: pdfData, title: "无缝卷.pdf", seamless: true),
              let normalPaper = PDFStripRenderer.loadPaper(pdfData: pdfData, title: "原页卷.pdf", seamless: false) else {
            XCTFail("模拟 PDF 加载失败")
            return
        }

        XCTAssertEqual(seamlessPaper.slices.count, 3)
        XCTAssertTrue(seamlessPaper.isSeamless)
        XCTAssertFalse(normalPaper.isSeamless)

        // 验证相邻页紧贴衔接 (gapY == 0.0)
        XCTAssertEqual(seamlessPaper.slices[1].canvasCGRect.minY, seamlessPaper.slices[0].canvasCGRect.maxY, accuracy: 0.02)
        XCTAssertEqual(seamlessPaper.slices[2].canvasCGRect.minY, seamlessPaper.slices[1].canvasCGRect.maxY, accuracy: 0.02)

        // 验证第 1 / 2 页均成功裁掉底部页码区域 (trimBottom > 150pt)
        XCTAssertGreaterThan(seamlessPaper.slices[0].trimBottom, 150.0)
        XCTAssertGreaterThan(seamlessPaper.slices[1].trimBottom, 150.0)
        XCTAssertLessThan(seamlessPaper.totalCanvasHeight, normalPaper.totalCanvasHeight - 300.0)
    }

    // 6. v1.3 LearningMemoryStore 跨 AI 本地记忆持久化与上下文拼装单测
    @MainActor
    func testLearningMemoryStorePersistenceAndCrossAIContext() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exampad_mem_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = LearningMemoryStore(directoryURL: tmpDir)
        try store.saveUserCustomNotes("比重差先看方向再算数值，首位接近再精算。")

        let thread = store.createOrFocusThread(
            paperHash: "hash_p1",
            paperTitle: "2026 联考模拟.pdf",
            questionLabel: "第 1 题",
            canvasRect: CGRect(x: 600, y: 495, width: 794, height: 180)
        )
        _ = try store.appendTurn(
            threadId: thread.id,
            role: .user,
            content: "这题总是把基期与现期看反",
            channelLabel: "CLI 网关",
            modelLabel: "codex"
        )
        _ = try store.appendTurn(
            threadId: thread.id,
            role: .assistant,
            content: "在题干年份下标注 24 -> 25 箭头即可避免方向弄反。",
            channelLabel: "CLI 网关",
            modelLabel: "codex"
        )

        try store.addLedgerEntry(MistakeLedgerEntry(
            paperHash: "hash_p1",
            paperTitle: "2026 联考模拟.pdf",
            questionLabel: "第 1 题",
            moduleTag: "资料分析",
            errorTags: ["方向看反", "截位偏差"],
            durationSec: 65,
            pauseCount: 1,
            eraseCount: 2,
            summary: "两期比重差方向看反",
            takeaway: "先画时间箭头再计算"
        ))

        // 重建实例检验 threads.json / mistake_ledger.jsonl / learner_memory.md 全量落盘恢复
        let reloaded = LearningMemoryStore(directoryURL: tmpDir)
        XCTAssertEqual(reloaded.threadsForPaper(paperHash: "hash_p1").count, 1)
        XCTAssertEqual(reloaded.threadsForPaper(paperHash: "hash_p1").first?.messages.count, 2)
        XCTAssertEqual(reloaded.ledger.count, 1)
        XCTAssertTrue(reloaded.userCustomNotes.contains("比重差先看方向"))
        XCTAssertTrue(reloaded.learnerMemoryMarkdown.contains("方向看反"))

        let ctx = reloaded.buildCrossAIContext(for: reloaded.threads.first)
        XCTAssertTrue(ctx.contains("比重差先看方向"))
        XCTAssertTrue(ctx.contains("方向看反"))
        XCTAssertTrue(ctx.contains("第 1 题"))
        XCTAssertTrue(ctx.contains("基期与现期看反"))
    }

    // 7. v1.3 CLI 订阅网关直连 (/health + 多轮多模态 /v1/chat/completions + 口令脱敏) 单测
    @MainActor
    func testCLIGatewayHealthChatAndTokenRedaction() async throws {
        let transport = MockHTTPTransport()
        let keyStore = InMemoryAPIKeyStore()
        try keyStore.saveGatewayToken("gw-secret-token-7788")
        let service = AIReviewService(transport: transport, keyStore: keyStore)

        let gwConfig = AIReviewConfig(
            preferredMode: .cliGateway,
            gatewayURL: "http://192.168.0.2:8788",
            cliBackend: .codex
        )

        // 1) GET /health 连通测试
        transport.handler = { req in
            let body = #"{"status":"ok","available_backends":["codex","gemini"]}"#
            let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), http)
        }
        let healthStatus = try await service.testGatewayHealth(config: gwConfig)
        XCTAssertEqual(transport.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(transport.lastRequest?.url?.absoluteString, "http://192.168.0.2:8788/health")
        XCTAssertEqual(transport.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer gw-secret-token-7788")
        XCTAssertTrue(healthStatus.contains("codex"))

        // 2) 多轮多模态 sendChatTurn 走 POST /v1/chat/completions 并携带 cli_backend 与系统记忆
        transport.handler = { req in
            let respJson: [String: Any] = [
                "choices": [["message": ["content": "改用百化分 1/9 可节省 20 秒"]]]
            ]
            let data = try JSONSerialization.data(withJSONObject: respJson)
            let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (data, http)
        }
        let thread = QuestionChatThread(
            paperHash: "hash_q",
            paperTitle: "模拟卷.pdf",
            questionLabel: "第 2 题",
            canvasRect: CanvasRectData(x: 600, y: 690, width: 794, height: 180),
            messages: [
                ChatTurn(role: .assistant, content: "上一步已识别为增长率计算", channelLabel: "CLI 网关", modelLabel: "codex")
            ]
        )
        let sampleJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let reply = try await service.sendChatTurn(
            config: gwConfig,
            thread: thread,
            userMessage: "有没有更快估算？",
            overlayImages: [sampleJpeg],
            memoryContext: "历史弱项：截位偏差"
        )
        XCTAssertEqual(reply, "改用百化分 1/9 可节省 20 秒")
        XCTAssertEqual(transport.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(transport.lastRequest?.url?.absoluteString, "http://192.168.0.2:8788/v1/chat/completions")
        XCTAssertEqual(transport.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer gw-secret-token-7788")
        if let reqBody = transport.lastRequest?.httpBody,
           let json = try JSONSerialization.jsonObject(with: reqBody) as? [String: Any] {
            XCTAssertEqual(json["cli_backend"] as? String, "codex")
            let msgs = json["messages"] as? [[String: Any]] ?? []
            XCTAssertEqual(msgs.first?["role"] as? String, "system")
            XCTAssertTrue((msgs.first?["content"] as? String ?? "").contains("截位偏差"))
        } else {
            XCTFail("Gateway 请求体 JSON 无效")
        }

        // 3) 网关口令报错脱敏校验
        transport.handler = { req in
            let errBody = #"{"detail":"Unauthorized token gw-secret-token-7788"}"#
            let http = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data(errBody.utf8), http)
        }
        do {
            _ = try await service.testGatewayHealth(config: gwConfig)
            XCTFail("应抛出 401 错误")
        } catch {
            let desc = error.localizedDescription
            XCTAssertFalse(desc.contains("gw-secret-token-7788"))
            XCTAssertTrue(desc.contains("***"))
        }
    }
}