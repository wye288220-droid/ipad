import XCTest
import PDFKit
import UIKit
@testable import ExamPad

final class V20BookStoryboardLiveDocsTests: XCTestCase {
    private func makeClock(wallStart: Int64 = 1_775_000_000_000, monoStart: Int64 = 20_000) -> (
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

    private func makeTempDir(_ suffix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exampad_v20_\(suffix)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeMultiPagePDF(pageTexts: [String]) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        return renderer.pdfData { ctx in
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 6
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: UIColor.black,
                .paragraphStyle: para
            ]
            for txt in pageTexts {
                ctx.beginPage()
                (txt as NSString).draw(in: CGRect(x: 42, y: 48, width: 510, height: 740), withAttributes: attrs)
            }
        }
    }

    // 1. 分章书解析、最近训练章节置顶、目录顺序切换与实心绿圆圈计数
    @MainActor
    func testBookChaptersParsingSortingRecentFirstAndGreenCircleCounts() throws {
        let singleMockData = MockExamPDFGenerator.generateMockPaperData(title: "单卷模考.pdf")
        XCTAssertTrue(BookChapterParser.parseChapters(fromData: singleMockData).isEmpty, "单卷少页模考应返回空分章数组")

        let sixPageBook = makeMultiPagePDF(pageTexts: [
            "第一章 基期与现期计算\n1. 某地区 2024 年总产值为 1200 亿元。",
            "第一章 习题巩固\n2. 请计算基期差值。",
            "第二章 两期比重差与平均数\n3. 2025 年高技术产业占比 16.4%。",
            "第二章 进阶训练\n4. 比较两期倍数变动。",
            "第三章 资料分析工程误差预算\n5. 选项精度 0.5% 的截位选择。",
            "第三章 综合实战\n6. 求平均增长率。"
        ])
        let parsedChapters = BookChapterParser.parseChapters(fromData: sixPageBook)
        XCTAssertGreaterThanOrEqual(parsedChapters.count, 3)
        XCTAssertEqual(parsedChapters[0].startPage, 1)

        let dir = makeTempDir("chapters")
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = PaperLibrary(baseURL: dir)
        let imported = try library.importPaper(pdfData: sixPageBook, title: "行测母式大全.pdf", pageCount: 6)
        let hash = imported.record.paperHash
        XCTAssertGreaterThanOrEqual(imported.record.chapters.count, 3)

        let ch0 = imported.record.chapters[0]
        let ch1 = imported.record.chapters[1]

        // ch0 已完成 3 次，ch1 最近才完成 1 次；单卷无分章应返回总计数 4
        let nowMs: Int64 = 1_775_000_500_000
        for i in 0..<3 {
            let sid = "s_ch0_\(i)"
            let meta = SessionMeta(
                sessionId: sid,
                mode: .practice,
                answerInputMode: "handwriting_ai",
                startTs: nowMs - Int64(10 - i) * 100_000,
                endTs: nowMs - Int64(10 - i) * 100_000 + 30_000,
                timeLimitMs: nil,
                paperHash: hash,
                paperTitle: "行测母式大全.pdf",
                layoutMap: [],
                strokeStyles: [:],
                chapterId: ch0.id,
                chapterTitle: ch0.title
            )
            try library.saveSessionSnapshot(SessionSnapshot(
                session: meta,
                questionIds: ["q001"],
                events: [],
                flushedAtTs: meta.endTs!,
                updatedAt: meta.endTs!
            ))
        }
        let ch1Meta = SessionMeta(
            sessionId: "s_ch1_recent",
            mode: .strictExam,
            answerInputMode: "handwriting_ai",
            startTs: nowMs - 20_000,
            endTs: nowMs,
            timeLimitMs: nil,
            paperHash: hash,
            paperTitle: "行测母式大全.pdf",
            layoutMap: [],
            strokeStyles: [:],
            chapterId: ch1.id,
            chapterTitle: ch1.title
        )
        try library.saveSessionSnapshot(SessionSnapshot(
            session: ch1Meta,
            questionIds: ["q003"],
            events: [],
            flushedAtTs: nowMs,
            updatedAt: nowMs
        ))

        XCTAssertEqual(library.completionCount(forPaperHash: hash, chapterId: ch0.id), 3)
        XCTAssertEqual(library.completionCount(forPaperHash: hash, chapterId: ch1.id), 1)
        XCTAssertEqual(library.completionCount(forPaperHash: hash), 4)

        let liveBook = try XCTUnwrap(library.papers.first(where: { $0.paperHash == hash }))
        let recentSorted = library.sortedChapters(for: liveBook, recentFirst: true)
        XCTAssertEqual(recentSorted.first?.id, ch1.id, "默认最近优先应将最近练习的章节排在第一位")

        let catalogSorted = library.sortedChapters(for: liveBook, recentFirst: false)
        XCTAssertEqual(catalogSorted.first?.id, ch0.id, "目录顺序应还原章节原始顺序")
    }

