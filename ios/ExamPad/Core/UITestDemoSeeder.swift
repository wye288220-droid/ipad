import Foundation
import CoreGraphics

/// UI 测试与首次体验演示数据注入器（纯本地 documents 目录，仅在 -UITestV14SeedDemo / -UITestV13SeedDemo 启动参数下自动触发）
@MainActor
public enum UITestDemoSeeder {
    private static var hasSeededInProcess = false

    public static func seedIfNeeded(
        library: PaperLibrary,
        memoryStore: LearningMemoryStore,
        themeSettings: ThemeSettings? = nil,
        answerKeyStore: AnswerKeyStore? = nil,
        spacedReviewStore: SpacedReviewStore? = nil,
        typeMasteryStore: TypeMasteryStore? = nil,
        now: Date = Date()
    ) {
        let args = ProcessInfo.processInfo.arguments
        let isV20 = args.contains("-UITestV20SeedDemo") || args.contains("-UITestV20StoryboardPreview")
        let isV19 = args.contains("-UITestV19SeedDemo") || args.contains("-UITestV19DarkLaunchModal")
        let isV18 = args.contains("-UITestV18SeedDemo")
        let isV17 = args.contains("-UITestV17SeedDemo")
        let isV16 = args.contains("-UITestV16SeedDemo")
        let isV15 = args.contains("-UITestV15SeedDemo")
        let isV14 = args.contains("-UITestV14SeedDemo")
        let isV13 = args.contains("-UITestV13SeedDemo")
        guard isV20 || isV19 || isV18 || isV17 || isV16 || isV15 || isV14 || isV13 else { return }
        guard !hasSeededInProcess else { return }
        hasSeededInProcess = true

        if isV14 || isV15 || isV16 || isV17 || isV18 || isV19 || isV20 {
            themeSettings?.theme = args.contains("-UITestV19DarkLaunchModal") ? .dark : .light
            PencilOnlySettings.setEnabled(true)
        }
        if isV20 {
            PenNibStyle.pen.save()
            try? KeychainHelper().saveKey("sk-uitest-v20-deepseek-demo", for: .deepseek)
            let v20Config = AIReviewConfig(
                preferredMode: .apiDirect,
                apiProvider: .deepseek,
                baseURL: AIAPIProvider.deepseek.defaultBaseURL,
                model: "deepseek-chat",
                recentCustomModels: [AIAPIProvider.deepseek.rawValue: ["deepseek-chat", "deepseek-reasoner"]]
            )
            v20Config.save()
        } else if isV19 {
            PenNibStyle.pen.save()
            // 初始设为 cliGateway，但钥匙串预先存有 DeepSeek Key，用于在 UI 截屏中实证点击「保存 API 配置」后自动切为 API 直连
            try? KeychainHelper().saveKey("sk-uitest-v19-deepseek-demo", for: .deepseek)
            let v19Config = AIReviewConfig(
                preferredMode: .cliGateway,
                apiProvider: .deepseek,
                baseURL: AIAPIProvider.deepseek.defaultBaseURL,
                model: "deepseek-chat",
                recentCustomModels: [AIAPIProvider.deepseek.rawValue: ["deepseek-chat", "deepseek-reasoner"]]
            )
            v19Config.save()
        } else if isV18 {
            PenNibStyle.pen.save()
            let v18Config = AIReviewConfig(
                preferredMode: .apiDirect,
                apiProvider: .deepseek,
                baseURL: AIAPIProvider.deepseek.defaultBaseURL,
                model: "deepseek-v4-preview",
                recentCustomModels: [AIAPIProvider.deepseek.rawValue: ["deepseek-v4-preview"]]
            )
            v18Config.save()
        }

        let mockPdfData = MockExamPDFGenerator.generateMockPaperData()
        guard let loadedMock = PDFStripRenderer.loadPaper(
            pdfData: mockPdfData,
            title: "模拟行测样卷.pdf",
            seamless: true
        ) else { return }

        if let res = try? library.importPaper(pdfData: mockPdfData, title: loadedMock.paperTitle, pageCount: loadedMock.slices.count) {
            if isV20 {
                let ansData = MockExamPDFGenerator.generateMockPaperData(title: "模拟行测样卷·工程思维答案解析.pdf")
                try? library.bindAnswerPDF(toPaperHash: res.record.paperHash, answerPdfData: ansData, answerTitle: "模拟行测样卷·工程思维答案解析.pdf")
            }
            seedSessionsAndWorkspaceStrokes(
                library: library,
                primaryHash: res.record.paperHash,
                primaryTitle: res.record.paperTitle,
                layoutMap: loadedMock.layoutMap,
                isV20: isV20,
                now: now
            )
        }

        if isV20 {
            seedV20BookChapters(library: library, layoutMap: loadedMock.layoutMap, now: now)
        }

        if library.papers.count < 3 {
            let secondaryTitle = "2026 国考副省级模考卷.pdf"
            let secData = MockExamPDFGenerator.generateMockPaperData(title: secondaryTitle)
            _ = try? library.importPaper(pdfData: secData, title: secondaryTitle, pageCount: 3)

            let drillTitle = "资料分析速算百化分专项.pdf"
            let drillData = MockExamPDFGenerator.generateMockPaperData(title: drillTitle)
            _ = try? library.importPaper(pdfData: drillData, title: drillTitle, pageCount: 3)
        }

        seedMemoryAndLedger(
            memoryStore: memoryStore,
            loadedMock: loadedMock,
            isV20: isV20,
            now: now
        )

        if isV16 || isV17 || isV18 || isV19 || isV20 {
            seedV16GradingAndSpacedReview(
                loadedMock: loadedMock,
                answerKeyStore: answerKeyStore,
                spacedReviewStore: spacedReviewStore,
                now: now
            )
        }

        if isV17 || isV18 || isV19 || isV20 {
            seedV17TypeMasteryAndVoice(
                loadedMock: loadedMock,
                memoryStore: memoryStore,
                typeMasteryStore: typeMasteryStore ?? TypeMasteryStore.shared,
                now: now
            )
        }

        if isV20 {
            LiveDocsStore.shared.refreshProgressState(
                library: library,
                typeMasteryStore: typeMasteryStore ?? TypeMasteryStore.shared,
                recentBreakdowns: [
                    QuestionTimeBreakdown(
                        questionId: "q001",
                        questionLabel: "第 1 题",
                        moduleTag: "资料分析",
                        pageIndex: 1,
                        totalMs: 42_000,
                        readingLocatingMs: 12_000,
                        modelingPauseMs: 11_000,
                        calculationScratchMs: 19_000,
                        reworkEraseMs: 4_000,
                        eraseCount: 1,
                        longPauseCount: 1,
                        steps: []
                    )
                ],
                latestChapterLabel: "资料分析逻辑母式 1000 题.pdf · 第二章 两期比重与极速估算"
            )
        }
    }

