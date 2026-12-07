import SwiftUI
import UIKit

public enum AIReviewTab: String, CaseIterable, Identifiable {
    case analyze
    case memory
    case settings
    case history

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .analyze: return "复盘分析"
        case .memory: return "记忆档案"
        case .settings: return "接口设置"
        case .history: return "历史报告"
        }
    }
}

/// 独立端侧 AI 复盘工作台（CLI 订阅网关直连 / API 直连 / 分享官方 App / 记忆档案 / 历史报告，100% 跟随护眼三主题）
public struct AIReviewSheetView: View {
    @ObservedObject public var store: SessionStore
    @ObservedObject public var reportStore: AIReportStore
    @ObservedObject public var memoryStore: LearningMemoryStore
    @ObservedObject public var themeSettings: ThemeSettings

    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: AIReviewTab = .analyze
    @State private var config: AIReviewConfig = AIReviewConfig.loadSaved()
    @State private var selectedQuestionScope: String = "ALL"

    @State private var apiKeyDraft: String = ""
    @State private var keySavedForCurrentProvider: Bool = false
    @State private var gatewayTokenDraft: String = ""
    @State private var gatewayTokenSaved: Bool = false

    @State private var isTestingConnection: Bool = false
    @State private var isTestingGateway: Bool = false
    @State private var settingsFeedback: String?

    @State private var renderedPages: [RenderedOverlayPage] = []
    @State private var summary: ExamAnalyticsSummary?

    @State private var isAnalyzingRemote: Bool = false
    @State private var analyzeError: String?
    @State private var activeReportText: String = ""

    @State private var customNotesDraft: String = ""
    @State private var memoryFeedback: String?

    @State private var showShareSheet: Bool = false
    @State private var shareActivityItems: [Any] = []
    @State private var showPasteImportSheet: Bool = false
    @State private var pastedReplyText: String = ""

    @State private var selectedHistoryReport: AIReportRecord?
    @State private var toastText: String?

    private let keychain = KeychainHelper()
    private let service = AIReviewService()