    // 2. 书本绑定答案 PDF 持久化与按题号提取解析文本 + 页图
    @MainActor
    func testBindAnswerPDFAndExtractQuestionExplanation() throws {
        let dir = makeTempDir("bind_answer")
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = PaperLibrary(baseURL: dir)

        let bookData = MockExamPDFGenerator.generateMockPaperData(title: "母式题库.pdf")
        let imported = try library.importPaper(pdfData: bookData, title: "母式题库.pdf", pageCount: 3)

        let answerData = makeMultiPagePDF(pageTexts: [
            "第1题\n【答案】B\n解析：2024年与2025年相比为逆向基准，15.7% - 16.4% = -0.7%，选下降 0.7 个百分点。\n\n第2题\n【答案】C\n解析：11.2% 近似 1/9，基期差值通过三位有效数字截位误差低于 0.4%，锁定 C 项。"
        ])
        let ansHash = try library.bindAnswerPDF(
            toPaperHash: imported.record.paperHash,
            answerPdfData: answerData,
            answerTitle: "母式题库·参考答案解析.pdf"
        )
        XCTAssertFalse(ansHash.isEmpty)

        library.reload()
        let updated = try XCTUnwrap(library.papers.first(where: { $0.paperHash == imported.record.paperHash }))
        XCTAssertEqual(updated.answerPdfHash, ansHash)
        XCTAssertEqual(updated.answerPdfTitle, "母式题库·参考答案解析.pdf")
        XCTAssertEqual(library.loadAnswerPDFData(forPaperHash: updated.paperHash), answerData)

        let excerpt2 = try XCTUnwrap(BookChapterParser.extractAnswerExcerpt(answerPDFData: answerData, questionNumber: 2))
        XCTAssertEqual(excerpt2.pageIndex, 1)
        XCTAssertTrue(excerpt2.text.contains("第2题"))
        XCTAssertTrue(excerpt2.text.contains("1/9"))
        XCTAssertNotNil(excerpt2.pageImage)
    }

    // 3. PDFStripRenderer 支持按单章 pageRange 切片加载（无需渲染整本书）
    func testPDFStripRendererLoadsSingleChapterPageRange() throws {
        let sixPageBook = makeMultiPagePDF(pageTexts: [
            "第1页 第一章", "第2页 第一章练习", "第3页 第二章开始",
            "第4页 第二章练习", "第5页 第三章开始", "第6页 第三章总结"
        ])
        let fullLoaded = try XCTUnwrap(PDFStripRenderer.loadPaper(pdfData: sixPageBook, title: "全书.pdf", seamless: true))
        XCTAssertEqual(fullLoaded.slices.count, 6)

        let chapterLoaded = try XCTUnwrap(PDFStripRenderer.loadPaper(
            pdfData: sixPageBook,
            title: "全书.pdf",
            seamless: true,
            pageRange: 3...4
        ))
        XCTAssertEqual(chapterLoaded.slices.count, 2)
        XCTAssertEqual(chapterLoaded.slices.map(\.block.pageIndex), [3, 4])
        XCTAssertEqual(chapterLoaded.paperHash, fullLoaded.paperHash)
        XCTAssertLessThan(chapterLoaded.totalCanvasHeight, fullLoaded.totalCanvasHeight)
    }

