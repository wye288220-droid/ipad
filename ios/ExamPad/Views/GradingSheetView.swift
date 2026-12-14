import SwiftUI
import PDFKit

/// 主界面 1 试卷答案录入 / PDF 尾页智能提取弹窗
public struct AnswerKeyImportSheet: View {
    public let paper: PaperRecord
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var answerKeyStore: AnswerKeyStore
    public let palette: ThemePalette

    @State private var inputText: String = ""
    @State private var sourceHint: String = "文本录入"
    @State private var statusMessage: String?
    @Environment(\.dismiss) private var dismiss

    public init(
        paper: PaperRecord,
        library: PaperLibrary,
        answerKeyStore: AnswerKeyStore,
        palette: ThemePalette
    ) {
        self.paper = paper
        self.library = library
        self.answerKeyStore = answerKeyStore
        self.palette = palette
    }

    private var parsedPreview: [String: AnswerOption] {
        AnswerKeyParser.parse(inputText)
    }

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(paper.paperTitle)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundColor(palette.textPrimary)
                        Text("支持 `1-5 ACBDC`、`1.A 2、B 3)C`、纯字母串 `ACBDC`，或自动扫描 PDF 尾页参考答案。")
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.textSecondary)
                    }
                    Spacer()
                    Button {
                        extractFromPaperPDF()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.text.magnifyingglass")
                            Text("从 PDF 尾页识别")
                                .fontWeight(.semibold)
                        }
                        .font(.system(size: 12))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)
                }

                TextEditor(text: $inputText)
                    .font(.system(size: 13.5, design: .monospaced))
                    .foregroundColor(palette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(height: 150)
                    .background(palette.surface)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

                HStack {
                    Text("实时解析结果：共 \(parsedPreview.count) 题")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(parsedPreview.isEmpty ? palette.textSecondary : AppTheme.success)
                    Spacer()
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.textSecondary)
                    }
                }

                if !parsedPreview.isEmpty {
                    ScrollView {
                        Text(AnswerKeyParser.formatCompactSummary(parsedPreview))
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundColor(palette.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                    }
                    .frame(maxHeight: 110)
                }

                Spacer()

                HStack(spacing: 10) {
                    if answerKeyStore.record(for: paper.paperHash) != nil {
                        Button("清空已存答案", role: .destructive) {
                            try? answerKeyStore.delete(paperHash: paper.paperHash)
                            inputText = ""
                            statusMessage = "已清除标准答案"
                        }
                        .buttonStyle(.bordered)
                    }
                    Spacer()
                    Button {
                        do {
                            try answerKeyStore.save(
                                paperHash: paper.paperHash,
                                paperTitle: paper.paperTitle,
                                answers: parsedPreview,
                                sourceHint: sourceHint
                            )
                            dismiss()
                        } catch {
                            statusMessage = "保存失败：\(error.localizedDescription)"
                        }
                    } label: {
                        Text("保存答案（\(parsedPreview.count) 题）")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(palette.activeFg)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(parsedPreview.isEmpty ? palette.textSecondary.opacity(0.35) : palette.activeBg)
                            .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)
                    .disabled(parsedPreview.isEmpty)
                }
            }
            .padding(18)
            .background(palette.canvasBg)
            .navigationTitle("导入试卷标准答案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if let existing = answerKeyStore.record(for: paper.paperHash) {
                    inputText = AnswerKeyParser.formatCompactSummary(existing.typedAnswers)
                    sourceHint = existing.sourceHint
                }
            }
        }
    }

    private func extractFromPaperPDF() {
        guard let data = library.loadPaperData(paperHash: paper.paperHash),
              let doc = PDFDocument(data: data) else {
            statusMessage = "无法读取本地 PDF 文本层"
            return
        }
        let found = AnswerKeyParser.extractFromPDF(document: doc)
        if found.isEmpty {
            statusMessage = "尾页未识别到标准答案区，请直接粘贴文本"
        } else {
            inputText = AnswerKeyParser.formatCompactSummary(found)
            sourceHint = "PDF 尾页自动识别"
            statusMessage = "成功识别 \(found.count) 题标准答案"
        }
    }
}

