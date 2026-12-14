import XCTest
import PDFKit
@testable import ExamPad

private final class V17MockHTTPTransport: HTTPTransport, @unchecked Sendable {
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

private final class V17MockKeyStore: APIKeyStore {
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

final class V17CanvasVoiceAndTypeMasteryTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
    }

    private func makeTempDir(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exampad_v17_\(name)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    @MainActor
    func testPracticePDFAssemblerIncludesPassageRectForDataAnalysisAndAssemblesBankPaperWithImages() throws {
        let libDir = makeTempDir("assembler_lib")
        let library = PaperLibrary(baseURL: libDir)
        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        let loaded = try XCTUnwrap(PDFStripRenderer.loadPaper(pdfData: pdfData, title: "模拟行测样卷.pdf", seamless: true))
        let imported = try library.importPaper(pdfData: pdfData, title: loaded.paperTitle, pageCount: loaded.slices.count)

        let q1Rect = GradingEngine.resolveQuestionCanvasRect(questionNumber: 1, strokeBox: nil, slices: loaded.slices)
        let p1Rect = GradingEngine.resolvePassageCanvasRect(
            questionNumber: 1,
            moduleTag: "资料分析",
            questionRect: q1Rect,
            slices: loaded.slices
        )
        XCTAssertNotNil(p1Rect, "资料分析题应自动绑定上方完整材料区域 passageRect")

        let q2Rect = GradingEngine.resolveQuestionCanvasRect(questionNumber: 2, strokeBox: nil, slices: loaded.slices)
        let spacedItems = [
            SpacedReviewItem(
                id: "sr_zl_1",
                paperHash: imported.record.paperHash,
                paperTitle: imported.record.paperTitle,
                questionId: "q001",
                questionLabel: "第 1 题（高技术比重差）",
                moduleTag: "资料分析",
                canvasRect: CodableRect(q1Rect),
                passageRect: p1Rect.map { CodableRect($0) },
                questionType: "两期比重差",
                wrongOption: "A",
                correctOption: "B",
                dueAt: 0
            ),
            SpacedReviewItem(
                id: "sr_zl_2",
                paperHash: imported.record.paperHash,
                paperTitle: imported.record.paperTitle,
                questionId: "q002",
                questionLabel: "第 2 题（现期营收预测）",
                moduleTag: "资料分析",
                canvasRect: CodableRect(q2Rect),
                passageRect: p1Rect.map { CodableRect($0) },
                questionType: "现期计算",
                wrongOption: "C",
                correctOption: "B",
                dueAt: 0
            )
        ]

        let spacedPaper = PracticePDFAssembler.assembleFromSpacedReview(items: spacedItems, library: library)
        let spacedDoc = try XCTUnwrap(PDFDocument(data: spacedPaper.pdfData))
        XCTAssertGreaterThanOrEqual(spacedDoc.pageCount, 1)
        XCTAssertEqual(spacedPaper.questionIds, ["q001", "q002"])
        XCTAssertEqual(spacedPaper.answerKey["q001"], .B)
        XCTAssertEqual(spacedPaper.answerKey["q002"], .B)
        let spacedText = spacedDoc.page(at: 0)?.string ?? ""
        XCTAssertTrue(spacedText.contains("共享材料"))

        // 验证同题型真题库拼卷（带 Base64 1x1 PNG 配图与完整材料，正卷不剧透答案/解析）
        let samplePngB64 = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let bankItems = [
            BankQuestionItem(
                qid: "bank_101",
                paperTitle: "2025 真题模拟卷",
                year: 2025,
                region: "国考",
                module: "资料分析",
                questionType: "两期比重差",
                materialText: "2024 年高技术制造业营收为 16.40 万亿元，同比增长 11.2%，规模以上工业增速 5.4%。",
                materialImages: [samplePngB64],
                stem: "2024 年高技术制造业占比与上年相比约变化多少？",
                options: ["A": "上升 0.7 个百分点", "B": "下降 0.7 个百分点", "C": "上升 1.4 个百分点", "D": "下降 1.4 个百分点"],
                answer: "A",
                explanation: "官方解析防剧透检测：a=11.2% > b=5.4%，绝不应出现在考生画布正文中。"
            ),
            BankQuestionItem(
                qid: "bank_102",
                paperTitle: "2024 真题模拟卷",
                year: 2024,
                region: "浙江",
                module: "资料分析",
                questionType: "两期比重差",
                materialText: "2023 年软件服务业收入 12.3 万亿元，同比增长 13.4%。",
                stem: "2023 年软件业务利润占比变动方向为：",
                options: ["A": "上升", "B": "下降", "C": "不变", "D": "无法判断"],
                answer: "B",
                explanation: "官方解析防剧透测试文本。"
            )
        ]

        let bankPaper = PracticePDFAssembler.assembleFromBankQuestions(
            questions: bankItems,
            targetModule: "资料分析",
            targetQuestionType: "两期比重差"
        )
        let bankDoc = try XCTUnwrap(PDFDocument(data: bankPaper.pdfData))
        XCTAssertGreaterThanOrEqual(bankDoc.pageCount, 1)
        XCTAssertEqual(bankPaper.answerKey["q001"], .A)
        XCTAssertEqual(bankPaper.answerKey["q002"], .B)
        XCTAssertEqual(bankPaper.bankQidsByQid["q001"], "bank_101")
        let allBankText = (0..<bankDoc.pageCount).compactMap { bankDoc.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(allBankText.contains("16.40 万亿元"))
        XCTAssertFalse(allBankText.contains("官方解析防剧透检测"))
    }

    @MainActor
    func testTypeMasteryStoreStateMachineDeduplicationAndMemoryMarkdown() throws {
        let memDir = makeTempDir("type_mastery")
        let typeStore = TypeMasteryStore(directoryURL: memDir)
        let memoryStore = LearningMemoryStore(directoryURL: memDir)

        let diag = """
        【核心题型】资料分析 · 两期比重差
        【母题特征与通用解法】先看 a 与 b 大小判断升降，再比较 |a-b|。
        【思路与笔迹共性误区】未标 24->25 箭头导致上升下降弄反。
        【同题型复测建议】抽 2 题对比选项量级。
        """
        let parsed = TypeMasteryStore.parseStructuredDiagnosis(diag + " `2024 vs 2025`", fallbackModule: "资料分析", questionLabel: "第 1 题")
        XCTAssertEqual(parsed.module, "资料分析")
        XCTAssertEqual(parsed.questionType, "两期比重差")
        XCTAssertFalse(parsed.retestHint.contains("`"))

        // 1. 原位语音复盘诊断入库 -> unmastered（验证去重拼接不出现 `。；` 双标点）
        _ = try typeStore.recordVoiceDiscussion(
            paperHash: "h1",
            paperTitle: "样卷.pdf",
            questionId: "q001",
            questionLabel: "第 1 题",
            module: parsed.module,
            questionType: parsed.questionType,
            transcript: "算完差值看反年份",
            aiDiagnosis: diag
        )
        _ = try typeStore.recordDiagnosis(
            module: parsed.module,
            questionType: parsed.questionType,
            insight: "第二轮提示。",
            incrementError: false
        )
        XCTAssertFalse(typeStore.records.first?.keyInsights.contains("。；") ?? true)
        XCTAssertEqual(typeStore.records.first?.status, .unmastered)
        XCTAssertEqual(typeStore.voiceDiscussions.count, 1)

        // 2. 第一轮复测有 1 题卡壳/错题 -> retesting 并去重记录 bankQids
        let r1 = try typeStore.recordRetestOutcome(
            module: "资料分析",
            questionType: "两期比重差",
            totalCount: 3,
            correctCount: 2,
            slowOrErasedCount: 1,
            bankQids: ["1001", "1002", "1003"]
        )
        XCTAssertEqual(r1.status, .retesting)
        XCTAssertEqual(r1.retestRound, 1)
        XCTAssertEqual(typeStore.usedQids(forModule: "资料分析", questionType: "两期比重差"), ["1001", "1002", "1003"])

        // 3. 第二轮复测全对且无卡壳 -> 晋级 mastered 并同步至 learner_memory.md
        let r2 = try typeStore.recordRetestOutcome(
            module: "资料分析",
            questionType: "两期比重差",
            totalCount: 2,
            correctCount: 2,
            slowOrErasedCount: 0,
            bankQids: ["1004", "1005"]
        )
        XCTAssertEqual(r2.status, .mastered)
        XCTAssertEqual(r2.retestRound, 2)
        XCTAssertEqual(r2.usedBankQids.count, 5)

        memoryStore.updateTypeMasteryMarkdownSection(typeStore.buildMemoryMarkdownSection())
        XCTAssertTrue(memoryStore.learnerMemoryMarkdown.contains("两期比重差"))
        XCTAssertTrue(memoryStore.learnerMemoryMarkdown.contains("[已掌握]"))

        let reloaded = TypeMasteryStore(directoryURL: memDir)
        XCTAssertEqual(reloaded.records.first?.status, .mastered)
        XCTAssertEqual(reloaded.voiceDiscussions.count, 1)
    }

    func testQuestionBankClientMockTransportAuthDedupeAndErrorRedaction() async throws {
        let transport = V17MockHTTPTransport()
        let keyStore = V17MockKeyStore()
        try keyStore.saveGatewayToken("qb_secret_token_9911")
        let client = QuestionBankClient(transport: transport, keyStore: keyStore)
        var cfg = AIReviewConfig()
        cfg.gatewayURL = "http://127.0.0.1:8788"

        // 1. /api/v1/question-bank/stats
        transport.handler = { req in
            let json = """
            {"available":true,"root_dir_configured":true,"total_papers":2,"total_questions":84,"modules":{"资料分析":40},"question_types":[{"question_type":"两期比重差","count":18}],"setup_hint":null}
            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(json.utf8), resp)
        }
        let stats = try await client.fetchStats(config: cfg)
        XCTAssertTrue(stats.available)
        XCTAssertEqual(stats.totalQuestions, 84)
        XCTAssertEqual(transport.capturedRequests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer qb_secret_token_9911")

        // 2. /api/v1/question-bank/similar
        transport.handler = { req in
            let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            XCTAssertEqual(body["module"] as? String, "资料分析")
            XCTAssertEqual(body["question_type"] as? String, "两期比重差")
            XCTAssertEqual(body["exclude_qids"] as? [String], ["1001"])
            let json = """
            {"available":true,"matched_count":1,"questions":[{"qid":"1002","paper_title":"2025 国考","year":2025,"region":"国考","module":"资料分析","question_type":"两期比重差","material_text":"材料正文","material_images":[],"stem":"题干正文","stem_images":[],"options":{"A":"上升"},"answer":"A","explanation":"解析"}],"setup_hint":null}
            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(json.utf8), resp)
        }
        let sim = try await client.fetchSimilarQuestions(
            module: "资料分析",
            questionType: "两期比重差",
            excludeQids: ["1001"],
            count: 2,
            config: cfg
        )
        XCTAssertTrue(sim.available)
        XCTAssertEqual(sim.questions.first?.qid, "1002")
        XCTAssertEqual(sim.questions.first?.answerOption, .A)

        // 3. 鉴权失败响应必须脱敏 gatewayToken + fallback 返回 2 道演练题
        transport.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data("Unauthorized token qb_secret_token_9911".utf8), resp)
        }
        do {
            _ = try await client.fetchStats(config: cfg)
            XCTFail("Expected 401")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("qb_secret_token_9911"))
            XCTAssertTrue(error.localizedDescription.contains("***"))
        }

        let fallback = try await client.fetchSimilarQuestions(
            module: "资料分析",
            questionType: "两期比重差",
            excludeQids: ["demo_zl_01"],
            count: 2,
            config: cfg,
            useDemoFallbackOnUnavailable: true
        )
        XCTAssertTrue(fallback.usedDemoFallback)
        XCTAssertEqual(fallback.questions.first?.qid, "demo_zl_02")
    }

    @MainActor
    func testMistakeBookPDFExporterRendersFullMaterialForDataAnalysis() throws {
        let libDir = makeTempDir("exporter_mat")
        let library = PaperLibrary(baseURL: libDir)
        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        let loaded = try XCTUnwrap(PDFStripRenderer.loadPaper(pdfData: pdfData, title: "模拟行测样卷.pdf", seamless: true))
        let imported = try library.importPaper(pdfData: pdfData, title: loaded.paperTitle, pageCount: loaded.slices.count)

        let q1 = GradingEngine.resolveQuestionCanvasRect(questionNumber: 1, strokeBox: nil, slices: loaded.slices)
        let p1 = GradingEngine.resolvePassageCanvasRect(questionNumber: 1, moduleTag: "资料分析", questionRect: q1, slices: loaded.slices)
        let items = [
            SpacedReviewItem(
                paperHash: imported.record.paperHash,
                paperTitle: imported.record.paperTitle,
                questionId: "q001",
                questionLabel: "第 1 题",
                moduleTag: "资料分析",
                canvasRect: CodableRect(q1),
                passageRect: p1.map { CodableRect($0) },
                wrongOption: "A",
                correctOption: "B",
                errorReason: "基准箭头写反",
                dueAt: 0
            )
        ]

        let exported = MistakeBookPDFExporter.exportPDFData(items: items, library: library)
        let doc = try XCTUnwrap(PDFDocument(data: exported))
        XCTAssertGreaterThanOrEqual(doc.pageCount, 2)
        let page0 = doc.page(at: 0)?.string ?? ""
        XCTAssertTrue(page0.contains("完整材料"))
    }

    func testDiagnosisParsingStripsMarkdownAndRespectsModuleFallbacks() {
        let mdDiag = """
        - **【核心题型】**：**`资料分析 · 两期比重差`**
        【母题特征与通用解法】先看升降再比大小。
        """
        let parsed = TypeMasteryStore.parseStructuredDiagnosis(mdDiag, fallbackModule: "资料分析", questionLabel: "第 1 题")
        XCTAssertEqual(parsed.module, "资料分析")
        XCTAssertEqual(parsed.questionType, "两期比重差")
        XCTAssertFalse(parsed.coreTagLine.contains("`"))
        XCTAssertFalse(parsed.coreTagLine.contains("*"))

        let quant = TypeMasteryStore.parseStructuredDiagnosis("暂无固定标签", fallbackModule: "数量关系", questionLabel: "第 5 题")
        XCTAssertEqual(quant.questionType, "数学运算")

        let logic = TypeMasteryStore.parseStructuredDiagnosis("暂无固定标签", fallbackModule: "判断推理", questionLabel: "第 6 题")
        XCTAssertEqual(logic.questionType, "逻辑判断")

        let verbal = TypeMasteryStore.parseStructuredDiagnosis("暂无固定标签", fallbackModule: "言语理解", questionLabel: "第 7 题")
        XCTAssertEqual(verbal.questionType, "片段阅读")
    }

    func testMultiStemImagesAssemblyAndGradingModuleOverridesAndIdempotencyFlag() throws {
        let samplePngB64 = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let q = BankQuestionItem(
            qid: "bank_multi_img",
            paperTitle: "2025 图形推理专项",
            year: 2025,
            region: "国考",
            module: "判断推理",
            questionType: "图形推理",
            stem: "从所给的四个选项中，选择最合适的一个填入问号处。",
            stemImages: [samplePngB64, samplePngB64, samplePngB64],
            options: ["A": "图1", "B": "图2", "C": "图3", "D": "图4"],
            answer: "C"
        )
        let paper = PracticePDFAssembler.assembleFromBankQuestions(
            questions: [q],
            targetModule: "判断推理",
            targetQuestionType: "图形推理"
        )
        let doc = try XCTUnwrap(PDFDocument(data: paper.pdfData))
        XCTAssertGreaterThanOrEqual(doc.pageCount, 1)

        let report = GradingEngine.grade(
            sessionId: "s_override_01",
            paperHash: "h_override",
            paperTitle: "同题型复测卷",
            questionIds: ["q001"],
            userAnswers: ["q001": .A],
            answerKey: ["q001": .C],
            analyticsSummary: nil,
            moduleOverrides: ["q001": "判断推理"]
        )
        XCTAssertEqual(report.items.first?.moduleTag, "判断推理")

        var meta = ActivePracticeSessionMetadata(context: .typeRetest(module: "判断推理", questionType: "图形推理", bankQids: ["bank_multi_img"]))
        XCTAssertNil(meta.appliedGradingSessionId)
        meta.appliedGradingSessionId = "s_override_01"
        XCTAssertEqual(meta.appliedGradingSessionId, "s_override_01")
    }
}
