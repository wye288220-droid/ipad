import XCTest
import PDFKit
import UIKit
@testable import ExamPad

private final class V19MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    var handler: ((URLRequest) throws -> (Data, HTTPURLResponse))?
    private(set) var capturedRequests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        capturedRequests.append(request)
        if let handler {
            return try handler(request)
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("{}".utf8), resp)
    }
}

private final class V19MockKeyStore: APIKeyStore, @unchecked Sendable {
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

final class V19RealDeviceFixesTests: XCTestCase {
    private func makeClock(wallStart: Int64 = 1_770_000_000_000, monoStart: Int64 = 10_000) -> (
        wall: () -> Int64,
        mono: () -> Int64,
        advance: (Int64) -> Void
    ) {
        var curWall = wallStart
        var curMono = monoStart
        return (
            wall: { curWall },
            mono: { curMono },
            advance: { delta in
                curWall += delta
                curMono += delta
            }
        )
    }

    // 1. 保存/测试 API 时自动将 preferredMode 切为 .apiDirect 并格式化 401/402/404/429 中文诊断 & 多模态纯文本降级
    func testSavingOrTestingAPIAutoActivatesAPIDirectModeAndFormats402Error() async throws {
        let suiteName = "exampad_v19_api_\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var cfg = AIReviewConfig(
            preferredMode: .cliGateway,
            apiProvider: .deepseek,
            baseURL: AIAPIProvider.deepseek.defaultBaseURL,
            model: "deepseek-chat"
        )
        XCTAssertFalse(cfg.activateAPIDirectIfKeyAvailable(hasKey: false, defaults: defaults))
        XCTAssertEqual(cfg.preferredMode, .cliGateway)

        XCTAssertTrue(cfg.activateAPIDirectIfKeyAvailable(hasKey: true, defaults: defaults))
        XCTAssertEqual(cfg.preferredMode, .apiDirect)
        let reloaded = AIReviewConfig.loadSaved(defaults: defaults)
        XCTAssertEqual(reloaded.preferredMode, .apiDirect)

        let transport = V19MockHTTPTransport()
        let keyStore = V19MockKeyStore()
        let service = AIReviewService(transport: transport, keyStore: keyStore)

        transport.handler = { req in
            let json = #"{"error":{"message":"Insufficient Balance"}}"#
            let resp = HTTPURLResponse(url: req.url!, statusCode: 402, httpVersion: nil, headerFields: nil)!
            return (Data(json.utf8), resp)
        }
        do {
            _ = try await service.testConnection(config: cfg, apiKey: "sk-ds-test-402")
            XCTFail("Expected HTTP 402 error")
        } catch {
            let desc = error.localizedDescription
            XCTAssertTrue(desc.contains("402"))
            XCTAssertTrue(desc.contains("余额不足"))
            XCTAssertTrue(desc.contains("DeepSeek"))
        }

        XCTAssertTrue(AIReviewService.isMultimodalUnsupportedError(statusCode: 400, errorText: "invalid_type: expected string, got array"))
        XCTAssertTrue(AIReviewService.isMultimodalUnsupportedError(statusCode: 422, errorText: "Failed to deserialize image_url"))

        // KeychainHelper 在无签名测试环境 (-34018) 下也应能完整保存、读取、判重和清除 DeepSeek 密钥
        let realHelper = KeychainHelper(service: "com.exampad.ipad.v19test.\(UUID().uuidString)")
        try realHelper.saveKey("sk-v19-sandbox-key", for: .deepseek)
        XCTAssertTrue(realHelper.hasKey(for: .deepseek))
        XCTAssertEqual(realHelper.loadKey(for: .deepseek), "sk-v19-sandbox-key")
        try realHelper.deleteKey(for: .deepseek)
        XCTAssertFalse(realHelper.hasKey(for: .deepseek))
    }