/// 交卷自动判分成绩单与优先复盘队列弹窗
public struct GradingSheetView: View {
    @ObservedObject public var store: SessionStore
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var memoryStore: LearningMemoryStore
    @ObservedObject public var answerKeyStore: AnswerKeyStore
    @ObservedObject public var spacedReviewStore: SpacedReviewStore
    @ObservedObject public var typeMasteryStore: TypeMasteryStore
    @Binding public var practiceMetadata: ActivePracticeSessionMetadata
    public let palette: ThemePalette
    public let onStartVoiceReview: (_ item: QuestionGradeItem) -> Void
    public let onLaunchTypeRetest: ((_ module: String, _ questionType: String) -> Void)?
    public let onAfterEnqueue: () -> Void

    @State private var quickAnswerInput: String = ""
    @State private var enqueueBanner: String?
    @State private var evaluatedTypeRecord: TypeMasteryRecord?
    @State private var spacedSyncBanner: String?
    @Environment(\.dismiss) private var dismiss

    public init(
        store: SessionStore,
        library: PaperLibrary,
        memoryStore: LearningMemoryStore,
        answerKeyStore: AnswerKeyStore,
        spacedReviewStore: SpacedReviewStore,
        typeMasteryStore: TypeMasteryStore = TypeMasteryStore.shared,
        practiceMetadata: Binding<ActivePracticeSessionMetadata>? = nil,
        palette: ThemePalette,
        onStartVoiceReview: @escaping (_ item: QuestionGradeItem) -> Void,
        onLaunchTypeRetest: ((_ module: String, _ questionType: String) -> Void)? = nil,
        onAfterEnqueue: @escaping () -> Void = {}
    ) {
        self.store = store
        self.library = library
        self.memoryStore = memoryStore
        self.answerKeyStore = answerKeyStore
        self.spacedReviewStore = spacedReviewStore
        self.typeMasteryStore = typeMasteryStore
        self._practiceMetadata = practiceMetadata ?? .constant(ActivePracticeSessionMetadata())
        self.palette = palette
        self.onStartVoiceReview = onStartVoiceReview
        self.onLaunchTypeRetest = onLaunchTypeRetest
        self.onAfterEnqueue = onAfterEnqueue
    }

    private var paperHash: String {
        store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
    }

    private var paperTitle: String {
        store.paperTitle ?? store.loadedPDF?.paperTitle ?? "模拟行测样卷.pdf"
    }

    private var currentReport: SessionGradingReport? {
        guard let record = answerKeyStore.record(for: paperHash), !record.typedAnswers.isEmpty else {
            return nil
        }
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds
        )
        return GradingEngine.grade(
            sessionId: store.sessionId,
            paperHash: paperHash,
            paperTitle: paperTitle,
            questionIds: store.questionIds,
            userAnswers: store.state.answers,
            answerKey: record.typedAnswers,
            analyticsSummary: summary,
            slices: store.loadedPDF?.slices ?? [],
            moduleOverrides: practiceMetadata.moduleByQid
        )
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let report = currentReport {
                        reportHeaderKPIs(report)

                        if let masteryRec = evaluatedTypeRecord {
                            typeRetestMasteryCard(masteryRec, report: report)
                        }

                        if let spacedSyncBanner {
                            Text(spacedSyncBanner)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(palette.activeFg)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.activeBg)
                                .cornerRadius(AppTheme.innerRadius)
                        }

                        enqueueActionBar(report)

                        if let enqueueBanner {
                            Text(enqueueBanner)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(AppTheme.success)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(AppTheme.success.opacity(0.10))
                                .cornerRadius(AppTheme.innerRadius)
                        }