    private static func seedSessionsAndWorkspaceStrokes(
        library: PaperLibrary,
        primaryHash: String,
        primaryTitle: String,
        layoutMap: [LayoutBlock],
        isV20: Bool = false,
        now: Date
    ) {
        let calendar = StudyDashboardMetrics.defaultCalendar
        let todayStart = calendar.startOfDay(for: now)
        let dayMs = { (daysAgo: Int, hourOffset: Int) -> Int64 in
            let d = calendar.date(byAdding: .day, value: -daysAgo, to: todayStart) ?? todayStart
            let h = calendar.date(byAdding: .hour, value: hourOffset, to: d) ?? d
            return Int64((h.timeIntervalSince1970 * 1000.0).rounded())
        }

        // 近 6 天连续打卡 + 第 10 天历史记录，呈现 6 天连续打卡与多色热力分布
        let historicalSpecs: [(daysAgo: Int, durationMin: Int, title: String, ended: Bool)] = [
            (10, 42, "2026 国考副省级模考卷.pdf", true),
            (5, 28, "资料分析速算百化分专项.pdf", true),
            (4, 36, "2026 国考副省级模考卷.pdf", true),
            (3, 52, "资料分析速算百化分专项.pdf", true),
            (2, 65, "2026 国考副省级模考卷.pdf", true),
            (1, 34, "资料分析速算百化分专项.pdf", true)
        ]

        for (idx, item) in historicalSpecs.enumerated() {
            let sid = String(format: "s_demo_hist_%02d", idx + 1)
            if library.loadSessionSnapshot(sessionId: sid) != nil { continue }
            let start = dayMs(item.daysAgo, 19)
            let end = start + Int64(item.durationMin * 60 * 1000)
            let meta = SessionMeta(
                sessionId: sid,
                mode: .practice,
                answerInputMode: "handwriting_ai",
                startTs: start,
                endTs: item.ended ? end : nil,
                timeLimitMs: nil,
                paperHash: primaryHash,
                paperTitle: item.title,
                layoutMap: layoutMap,
                strokeStyles: [:]
            )
            let startEv = ExamEvent(
                eventId: "ev_hist_\(idx)_1",
                ts: start,
                activeQuestionId: "q001",
                payload: .sessionStart(mode: .practice, timeLimitMs: nil)
            )
            let endEv = ExamEvent(
                eventId: "ev_hist_\(idx)_2",
                ts: end,
                activeQuestionId: "q001",
                payload: .sessionEnd(reason: .manual)
            )
            let snap = SessionSnapshot(
                session: meta,
                questionIds: ["q001", "q002", "q003"],
                events: [startEv, endEv],
                flushedAtTs: end,
                updatedAt: end
            )
            try? library.saveSessionSnapshot(snap)
        }

        // 今日活跃场次（关联模拟行测样卷，含多采样点钢笔笔锋笔迹 + 判分作答样本）
        let activeSid = "s_demo_active_v14"
        if library.loadSessionSnapshot(sessionId: activeSid) == nil {
            let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
            let startTs = max(dayMs(0, 0), nowMs - 260_000)
            var simOffsetMs: Int64 = 15_000
            let tempStore = SessionStore(
                sessionId: activeSid,
                mode: .strictExam,
                timeLimitMs: 120 * 60 * 1000,
                paperHash: primaryHash,
                paperTitle: primaryTitle,
                layoutMap: layoutMap,
                questionIds: ["q001", "q002", "q003", "q004", "q005"],
                nowWallMsFn: { startTs + simOffsetMs },
                nowMonoMsFn: { 10_000 + simOffsetMs }
            )
            _ = tempStore.start()

            if isV20 {
                // v2.0: 第 1 页分布早(蓝)→中(紫)→晚(红)清晰时间序列，含 1 次 >=30s 长停顿 + 右侧草稿同点位 2 次涂改热区 + 第 2 题笔迹位于右侧草稿留白区
                let readStroke1: [StrokeSample] = [
                    StrokeSample(ts: startTs + 1_000, x: 676, y: 248, f: 0.45),
                    StrokeSample(ts: startTs + 1_300, x: 760, y: 248, f: 0.90),
                    StrokeSample(ts: startTs + 1_600, x: 855, y: 250, f: 0.65)
                ]
                _ = tempStore.addStroke(samples: readStroke1, style: PenSlot.bold.defaultStyle(boldColorHex: "#1d4ed8"), layer: .onQuestion)

                let readStroke2: [StrokeSample] = [
                    StrokeSample(ts: startTs + 6_000, x: 1390, y: 446, f: 0.40),
                    StrokeSample(ts: startTs + 6_400, x: 1460, y: 448, f: 0.88)
                ]
                _ = tempStore.addStroke(samples: readStroke2, style: PenSlot.fine.defaultStyle(), layer: .onQuestion)

                // 停顿后在右侧草稿区同一热点连续起笔并涂改 2 次（触发红虚线返工框 + 涂改 2 笔徽标）
                simOffsetMs = 39_000
                _ = tempStore.addStroke(samples: [
                    StrokeSample(ts: startTs + simOffsetMs, x: 1420, y: 510, f: 0.65),
                    StrokeSample(ts: startTs + simOffsetMs + 300, x: 1538, y: 514, f: 0.95)
                ], style: PenSlot.fine.defaultStyle(), layer: .scratch)
                _ = tempStore.eraseAtRect([1405, 498, 1552, 528])

                simOffsetMs = 44_000
                _ = tempStore.addStroke(samples: [
                    StrokeSample(ts: startTs + simOffsetMs, x: 1420, y: 524, f: 0.65),
                    StrokeSample(ts: startTs + simOffsetMs + 300, x: 1542, y: 528, f: 0.95)
                ], style: PenSlot.fine.defaultStyle(), layer: .scratch)
                _ = tempStore.eraseAtRect([1405, 508, 1556, 542])

                // 长停顿（距第 2 笔 6.4s 约 48s >= 30s 默认阈值，触发橙色「停 48s」气泡与长停顿计数）后进入紫→红阶段推演
                simOffsetMs = 54_000
                _ = tempStore.addStroke(samples: [
                    StrokeSample(ts: startTs + simOffsetMs, x: 1420, y: 576, f: 0.72),
                    StrokeSample(ts: startTs + simOffsetMs + 400, x: 1564, y: 580, f: 1.00)
                ], style: PenSlot.bold.defaultStyle(boldColorHex: "#111827"), layer: .scratch)

                simOffsetMs = 72_000
                _ = tempStore.addStroke(samples: [
                    StrokeSample(ts: startTs + simOffsetMs, x: 1420, y: 616, f: 0.60),
                    StrokeSample(ts: startTs + simOffsetMs + 350, x: 1548, y: 620, f: 0.92)
                ], style: PenSlot.bold.defaultStyle(boldColorHex: "#1d4ed8"), layer: .scratch)

                simOffsetMs = 90_000
                _ = tempStore.addStroke(samples: [
                    StrokeSample(ts: startTs + simOffsetMs, x: 1495, y: 650, f: 0.45),
                    StrokeSample(ts: startTs + simOffsetMs + 200, x: 1516, y: 664, f: 1.00),
                    StrokeSample(ts: startTs + simOffsetMs + 400, x: 1548, y: 636, f: 0.55)
                ], style: PenSlot.bold.defaultStyle(boldColorHex: "#dc2626"), layer: .scratch)

                simOffsetMs = 92_000
                _ = tempStore.selectAnswer(.A) // 第 1 题错选 A（正解 B）

                // 第 2 题：置于右侧草稿空白区（避开题干 "2025" 文字且上移进视口），呈现梯度终点纯红末笔
                _ = tempStore.switchToQuestion("q002", isRollback: false)
                simOffsetMs = 104_000
                _ = tempStore.addStroke(samples: [
                    StrokeSample(ts: startTs + simOffsetMs, x: 1420, y: 716, f: 0.50),
                    StrokeSample(ts: startTs + simOffsetMs + 350, x: 1546, y: 720, f: 0.96)
                ], style: PenSlot.bold.defaultStyle(boldColorHex: "#dc2626"), layer: .scratch)
                simOffsetMs = 112_000
                _ = tempStore.selectAnswer(.B)
            } else {
                // 1) 粗笔默认黑/白槽（#111827，在黑夜模式中渲染为真实纯白 #F4F4F5 钢笔笔迹）— 在第 1 页右半部分演示起收笔锋
                let whiteInkStroke1: [StrokeSample] = [
                    StrokeSample(ts: startTs + 1_000, x: 1060, y: 310, f: 0.30),
                    StrokeSample(ts: startTs + 1_030, x: 1105, y: 294, f: 0.88),
                    StrokeSample(ts: startTs + 1_060, x: 1168, y: 292, f: 1.15),
                    StrokeSample(ts: startTs + 1_090, x: 1226, y: 312, f: 1.00),
                    StrokeSample(ts: startTs + 1_120, x: 1205, y: 344, f: 0.80),
                    StrokeSample(ts: startTs + 1_150, x: 1135, y: 350, f: 0.65),
                    StrokeSample(ts: startTs + 1_180, x: 1068, y: 330, f: 0.28)
                ]
                _ = tempStore.addStroke(samples: whiteInkStroke1, style: PenSlot.bold.defaultStyle(boldColorHex: "#111827"))

                // 2) 细笔（黑夜模式下为柔白 #E4E4E7）— 演算横线与钢笔起收笔尖
                let fineWhiteStroke: [StrokeSample] = [
                    StrokeSample(ts: startTs + 2_200, x: 1060, y: 392, f: 0.25),
                    StrokeSample(ts: startTs + 2_240, x: 1118, y: 386, f: 0.92),
                    StrokeSample(ts: startTs + 2_280, x: 1185, y: 384, f: 1.10),
                    StrokeSample(ts: startTs + 2_320, x: 1255, y: 390, f: 0.78),
                    StrokeSample(ts: startTs + 2_360, x: 1308, y: 396, f: 0.25)
                ]
                _ = tempStore.addStroke(samples: fineWhiteStroke, style: PenSlot.fine.defaultStyle())

                // 3) 粗笔白色勾号（#111827 -> 黑夜 #F4F4F5）
                let whiteCheckStroke: [StrokeSample] = [
                    StrokeSample(ts: startTs + 3_500, x: 1076, y: 448, f: 0.32),
                    StrokeSample(ts: startTs + 3_530, x: 1100, y: 472, f: 0.96),
                    StrokeSample(ts: startTs + 3_560, x: 1122, y: 492, f: 1.22),
                    StrokeSample(ts: startTs + 3_590, x: 1166, y: 454, f: 0.95),
                    StrokeSample(ts: startTs + 3_620, x: 1214, y: 422, f: 0.58),
                    StrokeSample(ts: startTs + 3_650, x: 1246, y: 406, f: 0.22)
                ]
                _ = tempStore.addStroke(samples: whiteCheckStroke, style: PenSlot.bold.defaultStyle(boldColorHex: "#111827"))

                // 4) 粗笔亮蓝（#1d4ed8 -> 黑夜 #60A5FA）画箭头
                let blueStroke: [StrokeSample] = [
                    StrokeSample(ts: startTs + 4_500, x: 1252, y: 318, f: 0.35),
                    StrokeSample(ts: startTs + 4_540, x: 1292, y: 320, f: 1.05),
                    StrokeSample(ts: startTs + 4_580, x: 1332, y: 322, f: 0.85),
                    StrokeSample(ts: startTs + 4_610, x: 1312, y: 306, f: 0.30)
                ]
                _ = tempStore.addStroke(samples: blueStroke, style: PenSlot.bold.defaultStyle(boldColorHex: "#1d4ed8"))
                simOffsetMs += 42_000
                _ = tempStore.selectAnswer(.A) // 第 1 题错选 A（正解 B）

                // 第 2 题：耗时 96s + 2 次擦除后选对 B -> 触发卡壳蒙对标黄
                _ = tempStore.switchToQuestion("q002", isRollback: false)
                _ = tempStore.addStroke(samples: [StrokeSample(ts: startTs + simOffsetMs, x: 700, y: 740), StrokeSample(ts: startTs + simOffsetMs + 50, x: 740, y: 740)], style: PenSlot.fine.defaultStyle())
                _ = tempStore.eraseAtRect([680, 720, 760, 760])
                _ = tempStore.addStroke(samples: [StrokeSample(ts: startTs + simOffsetMs + 100, x: 700, y: 750), StrokeSample(ts: startTs + simOffsetMs + 150, x: 740, y: 750)], style: PenSlot.fine.defaultStyle())
                _ = tempStore.eraseAtRect([680, 730, 760, 770])
                simOffsetMs += 96_000
                _ = tempStore.selectAnswer(.B)
            }

            // 第 3 题：错选 A（正解 C）；第 4 题留空未答；第 5 题稳对 C
            _ = tempStore.switchToQuestion("q003", isRollback: false)
            simOffsetMs += 48_000
            _ = tempStore.selectAnswer(.A)
            _ = tempStore.switchToQuestion("q004", isRollback: false)
            simOffsetMs += 20_000
            _ = tempStore.switchToQuestion("q005", isRollback: false)
            simOffsetMs += 32_000
            _ = tempStore.selectAnswer(.C)
            _ = tempStore.switchToQuestion("q001", isRollback: false)

            try? library.saveSessionSnapshot(tempStore.makeSnapshot())
        }
    }