    public init(
        store: SessionStore,
        reportStore: AIReportStore,
        memoryStore: LearningMemoryStore,
        themeSettings: ThemeSettings
    ) {
        self.store = store
        self.reportStore = reportStore
        self.memoryStore = memoryStore
        self.themeSettings = themeSettings
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    private var currentScope: AIReviewScope {
        selectedQuestionScope == "ALL" ? .fullSession : .singleQuestion(selectedQuestionScope)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabBar
                Divider().background(palette.border)

                Group {
                    switch selectedTab {
                    case .analyze:
                        analyzeTabBody
                    case .memory:
                        memoryTabBody
                    case .settings:
                        settingsTabBody
                    case .history:
                        historyTabBody
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.canvasBg)
            }
            .background(palette.canvasBg.ignoresSafeArea())
            .navigationTitle("AI 做题行为复盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                    .foregroundColor(palette.textPrimary)
                }
            }
        }
        .preferredColorScheme(themeSettings.theme == .dark ? .dark : .light)
        .onAppear {
            config = AIReviewConfig.loadSaved()
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
            gatewayTokenSaved = keychain.hasGatewayToken()
            customNotesDraft = memoryStore.userCustomNotes
            recomputeAnalyticsAndPreviews()
        }
        .onChange(of: selectedQuestionScope) { _, _ in
            recomputeAnalyticsAndPreviews()
        }
        .onChange(of: config.pauseThresholdSec) { _, _ in
            recomputeAnalyticsAndPreviews()
        }
        .sheet(isPresented: $showShareSheet) {
            ActivityShareSheet(items: shareActivityItems)
        }
        .sheet(isPresented: $showPasteImportSheet) {
            pasteImportModal
        }
        .sheet(item: $selectedHistoryReport) { item in
            historyDetailModal(item)
        }
    }

    // MARK: - 顶部分段 Tab（4 档）
    private var tabBar: some View {
        HStack(spacing: 8) {
            ForEach(AIReviewTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectedTab = tab
                    if tab == .memory {
                        customNotesDraft = memoryStore.userCustomNotes
                    }
                } label: {
                    Text(tab.label)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                        .background(isSelected ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.surface)
    }

    // MARK: - Tab 1: 复盘分析
    private var analyzeTabBody: some View {
        GeometryReader { geo in
            let hPad: CGFloat = 14
            let colSpacing: CGFloat = 10
            let contentW = max(320, geo.size.width - hPad * 2)
            let leftW = ((contentW - colSpacing) * 0.58).rounded(.down)
            let rightW = max(140, contentW - colSpacing - leftW)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    modeAndScopeCard

                    HStack(alignment: .top, spacing: colSpacing) {
                        if let summary {
                            digestSummaryCard(summary)
                                .frame(width: leftW, alignment: .topLeading)
                        }
                        overlayPreviewStrip
                            .frame(width: rightW, alignment: .topLeading)
                    }

                    switch config.preferredMode {
                    case .cliGateway:
                        cliGatewayActionsCard
                    case .apiDirect:
                        apiDirectActionsCard
                    case .subscriptionShare:
                        subscriptionActionsCard
                    }

                    if let toastText {
                        statusBanner(toastText, isError: false)
                    }
                    if let analyzeError {
                        statusBanner(analyzeError, isError: true)
                    }

                    if !activeReportText.isEmpty {
                        reportOutputCard(title: "本次诊断报告", text: activeReportText)
                    }
                }
                .padding(.horizontal, hPad)
                .padding(.vertical, 10)
            }
        }
    }

    private var modeAndScopeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("三通道 AI 复盘（自动注入跨 AI 学习记忆）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textSecondary)

                Spacer()

                HStack(spacing: 6) {
                    Text("分析范围")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.textSecondary)

                    Picker("分析范围", selection: $selectedQuestionScope) {
                        Text("整场复盘").tag("ALL")
                        ForEach(store.questionIds, id: \.self) { qid in
                            Text("单题 \(qid.uppercased())").tag(qid)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                }
            }

            HStack(spacing: 8) {
                ForEach(AIReviewMode.allCases) { mode in
                    let isSelected = config.preferredMode == mode
                    Button {
                        config.preferredMode = mode
                        config.save()
                        analyzeError = nil
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                    .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func digestSummaryCard(_ s: ExamAnalyticsSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("端侧实时行为分析摘要")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Text(s.scope.label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
            }

            let columns = [
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6)
            ]
            LazyVGrid(columns: columns, spacing: 6) {
                metricCell(label: "累计用时", value: formatDurationShort(s.totalDurationMs))
                metricCell(label: "活跃笔迹", value: "\(s.activeStrokeCount) 笔")
                metricCell(label: "软删除擦除", value: "\(s.erasedStrokeCount) 笔")
                metricCell(label: "长停笔(>=\(config.pauseThresholdSec)s)", value: "\(s.longPauses.count) 次")
                metricCell(label: "擦除热区", value: "\(s.eraseHotspots.count) 处")
                metricCell(label: "改选 / 撤销", value: "\(s.answerRevisions.count) / \(s.undoCount)")
            }
        }
        .padding(10)
        .frame(minHeight: 158, alignment: .top)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func metricCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundColor(palette.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(palette.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(palette.muted)
        .cornerRadius(AppTheme.innerRadius)
    }

    private var overlayPreviewStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("时序叠加 (蓝→红)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(1)
                Spacer()
                Text("\(renderedPages.count) 页")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundColor(palette.textSecondary)
            }

            if renderedPages.isEmpty {
                Text("当前暂无可渲染 PDF 页面")
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.textSecondary)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 8) {
                        ForEach(renderedPages) { item in
                            VStack(spacing: 3) {
                                Image(uiImage: item.image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(height: 104)
                                    .cornerRadius(AppTheme.innerRadius)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                            .stroke(palette.border, lineWidth: 1)
                                    )
                                Text("第 \(item.pageIndex) 页 · 笔迹 \(item.activeStrokeCount) · 热区 \(item.hotspotCount)")
                                    .font(.system(size: 10))
                                    .foregroundColor(palette.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(minHeight: 158, alignment: .top)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var cliGatewayActionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("CLI 订阅网关直连（\(config.cliBackend.label) · \(config.gatewayURL)）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(1)
                Spacer()
                Text("已注入记忆 \(memoryStore.ledger.count) 条")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textPrimary)
            }

            Button {
                runGatewayDirectReview()
            } label: {
                HStack(spacing: 8) {
                    if isAnalyzingRemote {
                        ProgressView().tint(palette.activeFg)
                    } else {
                        Image(systemName: "terminal")
                    }
                    Text(isAnalyzingRemote ? "正在调用本地/云端 CLI 订阅额度分析..." : "直连 CLI 订阅网关全自动复盘")
                        .fontWeight(.semibold)
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .foregroundColor(palette.activeFg)
                .background(palette.activeBg.opacity(isAnalyzingRemote ? 0.75 : 1.0))
                .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .disabled(isAnalyzingRemote)
        }
        .padding(10)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var subscriptionActionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("订阅额度投喂（零额外 API 费用 · 附带跨 AI 记忆直投官方 App）")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(palette.textSecondary)

            Button {
                triggerSubscriptionShare()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                    Text("生成图包并分享给 ChatGPT / Gemini")
                        .fontWeight(.semibold)
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .foregroundColor(palette.activeFg)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Button {
                    if let s = summary {
                        let pack = service.prepareSubscriptionSharePack(
                            summary: s,
                            pages: renderedPages,
                            memoryContext: memoryStore.buildCrossAIContext(),
                            copyPromptToPasteboard: true
                        )
                        _ = pack
                        toastText = "已复制含跨 AI 记忆的诊断提示词，可直接粘贴进官方 App"
                    }
                } label: {
                    Text("仅复制诊断提示词")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    pastedReplyText = ""
                    showPasteImportSheet = true
                } label: {
                    Text("粘贴官方 App 回复入库")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var apiDirectActionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("API 直连（\(config.apiProvider.label) · \(config.model)）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                Spacer()
                Text(keySavedForCurrentProvider ? "钥匙串已保存密钥" : "未配置密钥")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(keySavedForCurrentProvider ? palette.textPrimary : AppTheme.destructive)
            }

            if !keySavedForCurrentProvider {
                Button {
                    selectedTab = .settings
                } label: {
                    Text("尚未保存 API Key，点击前往「接口设置」填写")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(AppTheme.overtimeBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Button {
                runAPIDirectReview()
            } label: {
                HStack(spacing: 8) {
                    if isAnalyzingRemote {
                        ProgressView().tint(palette.activeFg)
                    } else {
                        Image(systemName: "sparkles")
                    }
                    Text(isAnalyzingRemote ? "正在发送时间着色图与日志分析..." : "开始 API 全自动复盘")
                        .fontWeight(.semibold)
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .foregroundColor(palette.activeFg)
                .background(palette.activeBg.opacity(isAnalyzingRemote ? 0.75 : 1.0))
                .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .disabled(isAnalyzingRemote)
        }
        .padding(10)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    // MARK: - Tab 2: 记忆档案（跨 AI 解耦学习记忆 + 错因台账）
    private var memoryTabBody: some View {
        GeometryReader { geo in
            let hPad: CGFloat = 14
            let spacing: CGFloat = 10
            let contentW = max(320, geo.size.width - hPad * 2)
            let leftW = ((contentW - spacing) * 0.50).rounded(.down)
            let rightW = max(140, contentW - spacing - leftW)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("跨 AI 通用长期学习记忆档案（换任何模型秒继承全盘历史）")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(palette.textPrimary)
                        Text("本地路径：Documents/ExamPadData/memory/ · 错因台账 \(memoryStore.ledger.count) 条 · 单题讨论 \(memoryStore.threads.count) 题")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(palette.textSecondary)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Button {
                            UIPasteboard.general.string = memoryStore.learnerMemoryMarkdown
                            memoryFeedback = "已复制完整 learner_memory.md，可直接贴给任何新 AI 接管分析"
                        } label: {
                            Text("复制全部记忆")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(palette.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button {
                            shareActivityItems = [memoryStore.memoryMarkdownURL]
                            showShareSheet = true
                        } label: {
                            Text("导出 .md")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(palette.activeFg)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.activeBg)
                                .cornerRadius(AppTheme.innerRadius)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background(palette.surface)
                .cornerRadius(AppTheme.outerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))

                HStack(alignment: .top, spacing: spacing) {
                    // 左栏：个人置顶长期记忆编辑器 + 自动汇总快照
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("个人备考置顶记忆（自动注入每次 AI 复盘）")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(palette.textPrimary)
                            Spacer()
                            Button("保存记忆") {
                                try? memoryStore.saveUserCustomNotes(customNotesDraft)
                                memoryFeedback = "已保存个人备考记忆至 learner_memory.md"
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(palette.activeFg)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(palette.activeBg)
                            .cornerRadius(AppTheme.innerRadius)
                            .buttonStyle(.plain)
                        }

                        TextEditor(text: $customNotesDraft)
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.textPrimary)
                            .scrollContentBackground(.hidden)
                            .frame(height: 64)
                            .padding(6)
                            .background(palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

                        Text("learner_memory.md 自动画像预览")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(palette.textSecondary)

                        ScrollView {
                            Text(Self.cleanMemoryPreview(memoryStore.learnerMemoryMarkdown))
                                .font(.system(size: 11))
                                .foregroundColor(palette.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(minHeight: 130, maxHeight: .infinity)
                        .padding(8)
                        .background(palette.muted.opacity(0.6))
                        .cornerRadius(AppTheme.innerRadius)
                    }
                    .padding(10)
                    .frame(width: leftW)
                    .frame(maxHeight: .infinity)
                    .background(palette.surface)
                    .cornerRadius(AppTheme.outerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))

                    // 右栏：跨套题结构化错因台账
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("跨套题错因台账 (mistake_ledger.jsonl)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(palette.textPrimary)
                            Spacer()
                            Text("\(memoryStore.ledger.count) 条")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundColor(palette.textSecondary)
                        }

                        if memoryStore.ledger.isEmpty {
                            VStack(spacing: 6) {
                                Text("暂无错因记录")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(palette.textPrimary)
                                Text("在 PDF 上框选提问并在侧边抽屉点「存入学习记忆」后，跨套题错因会自动汇聚到这里。")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(palette.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(16)
                        } else {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 8) {
                                    ForEach(memoryStore.ledger) { entry in
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 6) {
                                                Text(entry.moduleTag)
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundColor(palette.activeFg)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(palette.activeBg)
                                                    .cornerRadius(4)
                                                Spacer()
                                                Text("\(entry.durationSec)s · 停\(entry.pauseCount) · 擦\(entry.eraseCount)")
                                                    .font(.system(size: 10.5))
                                                    .monospacedDigit()
                                                    .foregroundColor(palette.textSecondary)
                                            }
                                            Text(entry.questionLabel)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(palette.textPrimary)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text(entry.summary)
                                                .font(.system(size: 11.5))
                                                .foregroundColor(palette.textPrimary)
                                            Text("避坑：\(entry.takeaway)")
                                                .font(.system(size: 11))
                                                .foregroundColor(palette.textSecondary)
                                        }
                                        .padding(8)
                                        .background(palette.muted)
                                        .cornerRadius(AppTheme.innerRadius)
                                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                    .frame(width: rightW)
                    .frame(maxHeight: .infinity)
                    .background(palette.surface)
                    .cornerRadius(AppTheme.outerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
                }

                if let memoryFeedback {
                    statusBanner(memoryFeedback, isError: false)
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, 10)
        }
    }

    // MARK: - Tab 3: 接口设置（双栏紧凑布局：左 CLI 订阅网关 + 右 API 直连，一屏全显无裁切）
    private var settingsTabBody: some View {
        GeometryReader { geo in
            let hPad: CGFloat = 14
            let spacing: CGFloat = 10
            let contentW = max(320, geo.size.width - hPad * 2)
            let colW = ((contentW - spacing) * 0.5).rounded(.down)
            let rightW = max(140, contentW - spacing - colW)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    // 顶排：默认复盘通道 + 长停笔阈值
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("默认工作通道")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(palette.textSecondary)
                            HStack(spacing: 6) {
                                ForEach(AIReviewMode.allCases) { mode in
                                    let isSelected = config.preferredMode == mode
                                    Button {
                                        config.preferredMode = mode
                                        config.save()
                                    } label: {
                                        Text(mode.shortLabel)
                                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                                            .background(isSelected ? palette.activeBg : palette.muted)
                                            .cornerRadius(AppTheme.innerRadius)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 5) {
                            Text("长停笔判定阈值")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(palette.textSecondary)
                            HStack(spacing: 5) {
                                ForEach(AIReviewConfig.allowedPauseThresholds, id: \.self) { sec in
                                    let isSelected = config.pauseThresholdSec == sec
                                    Button {
                                        config.pauseThresholdSec = sec
                                        config.save()
                                    } label: {
                                        Text("\(sec)s")
                                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                            .monospacedDigit()
                                            .frame(width: 44)
                                            .padding(.vertical, 6)
                                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                                            .background(isSelected ? palette.activeBg : palette.muted)
                                            .cornerRadius(AppTheme.innerRadius)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(palette.surface)
                    .cornerRadius(AppTheme.outerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))

                    // 中排双栏：左 CLI 订阅网关直连 / 右 API 直连
                    HStack(alignment: .top, spacing: spacing) {
                        cliGatewaySettingsCard
                            .frame(width: colW, alignment: .topLeading)
                        apiDirectSettingsCard
                            .frame(width: rightW, alignment: .topLeading)
                    }

                    if let settingsFeedback {
                        statusBanner(settingsFeedback, isError: settingsFeedback.contains("失败") || settingsFeedback.contains("未配置"))
                    }
                }
                .padding(.horizontal, hPad)
                .padding(.vertical, 10)
            }
        }
    }

    private var cliGatewaySettingsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("CLI 订阅网关直连")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Text(gatewayTokenSaved ? "钥匙串已存口令" : "无口令/可选")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.muted)
                    .cornerRadius(4)
            }

            Text("本机 / 云主机跑 cli_gateway 直调订阅 CLI")
                .font(.system(size: 10.5))
                .foregroundColor(palette.textSecondary)
                .lineLimit(1)

            labeledField(title: "Gateway URL", text: $config.gatewayURL, placeholder: AIReviewConfig.defaultGatewayURL)

            VStack(alignment: .leading, spacing: 4) {
                Text("CLI 后端")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 5) {
                    ForEach(CLIBackendPreset.allCases) { backend in
                        let isSelected = config.cliBackend == backend
                        Button {
                            config.cliBackend = backend
                        } label: {
                            Text(backend.label)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                                .background(isSelected ? palette.activeBg : palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("访问口令 (Keychain: provider.cliGateway)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 6) {
                    SecureField(
                        gatewayTokenSaved ? "已存口令（留空沿用）" : "Bearer Token（若网关开启校验）",
                        text: $gatewayTokenDraft
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

                    if gatewayTokenSaved {
                        Button("清除") {
                            try? keychain.deleteGatewayToken()
                            gatewayTokenSaved = false
                            gatewayTokenDraft = ""
                            settingsFeedback = "已移除 CLI 网关访问口令"
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(AppTheme.destructive)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    saveGatewayConfiguration()
                } label: {
                    let active = config.preferredMode == .cliGateway
                    Text("保存网关配置")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(active ? palette.activeFg : palette.textPrimary)
                        .background(active ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(active ? Color.clear : palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    testGatewayHealth()
                } label: {
                    Text(isTestingGateway ? "检测中..." : "测试 /health")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isTestingGateway)
            }
        }
        .padding(11)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(config.preferredMode == .cliGateway ? palette.activeBg : palette.border, lineWidth: config.preferredMode == .cliGateway ? 1.5 : 1))
    }

    private var apiDirectSettingsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("API 直连（独立运行）")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                if keySavedForCurrentProvider {
                    Text("钥匙串已存 Key")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.activeBg)
                        .cornerRadius(4)
                }
            }

            HStack(spacing: 6) {
                ForEach(AIAPIProvider.allCases) { provider in
                    let isSelected = config.apiProvider == provider
                    Button {
                        switchProvider(to: provider)
                    } label: {
                        Text(provider.label)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)
                }
            }

            labeledField(title: "Base URL", text: $config.baseURL, placeholder: config.apiProvider.defaultBaseURL)
            labeledField(title: "模型名称 (Model)", text: $config.model, placeholder: config.apiProvider.defaultModel)

            VStack(alignment: .leading, spacing: 4) {
                Text("API Key（Keychain 隔离加密存储）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 6) {
                    SecureField(
                        keySavedForCurrentProvider ? "已保存（留空沿用）" : "sk-... / AIza...",
                        text: $apiKeyDraft
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

                    if keySavedForCurrentProvider {
                        Button("清除") {
                            clearCurrentAPIKey()
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(AppTheme.destructive)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    saveConfiguration()
                } label: {
                    let active = config.preferredMode == .apiDirect
                    Text("保存 API 配置")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(active ? palette.activeFg : palette.textPrimary)
                        .background(active ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(active ? Color.clear : palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    testAPIConnection()
                } label: {
                    Text(isTestingConnection ? "测试中..." : "测试连接")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isTestingConnection)
            }
        }
        .padding(11)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(config.preferredMode == .apiDirect ? palette.activeBg : palette.border, lineWidth: config.preferredMode == .apiDirect ? 1.5 : 1))
    }

    // MARK: - Tab 4: 历史报告
    private var historyTabBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if reportStore.reports.isEmpty {
                    VStack(spacing: 8) {
                        Text("暂无已保存的复盘报告")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(palette.textPrimary)
                        Text("可通过「CLI 网关」或「API 直连」自动生成，或在投喂官方 App 后粘贴回复入库")
                            .font(.system(size: 12))
                            .foregroundColor(palette.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(32)
                    .background(palette.surface)
                    .cornerRadius(AppTheme.outerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
                } else {
                    ForEach(reportStore.reports) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(item.sourceMode.badgeLabel)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(palette.activeFg)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(palette.activeBg)
                                    .cornerRadius(4)

                                Text(item.scopeLabel)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(palette.textSecondary)

                                Spacer()

                                Text(formatTimestamp(item.createdAt))
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundColor(palette.textSecondary)
                            }

                            Text(item.paperTitle)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(palette.textPrimary)

                            Text(item.markdownReport)
                                .font(.system(size: 12))
                                .foregroundColor(palette.textSecondary)
                                .lineLimit(3)

                            HStack(spacing: 10) {
                                Button("查看全文") {
                                    selectedHistoryReport = item
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(palette.textPrimary)

                                Button("复制") {
                                    UIPasteboard.general.string = item.markdownReport
                                    toastText = "已复制历史报告正文"
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(palette.textSecondary)

                                Spacer()

                                Button("删除", role: .destructive) {
                                    try? reportStore.deleteReport(id: item.id)
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(AppTheme.destructive)
                            }
                            .padding(.top, 2)
                        }
                        .padding(12)
                        .background(palette.surface)
                        .cornerRadius(AppTheme.outerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - 辅助视图与弹窗
    private func labeledField(title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(palette.textSecondary)
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
        }
    }

    private func reportOutputCard(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Button("复制全文") {
                    UIPasteboard.general.string = text
                    toastText = "诊断报告已复制到剪贴板"
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(palette.textSecondary)
            }
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(palette.textPrimary)
                .textSelection(.enabled)
        }
        .padding(14)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func statusBanner(_ msg: String, isError: Bool) -> some View {
        Text(msg)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(isError ? AppTheme.destructive : palette.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(isError ? AppTheme.lockedBg.opacity(themeSettings.theme == .dark ? 0.2 : 1.0) : palette.muted)
            .cornerRadius(AppTheme.innerRadius)
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                    .stroke(isError ? AppTheme.lockedBorder : palette.border, lineWidth: 1)
            )
    }

    private var pasteImportModal: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("将 ChatGPT / Gemini 官方 App 生成的诊断文本粘贴到下方即可归档")
                        .font(.system(size: 12))
                        .foregroundColor(palette.textSecondary)
                    Spacer()
                    Button("从剪贴板读取") {
                        if let clip = UIPasteboard.general.string {
                            pastedReplyText = clip
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                }

                TextEditor(text: $pastedReplyText)
                    .font(.system(size: 13))
                    .foregroundColor(palette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

                Button {
                    let trimmed = pastedReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, let s = summary else { return }
                    let record = AIReportRecord(
                        sessionId: s.sessionId,
                        paperTitle: s.paperTitle,
                        scopeLabel: s.scope.label,
                        sourceMode: .subscriptionShare,
                        modelLabel: "官方 App 订阅导入",
                        promptSnapshot: s.prompt,
                        markdownReport: trimmed
                    )
                    try? reportStore.saveReport(record)
                    activeReportText = trimmed
                    showPasteImportSheet = false
                    toastText = "已保存至本地「历史报告」"
                } label: {
                    Text("保存至历史报告")
                        .font(.system(size: 13.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundColor(palette.activeFg)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .background(palette.canvasBg.ignoresSafeArea())
            .navigationTitle("导入官方 App 复盘回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPasteImportSheet = false }
                }
            }
        }
        .preferredColorScheme(themeSettings.theme == .dark ? .dark : .light)
    }

    private func historyDetailModal(_ item: AIReportRecord) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("\(item.sourceMode.badgeLabel) · \(item.modelLabel)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(palette.textSecondary)
                        Spacer()
                        Text(formatTimestamp(item.createdAt))
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.textSecondary)
                    }
                    reportOutputCard(title: "\(item.paperTitle)（\(item.scopeLabel)）", text: item.markdownReport)
                }
                .padding(16)
            }
            .background(palette.canvasBg.ignoresSafeArea())
            .navigationTitle("复盘报告详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { selectedHistoryReport = nil }
                }
            }
        }
        .preferredColorScheme(themeSettings.theme == .dark ? .dark : .light)
    }

    // MARK: - 业务动作
    private func recomputeAnalyticsAndPreviews() {
        let computed = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            scope: currentScope,
            pauseThresholdSec: config.pauseThresholdSec
        )
        summary = computed
        renderedPages = StrokeOverlayRenderer.renderOverlayPages(paper: store.loadedPDF, summary: computed)
    }

    private func triggerSubscriptionShare() {
        recomputeAnalyticsAndPreviews()
        guard let summary else { return }
        let pack = service.prepareSubscriptionSharePack(
            summary: summary,
            pages: renderedPages,
            memoryContext: memoryStore.buildCrossAIContext(),
            copyPromptToPasteboard: true
        )
        var items: [Any] = pack.images
        items.append(pack.prompt)
        shareActivityItems = items
        toastText = "已复制含跨 AI 记忆的诊断 Prompt，请在分享面板选择 ChatGPT / Gemini"
        showShareSheet = true
    }

    private func runGatewayDirectReview() {
        recomputeAnalyticsAndPreviews()
        guard let summary else { return }
        config.save()

        isAnalyzingRemote = true
        analyzeError = nil
        toastText = nil
        let jpegs = renderedPages.map(\.jpegData)
        let fullPrompt = "\(memoryStore.buildCrossAIContext())\n\n---\n\n\(summary.prompt)"
        let token = keychain.loadGatewayToken() ?? ""

        Task { @MainActor in
            do {
                let reportText = try await service.analyzeWithGateway(
                    config: config,
                    token: token,
                    prompt: fullPrompt,
                    jpegImages: jpegs
                )
                let record = AIReportRecord(
                    sessionId: summary.sessionId,
                    paperTitle: summary.paperTitle,
                    scopeLabel: summary.scope.label,
                    sourceMode: .cliGateway,
                    modelLabel: "CLI · \(config.cliBackend.label)",
                    promptSnapshot: fullPrompt,
                    markdownReport: reportText
                )
                try? reportStore.saveReport(record)
                activeReportText = reportText
                toastText = "CLI 订阅网关复盘完成并已保存至「历史报告」"
            } catch {
                analyzeError = error.localizedDescription
            }
            isAnalyzingRemote = false
        }
    }

    private func runAPIDirectReview() {
        recomputeAnalyticsAndPreviews()
        guard let summary else { return }
        let key = keychain.loadKey(for: config.apiProvider) ?? ""
        guard !key.isEmpty else {
            analyzeError = AIReviewError.missingAPIKey.localizedDescription
            return
        }

        isAnalyzingRemote = true
        analyzeError = nil
        toastText = nil
        let jpegs = renderedPages.map(\.jpegData)
        let fullPrompt = "\(memoryStore.buildCrossAIContext())\n\n---\n\n\(summary.prompt)"

        Task { @MainActor in
            do {
                let reportText = try await service.analyzeWithAPI(
                    config: config,
                    apiKey: key,
                    prompt: fullPrompt,
                    jpegImages: jpegs
                )
                let record = AIReportRecord(
                    sessionId: summary.sessionId,
                    paperTitle: summary.paperTitle,
                    scopeLabel: summary.scope.label,
                    sourceMode: .apiDirect,
                    modelLabel: "\(config.apiProvider.label) · \(config.model)",
                    promptSnapshot: fullPrompt,
                    markdownReport: reportText
                )
                try? reportStore.saveReport(record)
                activeReportText = reportText
                toastText = "API 复盘完成并已保存至「历史报告」"
            } catch {
                analyzeError = error.localizedDescription
            }
            isAnalyzingRemote = false
        }
    }

    private func switchProvider(to provider: AIAPIProvider) {
        let oldProvider = config.apiProvider
        config.apiProvider = provider
        if config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || config.baseURL == oldProvider.defaultBaseURL {
            config.baseURL = provider.defaultBaseURL
        }
        if config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || config.model == oldProvider.defaultModel {
            config.model = provider.defaultModel
        }
        apiKeyDraft = ""
        keySavedForCurrentProvider = keychain.hasKey(for: provider)
        settingsFeedback = nil
    }

    private func saveGatewayConfiguration() {
        config.save()
        let trimmed = gatewayTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !trimmed.isEmpty {
                try keychain.saveGatewayToken(trimmed)
                gatewayTokenDraft = ""
            }
            gatewayTokenSaved = keychain.hasGatewayToken()
            settingsFeedback = "CLI 网关配置已保存（后端: \(config.cliBackend.label)）" + (gatewayTokenSaved ? "，口令已存入 Keychain" : "")
        } catch {
            settingsFeedback = "保存网关口令失败：\(error.localizedDescription)"
        }
    }

    private func testGatewayHealth() {
        config.save()
        let draft = gatewayTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeToken = draft.isEmpty ? (keychain.loadGatewayToken() ?? "") : draft
        if !draft.isEmpty {
            try? keychain.saveGatewayToken(draft)
            gatewayTokenDraft = ""
            gatewayTokenSaved = keychain.hasGatewayToken()
        }

        isTestingGateway = true
        settingsFeedback = nil
        Task { @MainActor in
            do {
                let status = try await service.testGatewayHealth(config: config, token: activeToken)
                settingsFeedback = status
            } catch {
                settingsFeedback = "网关检测失败：\(error.localizedDescription)"
            }
            isTestingGateway = false
        }
    }

    private func saveConfiguration() {
        config.save()
        let trimmedKey = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !trimmedKey.isEmpty {
                try keychain.saveKey(trimmedKey, for: config.apiProvider)
                apiKeyDraft = ""
            }
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
            settingsFeedback = "API 配置已保存" + (keySavedForCurrentProvider ? "（密钥已安全存入系统钥匙串）" : "")
        } catch {
            settingsFeedback = "保存密钥失败：\(error.localizedDescription)"
        }
    }

    private func clearCurrentAPIKey() {
        do {
            try keychain.deleteKey(for: config.apiProvider)
            apiKeyDraft = ""
            keySavedForCurrentProvider = false
            settingsFeedback = "已从系统钥匙串移除 \(config.apiProvider.label) 密钥"
        } catch {
            settingsFeedback = "清除密钥失败：\(error.localizedDescription)"
        }
    }

    private func testAPIConnection() {
        config.save()
        let draft = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeKey = draft.isEmpty ? (keychain.loadKey(for: config.apiProvider) ?? "") : draft
        guard !activeKey.isEmpty else {
            settingsFeedback = "未配置 API Key，请先输入后再测试"
            return
        }
        if !draft.isEmpty {
            try? keychain.saveKey(draft, for: config.apiProvider)
            apiKeyDraft = ""
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
        }

        isTestingConnection = true
        settingsFeedback = nil
        Task { @MainActor in
            do {
                let reply = try await service.testConnection(config: config, apiKey: activeKey)
                settingsFeedback = "连接成功：\(reply)"
            } catch {
                settingsFeedback = "连接失败：\(error.localizedDescription)"
            }
            isTestingConnection = false
        }
    }

    private func formatDurationShort(_ ms: Int64) -> String {
        let total = max(0, Int((Double(ms) / 1000.0).rounded()))
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    private static func cleanMemoryPreview(_ raw: String) -> String {
        let filtered = raw
            .components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed != "<!-- USER_MEMORY_START -->" && trimmed != "<!-- USER_MEMORY_END -->"
            }
            .map { line -> String in
                var s = line
                if s.hasPrefix("### ") { s = String(s.dropFirst(4)) }
                else if s.hasPrefix("## ") { s = "【" + String(s.dropFirst(3)) + "】" }
                else if s.hasPrefix("# ") { s = String(s.dropFirst(2)) }
                return s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            }
        return filtered.joined(separator: "\n")
    }

    private func formatTimestamp(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        return fmt.string(from: date)
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
