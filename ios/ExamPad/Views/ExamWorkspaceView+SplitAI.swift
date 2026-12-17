import SwiftUI
import UIKit
import PDFKit

extension ExamWorkspaceView {
    // MARK: - 原位画布 AI 批注与跨 AI 对话联动
    func computePauseCapsulesForOverlay() -> [CanvasPauseCapsuleItem] {
        guard showAIReviewOverlay else { return [] }
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec
        )
        return summary.longPauses.compactMap { pause in
            guard let match = summary.strokesInScope.first(where: { $0.eventId == pause.eventId }),
                  let firstPt = match.samples.first else {
                return nil
            }
            let sec = Int((Double(pause.durationMs) / 1000.0).rounded())
            return CanvasPauseCapsuleItem(
                id: pause.id,
                text: "⏸ 停笔\(sec)s",
                canvasPoint: CGPoint(x: firstPt.x, y: firstPt.y)
            )
        }
    }

    func focusThread(_ thread: QuestionChatThread) {
        inlineChatError = nil
        inlineChatToast = nil
        if let qNum = QuestionNumberParser.parseQuestionNumber(from: thread.questionLabel) {
            selectedVoiceQuestionNumber = qNum
        }
        focusCanvasRect = thread.canvasRect.cgRect
        focusTrigger += 1
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            activeChatThreadId = thread.id
        }
    }

    func openSplitPDFAndAIReview(targetQuestionNumber: Int? = nil) {
        aiReviewConfig = AIReviewConfig.loadSaved()
        let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
        let pTitle = store.paperTitle ?? store.loadedPDF?.paperTitle ?? "模拟行测样卷.pdf"
        let anchors = store.loadedPDF?.questionAnchors ?? []
        let resolvedAnchor: PDFQuestionAnchor? = {
            if let qNum = targetQuestionNumber {
                return anchors.first(where: { $0.questionNumber == qNum })
            }
            if let activeNum = AnswerKeyParser.questionNumber(from: store.activeQuestionId) {
                return anchors.first(where: { $0.questionNumber == activeNum }) ?? anchors.first
            }
            return anchors.first
        }()

        let targetRect: CGRect
        let qLabel: String
        if let resolvedAnchor {
            targetRect = resolvedAnchor.canvasRect
            qLabel = "第 \(resolvedAnchor.questionNumber) 题"
            selectedVoiceQuestionNumber = resolvedAnchor.questionNumber
        } else {
            let s0 = store.loadedPDF?.slices.first
            let baseTop = (s0?.canvasCGRect.minY ?? 40.0) - (s0?.trimTop ?? 14.0)
            targetRect = CGRect(x: 600, y: baseTop + 460, width: 794, height: 240)
            qLabel = "第 1 题"
            selectedVoiceQuestionNumber = 1
        }

        if let existing = memoryStore.threadsForPaper(paperHash: pHash).first {
            focusCanvasRect = targetRect
            focusTrigger += 1
            inlineChatError = nil
            inlineChatToast = nil
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                activeChatThreadId = existing.id
            }
        } else {
            let thread = memoryStore.createOrFocusThread(
                paperHash: pHash,
                paperTitle: pTitle,
                questionLabel: qLabel,
                canvasRect: targetRect,
                initialMessage: nil
            )
            focusThread(thread)
        }
    }

    func selectQuestionAnchorInDrawer(_ anchor: PDFQuestionAnchor) {
        selectedVoiceQuestionNumber = anchor.questionNumber
        focusCanvasRect = anchor.canvasRect
        focusTrigger += 1
        inlineChatToast = "左侧 PDF 已自动定位至第 \(anchor.questionNumber) 题（可直接语音或点按钮提问）"
    }

    func startNewBlankRedoRound() {
        guard let loaded = store.loadedPDF else { return }
        if store.startTs != nil {
            if !store.ended {
                store.pauseTimer()
            }
            store.flush(force: true)
            saveCurrentSessionToLibrary()
            library.reload()
        }
        try? store.persistence.clearSnapshot()
        activeChatThreadId = nil
        inlineVoiceCard = nil
        isInlineVoiceComposerOpen = false
        selectedModeDraft = .practice
        selectedMinutesDraft = 120
        store.startFreshPaperSession(mode: .practice, timeLimitMs: nil, loaded: loaded)
        tickClock()
        fitTrigger += 1
        showModeLaunchSheet = true
    }

    func handleAIAnnotateSelection(canvasRect: CGRect) {
        activeTool = .fine
        aiReviewConfig = AIReviewConfig.loadSaved()
        let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
        let pTitle = store.paperTitle ?? store.loadedPDF?.paperTitle ?? "模拟行测样卷.pdf"

        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: pTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec
        )
        let expanded = canvasRect.insetBy(dx: -24, dy: -20)
        let localStrokes = summary.strokesInScope.filter { st in
            !st.isUndone && st.samples.contains { expanded.contains(CGPoint(x: $0.x, y: $0.y)) }
        }
        let activeCount = localStrokes.filter { !$0.isErased }.count
        let erasedCount = localStrokes.filter { $0.isErased }.count
        let hotspotCount = summary.eraseHotspots.filter { $0.cgRect.intersects(expanded) }.count

        let quickDiag = "端侧原位扫描：框选区含有效笔迹 \(activeCount) 笔、擦除 \(erasedCount) 笔、热区 \(hotspotCount) 处。已加载跨 AI 长期记忆档案（\(memoryStore.ledger.count) 条），可直接点下方发送追问。"
        let thread = memoryStore.createOrFocusThread(
            paperHash: pHash,
            paperTitle: pTitle,
            questionLabel: nil,
            canvasRect: canvasRect,
            initialMessage: nil
        )
        var targetThread = thread
        if targetThread.messages.isEmpty {
            targetThread = (try? memoryStore.appendTurn(
                threadId: thread.id,
                role: .system,
                content: quickDiag,
                channelLabel: "端侧原位扫描",
                modelLabel: "ExamAnalyticsEngine"
            )) ?? thread
        }
        focusThread(targetThread)
        flashStatus("已锁定 \(targetThread.questionLabel)，侧边 AI 对话抽屉已展开")
    }

    func startVoiceReviewFromGrading(_ item: QuestionGradeItem) {
        _ = store.switchToQuestion(item.questionId, isRollback: false)
        let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
        let pTitle = store.paperTitle ?? store.loadedPDF?.paperTitle ?? "模拟行测样卷.pdf"
        let thread = memoryStore.createOrFocusThread(
            paperHash: pHash,
            paperTitle: pTitle,
            questionLabel: "\(item.questionLabel) · \(item.moduleTag)",
            canvasRect: item.canvasRect.cgRect,
            initialMessage: nil
        )
        let summaryLine = "自动判分上下文：\(item.questionLabel)（\(item.status.label)），你的选择：\(item.userOption?.rawValue ?? "未答")，正确答案：\(item.correctOption.rawValue)，耗时 \(item.durationSec)s / 擦除 \(item.eraseCount) 次。请点左下角麦克风口述思路路径或直接提问分析偏差。"
        let updated = (try? memoryStore.appendTurn(
            threadId: thread.id,
            role: .system,
            content: summaryLine,
            channelLabel: "自动判分联动",
            modelLabel: "GradingEngine"
        )) ?? thread
        focusThread(updated)
        flashStatus("已定位 \(item.questionLabel)，可直接语音对照复盘")
    }

    func sendThinkingPathAnalysis(userPath: String, thread: QuestionChatThread, stageSize: CGSize) {
        aiReviewConfig = AIReviewConfig.loadSaved()
        let anchors = store.loadedPDF?.questionAnchors ?? []
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec,
            questionAnchors: anchors
        )
        let expanded = thread.canvasRect.cgRect.insetBy(dx: -24, dy: -20)
        let localStrokes = summary.strokesInScope.filter { st in
            !st.isUndone && st.samples.contains { expanded.contains(CGPoint(x: $0.x, y: $0.y)) }
        }
        let activeCount = localStrokes.filter { !$0.isErased }.count
        let erasedCount = localStrokes.filter { $0.isErased }.count
        let hotspotCount = summary.eraseHotspots.filter { $0.cgRect.intersects(expanded) }.count
        let digest = "有效笔迹 \(activeCount) 笔 · 擦除 \(erasedCount) 笔 · 热区 \(hotspotCount) 处"
        let memCtx = memoryStore.buildCrossAIContext(for: thread)

        let cleanPath = userPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayMsg = cleanPath.isEmpty
            ? "【思路路径对照】请结合蓝→红笔迹时序与擦除热区，还原我的思路偏差并用独立列式给出最短解法。"
            : "【思路路径对照】\(cleanPath)"
        let fullPrompt = ExamAnalyticsEngine.buildThinkingPathPrompt(
            userPath: cleanPath,
            digest: digest,
            questionLabel: thread.questionLabel,
            memoryContext: memCtx,
            summary: summary
        )
        sendInlineChatMessage(displayMsg, promptOverride: fullPrompt, thread: thread, stageSize: stageSize)
    }

    func sendAnswerPageToInlineAI(pageIndex: Int, pageImage: Data?, pageText: String) {
        if activeChatThreadId == nil {
            openSplitPDFAndAIReview()
        }
        guard let thr = activeChatThreadId.flatMap({ tid in
            memoryStore.threads.first(where: { $0.id == tid })
        }) ?? memoryStore.threadsForPaper(paperHash: store.paperHash).first else {
            return
        }
        let targetQ = selectedVoiceQuestionNumber ?? boundAnswerQNum
        let msg = "请对照第 \(targetQ) 题与配套答案第 \(pageIndex) 页（已附当前答案页截图与文本），给我用独立算式卡片列式讲透最优解法与避坑点。"
        let prompt = """
        用户手动指定使用配套答案 PDF 第 \(pageIndex) 页作为参考发给你讲解第 \(targetQ) 题。
        【当前答案页 OCR/文本摘录】
        \(pageText)

        请结合附带的答案页原图与我左侧原卷笔迹，用 ```formula 代码块逐行列式子对比讲解最优步骤与易错点。
        """
        sendInlineChatMessage(
            msg,
            promptOverride: prompt,
            extraImages: pageImage.map { [$0] } ?? [],
            thread: thr,
            stageSize: lastStageSize
        )
    }

    func sendInlineChatMessage(
        _ text: String,
        promptOverride: String? = nil,
        extraImages: [Data] = [],
        thread: QuestionChatThread,
        stageSize: CGSize
    ) {
        aiReviewConfig = AIReviewConfig.loadSaved()
        let channelLabel = aiReviewConfig.preferredMode.shortLabel
        let modelLabel: String
        switch aiReviewConfig.preferredMode {
        case .cliGateway: modelLabel = aiReviewConfig.cliBackend.label
        case .apiDirect: modelLabel = aiReviewConfig.model
        case .subscriptionShare: modelLabel = "官方 App"
        }

        let updatedThread = (try? memoryStore.appendTurn(
            threadId: thread.id,
            role: .user,
            content: text,
            channelLabel: channelLabel,
            modelLabel: modelLabel
        )) ?? thread

        let anchors = store.loadedPDF?.questionAnchors ?? []
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec,
            questionAnchors: anchors
        )

        let parsedQNum = QuestionNumberParser.parseQuestionNumber(from: text)
        let matchedAnchor: PDFQuestionAnchor? = {
            if let qNum = parsedQNum {
                return anchors.first(where: { $0.questionNumber == qNum })
            }
            if let selNum = selectedVoiceQuestionNumber {
                return anchors.first(where: { $0.questionNumber == selNum })
            }
            return nil
        }()

        let targetRect: CGRect
        let targetLabel: String
        if let anchor = matchedAnchor {
            selectedVoiceQuestionNumber = anchor.questionNumber
            focusCanvasRect = anchor.canvasRect
            focusTrigger += 1
            targetRect = anchor.canvasRect
            targetLabel = "第 \(anchor.questionNumber) 题"
        } else {
            let zoom = max(0.25, viewport.zoom)
            let effW = max(320.0, Double(stageSize.width))
            let effH = max(280.0, Double(stageSize.height))
            let visRect = CGRect(
                x: max(0.0, -viewport.ox / zoom),
                y: max(0.0, -viewport.oy / zoom),
                width: effW / zoom,
                height: effH / zoom
            )
            let paperBounds = CanvasCoords.getPaperBounds(layoutMap: store.layoutMap)
            let clampedVis = visRect.intersection(CGRect(
                x: paperBounds.minX - 60,
                y: paperBounds.minY - 20,
                width: paperBounds.width + 380,
                height: paperBounds.height + 40
            ))
            targetRect = (clampedVis.width > 40 && clampedVis.height > 40) ? clampedVis : updatedThread.canvasRect.cgRect
            targetLabel = updatedThread.questionLabel
        }

        var overlayImages: [Data] = []
        if let anchor = matchedAnchor, anchor.passageExcerpt != nil,
           let pRect = GradingEngine.resolvePassageCanvasRect(
            questionNumber: anchor.questionNumber,
            moduleTag: "资料分析",
            questionRect: anchor.canvasRect,
            slices: store.loadedPDF?.slices ?? []
           ),
           !pRect.intersects(targetRect),
           let matPage = StrokeOverlayRenderer.renderRegionOverlay(
            paper: store.loadedPDF,
            canvasRect: pRect,
            summary: summary,
            questionLabel: "关联材料与统计表"
           ) {
            overlayImages.append(matPage.jpegData)
        }
        if let regionPage = StrokeOverlayRenderer.renderRegionOverlay(
            paper: store.loadedPDF,
            canvasRect: targetRect,
            summary: summary,
            questionLabel: targetLabel
        ) {
            overlayImages.append(regionPage.jpegData)
        }
        let targetQNum = matchedAnchor?.questionNumber ?? selectedVoiceQuestionNumber ?? 1
        let boundAnswerRes = boundAnswerExcerptResult(for: targetQNum)
        if !extraImages.isEmpty {
            overlayImages.append(contentsOf: extraImages)
        } else if let ansImg = boundAnswerRes?.pageImage {
            overlayImages.append(ansImg)
        }

        let promptToSend: String
        if let promptOverride {
            promptToSend = promptOverride
        } else if let anchor = matchedAnchor {
            let qStrokes = summary.strokesInScope.filter { $0.questionId == anchor.questionId }
            let qActive = qStrokes.filter { !$0.isErased && !$0.isUndone }.count
            let qErased = qStrokes.filter { $0.isErased && !$0.isUndone }.count
            let qPauses = summary.longPauses.filter { $0.questionId == anchor.questionId }
                .map { "\(Int((Double($0.durationMs) / 1000.0).rounded()))s" }
                .joined(separator: "、")
            var parts: [String] = []
            parts.append("用户提问：\(text)")
            parts.append("【定位题号】第 \(anchor.questionNumber) 题（第 \(anchor.pageIndex) 页）")
            if let passage = anchor.passageExcerpt, !passage.isEmpty {
                parts.append("【关联资料分析材料】\n\(passage)")
            }
            parts.append("【原题题干】\n\(anchor.excerptText)")
            parts.append("【考生在本题的手写反应】有效笔迹 \(qActive) 笔 · 擦除 \(qErased) 笔" + (qPauses.isEmpty ? "" : " · 长停顿：\(qPauses)"))
            parts.append("请结合左侧 PDF 原题图、手写笔迹与上述题干逐行列式子讲解，务必使用 ```formula 代码块或 `列式：` 独立行清晰展示公式、代入数据与计算步骤。")
            promptToSend = parts.joined(separator: "\n\n")
        } else {
            let visibleAnchors = anchors.filter { $0.canvasRect.intersects(targetRect) }
            let visibleText = visibleAnchors.map { "第\($0.questionNumber)题：\($0.excerptText)" }.joined(separator: "\n")
            if visibleText.isEmpty {
                promptToSend = text + "\n\n请结合附带当前视口 PDF 原题截图与我的蓝→红笔迹讲解，涉及计算请用 ```formula 代码块逐行列式。"
            } else {
                promptToSend = "用户提问：\(text)\n\n【当前左侧 PDF 视口题目参考】\n\(visibleText)\n\n请结合附带 PDF 底板与我的笔迹逐行列式子清晰讲解（用 ```formula 代码块展示算式）。"
            }
        }

        let memoryCtx = memoryStore.buildCrossAIContext(for: updatedThread)
        let injectedSysPrompt = LiveDocsStore.shared.buildInjectedContext(
            memoryContext: memoryCtx,
            answerExcerpt: boundAnswerRes?.text
        )

        isSendingInlineChat = true
        inlineChatError = nil
        inlineChatToast = nil
        let service = AIReviewService()
        let cfg = aiReviewConfig

        Task { @MainActor in
            do {
                let reply = try await service.sendChatTurn(
                    config: cfg,
                    thread: thread,
                    userMessage: promptToSend,
                    overlayImages: overlayImages,
                    memoryContext: memoryCtx,
                    systemPromptOverride: injectedSysPrompt
                )
                _ = try? memoryStore.appendTurn(
                    threadId: updatedThread.id,
                    role: .assistant,
                    content: reply,
                    channelLabel: channelLabel,
                    modelLabel: modelLabel
                )
                HubSyncService.shared.triggerAutoSyncIfEnabled(
                    library: library,
                    memoryStore: memoryStore,
                    latestQuestionId: matchedAnchor?.questionId ?? store.activeQuestionId
                )
            } catch {
                inlineChatError = error.localizedDescription
            }
            isSendingInlineChat = false
        }
    }

    func saveThreadToMemory(_ thread: QuestionChatThread) {
        let lastAssistant = thread.messages.last(where: { $0.role == .assistant })?.content
            ?? thread.messages.last?.content
            ?? "原位框选题目行为分析待巩固"
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds
        )
        let durationSec = max(15, Int((Double(summary.totalDurationMs) / 1000.0).rounded()))
        let entry = MistakeLedgerEntry(
            paperHash: thread.paperHash,
            paperTitle: thread.paperTitle,
            questionLabel: thread.questionLabel,
            moduleTag: "资料分析/数量",
            errorTags: ["计算截位偏差", "停笔卡点"],
            durationSec: durationSec,
            pauseCount: summary.longPauses.count,
            eraseCount: summary.erasedStrokeCount,
            summary: String(lastAssistant.replacingOccurrences(of: "\n", with: " ").prefix(90)),
            takeaway: "优先判别选项量级与截位精度，连续卡顿 >30s 先标疑跳过。"
        )
        try? memoryStore.addLedgerEntry(entry)
        inlineChatToast = "已沉淀至错因台账并更新跨 AI 长期记忆档案"
        HubSyncService.shared.triggerAutoSyncIfEnabled(
            library: library,
            memoryStore: memoryStore,
            latestQuestionId: store.activeQuestionId
        )
    }

    func shareThreadForOfficialApp(_ thread: QuestionChatThread) {
        let ctx = memoryStore.buildCrossAIContext(for: thread)
        let text = "\(ctx)\n\n请针对《\(thread.paperTitle)》的「\(thread.questionLabel)」继续分析我的演算过程与提速方案。"
        UIPasteboard.general.string = text
        inlineChatToast = "已复制题目背景与跨 AI 记忆，可直接在 ChatGPT / Gemini 粘贴提问"
    }

    func importReplyIntoThread(_ reply: String, thread: QuestionChatThread) {
        _ = try? memoryStore.appendTurn(
            threadId: thread.id,
            role: .assistant,
            content: reply,
            channelLabel: "官方 App",
            modelLabel: "订阅粘贴导入"
        )
        inlineChatToast = "已将官方 App 回复保存至当前题目对话"
        HubSyncService.shared.triggerAutoSyncIfEnabled(
            library: library,
            memoryStore: memoryStore,
            latestQuestionId: store.activeQuestionId
        )
    }

    // MARK: - 笔锋手感快选浮条（底栏复点已选笔具弹出，0pt 影响底栏高度/宽度）
    var nibStyleQuickPickerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "pencil.tip")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.activeBg)
                Text("笔锋手感选择（下一笔立即生效 · 随时切换实写对比）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showNibStylePicker = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(palette.textSecondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                ForEach(PenNibStyle.allCases) { style in
                    let isSelected = (nibStyle == style)
                    Button {
                        nibStyle = style
                        style.save()
                        Self.hapticGenerator.impactOccurred()
                        withAnimation(.easeOut(duration: 0.16)) {
                            showNibStylePicker = false
                        }
                        flashStatus("已切换笔锋：\(style.label)（\(style.shortSubtitle)）")
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 4) {
                                Text(style.label)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(palette.activeFg)
                                }
                            }

                            nibStrokeSampleView(for: style, foreground: isSelected ? palette.activeFg : palette.textPrimary)
                                .frame(height: 16)

                            Text(style.shortSubtitle)
                                .font(.system(size: 10))
                                .foregroundColor(isSelected ? palette.activeFg.opacity(0.88) : palette.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(isSelected ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("nib_quick_\(style.rawValue)")
                }
            }
        }
        .padding(11)
        .frame(maxWidth: 520)
        .background(palette.surface.opacity(0.98))
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1.2))
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nib_style_quick_picker")
    }

    @ViewBuilder
    private func nibStrokeSampleView(for style: PenNibStyle, foreground: Color) -> some View {
        Canvas { ctx, size in
            let midY = size.height * 0.52
            let w = size.width
            switch style {
            case .monoline:
                var p = Path()
                p.move(to: CGPoint(x: 4, y: midY + 2))
                p.addCurve(
                    to: CGPoint(x: w - 4, y: midY - 1),
                    control1: CGPoint(x: w * 0.35, y: midY - 5),
                    control2: CGPoint(x: w * 0.65, y: midY + 4)
                )
                ctx.stroke(p, with: .color(foreground), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            case .pen:
                var top = Path()
                top.move(to: CGPoint(x: 4, y: midY + 1.5))
                top.addCurve(
                    to: CGPoint(x: w - 4, y: midY - 1.5),
                    control1: CGPoint(x: w * 0.35, y: midY - 6),
                    control2: CGPoint(x: w * 0.68, y: midY + 3)
                )
                ctx.stroke(top, with: .color(foreground), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: 2.5, y: midY, width: 3, height: 3)), with: .color(foreground))
                ctx.fill(Path(ellipseIn: CGRect(x: w - 5.5, y: midY - 3, width: 3, height: 3)), with: .color(foreground))
            case .fountainPen:
                var ribbon = Path()
                ribbon.move(to: CGPoint(x: 4, y: midY + 2))
                ribbon.addCurve(
                    to: CGPoint(x: w - 4, y: midY - 2),
                    control1: CGPoint(x: w * 0.32, y: midY - 8),
                    control2: CGPoint(x: w * 0.68, y: midY + 2)
                )
                ribbon.addLine(to: CGPoint(x: w - 4, y: midY - 1.2))
                ribbon.addCurve(
                    to: CGPoint(x: 4, y: midY + 2.8),
                    control1: CGPoint(x: w * 0.68, y: midY + 6.5),
                    control2: CGPoint(x: w * 0.32, y: midY - 2.5)
                )
                ribbon.closeSubpath()
                ctx.fill(ribbon, with: .color(foreground))
            }
        }
    }

    // MARK: - ExamPad v2.0 配套答案对照、母式沉淀与底板剧本预览
    var currentPaperHasBoundAnswerPDF: Bool {
        guard let pHash = store.paperHash ?? store.loadedPDF?.paperHash else { return false }
        return library.papers.first(where: { $0.paperHash == pHash })?.answerPdfHash != nil
    }

    func boundAnswerExcerptResult(for questionNumber: Int) -> BookChapterParser.AnswerExcerptResult? {
        guard let pHash = store.paperHash ?? store.loadedPDF?.paperHash,
              let ansData = library.loadAnswerPDFData(forPaperHash: pHash) else { return nil }
        return BookChapterParser.extractAnswerExcerpt(answerPDFData: ansData, questionNumber: questionNumber)
    }

    func boundAnswerExcerptText(for questionNumber: Int) -> String? {
        boundAnswerExcerptResult(for: questionNumber)?.text
    }

    func openBoundAnswerViewer() {
        let qNum = selectedVoiceQuestionNumber ?? AnswerKeyParser.questionNumber(from: store.activeQuestionId) ?? 1
        guard let pHash = store.paperHash ?? store.loadedPDF?.paperHash,
              let record = library.papers.first(where: { $0.paperHash == pHash }),
              let excerpt = boundAnswerExcerptResult(for: qNum) else {
            inlineChatToast = "暂未找到该书绑定的答案 PDF 或对应题号页"
            return
        }
        boundAnswerTitle = record.answerPdfTitle ?? "配套答案解析.pdf"
        boundAnswerQNum = qNum
        boundAnswerExcerpt = excerpt
        showBoundAnswerSheet = true
    }

    func depositMotherFormula(replyContent: String, thread: QuestionChatThread) {
        try? LiveDocsStore.shared.appendMethodFromAIReply(
            questionLabel: thread.questionLabel,
            replyContent: replyContent
        )
        inlineChatToast = "已将本题母式与变式沉淀到 method_memory.md（可随时在「模型与记忆」热编辑）"
    }

    func buildStoryboardPreviewData() -> (pages: [RenderedOverlayPage], storyboard: StoryboardAnalysisResult) {
        let anchors = store.loadedPDF?.questionAnchors ?? []
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            questionAnchors: anchors
        )
        let storyboard = SceneStoryboardEngine.analyze(
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionAnchors: anchors,
            questionIds: store.questionIds
        )
        let pages = StrokeOverlayRenderer.renderAllAnnotatedPages(
            paper: store.loadedPDF,
            summary: summary,
            questionAnchors: anchors,
            sceneSteps: storyboard.allSteps
        )
        return (pages, storyboard)
    }
}