    private static func seedV20BookChapters(
        library: PaperLibrary,
        layoutMap: [LayoutBlock],
        now: Date
    ) {
        let bookTitle = "资料分析逻辑母式 1000 题.pdf"
        let bookData = MockExamPDFGenerator.generateMockPaperData(title: bookTitle)
        guard let bookRes = try? library.importPaper(pdfData: bookData, title: bookTitle, pageCount: 3) else { return }
        let bookHash = bookRes.record.paperHash
        let chapters: [BookChapter] = [
            BookChapter(id: "ch_01", title: "第一章 基期与现期母式映射", startPage: 1, endPage: 1, orderIndex: 0),
            BookChapter(id: "ch_02", title: "第二章 两期比重与增长率极速估算", startPage: 2, endPage: 2, orderIndex: 1),
            BookChapter(id: "ch_03", title: "第三章 综合表格工程误差预算", startPage: 3, endPage: 3, orderIndex: 2)
        ]
        try? library.updateChapters(forPaperHash: bookHash, chapters: chapters)
        let ansData = MockExamPDFGenerator.generateMockPaperData(title: "配套工程思维答案解析.pdf")
        try? library.bindAnswerPDF(toPaperHash: bookHash, answerPdfData: ansData, answerTitle: "配套工程思维答案解析.pdf")

        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let specs: [(sid: String, cid: String, ctitle: String, hoursAgo: Int64)] = [
            ("s_v20_ch1_1", "ch_01", "第一章 基期与现期母式映射", 72),
            ("s_v20_ch1_2", "ch_01", "第一章 基期与现期母式映射", 48),
            ("s_v20_ch1_3", "ch_01", "第一章 基期与现期母式映射", 24),
            ("s_v20_ch2_1", "ch_02", "第二章 两期比重与极速估算", 2)
        ]
        for item in specs {
            if library.loadSessionSnapshot(sessionId: item.sid) != nil { continue }
            let start = nowMs - item.hoursAgo * 3_600_000
            let end = start + 1_200_000
            let meta = SessionMeta(
                sessionId: item.sid,
                mode: .practice,
                answerInputMode: "handwriting_ai",
                startTs: start,
                endTs: end,
                timeLimitMs: nil,
                paperHash: bookHash,
                paperTitle: bookTitle,
                layoutMap: layoutMap,
                strokeStyles: [:],
                chapterId: item.cid,
                chapterTitle: item.ctitle
            )
            let ev1 = ExamEvent(eventId: "e_\(item.sid)_1", ts: start, activeQuestionId: "q001", payload: .sessionStart(mode: .practice, timeLimitMs: nil))
            let ev2 = ExamEvent(eventId: "e_\(item.sid)_2", ts: end, activeQuestionId: "q001", payload: .sessionEnd(reason: .manual))
            let snap = SessionSnapshot(
                session: meta,
                questionIds: ["q001", "q002", "q003"],
                events: [ev1, ev2],
                flushedAtTs: end,
                updatedAt: end
            )
            try? library.saveSessionSnapshot(snap)
        }
    }

