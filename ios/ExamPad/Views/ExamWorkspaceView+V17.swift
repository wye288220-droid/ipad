import SwiftUI
import PDFKit

extension ExamWorkspaceView {
    // MARK: - v1.7 画布内原位语音复盘与同题型真题库复测直入主画布

    func startOrToggleInlineVoice() {
        inlineVoiceError = nil
        isInlineVoiceComposerOpen = true
        if ProcessInfo.processInfo.arguments.contains("-UITestV17SeedDemo") && inlineVoiceDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inlineVoiceDraft = "我刚才先找了高技术制造业占比 16.4% 与上年 15.7%，做差时没标 24→25 箭头方向，差点把上升选成下降。"
        }
        inlineVoiceRecognizer.startListening(existingText: inlineVoiceDraft) { liveText in
            inlineVoiceDraft = liveText
        }
    }

    func continueInlineVoiceFollowUp() {
        inlineVoiceDraft = ""
        startOrToggleInlineVoice()
    }

    func expandInlineVoiceCardIntoDrawer() {
        guard let card = inlineVoiceCard,
              let thr = memoryStore.threads.first(where: { $0.id == card.threadId }) else { return }
        inlineVoiceCard = nil
        focusThread(thr)
    }

    func sendInlineVoiceDiagnosis() {
        aiReviewConfig = AIReviewConfig.loadSaved()
        inlineVoiceError = nil
        let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
        let pTitle = store.paperTitle ?? store.loadedPDF?.paperTitle ?? "模拟行测样卷.pdf"
        let transcript = inlineVoiceDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedQNum = QuestionNumberParser.parseQuestionNumber(from: transcript)
        let anchors = store.loadedPDF?.questionAnchors ?? []
        let matchedAnchor = parsedQNum.flatMap { num in anchors.first(where: { $0.questionNumber == num }) }
        let activeQid = matchedAnchor?.questionId ?? store.activeQuestionId
        let qNum = matchedAnchor?.questionNumber ?? parsedQNum ?? AnswerKeyParser.questionNumber(from: activeQid) ?? 1
        let moduleTag = practiceMetadata.moduleByQid[activeQid]
            ?? GradingEngine.inferModuleTag(paperTitle: pTitle, questionNumber: qNum)
        let qTypeHint = practiceMetadata.questionTypesByQid[activeQid]

        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: pTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec,
            questionAnchors: anchors
        )
        let slices = store.loadedPDF?.slices ?? []
        let qRect = matchedAnchor?.canvasRect ?? GradingEngine.resolveQuestionCanvasRect(questionNumber: qNum, strokeBox: nil, slices: slices)
        let pRect = GradingEngine.resolvePassageCanvasRect(questionNumber: qNum, moduleTag: moduleTag, questionRect: qRect, slices: slices)
        if let matchedAnchor {
            focusCanvasRect = matchedAnchor.canvasRect
            focusTrigger += 1
        }

        let questionLabel = "第 \(qNum) 题 · \(moduleTag)"
        let thread = memoryStore.createOrFocusThread(
            paperHash: pHash,
            paperTitle: pTitle,
            questionLabel: questionLabel,
            canvasRect: qRect,
            initialMessage: nil
        )

        let userText = transcript.isEmpty ? "请结合本题材料与蓝→红笔迹帮我做题型级诊断。" : "🎙 \(transcript)"
        let channelLabel = aiReviewConfig.preferredMode.shortLabel
        let modelLabel: String = {
            switch aiReviewConfig.preferredMode {
            case .cliGateway: return aiReviewConfig.cliBackend.label
            case .apiDirect: return aiReviewConfig.model
            case .subscriptionShare: return "原位语音诊断"
            }
        }()
        let updatedThread = (try? memoryStore.appendTurn(
            threadId: thread.id,
            role: .user,
            content: userText,
            channelLabel: channelLabel,
            modelLabel: modelLabel
        )) ?? thread

        var overlayImages: [Data] = []
        if let pRect,
           let matPage = StrokeOverlayRenderer.renderRegionOverlay(
            paper: store.loadedPDF,
            canvasRect: pRect,
            summary: summary,
            questionLabel: "资料分析完整材料与表格"
           ) {
            overlayImages.append(matPage.jpegData)
        }
        if let qPage = StrokeOverlayRenderer.renderRegionOverlay(
            paper: store.loadedPDF,
            canvasRect: qRect,
            summary: summary,
            questionLabel: questionLabel
        ) {
            overlayImages.append(qPage.jpegData)
        }

        let layeredCtx = typeMasteryStore.buildLayeredPromptContext(module: moduleTag, questionType: qTypeHint)
        let memCtx = memoryStore.buildCrossAIContext(for: updatedThread)
        let fullPrompt = ExamAnalyticsEngine.buildThinkingPathPrompt(
            userPath: transcript,
            digest: "有效笔迹 \(summary.activeStrokeCount) 笔 · 擦除 \(summary.erasedStrokeCount) 笔 · 长停笔 \(summary.longPauses.count) 次",
            questionLabel: questionLabel,
            memoryContext: memCtx,
            summary: summary,
            typeMasteryContext: layeredCtx,
            materialIncludedHint: pRect != nil ? "已同时附带资料分析完整材料与统计表截图 + 本题题干及笔迹" : nil
        )

        isSendingInlineVoice = true
        let service = AIReviewService()
        let cfg = aiReviewConfig
        let hasMat = (pRect != nil)

        Task { @MainActor in
            let replyText: String
            do {
                replyText = try await service.sendChatTurn(
                    config: cfg,
                    thread: thread,
                    userMessage: fullPrompt,
                    overlayImages: overlayImages,
                    memoryContext: memCtx
                )
            } catch {
                if ProcessInfo.processInfo.arguments.contains("-UITestV17SeedDemo") {
                    replyText = """
                    【核心题型】\(moduleTag) · \(qTypeHint ?? "两期比重差")
                    【母题特征与通用解法】识别关键词「比重与上年相比变化多少个百分点」：先比部分增速 a 与整体增速 b 判断升降，再用「小于 |a-b|」秒杀选项。
                    【思路与笔迹共性误区】你在草稿算出 0.7 个百分点思路正确，但末笔勾选前未先在题干标出「2024 vs 2025」逆基准，容易把上升/下降方向选反。
                    【同题型复测建议】先圈年份基准箭头再比选项；建议抽取同题型真题复测巩固。
                    """
                } else {
                    isSendingInlineVoice = false
                    inlineVoiceError = error.localizedDescription
                    return
                }
            }

            _ = try? memoryStore.appendTurn(
                threadId: updatedThread.id,
                role: .assistant,
                content: replyText,
                channelLabel: channelLabel,
                modelLabel: modelLabel
            )

            let parsed = TypeMasteryStore.parseStructuredDiagnosis(
                replyText,
                fallbackModule: moduleTag,
                questionLabel: questionLabel
            )
            _ = try? typeMasteryStore.recordVoiceDiscussion(
                paperHash: pHash,
                paperTitle: pTitle,
                questionId: activeQid,
                questionLabel: questionLabel,
                module: parsed.module,
                questionType: parsed.questionType,
                transcript: transcript,
                aiDiagnosis: replyText,
                insightSnippet: parsed.misconception,
                incrementError: true
            )
            memoryStore.updateTypeMasteryMarkdownSection(typeMasteryStore.buildMemoryMarkdownSection())
            HubSyncService.shared.triggerAutoSyncIfEnabled(
                library: library,
                memoryStore: memoryStore,
                latestQuestionId: activeQid,
                dueReviewCount: spacedReviewStore.dueItems().count,
                typeMasteryStore: typeMasteryStore
            )

            inlineVoiceCard = InlineVoiceCardModel(
                threadId: updatedThread.id,
                questionId: activeQid,
                questionLabel: questionLabel,
                module: parsed.module,
                questionType: parsed.questionType,
                userTranscript: transcript,
                coreTagLine: parsed.coreTagLine,
                patternFeature: parsed.patternFeature,
                misconception: parsed.misconception,
                retestHint: parsed.retestHint,
                materialAttached: hasMat
            )
            isInlineVoiceComposerOpen = false
            isSendingInlineVoice = false
            flashStatus("已完成「\(parsed.questionType)」原位语音诊断并存入记忆")
        }
    }

    public func launchTypeRetestIntoMainCanvas(module: String, questionType: String) {
        isLoadingTypeRetest = true
        aiReviewConfig = AIReviewConfig.loadSaved()
        let excludeQids = typeMasteryStore.usedQids(forModule: module, questionType: questionType)
        let cfg = aiReviewConfig

        Task { @MainActor in
            let client = QuestionBankClient()
            do {
                let resp: SimilarQuestionsResponse
                if ProcessInfo.processInfo.arguments.contains("-UITestV17SeedDemo") {
                    let demo = QuestionBankClient.builtInDemoQuestions(
                        module: module,
                        questionType: questionType,
                        excludeQids: excludeQids,
                        count: 2
                    )
                    resp = SimilarQuestionsResponse(
                        available: true,
                        matchedCount: demo.count,
                        questions: demo,
                        setupHint: "UI 演练模式：已使用内置同题型合成样题",
                        usedDemoFallback: true
                    )
                } else {
                    resp = try await client.fetchSimilarQuestions(
                        module: module,
                        questionType: questionType,
                        keywords: [],
                        excludeQids: excludeQids,
                        count: 2,
                        includeImages: true,
                        config: cfg,
                        useDemoFallbackOnUnavailable: true
                    )
                }
                let assembled = PracticePDFAssembler.assembleFromBankQuestions(
                    questions: resp.questions,
                    targetModule: module,
                    targetQuestionType: questionType
                )
                guard let loaded = PDFStripRenderer.loadPaper(
                    pdfData: assembled.pdfData,
                    title: assembled.title,
                    seamless: true
                ) else {
                    isLoadingTypeRetest = false
                    flashStatus("同题型复测卷拼装失败")
                    return
                }

                if store.startTs != nil {
                    store.flush(force: true)
                    saveCurrentSessionToLibrary()
                }
                _ = try? library.importPaper(pdfData: assembled.pdfData, title: assembled.title, pageCount: assembled.pageCount)
                if !assembled.answerKey.isEmpty {
                    try? answerKeyStore.save(
                        paperHash: loaded.paperHash,
                        paperTitle: assembled.title,
                        answers: assembled.answerKey,
                        sourceHint: "同题型复测自动挂载"
                    )
                }

                try? store.persistence.clearSnapshot()
                store.startFreshPaperSession(
                    mode: .practice,
                    timeLimitMs: nil,
                    loaded: loaded,
                    questionIds: assembled.questionIds
                )
                practiceMetadata = ActivePracticeSessionMetadata(
                    context: .typeRetest(
                        module: module,
                        questionType: questionType,
                        bankQids: Array(assembled.bankQidsByQid.values)
                    ),
                    questionTypesByQid: assembled.questionTypesByQid,
                    moduleByQid: assembled.moduleByQid,
                    bankQidsByQid: assembled.bankQidsByQid,
                    spacedItemIdsByQid: [:],
                    usedDemoFallback: resp.usedDemoFallback,
                    setupHint: resp.setupHint
                )
                inlineVoiceCard = nil
                isInlineVoiceComposerOpen = false
                activeChatThreadId = nil
                fitTrigger += 1
                isLoadingTypeRetest = false
                let sourceNote = resp.usedDemoFallback ? "（演练样题）" : "（xingcezhenti 真题库）"
                flashStatus("已开启「\(questionType)」同题型复测\(sourceNote)：共 \(assembled.questionIds.count) 题", durationSeconds: 3.5)
            } catch {
                isLoadingTypeRetest = false
                flashStatus("拉取同题型真题失败：\(error.localizedDescription)")
            }
        }
    }

    func seedInlineVoiceCardForUITestIfNeeded() {
        let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
        let pTitle = store.paperTitle ?? store.loadedPDF?.paperTitle ?? "模拟行测样卷.pdf"
        let thrId = memoryStore.threadsForPaper(paperHash: pHash).first?.id ?? "thr_ui_v17"
        let transcript = "我刚才先找了高技术制造业占比 16.4% 与上年 15.7%，做差时没标 24→25 箭头方向，差点把上升选成下降。"
        inlineVoiceDraft = transcript
        inlineVoiceCard = InlineVoiceCardModel(
            threadId: thrId,
            questionId: "q001",
            questionLabel: "第 1 题 · 资料分析",
            module: "资料分析",
            questionType: "两期比重差",
            userTranscript: transcript,
            coreTagLine: "资料分析 · 两期比重差",
            patternFeature: "先比较部分增速 a 与整体增速 b 判断比重升降，再以「差值小于 |a - b|」快速排除干扰项。",
            misconception: "从蓝→红笔迹可见先算出 0.7 个百分点完全正确，但未先标注「2024 vs 2025」基准方向，导致上升/下降容易看反。",
            retestHint: "审题先圈年份基准箭头再看选项",
            materialAttached: true
        )
        _ = pTitle
    }

    func seedDemoMemoryIfUITesting(loaded: LoadedPDFPaper) {
        guard ProcessInfo.processInfo.arguments.contains("-UITestV13SeedDemo") else { return }
        if memoryStore.ledger.isEmpty {
            try? memoryStore.saveUserCustomNotes("1. 资料分析比重差先看方向再算数值，首位接近才精算。\n2. 工程问题优先设工作总量为最小公倍数，少列复杂分数。")
            try? memoryStore.addLedgerEntry(MistakeLedgerEntry(
                paperHash: loaded.paperHash,
                paperTitle: loaded.paperTitle,
                questionLabel: "第 1 题（高技术比重差）",
                moduleTag: "资料分析",
                errorTags: ["方向看反", "估算过粗"],
                durationSec: 68,
                pauseCount: 1,
                eraseCount: 2,
                summary: "两期比重差把上年 15.7% 与 2025 年 16.4% 方向弄反（2024 vs 2025）。",
                takeaway: "审题先圈「与…相比」，2024 相对 2025 为下降 0.7 个百分点（选 B）。"
            ))
            try? memoryStore.addLedgerEntry(MistakeLedgerEntry(
                paperHash: loaded.paperHash,
                paperTitle: loaded.paperTitle,
                questionLabel: "第 2 题（基期与增长率估算）",
                moduleTag: "资料分析",
                errorTags: ["估算截位偏大"],
                durationSec: 52,
                pauseCount: 0,
                eraseCount: 1,
                summary: "16.84 × (1 + 11.2%) 错按 16.84 × 1.15 心算导致落入 19.4。",
                takeaway: "11.2% 拆为 10% + 1.2%，16.84 + 1.68 + 0.20 = 18.72，秒选 B。"
            ))
        }
        if memoryStore.threadsForPaper(paperHash: loaded.paperHash).isEmpty {
            let s0 = loaded.slices.first
            let baseTop = (s0?.canvasCGRect.minY ?? 40.0) - (s0?.trimTop ?? 14.0)
            let demoRect = CGRect(x: 616, y: baseTop + 487, width: 762, height: 200)
            let t = memoryStore.createOrFocusThread(
                paperHash: loaded.paperHash,
                paperTitle: loaded.paperTitle,
                questionLabel: "第 1 题 · 比重差",
                canvasRect: demoRect
            )
            _ = try? memoryStore.appendTurn(
                threadId: t.id,
                role: .user,
                content: "这道题我反复涂改了两次，为什么总是把上升/下降选反？",
                channelLabel: "CLI 网关",
                modelLabel: "codex"
            )
            _ = try? memoryStore.appendTurn(
                threadId: t.id,
                role: .assistant,
                content: "从你的蓝→红时序笔迹看，你最先算出 16.4 - 15.7 = 0.7 是完全正确的；但在框选选项时没有标注「2024 年比 2025 年」的时间基准，导致把上升/下降方向写反。\n\n快速防错法：在题干年份下画箭头 `24 → 25 (+0.7%)`，题问 2024 相对 2025 则逆箭头即 **下降 0.7 个百分点（B）**。",
                channelLabel: "CLI 网关",
                modelLabel: "codex"
            )
            let secondRect = CGRect(x: 616, y: baseTop + 686, width: 762, height: 198)
            _ = memoryStore.createOrFocusThread(
                paperHash: loaded.paperHash,
                paperTitle: loaded.paperTitle,
                questionLabel: "第 2 题 · 增长率估算",
                canvasRect: secondRect,
                initialMessage: ChatTurn(
                    role: .assistant,
                    content: "推荐拆分口算：16.84 × 1.112 = 16.84 + 1.684 + 0.202 ≈ 18.73，直接锁定 B。",
                    channelLabel: "API 直连",
                    modelLabel: "gemini-2.5-flash"
                )
            )
        }
        if store.events.isEmpty {
            _ = store.addStroke(
                samples: [
                    StrokeSample(ts: 1_000, x: 1125, y: 558),
                    StrokeSample(ts: 1_060, x: 1185, y: 558),
                    StrokeSample(ts: 1_120, x: 1210, y: 576),
                    StrokeSample(ts: 1_180, x: 1140, y: 580)
                ],
                style: PenSlot.bold.defaultStyle(boldColorHex: "#1d4ed8")
            )
            _ = store.addStroke(
                samples: [
                    StrokeSample(ts: 2_000, x: 1140, y: 632),
                    StrokeSample(ts: 2_050, x: 1180, y: 632),
                    StrokeSample(ts: 2_100, x: 1235, y: 632)
                ],
                style: PenSlot.fine.defaultStyle()
            )
            _ = store.addStroke(
                samples: [
                    StrokeSample(ts: 3_000, x: 668, y: 636),
                    StrokeSample(ts: 3_060, x: 676, y: 648),
                    StrokeSample(ts: 3_120, x: 696, y: 626)
                ],
                style: PenSlot.bold.defaultStyle(boldColorHex: "#dc2626")
            )
        }
    }
}