                        priorityQueueSection(report)
                        allQuestionsGridSection(report)
                    } else {
                        missingAnswerKeyCard
                    }
                }
                .padding(18)
            }
            .background(palette.canvasBg)
            .navigationTitle("自动判分成绩单与优先复盘队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                applyPracticeContextOutcomesIfNeeded()
            }
        }
    }

    private func reportHeaderKPIs(_ report: SessionGradingReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(report.paperTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text("共 \(report.totalQuestions) 题 · 已答 \(report.answeredCount) 题")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundColor(palette.textSecondary)
            }

            HStack(spacing: 10) {
                kpiBox(title: "卷面正确率", value: String(format: "%.0f%%", report.accuracyPercent), tint: palette.activeBg)
                kpiBox(title: "错题（最高优）", value: "\(report.wrongCount) 题", tint: AppTheme.destructive)
                kpiBox(title: "卡壳蒙对", value: "\(report.slowCorrectCount) 题", tint: Color(hex: "#D97706"))
                kpiBox(title: "稳对 / 未答", value: "\(report.correctCount) / \(report.unansweredCount)", tint: AppTheme.success)
            }
        }
        .padding(14)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func kpiBox(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(palette.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 18, weight: .bold))
                .monospacedDigit()
                .foregroundColor(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(palette.muted)
        .cornerRadius(AppTheme.innerRadius)
    }

    private func enqueueActionBar(_ report: SessionGradingReport) -> some View {
        HStack(spacing: 10) {
            let needCount = report.priorityReviewQueue.count
            Button {
                do {
                    let added = try spacedReviewStore.enqueueFromGrading(
                        report,
                        includeSlowCorrect: true,
                        includeUnanswered: true,
                        dueImmediately: false,
                        memoryLedger: memoryStore.ledger
                    )
                    enqueueBanner = added > 0
                        ? "已将 \(added) 道待复盘题目加入 1/3/7 天遗忘曲线二刷计划"
                        : "本卷待复盘题目均已在 1/3/7 天二刷计划中"
                    onAfterEnqueue()
                } catch {
                    enqueueBanner = "入库失败：\(error.localizedDescription)"
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.plus")
                    Text("将错题加入 1/3/7 天二刷计划（\(needCount) 题）")
                        .fontWeight(.semibold)
                }
                .font(.system(size: 13))
                .foregroundColor(palette.activeFg)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(needCount == 0 ? palette.textSecondary.opacity(0.4) : palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .disabled(needCount == 0)
            .accessibilityIdentifier("enqueue_spaced_review_btn")

            Spacer()

            Button("重新识别/修改答案") {
                if let existing = answerKeyStore.record(for: paperHash) {
                    quickAnswerInput = AnswerKeyParser.formatCompactSummary(existing.typedAnswers)
                }
                try? answerKeyStore.delete(paperHash: paperHash)
            }
            .font(.system(size: 12))
            .buttonStyle(.bordered)
        }
    }

    private func priorityQueueSection(_ report: SessionGradingReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("优先复盘队列（错题 → 卡壳蒙对 → 未答）")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Text("点击右侧直接定位原题并开启语音思路对照")
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.textSecondary)
            }

            if report.priorityReviewQueue.isEmpty {
                Text("太棒了！本场所有有答案题均稳步做对，无高风险卡壳题。")
                    .font(.system(size: 12.5))
                    .foregroundColor(AppTheme.success)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface)
                    .cornerRadius(AppTheme.innerRadius)
            } else {
                ForEach(report.priorityReviewQueue) { item in
                    priorityRow(item)
                }
            }
        }
    }

    private func priorityRow(_ item: QuestionGradeItem) -> some View {
        let badgeColor: Color = {
            switch item.status {
            case .wrong: return AppTheme.destructive
            case .slowCorrect: return Color(hex: "#D97706")
            case .unanswered: return palette.textSecondary
            case .correct: return AppTheme.success
            }
        }()

        let resolvedModule = practiceMetadata.moduleByQid[item.questionId] ?? item.moduleTag

        return HStack(spacing: 10) {
            Text(item.status.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(badgeColor)
                .cornerRadius(5)
                .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 3) {
                Text("\(item.questionLabel) · \(resolvedModule)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text("你的选择：\(item.userOption?.rawValue ?? "未答")  vs  正确答案：\(item.correctOption.rawValue)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(item.status == .wrong ? AppTheme.destructive : palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text("用时 \(item.durationSec)s · 擦除 \(item.eraseCount) 次 · 长停笔 \(item.longPauseCount) 次")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if let onLaunchTypeRetest {
                    Button {
                        let qType = practiceMetadata.questionTypesByQid[item.questionId]
                            ?? TypeMasteryStore.parseStructuredDiagnosis("", fallbackModule: resolvedModule, questionLabel: item.questionLabel).questionType
                        dismiss()
                        onLaunchTypeRetest(resolvedModule, qType)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("同题型复测")
                                .fontWeight(.semibold)
                        }
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("retest_from_grade_\(item.questionId)")
                }

                Button {
                    dismiss()
                    onStartVoiceReview(item)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "mic.fill")
                        Text("去语音复盘")
                            .fontWeight(.semibold)
                    }
                    .font(.system(size: 12))
                    .foregroundColor(palette.activeFg)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.activeBg)
                    .cornerRadius(AppTheme.innerRadius)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("voice_review_\(item.questionId)")
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(11)
        .background(palette.surface)
        .cornerRadius(AppTheme.innerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func allQuestionsGridSection(_ report: SessionGradingReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("逐题总览")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(palette.textPrimary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 8)], spacing: 8) {
                ForEach(report.items) { item in
                    let chipBg: Color = {
                        switch item.status {
                        case .wrong: return AppTheme.destructive.opacity(0.12)
                        case .slowCorrect: return Color(hex: "#D97706").opacity(0.14)
                        case .unanswered: return palette.muted
                        case .correct: return AppTheme.success.opacity(0.12)
                        }
                    }()
                    HStack(spacing: 4) {
                        Text("\(item.questionNumber).")
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                        Text("\(item.userOption?.rawValue ?? "-")/\(item.correctOption.rawValue)")
                            .font(.system(size: 11.5, design: .monospaced))
                        Spacer()
                        Text("\(item.durationSec)s")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundColor(palette.textSecondary)
                    }
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(chipBg)
                    .cornerRadius(6)
                }
            }
        }
        .padding(12)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var missingAnswerKeyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("尚未录入本卷标准答案")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(palette.textPrimary)
            Text("粘贴答案文本（如 `1-5 BBCCC`）或点击右侧按钮直接扫描 PDF 尾页参考答案，立即自动判分并生成优先复盘队列。")
                .font(.system(size: 12.5))
                .foregroundColor(palette.textSecondary)

            TextEditor(text: $quickAnswerInput)
                .font(.system(size: 13, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 110)
                .background(palette.canvasBg)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

            HStack(spacing: 10) {
                Button("自动识别 PDF 尾页答案") {
                    if let doc = store.loadedPDF?.document {
                        let parsed = AnswerKeyParser.extractFromPDF(document: doc)
                        if !parsed.isEmpty {
                            quickAnswerInput = AnswerKeyParser.formatCompactSummary(parsed)
                        }
                    }
                }
                .buttonStyle(.bordered)

                Spacer()

                let parsed = AnswerKeyParser.parse(quickAnswerInput)
                Button("立即判分（\(parsed.count) 题）") {
                    try? answerKeyStore.save(
                        paperHash: paperHash,
                        paperTitle: paperTitle,
                        answers: parsed,
                        sourceHint: "交卷时录入"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.activeBg)
                .disabled(parsed.isEmpty)
            }
        }
        .padding(16)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    // MARK: - v1.7 同题型复测 & 二刷闭环评估

    private func typeRetestMasteryCard(_ rec: TypeMasteryRecord, report: SessionGradingReport) -> some View {
        let isMastered = rec.status == .mastered
        let statusTint: Color = isMastered ? AppTheme.success : Color(hex: "#D97706")

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(rec.status.label)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(statusTint)
                    .cornerRadius(5)

                Text("同题型攻克评估：\(rec.module) · \(rec.questionType)")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(palette.textPrimary)

                Spacer()

                Text("第 \(rec.retestRound) 轮复测 · 已去重 \(rec.usedBankQids.count) 题")
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(palette.textSecondary)
            }

            Text(
                isMastered
                    ? "本轮复测全对（\(report.correctCount)/\(report.totalQuestions)）且无长停笔卡壳，系统已自动晋级为「已理解攻克（mastered）」并写入跨 AI 学习记忆档案。"
                    : "本轮尚有错题或卡壳（稳对 \(report.correctCount)/\(report.totalQuestions)），题型维持「复测中」。建议继续针对错题做 AI 题型深挖，并立即抽取下一批未刷新题巩固。"
            )
            .font(.system(size: 12.5))
            .foregroundColor(palette.textPrimary)

            if !rec.keyInsights.isEmpty {
                Text("跨 AI 核心要点：\(rec.keyInsights)")
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(2)
            }

            if !isMastered, let onLaunchTypeRetest {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                        onLaunchTypeRetest(rec.module, rec.questionType)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("继续下一轮同题型新题复测（跳过已刷题）")
                                .fontWeight(.semibold)
                        }
                        .font(.system(size: 12))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("next_round_type_retest_btn")
                }
            }
        }
        .padding(14)
        .background(statusTint.opacity(0.08))
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(statusTint.opacity(0.45), lineWidth: 1.2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("type_retest_mastery_card")
    }

    private func applyPracticeContextOutcomesIfNeeded() {
        guard let report = currentReport else { return }
        if practiceMetadata.appliedGradingSessionId == store.sessionId {
            switch practiceMetadata.context {
            case .regularPaper:
                if ProcessInfo.processInfo.arguments.contains("-UITestV17SeedDemo"),
                   let existing = typeMasteryStore.records.first(where: { $0.questionType == "两期比重差" || $0.status == .retesting }) {
                    evaluatedTypeRecord = existing
                }
            case .spacedRedo:
                spacedSyncBanner = "本场 1/3/7 天二刷进度已同步。"
            case .typeRetest(let mod, let qType, _):
                evaluatedTypeRecord = typeMasteryStore.record(forModule: mod, questionType: qType)
            }
            return
        }

        practiceMetadata.appliedGradingSessionId = store.sessionId

        switch practiceMetadata.context {
        case .regularPaper:
            if ProcessInfo.processInfo.arguments.contains("-UITestV17SeedDemo"),
               let existing = typeMasteryStore.records.first(where: { $0.questionType == "两期比重差" || $0.status == .retesting }) {
                evaluatedTypeRecord = existing
            }
        case .spacedRedo:
            var advanced = 0
            var resetCount = 0
            for item in report.items {
                if let spacedId = practiceMetadata.spacedItemIdsByQid[item.questionId] {
                    let ok = (item.status == .correct)
                    if ok { advanced += 1 } else { resetCount += 1 }
                    _ = try? spacedReviewStore.recordOutcome(itemId: spacedId, mastered: ok)
                }
            }
            if advanced + resetCount > 0 {
                spacedSyncBanner = "已自动回写 1/3/7 天二刷进度：\(advanced) 题进阶巩固，\(resetCount) 题重置为明日再刷。"
                onAfterEnqueue()
            }
        case .typeRetest(let mod, let qType, let bankQids):
            let stuckOrError = report.wrongCount + report.unansweredCount + report.slowCorrectCount
            if let updated = try? typeMasteryStore.recordRetestOutcome(
                module: mod,
                questionType: qType,
                totalCount: report.totalQuestions,
                correctCount: report.correctCount,
                slowOrErasedCount: stuckOrError,
                bankQids: bankQids
            ) {
                evaluatedTypeRecord = updated
                memoryStore.updateTypeMasteryMarkdownSection(typeMasteryStore.buildMemoryMarkdownSection())
                onAfterEnqueue()
            }
        }
    }
}