    private static func seedMemoryAndLedger(
        memoryStore: LearningMemoryStore,
        loadedMock: LoadedPDFPaper,
        isV20: Bool = false,
        now: Date
    ) {
        if memoryStore.ledger.isEmpty {
            try? memoryStore.saveUserCustomNotes("1. 资料分析比重差先看方向再算数值，首位接近再精算。\n2. 数量关系优先设最小公倍数，少列高次方程。\n3. 判断推理注意因果倒置与偷换概念。")

            let cal = StudyDashboardMetrics.defaultCalendar
            let todayStart = cal.startOfDay(for: now)
            let dayMs = { (daysAgo: Int) -> Int64 in
                let d = cal.date(byAdding: .day, value: -daysAgo, to: todayStart) ?? todayStart
                return Int64((d.timeIntervalSince1970 * 1000.0).rounded()) + 36_000_000
            }

            let demoLedger: [MistakeLedgerEntry] = [
                MistakeLedgerEntry(
                    createdAt: dayMs(5),
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionLabel: "第 1 题（工程合作效率）",
                    moduleTag: "数量关系",
                    errorTags: ["特值未设整数"],
                    durationSec: 88,
                    pauseCount: 2,
                    eraseCount: 3,
                    summary: "直接按 1/12 + 1/18 设未知数，通分耗时过长。",
                    takeaway: "设工作总量为最小公倍数 36，效率比一目了然。"
                ),
                MistakeLedgerEntry(
                    createdAt: dayMs(4),
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionLabel: "第 2 题（加强削弱论证）",
                    moduleTag: "判断推理",
                    errorTags: ["因果倒置"],
                    durationSec: 62,
                    pauseCount: 1,
                    eraseCount: 2,
                    summary: "误把伴随现象当作原因，漏看对照实验组样本。",
                    takeaway: "先抓论点主谓宾，再核对实验差异变量。"
                ),
                MistakeLedgerEntry(
                    createdAt: dayMs(3),
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionLabel: "第 3 题（两期比重差）",
                    moduleTag: "资料分析",
                    errorTags: ["方向看反", "估算截位偏大"],
                    durationSec: 68,
                    pauseCount: 1,
                    eraseCount: 2,
                    summary: "把上年 15.7% 与当年 16.4% 方向弄反。",
                    takeaway: "题干年份下先画箭头 24 -> 25 再算差值。"
                ),
                MistakeLedgerEntry(
                    createdAt: dayMs(2),
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionLabel: "第 4 题（主旨概括转折）",
                    moduleTag: "言语理解",
                    errorTags: ["忽略转折重心"],
                    durationSec: 48,
                    pauseCount: 0,
                    eraseCount: 1,
                    summary: "被前文背景例证干扰，错选了转折前的对策。",
                    takeaway: "紧盯「然而 / 事实上」之后的核心句。"
                ),
                MistakeLedgerEntry(
                    createdAt: dayMs(1),
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionLabel: "第 5 题（增长率百化分）",
                    moduleTag: "资料分析",
                    errorTags: ["估算截位偏大"],
                    durationSec: 44,
                    pauseCount: 0,
                    eraseCount: 1,
                    summary: "11.2% 误按 15% 估大，落入干扰项。",
                    takeaway: "11.1% ≈ 1/9，直除一次锁定区间。"
                ),
                MistakeLedgerEntry(
                    createdAt: dayMs(0),
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionLabel: "第 6 题（图形对称与数量）",
                    moduleTag: "判断推理",
                    errorTags: ["漏数对称轴交点"],
                    durationSec: 39,
                    pauseCount: 0,
                    eraseCount: 0,
                    summary: "前 4 图对称轴顺时针旋转 45 度，第 5 图未验证交点位置。",
                    takeaway: "轴对称高频考点优先看方向 + 过点/过线关系。"
                )
            ]
            for entry in demoLedger {
                try? memoryStore.addLedgerEntry(entry)
            }
        }

        if memoryStore.threadsForPaper(paperHash: loadedMock.paperHash).isEmpty {
            let s0 = loadedMock.slices.first
            let baseTop = (s0?.canvasCGRect.minY ?? 40.0) - (s0?.trimTop ?? 14.0)
            let demoRect = CGRect(x: 616, y: baseTop + 487, width: 762, height: 200)
            let t = memoryStore.createOrFocusThread(
                paperHash: loadedMock.paperHash,
                paperTitle: loadedMock.paperTitle,
                questionLabel: "第 1 题 · 比重差",
                canvasRect: demoRect
            )
            _ = try? memoryStore.appendTurn(
                threadId: t.id,
                role: .user,
                content: "🎙 帮我讲一下第 1 题怎么列式子算最快？",
                channelLabel: "API 直连",
                modelLabel: "deepseek-chat"
            )
            _ = try? memoryStore.appendTurn(
                threadId: t.id,
                role: .assistant,
                content: isV20 ? """
                1. **【物理/工程本质与不变量】**：比重升降只取决于部分增长率与总体增长率的相对差值，基期方向决定符号。

                2. **【母式 → 本题变式映射（独立算式卡）】**：
                ```formula
                母式：比重变化量 = (A/B) × (a - b) / (1 + a) ≈ (a - b) 方向缩放
                变式：2024年比重 - 2025年比重（注意：问 2024 比 2025）
                代入：15.7% - 16.4% = -0.7%（下降 0.7 个百分点）
                ```

                3. **【工程误差预算估算】**：选项间距 ≥ 0.7 个百分点，直接两位精减即唯一锁定 B。

                4. **【做题场景与三段耗时复盘】**：对照底板 `① 读题标数 → ② 建模停顿 11s → ③ 草稿返工`，卡顿集中在逆向基准确认，建议下轮强制圈画「比」字前主体。
                """ : """
                结合左侧第 1 题 PDF 材料与你的蓝→红手写草稿：你在草稿区先写出 `16.4% - 15.7%` 方向找对，但在选项框前犹豫停顿。

                ```formula
                列式：2024年比重 = 2025年比重 - 两期比重变化量
                代入：2025年 = 16.4%，2024年(上年同期) = 15.7%
                差值：15.7% - 16.4% = -0.7%（下降 0.7 个百分点）
                答案：B. 下降 0.7 个百分点
                ```

                **防错要点**：题干问「2024 年与 2025 年相比」，以 2025 年为基期，15.7% < 16.4% 直接锁定 **下降 0.7 个百分点**。
                """,
                channelLabel: "API 直连",
                modelLabel: "deepseek-chat"
            )
        }
    }

