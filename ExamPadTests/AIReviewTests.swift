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
        XCTAssertTrue(full.prompt.contains("卡点还原"))
        XCTAssertTrue(full.prompt.contains("错因归类"))
        XCTAssertTrue(full.prompt.contains("提速建议"))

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
            layoutMap: paper.layoutMap,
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
            pauseThresholdSec: 45
        )
        cfg.save(to: defaults)
        let loadedCfg = AIReviewConfig.loadSaved(defaults: defaults)
        XCTAssertEqual(loadedCfg, cfg)
    }
}