    // 4. 无感三段耗时拆解：准确分离读题找数、建模停顿(>=6s)、草稿计算与涂改返工
    @MainActor
    func testThreePhaseTimeBreakdownSeparatesReadingModelingAndCalculation() throws {
        let clock = makeClock()
        let loaded = try XCTUnwrap(PDFStripRenderer.loadPaper(
            pdfData: MockExamPDFGenerator.generateMockPaperData(),
            title: "三段耗时样卷.pdf",
            seamless: true
        ))
        let q1 = try XCTUnwrap(loaded.questionAnchors.first(where: { $0.questionNumber == 1 }))
        let y1 = Double(q1.canvasRect.midY)

        let store = SessionStore(
            mode: .practice,
            paperHash: loaded.paperHash,
            paperTitle: loaded.paperTitle,
            layoutMap: loaded.layoutMap,
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )
        store.setPaper(paperHash: loaded.paperHash, paperTitle: loaded.paperTitle, layoutMap: loaded.layoutMap, loadedPDF: loaded)
        _ = store.start()

        // 10s 读题找数
        clock.advance(10_000)
        // 第一笔（写 2s）
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 700, y: y1), StrokeSample(ts: clock.wall() + 2_000, x: 780, y: y1 + 10)],
            style: PenSlot.fine.defaultStyle()
        )
        clock.advance(2_000)

        // 12s 建模卡顿长停顿
        clock.advance(12_000)

        // 返工笔迹 + 擦除 + 最终作答笔迹
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 700, y: y1 + 40), StrokeSample(ts: clock.wall() + 1_500, x: 770, y: y1 + 45)],
            style: PenSlot.fine.defaultStyle()
        )
        clock.advance(3_000)
        _ = store.eraseAtRect([685, y1 + 25, 795, y1 + 65])
        clock.advance(2_000)
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 1060, y: y1 + 20), StrokeSample(ts: clock.wall() + 1_500, x: 1180, y: y1 + 20)],
            style: PenSlot.bold.defaultStyle(boldColorHex: "#1d4ed8")
        )
        _ = store.selectAnswer(.B)
        _ = store.end(reason: .manual)

        let storyboard = SceneStoryboardEngine.analyze(
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionAnchors: loaded.questionAnchors,
            questionIds: store.questionIds
        )

        let b1 = try XCTUnwrap(storyboard.breakdowns.first(where: { $0.questionId == "q001" }))
        XCTAssertGreaterThanOrEqual(b1.readingLocatingMs, 8_000)
        XCTAssertGreaterThanOrEqual(b1.modelingPauseMs, 10_000)
        XCTAssertGreaterThan(b1.calculationScratchMs, 0)
        XCTAssertGreaterThan(b1.reworkEraseMs, 0)
        XCTAssertEqual(b1.eraseCount, 1)
        XCTAssertGreaterThanOrEqual(b1.longPauseCount, 1)
        XCTAssertFalse(storyboard.moduleRadars.isEmpty)
        XCTAssertFalse(storyboard.moduleRadars[0].bottleneckDiagnosis.isEmpty)
    }

    // 5. 做题场景剧本 + ①②③ 角标 + 涂改前/后对比图 + 活文档注入写入 ZIP 包（同时保持 events.jsonl 零破坏）
    @MainActor
    func testSceneStoryboardAndZipExportIncludeNumberedStepsAndLiveDocs() throws {
        let clock = makeClock()
        let loaded = try XCTUnwrap(PDFStripRenderer.loadPaper(
            pdfData: MockExamPDFGenerator.generateMockPaperData(),
            title: "剧本导出样卷.pdf",
            seamless: true
        ))
        let q1 = try XCTUnwrap(loaded.questionAnchors.first(where: { $0.questionNumber == 1 }))
        let y1 = Double(q1.canvasRect.midY)

        let store = SessionStore(
            mode: .practice,
            paperHash: loaded.paperHash,
            paperTitle: loaded.paperTitle,
            layoutMap: loaded.layoutMap,
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )
        store.startFreshPaperSession(
            mode: .practice,
            timeLimitMs: nil,
            loaded: loaded,
            chapterId: "ch_02",
            chapterTitle: "第二章 两期比重估算"
        )
        _ = store.start()
        clock.advance(5_000)
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 660, y: y1), StrokeSample(ts: clock.wall() + 100, x: 750, y: y1 + 8)],
            style: PenSlot.fine.defaultStyle()
        )
        _ = store.eraseAtRect([640, y1 - 15, 770, y1 + 25])
        clock.advance(11_000)
        _ = store.addStroke(
            samples: [StrokeSample(ts: clock.wall(), x: 1060, y: y1 + 15), StrokeSample(ts: clock.wall() + 100, x: 1180, y: y1 + 25)],
            style: PenSlot.bold.defaultStyle(boldColorHex: "#1d4ed8")
        )
        _ = store.end(reason: .manual)

        let zipData = try store.exportZipData(
            liveDocsContext: "# LIVE_DOCS_TEST_MARKER\n逻辑构建者 4 段协议",
            answerExcerptProvider: { qNum in qNum == 1 ? "【答案】B（15.7% - 16.4% = -0.7%）" : nil }
        )
        let zipText = String(decoding: zipData, as: UTF8.self)
        XCTAssertTrue(zipText.contains("session.json"))
        XCTAssertTrue(zipText.contains("events.jsonl"))
        XCTAssertTrue(zipText.contains("README_FOR_AI.md"))
        XCTAssertTrue(zipText.contains("annotated_review.pdf"))
        XCTAssertTrue(zipText.contains("pages/page_01_annotated.jpg"))
        XCTAssertTrue(zipText.contains("pages/q01_before_after.jpg"), "存在擦除返工的题目应额外打包涂改前后对比图")
        XCTAssertTrue(zipText.contains("LIVE_DOCS_TEST_MARKER"))
        XCTAssertTrue(zipText.contains("①"))
        XCTAssertTrue(zipText.contains("读题"))
        XCTAssertTrue(zipText.contains("建模"))
        XCTAssertTrue(zipText.contains("配套答案解析参考"))
        XCTAssertTrue(zipText.contains("\"chapterId\" : \"ch_02\""))

        // 优雅降级：无 PDF 时仅输出 3 个核心数据/文本文件不崩
        let noPdfStore = SessionStore(mode: .practice, nowWallMsFn: clock.wall, nowMonoMsFn: clock.mono)
        _ = noPdfStore.start()
        _ = noPdfStore.end(reason: .manual)
        let miniZip = try noPdfStore.exportZipData()
        let miniText = String(decoding: miniZip, as: UTF8.self)
        XCTAssertTrue(miniText.contains("README_FOR_AI.md"))
        XCTAssertFalse(miniText.contains("annotated_review.pdf"))
    }

    // 6. 外置活文档三件套持久化热更新、AI 回复沉淀母式 & Kimi 预设检查
    @MainActor
    func testLiveDocsHotUpdatePersistenceAndKimiPreset() throws {
        let dir = makeTempDir("livedocs")
        defer { try? FileManager.default.removeItem(at: dir) }

        let docs = LiveDocsStore(directoryURL: dir)
        XCTAssertTrue(docs.personaPromptMarkdown.contains("逻辑构建者"))
        XCTAssertTrue(docs.methodMemoryMarkdown.contains("两期比重"))
        XCTAssertTrue(docs.progressStateMarkdown.contains("progress_state.md"))

        let customPersona = "# 热更新角色协议\n请用工程量纲法先验 2 步直锁。"
        try docs.saveDoc(.personaPrompt, content: customPersona)

        try docs.appendMethodFromAIReply(
            questionLabel: "第 3 题",
            replyContent: "1. 量纲分析\n```formula\n列式：增量 = 现期 × r / (1 + r)\n```\n防错：注意正负号。"
        )

        let docsReloaded = LiveDocsStore(directoryURL: dir)
        XCTAssertTrue(docsReloaded.personaPromptMarkdown.contains("热更新角色协议"))
        XCTAssertTrue(docsReloaded.methodMemoryMarkdown.contains("增量 = 现期 × r / (1 + r)"))

        let mdImport = Data("# 导入新母式\n- 十字交叉母式\n".utf8)
        try docsReloaded.importMarkdown(for: .methodMemory, data: mdImport)
        XCTAssertTrue(docsReloaded.methodMemoryMarkdown.contains("十字交叉母式"))

        let merged = docsReloaded.buildInjectedContext(
            memoryContext: "错因：易忽略上年基准",
            answerExcerpt: "第 1 题选 B"
        )
        XCTAssertTrue(merged.contains("热更新角色协议"))
        XCTAssertTrue(merged.contains("十字交叉母式"))
        XCTAssertTrue(merged.contains("第 1 题选 B"))

        // 验证 Kimi 预设已加入 OpenAI 兼容快捷入口且同步切至非 gpt-4o 默认模型 + personaPrompt 无多余反引号转义
        let kimiPreset = AIAPIProvider.openAICompatibleQuickPresets.first(where: {
            $0.name == "Kimi" && $0.baseURL == "https://api.moonshot.cn/v1"
        })
        XCTAssertNotNil(kimiPreset)
        XCTAssertEqual(kimiPreset?.defaultModel, "moonshot-v1-8k")
        XCTAssertNotEqual(kimiPreset?.defaultModel, "gpt-4o")
        XCTAssertTrue(AIAPIProvider.openAICompatibleQuickPresets.allSatisfy { !$0.defaultModel.isEmpty })

        let freshDocs = LiveDocsStore(directoryURL: makeTempDir("livedocs_tpl"))
        XCTAssertTrue(freshDocs.personaPromptMarkdown.contains("```formula"))
        XCTAssertFalse(freshDocs.personaPromptMarkdown.contains("````"))
    }
}