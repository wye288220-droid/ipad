import XCTest
import PDFKit
@testable import ExamPad

final class V16GradingAndReviewTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
    }

    private func makeTempDir(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exampad_v16_\(name)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    func testAnswerKeyParserFormatsAndSamplePDFExtraction() throws {
        // 1. 分组范围格式
        let grouped = AnswerKeyParser.parse("1-5 ACBDC 6-10 BDACA")
        XCTAssertEqual(grouped.count, 10)
        XCTAssertEqual(grouped["q001"], .A)
        XCTAssertEqual(grouped["q005"], .C)
        XCTAssertEqual(grouped["q006"], .B)
        XCTAssertEqual(grouped["q010"], .A)

        // 2. 题号分隔混合格式
        let numbered = AnswerKeyParser.parse("1.A 2、C 3)B 4：D 5 c")
        XCTAssertEqual(numbered.count, 5)
        XCTAssertEqual(numbered["q001"], .A)
        XCTAssertEqual(numbered["q002"], .C)
        XCTAssertEqual(numbered["q003"], .B)
        XCTAssertEqual(numbered["q004"], .D)
        XCTAssertEqual(numbered["q005"], .C)

        // 3. 纯字母紧凑串
        let compact = AnswerKeyParser.parse("ACBDCBDACA")
        XCTAssertEqual(compact.count, 10)
        XCTAssertEqual(compact["q001"], .A)
        XCTAssertEqual(compact["q009"], .C)

        // 4. 内置样卷 PDF 尾页参考答案自动提取
        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        let doc = try XCTUnwrap(PDFDocument(data: pdfData))
        let extracted = AnswerKeyParser.extractFromPDF(document: doc)
        XCTAssertEqual(extracted.count, 5)
        XCTAssertEqual(extracted["q001"], .B)
        XCTAssertEqual(extracted["q002"], .B)
        XCTAssertEqual(extracted["q003"], .C)
        XCTAssertEqual(extracted["q004"], .C)
        XCTAssertEqual(extracted["q005"], .C)
    }

    @MainActor
    func testGradingEngineAccuracySlowCorrectAndPriorityQueue() {
        var nowMs: Int64 = 1_765_000_000_000
        let store = SessionStore(
            sessionId: "s_v16_grade",
            mode: .strictExam,
            paperHash: "hash_grade_1",
            paperTitle: "2026 模拟行测·资料分析与数量关系（样卷）",
            questionIds: ["q001", "q002", "q003", "q004", "q005"],
            nowWallMsFn: { nowMs },
            nowMonoMsFn: { nowMs }
        )
        _ = store.start()
        // q001: 错选 A，耗时 40s
        nowMs += 40_000
        _ = store.selectAnswer(.A)
        // q002: 选对 B，但耗时 105s（触发卡壳蒙对）
        _ = store.switchToQuestion("q002", isRollback: false)
        nowMs += 105_000
        _ = store.selectAnswer(.B)
        // q003: 错选 D，耗时 70s（应排在 q001 之前因为同为 wrong 但耗时更久）
        _ = store.switchToQuestion("q003", isRollback: false)
        nowMs += 70_000
        _ = store.selectAnswer(.D)
        // q004: 未作答
        _ = store.switchToQuestion("q004", isRollback: false)
        nowMs += 10_000
        // q005: 选对 C，耗时 30s（稳对）
        _ = store.switchToQuestion("q005", isRollback: false)
        nowMs += 30_000
        _ = store.selectAnswer(.C)

        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle ?? "",
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds
        )
        let key: [String: AnswerOption] = [
            "q001": .B, "q002": .B, "q003": .C, "q004": .C, "q005": .C
        ]

        let report = GradingEngine.grade(
            sessionId: store.sessionId,
            paperHash: "hash_grade_1",
            paperTitle: store.paperTitle ?? "",
            questionIds: store.questionIds,
            userAnswers: store.state.answers,
            answerKey: key,
            analyticsSummary: summary
        )

        XCTAssertEqual(report.totalQuestions, 5)
        XCTAssertEqual(report.answeredCount, 4)
        XCTAssertEqual(report.correctCount, 1)
        XCTAssertEqual(report.slowCorrectCount, 1)
        XCTAssertEqual(report.wrongCount, 2)
        XCTAssertEqual(report.unansweredCount, 1)
        XCTAssertEqual(report.accuracyPercent, 40.0, accuracy: 0.1)

        // 优先复盘队列顺序：wrong(耗时高在前) -> slowCorrect -> unanswered
        XCTAssertEqual(report.priorityReviewQueue.map(\.questionId), ["q003", "q001", "q002", "q004"])
        XCTAssertEqual(QuestionGradeStatus.slowCorrect.label, "卡壳蒙对")

        if let loaded = PDFStripRenderer.loadPaper(
            pdfData: MockExamPDFGenerator.generateMockPaperData(),
            title: "模拟行测样卷.pdf",
            seamless: true
        ) {
            let q1Rect = GradingEngine.resolveQuestionCanvasRect(questionNumber: 1, strokeBox: nil, slices: loaded.slices)
            XCTAssertGreaterThanOrEqual(q1Rect.height, 200)
        }
    }

    @MainActor
    func testSpacedReviewStoreProgressionResetAndDiskPersistence() throws {
        let dir = makeTempDir("spaced")
        let store = SpacedReviewStore(directoryURL: dir)
        let baseDate = Date(timeIntervalSince1970: 1_765_000_000)

        let item = SpacedReviewItem(
            id: "sr_1",
            paperHash: "p1",
            paperTitle: "样卷.pdf",
            questionId: "q001",
            questionLabel: "第 1 题",
            moduleTag: "资料分析",
            canvasRect: CodableRect(CGRect(x: 50, y: 100, width: 600, height: 180)),
            wrongOption: "A",
            correctOption: "B",
            errorReason: "方向写反",
            stage: 0,
            dueAt: Int64((baseDate.timeIntervalSince1970 * 1000.0).rounded())
        )
        try store.upsertItem(item)
        XCTAssertEqual(store.dueItems(asOf: baseDate).count, 1)

        // 1) stage 0 做对 -> stage 1 (+3天)
        let after1 = try XCTUnwrap(try store.recordOutcome(itemId: "sr_1", mastered: true, now: baseDate))
        XCTAssertEqual(after1.stage, 1)
        XCTAssertEqual(after1.dueAt, Int64((baseDate.timeIntervalSince1970 * 1000.0).rounded()) + 3 * SpacedReviewStore.oneDayMs)

        // 2) stage 1 做对 -> stage 2 (+7天)
        let day3 = baseDate.addingTimeInterval(3 * 86_400)
        let after2 = try XCTUnwrap(try store.recordOutcome(itemId: "sr_1", mastered: true, now: day3))
        XCTAssertEqual(after2.stage, 2)
        XCTAssertEqual(after2.dueAt, Int64((day3.timeIntervalSince1970 * 1000.0).rounded()) + 7 * SpacedReviewStore.oneDayMs)

        // 3) stage 2 仍卡壳 -> 重置回 stage 0 (+1天)
        let day10 = day3.addingTimeInterval(7 * 86_400)
        let afterFail = try XCTUnwrap(try store.recordOutcome(itemId: "sr_1", mastered: false, now: day10))
        XCTAssertEqual(afterFail.stage, 0)
        XCTAssertEqual(afterFail.dueAt, Int64((day10.timeIntervalSince1970 * 1000.0).rounded()) + SpacedReviewStore.oneDayMs)

        // 4) 连续推进到 stage 3 已掌握，移出到期队列并在重加载后持久化
        let d11 = day10.addingTimeInterval(86_400)
        _ = try store.recordOutcome(itemId: "sr_1", mastered: true, now: d11)
        _ = try store.recordOutcome(itemId: "sr_1", mastered: true, now: d11.addingTimeInterval(3 * 86_400))
        let mastered = try XCTUnwrap(try store.recordOutcome(itemId: "sr_1", mastered: true, now: d11.addingTimeInterval(10 * 86_400)))
        XCTAssertEqual(mastered.stage, 3)
        XCTAssertTrue(mastered.isMastered)
        XCTAssertTrue(store.dueItems(asOf: d11.addingTimeInterval(30 * 86_400)).isEmpty)

        let reloaded = SpacedReviewStore(directoryURL: dir)
        XCTAssertEqual(reloaded.items.count, 1)
        XCTAssertTrue(reloaded.items[0].isMastered)
    }

    @MainActor
    func testMistakeBookPDFExporterGeneratesValidMultiPagePDF() throws {
        let libDir = makeTempDir("lib")
        let library = PaperLibrary(baseURL: libDir)
        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        let imported = try library.importPaper(pdfData: pdfData, title: "模拟行测样卷.pdf", pageCount: 3)

        let items = [
            SpacedReviewItem(
                paperHash: imported.record.paperHash,
                paperTitle: imported.record.paperTitle,
                questionId: "q001",
                questionLabel: "第 1 题",
                moduleTag: "资料分析",
                canvasRect: CodableRect(CGRect(x: 42, y: 484, width: 700, height: 204)),
                wrongOption: "A",
                correctOption: "B",
                errorReason: "基准年份箭头方向写反",
                stage: 0,
                dueAt: 0
            ),
            SpacedReviewItem(
                paperHash: "missing_offline_hash",
                paperTitle: "离线占位真题.pdf",
                questionId: "q002",
                questionLabel: "第 2 题",
                moduleTag: "数量关系",
                canvasRect: CodableRect(CGRect(x: 42, y: 675, width: 700, height: 195)),
                wrongOption: "D",
                correctOption: "C",
                errorReason: "工程效率特值设小了",
                stage: 1,
                dueAt: 0
            )
        ]

        let exportedData = MistakeBookPDFExporter.exportPDFData(items: items, library: library)
        let doc = try XCTUnwrap(PDFDocument(data: exportedData))
        XCTAssertGreaterThanOrEqual(doc.pageCount, 2)
        let lastPageText = doc.page(at: doc.pageCount - 1)?.string ?? ""
        XCTAssertTrue(lastPageText.contains("参考答案与历史错因提示"))
        XCTAssertTrue(lastPageText.contains("基准年份箭头方向写反"))
    }
}