    private static func seedV16GradingAndSpacedReview(
        loadedMock: LoadedPDFPaper,
        answerKeyStore: AnswerKeyStore?,
        spacedReviewStore: SpacedReviewStore?,
        now: Date
    ) {
        if let answerKeyStore, answerKeyStore.record(for: loadedMock.paperHash) == nil {
            let parsed = AnswerKeyParser.extractFromPDF(document: loadedMock.document)
            let fallback: [String: AnswerOption] = [
                "q001": .B,
                "q002": .B,
                "q003": .C,
                "q004": .C,
                "q005": .C
            ]
            try? answerKeyStore.save(
                paperHash: loadedMock.paperHash,
                paperTitle: loadedMock.paperTitle,
                answers: parsed.isEmpty ? fallback : parsed,
                sourceHint: "PDF 尾页自动识别"
            )
        }

        if let spacedReviewStore, spacedReviewStore.items.isEmpty {
            let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
            let dueMs = nowMs - 3_600_000
            let r1 = GradingEngine.resolveQuestionCanvasRect(questionNumber: 1, strokeBox: nil, slices: loadedMock.slices)
            let p1 = GradingEngine.resolvePassageCanvasRect(questionNumber: 1, moduleTag: "资料分析", questionRect: r1, slices: loadedMock.slices)
            let r2 = GradingEngine.resolveQuestionCanvasRect(questionNumber: 2, strokeBox: nil, slices: loadedMock.slices)
            let p2 = GradingEngine.resolvePassageCanvasRect(questionNumber: 2, moduleTag: "资料分析", questionRect: r2, slices: loadedMock.slices)
            let r3 = GradingEngine.resolveQuestionCanvasRect(questionNumber: 3, strokeBox: nil, slices: loadedMock.slices)
            let p3 = GradingEngine.resolvePassageCanvasRect(questionNumber: 3, moduleTag: "资料分析", questionRect: r3, slices: loadedMock.slices)

            let demoItems: [SpacedReviewItem] = [
                SpacedReviewItem(
                    id: "sr_demo_q001",
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionId: "q001",
                    questionLabel: "第 1 题（高技术比重差）",
                    moduleTag: "资料分析",
                    canvasRect: CodableRect(r1),
                    passageRect: p1.map { CodableRect($0) },
                    questionType: "两期比重差",
                    wrongOption: "A",
                    correctOption: "B",
                    errorReason: "审题未标「2024 年比 2025 年」逆向基准，导致上升/下降选反。",
                    stage: 0,
                    dueAt: dueMs,
                    reviewCount: 0,
                    createdAt: nowMs - SpacedReviewStore.oneDayMs
                ),
                SpacedReviewItem(
                    id: "sr_demo_q002",
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionId: "q002",
                    questionLabel: "第 2 题（基期增长估算）",
                    moduleTag: "资料分析",
                    canvasRect: CodableRect(r2),
                    passageRect: p2.map { CodableRect($0) },
                    questionType: "现期计算",
                    wrongOption: "B",
                    correctOption: "B",
                    errorReason: "原卷虽选对 B 但耗时 96s 且擦除 2 次：记住 16.84×(1+11.2%) 拆 10%+1.2% 速算。",
                    stage: 1,
                    dueAt: dueMs,
                    lastReviewedAt: nowMs - 3 * SpacedReviewStore.oneDayMs,
                    reviewCount: 1,
                    createdAt: nowMs - 4 * SpacedReviewStore.oneDayMs
                ),
                SpacedReviewItem(
                    id: "sr_demo_q003",
                    paperHash: loadedMock.paperHash,
                    paperTitle: loadedMock.paperTitle,
                    questionId: "q003",
                    questionLabel: "第 3 题（利润贡献增量）",
                    moduleTag: "资料分析",
                    canvasRect: CodableRect(r3),
                    passageRect: p3.map { CodableRect($0) },
                    questionType: "增量求和",
                    wrongOption: "A",
                    correctOption: "C",
                    errorReason: "漏加第三项电子通信 2.1 个百分点，导致 1.6+1.2 错选。",
                    stage: 2,
                    dueAt: dueMs,
                    lastReviewedAt: nowMs - 7 * SpacedReviewStore.oneDayMs,
                    reviewCount: 2,
                    createdAt: nowMs - 11 * SpacedReviewStore.oneDayMs
                )
            ]
            for item in demoItems {
                _ = try? spacedReviewStore.upsertItem(item)
            }
        }
    }