    // 2. 中途退出自动暂停计时、恢复后不计入离场壁钟时长、重新落笔自动续计
    @MainActor
    func testPauseAndResumeTimerFreezesElapsedTimeWhileExited() throws {
        let clock = makeClock()
        let persistence = InMemorySessionPersistence()
        let store = SessionStore(
            mode: .strictExam,
            timeLimitMs: 120 * 60 * 1000,
            persistence: persistence,
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )
        _ = store.start()
        clock.advance(45_000)
        XCTAssertEqual(store.elapsedMs(), 45_000)

        // 退出前暂停并落盘
        store.pauseTimer()
        XCTAssertTrue(store.isPaused)
        _ = store.flush(force: true)

        // 退出画布 10 分钟（600_000 ms）
        clock.advance(600_000)
        XCTAssertEqual(store.elapsedMs(), 45_000)
        XCTAssertFalse(store.checkTimeLimit())

        // 重新恢复快照后仍保持暂停态与 45_000 ms，不加上退出期间 600s
        let recovered = try XCTUnwrap(SessionStore.recover(
            persistence: persistence,
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        ))
        XCTAssertTrue(recovered.isPaused)
        XCTAssertEqual(recovered.elapsedMs(), 45_000)

        // 再过 5 分钟仍静止
        clock.advance(300_000)
        XCTAssertEqual(recovered.elapsedMs(), 45_000)

        // 用户落笔自动续计
        let strokeRes = recovered.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 700, y: 520)],
            style: PenSlot.fine.defaultStyle()
        )
        XCTAssertTrue(strokeRes.isOK)
        XCTAssertFalse(recovered.isPaused)

        clock.advance(15_000)
        XCTAssertEqual(recovered.elapsedMs(), 60_000)
    }

    // 3. 重新打开已交卷 PDF 永远保留原有做题记录（含完整笔迹与只读态），绝不静默清空
    @MainActor
    func testReopeningSubmittedPaperPreservesPreviousSessionRecord() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("v19_lib_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let library = PaperLibrary(baseURL: tmpDir)

        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        let imported = try library.importPaper(pdfData: pdfData, title: "2026 真题模拟卷.pdf", pageCount: 3)
        let loaded = try XCTUnwrap(PDFStripRenderer.loadPaper(pdfData: pdfData, title: imported.record.paperTitle, paperHash: imported.record.paperHash))

        let clock = makeClock()
        let store = SessionStore(
            mode: .practice,
            paperHash: loaded.paperHash,
            paperTitle: loaded.paperTitle,
            layoutMap: loaded.layoutMap,
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )
        _ = store.addStroke(
            samples: [
                StrokeSample(ts: clock.wall(), x: 680, y: 530),
                StrokeSample(ts: clock.wall() + 50, x: 740, y: 550)
            ],
            style: PenSlot.bold.defaultStyle(boldColorHex: "#1d4ed8")
        )
        clock.advance(25_000)
        _ = store.end(reason: EndReason.manual)
        try library.saveSessionSnapshot(store.makeSnapshot())
        library.reload()

        // 模拟重开同一份 PDF（不限制 endTs == nil）：优先未交卷，否则取最近已交卷快照
        let matching = library.sessions
            .filter { $0.paperHash == imported.record.paperHash }
            .sorted { $0.updatedAt > $1.updatedAt }
        let unfinished = matching.first(where: { $0.endTs == nil })
        let finished = matching.first(where: { $0.endTs != nil })
        let target = try XCTUnwrap(unfinished ?? finished)
        let snap = try XCTUnwrap(library.loadSessionSnapshot(sessionId: target.sessionId))

        let reopenedStore = SessionStore()
        reopenedStore.applySnapshot(snap, loadedPDF: loaded)
        XCTAssertTrue(reopenedStore.ended)
        XCTAssertTrue(reopenedStore.locked)
        XCTAssertEqual(reopenedStore.state.activeStrokes.count, 1)
        XCTAssertEqual(reopenedStore.sessionId, store.sessionId)
    }

    // 4 & 9a. PDFQuestionLocator 识别各页题号位置与题干，填充 layoutMap.questionIds，并将笔迹归属到真实题号（非全部 q001）
    @MainActor
    func testPDFQuestionLocatorMapsStrokesToQuestionAnchorsInsteadOfAllQ001() throws {
        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        let loaded = try XCTUnwrap(PDFStripRenderer.loadPaper(pdfData: pdfData, title: "空间锚定测试卷.pdf", seamless: true))

        XCTAssertGreaterThanOrEqual(loaded.questionAnchors.count, 5)
        let q1Anchor = try XCTUnwrap(loaded.questionAnchors.first(where: { $0.questionNumber == 1 }))
        let q2Anchor = try XCTUnwrap(loaded.questionAnchors.first(where: { $0.questionNumber == 2 }))
        let q3Anchor = try XCTUnwrap(loaded.questionAnchors.first(where: { $0.questionNumber == 3 }))

        XCTAssertTrue(q1Anchor.excerptText.contains("2024"))
        XCTAssertNotNil(q1Anchor.passageExcerpt)
        XCTAssertTrue(loaded.layoutMap[0].questionIds.contains("q001"))
        XCTAssertTrue(loaded.layoutMap[0].questionIds.contains("q002"))
        XCTAssertTrue(loaded.layoutMap[1].questionIds.contains("q003"))

        let store = SessionStore(mode: .practice, paperHash: loaded.paperHash, paperTitle: loaded.paperTitle, layoutMap: loaded.layoutMap)
        store.setPaper(paperHash: loaded.paperHash, paperTitle: loaded.paperTitle, layoutMap: loaded.layoutMap, loadedPDF: loaded)

        // 在第 2 题右侧草稿区（超出页面右缘 x = 1480）写一笔 -> 应按 Y 轴归属到 q002
        let res2 = store.addStroke(
            samples: [
                StrokeSample(ts: 1_000, x: 1480, y: Double(q2Anchor.canvasRect.midY)),
                StrokeSample(ts: 1_060, x: 1540, y: Double(q2Anchor.canvasRect.midY + 12))
            ],
            style: PenSlot.fine.defaultStyle()
        )
        XCTAssertTrue(res2.isOK)
        XCTAssertEqual(res2.event?.activeQuestionId, "q002")

        // 在第 3 题题面写一笔 -> 应归属到 q003
        let res3 = store.addStroke(
            samples: [
                StrokeSample(ts: 42_000, x: 720, y: Double(q3Anchor.canvasRect.midY)),
                StrokeSample(ts: 42_080, x: 780, y: Double(q3Anchor.canvasRect.midY + 10))
            ],
            style: PenSlot.bold.defaultStyle()
        )
        XCTAssertTrue(res3.isOK)
        XCTAssertEqual(res3.event?.activeQuestionId, "q003")
    }

    // 4 & 9b. 导出 ZIP 包含 session.json、events.jsonl、README_FOR_AI.md、annotated_review.pdf 与 pages/page_XX_annotated.jpg
    @MainActor
    func testExportZipIncludesPDFAnchoredReviewPDFImagesAndAIReport() throws {
        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        let loaded = try XCTUnwrap(PDFStripRenderer.loadPaper(pdfData: pdfData, title: "底板复盘包测试.pdf", seamless: true))
        let q1 = try XCTUnwrap(loaded.questionAnchors.first(where: { $0.questionNumber == 1 }))
        let q3 = try XCTUnwrap(loaded.questionAnchors.first(where: { $0.questionNumber == 3 }))

        let clock = makeClock()
        let store = SessionStore(
            mode: .practice,
            paperHash: loaded.paperHash,
            paperTitle: loaded.paperTitle,
            layoutMap: loaded.layoutMap,
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )
        store.setPaper(paperHash: loaded.paperHash, paperTitle: loaded.paperTitle, layoutMap: loaded.layoutMap, loadedPDF: loaded)

        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 700, y: Double(q1.canvasRect.midY)), StrokeSample(ts: clock.wall() + 50, x: 780, y: Double(q1.canvasRect.midY + 15))],
            style: PenSlot.fine.defaultStyle()
        )
        clock.advance(42_000) // 长停顿 42s
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 700, y: Double(q3.canvasRect.midY)), StrokeSample(ts: clock.wall() + 50, x: 780, y: Double(q3.canvasRect.midY + 15))],
            style: PenSlot.bold.defaultStyle(boldColorHex: "#dc2626")
        )
        _ = store.end(reason: .manual)

        let zipData = try store.exportZipData()
        XCTAssertGreaterThan(zipData.count, 10_000)
        XCTAssertEqual([zipData[0], zipData[1], zipData[2], zipData[3]], [0x50, 0x4B, 0x03, 0x04])

        let latin = String(decoding: zipData, as: UTF8.self)
        XCTAssertTrue(latin.contains("session.json"))
        XCTAssertTrue(latin.contains("events.jsonl"))
        XCTAssertTrue(latin.contains("README_FOR_AI.md"))
        XCTAssertTrue(latin.contains("annotated_review.pdf"))
        XCTAssertTrue(latin.contains("pages/page_01_annotated.jpg"))
        XCTAssertTrue(latin.contains("pages/page_02_annotated.jpg"))
        XCTAssertTrue(latin.contains("%PDF-1."))
        XCTAssertTrue(latin.contains("第 1 题"))
        XCTAssertTrue(latin.contains("停顿 42s"))
    }

    // 7. 阿拉伯数字与中文数字题号解析 + 强制列式系统提示词
    func testVoiceQuestionNumberParserSupportsArabicAndChineseNumeralsAndFormulaPrompt() throws {
        XCTAssertEqual(QuestionNumberParser.parseQuestionNumber(from: "帮我讲一下第3题怎么算"), 3)
        XCTAssertEqual(QuestionNumberParser.parseQuestionNumber(from: "第十二题怎么列式"), 12)
        XCTAssertEqual(QuestionNumberParser.parseQuestionNumber(from: "第二十三题卡住了"), 23)
        XCTAssertEqual(QuestionNumberParser.parseQuestionNumber(from: "105题讲解"), 105)
        XCTAssertEqual(QuestionNumberParser.parseQuestionNumber(from: "Q8 为什么选 B"), 8)
        XCTAssertNil(QuestionNumberParser.parseQuestionNumber(from: "整体复盘一下哪里需要提速"))

        let sysPrompt = ExamAnalyticsEngine.buildFormulaReviewSystemPrompt(memoryContext: "")
        XCTAssertTrue(sysPrompt.contains("formula"))
        XCTAssertTrue(sysPrompt.contains("列式"))
        XCTAssertTrue(sysPrompt.contains("PDF"))
    }
}