    private static func seedV17TypeMasteryAndVoice(
        loadedMock: LoadedPDFPaper,
        memoryStore: LearningMemoryStore,
        typeMasteryStore: TypeMasteryStore,
        now: Date
    ) {
        if typeMasteryStore.records.isEmpty {
            _ = try? typeMasteryStore.recordDiagnosis(
                module: "资料分析",
                questionType: "两期比重差",
                insight: "先在题干标 24→25 箭头区分上升/下降，再用小于 |a-b| 排除干扰项。",
                incrementError: true,
                bankQid: "11226619",
                now: now.addingTimeInterval(-7200)
            )
            _ = try? typeMasteryStore.recordRetestOutcome(
                module: "资料分析",
                questionType: "两期比重差",
                totalCount: 2,
                correctCount: 1,
                slowOrErasedCount: 1,
                bankQids: ["11226619"],
                now: now.addingTimeInterval(-3600)
            )
            _ = try? typeMasteryStore.recordDiagnosis(
                module: "资料分析",
                questionType: "基期计算",
                insight: "选项首两位不同直接截两位直除，3 秒锁定答案区间。",
                incrementError: true,
                bankQid: "11226618",
                now: now.addingTimeInterval(-10_800)
            )
            _ = try? typeMasteryStore.recordRetestOutcome(
                module: "资料分析",
                questionType: "基期计算",
                totalCount: 2,
                correctCount: 2,
                slowOrErasedCount: 0,
                bankQids: ["11226620"],
                now: now.addingTimeInterval(-1800)
            )
            _ = try? typeMasteryStore.recordDiagnosis(
                module: "数量关系",
                questionType: "工程问题",
                insight: "给出多队单独完工天数时，设工作总量为最小公倍数避开分数通分。",
                incrementError: true,
                now: now.addingTimeInterval(-600)
            )
        }

        if typeMasteryStore.voiceDiscussions.isEmpty {
            _ = try? typeMasteryStore.recordVoiceDiscussion(
                paperHash: loadedMock.paperHash,
                paperTitle: loadedMock.paperTitle,
                questionId: "q001",
                questionLabel: "第 1 题 · 资料分析",
                module: "资料分析",
                questionType: "两期比重差",
                transcript: "我先把 16.4% 减 15.7% 算出 0.7 个百分点，但没标 2024 比 2025 的反向基准差点选反。",
                aiDiagnosis: "【核心题型】资料分析 · 两期比重差\n【母题特征与通用解法】先看基准升降再算 |a-b|。\n【思路与笔迹共性误区】未在题干标注年份箭头导致方向判断失误。",
                incrementError: false,
                now: now
            )
        }

        memoryStore.updateTypeMasteryMarkdownSection(typeMasteryStore.buildMemoryMarkdownSection())
    }
}
