import SwiftUI
import UIKit

/// 主界面 3 · 模型与记忆：跨助手数据互联（MCP / OpenAPI / 深度链接）+ 三通道模型配置 + 护眼主题与跨 AI 学习记忆
public struct AIHubHomeView: View {
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var themeSettings: ThemeSettings
    @ObservedObject public var memoryStore: LearningMemoryStore
    @ObservedObject public var reportStore: AIReportStore
    @ObservedObject public var typeMasteryStore: TypeMasteryStore
    @ObservedObject private var hubSync = HubSyncService.shared

    @State private var config: AIReviewConfig = AIReviewConfig.loadSaved()
    @State private var uiScalePreset: UIScalePreset = UIScalePreset.loadSaved()
    @State private var seamlessMerge: Bool = SeamlessMergeSettings.isEnabled()
    @State private var pencilOnly: Bool = PencilOnlySettings.isEnabled()
    @State private var autoHubSync: Bool = HubSyncSettings.isAutoSyncEnabled()
    @State private var customNotesDraft: String = ""
    @State private var memoryToast: String?
    @State private var hubToast: String?
    @State private var qbStats: QuestionBankStatsResponse?
    @State private var isCheckingQB: Bool = false
    @State private var qbStatusMessage: String?

    public init(
        library: PaperLibrary,
        themeSettings: ThemeSettings,
        memoryStore: LearningMemoryStore,
        reportStore: AIReportStore,
        typeMasteryStore: TypeMasteryStore = TypeMasteryStore.shared
    ) {
        self.library = library
        self.themeSettings = themeSettings
        self.memoryStore = memoryStore
        self.reportStore = reportStore
        self.typeMasteryStore = typeMasteryStore
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerRow
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .background(palette.surface)
                .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .bottom)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    LiveDocsEditorCard(liveDocs: LiveDocsStore.shared, memoryStore: memoryStore, palette: palette)
                    AIConfigEditorView(config: $config, palette: palette, sideBySideThreshold: 640)
                    crossAssistantHubCard
                    typeMasteryAndQuestionBankCard

                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            appearanceAndPenCard
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            crossAIMemoryOverviewCard
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .frame(minWidth: 720)

                        VStack(alignment: .leading, spacing: 10) {
                            appearanceAndPenCard
                            crossAIMemoryOverviewCard
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 22)
            }
        }
        .background(palette.canvasBg.ignoresSafeArea())
        .onAppear {
            config = AIReviewConfig.loadSaved()
            uiScalePreset = UIScalePreset.loadSaved()
            seamlessMerge = SeamlessMergeSettings.isEnabled()
            pencilOnly = PencilOnlySettings.isEnabled()
            autoHubSync = HubSyncSettings.isAutoSyncEnabled()
            customNotesDraft = memoryStore.userCustomNotes
            typeMasteryStore.reload()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("模型与记忆")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(palette.textPrimary)
                Text("跨助手数据互联（MCP / OpenAPI / 深度链接）、三通道模型网关与跨 AI 通用学习记忆")
                    .font(.system(size: 12))
                    .foregroundColor(palette.textSecondary)
            }
            Spacer()
            Text("当前通道：\(config.preferredMode.shortLabel)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(palette.activeFg)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
        }
    }

    // MARK: - v1.5 跨助手数据互联（MCP / OpenAPI / 深度链接）
    private var crossAssistantHubCard: some View {
        let mcpAddress = HubSyncService.buildMCPAddress(from: config.gatewayURL)
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("跨助手数据互联（MCP / OpenAPI / 深度链接）")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(palette.textPrimary)
                        Text("同步状态：\(hubSync.isSyncing ? "正在同步到 ExamPad Hub..." : hubSync.lastSyncStatus)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(palette.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Toggle("自动同步到 AI 数据中心", isOn: $autoHubSync)
                        .toggleStyle(.switch)
                        .labelsHidden()
                    Text("自动同步到 AI 数据中心")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.textPrimary)
                        .onChange(of: autoHubSync) { _, val in
                            HubSyncSettings.setAutoSyncEnabled(val)
                        }
                    Button {
                        triggerManualSync()
                    } label: {
                        Text(hubSync.isSyncing ? "同步中..." : "立即同步")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(palette.activeFg)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.activeBg)
                            .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)
                    .disabled(hubSync.isSyncing)
                }
                .frame(minWidth: 680)

                VStack(alignment: .leading, spacing: 6) {
                    Text("跨助手数据互联（MCP / OpenAPI / 深度链接）")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text("同步状态：\(hubSync.isSyncing ? "正在同步到 ExamPad Hub..." : hubSync.lastSyncStatus)")
                        .font(.system(size: 11))
                        .foregroundColor(palette.textSecondary)
                    HStack {
                        Toggle("自动同步到 AI 数据中心", isOn: $autoHubSync)
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.textPrimary)
                            .onChange(of: autoHubSync) { _, val in
                                HubSyncSettings.setAutoSyncEnabled(val)
                            }
                        Button {
                            triggerManualSync()
                        } label: {
                            Text(hubSync.isSyncing ? "同步中..." : "立即同步")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(palette.activeFg)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.activeBg)
                                .cornerRadius(AppTheme.innerRadius)
                        }
                        .buttonStyle(.plain)
                        .disabled(hubSync.isSyncing)
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    mcpCopyPill(mcpAddress: mcpAddress)
                    Spacer(minLength: 4)
                    deepLinkQuickButtons
                }
                .frame(minWidth: 680)

                VStack(alignment: .leading, spacing: 6) {
                    mcpCopyPill(mcpAddress: mcpAddress)
                    deepLinkQuickButtons
                }
            }

            if let hubToast {
                Text(hubToast)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textPrimary)
            }
        }
        .padding(11)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func mcpCopyPill(mcpAddress: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "link")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(palette.textSecondary)
            Text("MCP 地址: \(mcpAddress)")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(palette.textPrimary)
                .lineLimit(1)
            Button("复制 MCP 地址") {
                UIPasteboard.general.string = mcpAddress
                hubToast = "已复制 MCP 地址与 OpenAPI 网关前缀到剪贴板"
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(palette.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(palette.surface)
            .cornerRadius(AppTheme.innerRadius)
            .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(palette.muted)
        .cornerRadius(AppTheme.innerRadius)
    }

    private var deepLinkQuickButtons: some View {
        HStack(spacing: 6) {
            Button {
                DeepLinkState.shared.dispatch(.continueLast)
            } label: {
                Text("继续做题 (exampad://continue)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("继续做题链接")

            Button {
                DeepLinkState.shared.dispatch(.todayTask)
            } label: {
                Text("今日任务 (exampad://today)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(palette.activeFg)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(palette.activeBg)
                    .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("今日任务链接")
        }
    }

    private func triggerManualSync() {
        Task { @MainActor in
            let res = await hubSync.syncNow(
                library: library,
                memoryStore: memoryStore,
                config: config,
                typeMasteryStore: typeMasteryStore
            )
            switch res {
            case .success(let summaryText):
                hubToast = "同步成功：\(summaryText)"
            case .failure(let err):
                hubToast = err.localizedDescription
            }
        }
    }

    // MARK: - v1.7 题型攻克进度 & ERRRC/xingcezhenti 本地真题库状态
    private var typeMasteryAndQuestionBankCard: some View {
        let counts = typeMasteryStore.statusCounts()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("题型攻克进度（待攻克 / 复测中 / 已掌握）与真题库状态")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text("待攻克 \(counts.unmastered) 项 · 复测中 \(counts.retesting) 项 · 已掌握 \(counts.mastered) 项 · 原位语音讨论 \(typeMasteryStore.voiceDiscussions.count) 条")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundColor(palette.textSecondary)
                }

                Spacer()

                Button {
                    refreshQuestionBankStats()
                } label: {
                    Text(isCheckingQB ? "探测中..." : "探测本地 xingcezhenti 真题库")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isCheckingQB)
            }

            if let qbStats {
                let statusLine = qbStats.available
                    ? "已挂载 ERRRC/xingcezhenti：\(qbStats.totalPapers) 份真题 · \(qbStats.totalQuestions) 题（支持按细粒度题型召回并附完整资料材料）"
                    : "本地真题库尚未挂载：\(qbStats.setupHint ?? "在电脑克隆 https://github.com/ERRRC/xingcezhenti 至 D:\\xingcezhenti")"
                Text(statusLine)
                    .font(.system(size: 11))
                    .foregroundColor(qbStats.available ? AppTheme.success : palette.textSecondary)
            } else if let qbStatusMessage {
                Text(qbStatusMessage)
                    .font(.system(size: 11))
                    .foregroundColor(palette.textSecondary)
            } else {
                Text("本地真题库：经 ExamPad Hub 对接 D:\\xingcezhenti（点击右上角「探测」查看可用题量；离线可启用内置同题型演练题闭环）")
                    .font(.system(size: 11))
                    .foregroundColor(palette.textSecondary)
            }

            if !typeMasteryStore.records.isEmpty {
                let displayRecords = Array(typeMasteryStore.records.prefix(6))
                if displayRecords.count <= 3 {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(displayRecords) { rec in
                                typeMasteryCardTile(rec)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(minWidth: 620)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                            ForEach(displayRecords) { rec in
                                typeMasteryCardTile(rec)
                            }
                        }
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 180), spacing: 8), count: 3), spacing: 8) {
                            ForEach(displayRecords) { rec in
                                typeMasteryCardTile(rec)
                            }
                        }
                        .frame(minWidth: 680)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                            ForEach(displayRecords) { rec in
                                typeMasteryCardTile(rec)
                            }
                        }
                    }
                }
            }

            if !typeMasteryStore.voiceDiscussions.isEmpty {
                recentVoiceDiscussionsSection
            }
        }
        .padding(11)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("type_mastery_hub_card")
    }

    private func typeMasteryCardTile(_ rec: TypeMasteryRecord) -> some View {
        let pillTint: Color = {
            switch rec.status {
            case .unmastered: return AppTheme.destructive
            case .retesting: return Color(hex: "#D97706")
            case .mastered: return AppTheme.success
            }
        }()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(rec.status.label)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(pillTint)
                    .cornerRadius(4)
                    .fixedSize(horizontal: true, vertical: false)
                Text("\(rec.module) · \(rec.questionType)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("复测\(rec.retestRound)轮")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundColor(palette.textSecondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(rec.keyInsights.isEmpty ? "待继续通过语音复盘沉淀规律" : rec.keyInsights)
                .font(.system(size: 11))
                .foregroundColor(palette.textSecondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.muted)
        .cornerRadius(AppTheme.innerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 0.8))
    }

    private var recentVoiceDiscussionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(palette.activeBg)
                Text("最近试卷原位语音讨论记忆（\(typeMasteryStore.voiceDiscussions.count) 条 · 已入跨 AI 记忆）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
            }

            ForEach(typeMasteryStore.voiceDiscussions.prefix(2)) { entry in
                let parsed = TypeMasteryStore.parseStructuredDiagnosis(
                    entry.aiDiagnosis,
                    fallbackModule: entry.module,
                    questionLabel: entry.questionLabel
                )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("\(entry.module) · \(entry.questionType)")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(palette.activeFg)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.activeBg)
                            .cornerRadius(4)
                        Text("\(entry.paperTitle) · \(entry.questionLabel)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(palette.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        Text(Self.formatVoiceTime(entry.createdAt))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundColor(palette.textSecondary)
                    }
                    if !entry.transcript.isEmpty {
                        Text("口述思路：「\(entry.transcript)」")
                            .font(.system(size: 11))
                            .foregroundColor(palette.textPrimary)
                            .lineLimit(1)
                    }
                    Text("核心复盘要点：\(parsed.misconception)")
                        .font(.system(size: 11))
                        .foregroundColor(palette.textSecondary)
                        .lineLimit(1)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 0.8))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice_discussions_memory_section")
    }

    private static func formatVoiceTime(_ ms: Int64) -> String {
        let d = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }

    private func refreshQuestionBankStats() {
        isCheckingQB = true
        qbStatusMessage = nil
        let cfg = config
        Task { @MainActor in
            do {
                let stats = try await QuestionBankClient().fetchStats(config: cfg)
                qbStats = stats
            } catch {
                qbStatusMessage = "Hub 未连接：\(error.localizedDescription)"
            }
            isCheckingQB = false
        }
    }

    private var appearanceAndPenCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("护眼主题与全局书写偏好")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(palette.textPrimary)

            VStack(alignment: .leading, spacing: 4) {
                Text("护眼外观（全 App + PDF 纸面同步切换）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 8) {
                    ForEach(AppAppearanceTheme.allCases, id: \.self) { item in
                        themeChipButton(for: item)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("工作区栏位缩放比例")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 8) {
                    ForEach(UIScalePreset.allCases, id: \.self) { preset in
                        scaleChipButton(for: preset)
                    }
                }
            }

            Divider().background(palette.border)

            Toggle("仅 Apple Pencil 写（手指单指直拖画布）", isOn: $pencilOnly)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .tint(palette.activeBg)
                .onChange(of: pencilOnly) { _, val in
                    PencilOnlySettings.setEnabled(val)
                }

            Toggle("无缝融合成一整张纸（自动去页码裁白边）", isOn: $seamlessMerge)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .tint(palette.activeBg)
                .onChange(of: seamlessMerge) { _, val in
                    SeamlessMergeSettings.setEnabled(val)
                }
        }
        .padding(11)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var crossAIMemoryOverviewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("跨 AI 学习记忆与历史复盘")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text("单题对话 \(memoryStore.threads.count) 题 · 错因台账 \(memoryStore.ledger.count) 条 · 历史报告 \(reportStore.reports.count) 份")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundColor(palette.textSecondary)
                }
                Spacer()
                Button("复制全部记忆") {
                    UIPasteboard.general.string = memoryStore.learnerMemoryMarkdown
                    memoryToast = "已复制 learner_memory.md 到剪贴板"
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                .buttonStyle(.plain)
            }

            HStack {
                Text("个人置顶备考规律（每次 AI 对话自动注入）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                Spacer()
                Button("保存记忆") {
                    try? memoryStore.saveUserCustomNotes(customNotesDraft)
                    memoryToast = "已保存个人备考记忆"
                    HubSyncService.shared.triggerAutoSyncIfEnabled(
                        library: library,
                        memoryStore: memoryStore
                    )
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
                .font(.system(size: 12))
                .foregroundColor(palette.textPrimary)
                .scrollContentBackground(.hidden)
                .frame(height: 52)
                .padding(6)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

            if let latest = memoryStore.ledger.first {
                VStack(alignment: .leading, spacing: 3) {
                    Text("最近错因台账：\(latest.moduleTag) · \(latest.questionLabel)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text(latest.takeaway)
                        .font(.system(size: 11))
                        .foregroundColor(palette.textSecondary)
                        .lineLimit(2)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
            }

            if let memoryToast {
                Text(memoryToast)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textPrimary)
            }
        }
        .padding(11)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func themeChipButton(for item: AppAppearanceTheme) -> some View {
        let selected = (themeSettings.theme == item)
        return Button {
            themeSettings.theme = item
        } label: {
            Text(item.label)
                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .foregroundColor(selected ? palette.activeFg : palette.textPrimary)
                .background(selected ? palette.activeBg : palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.label)
    }

    private func scaleChipButton(for preset: UIScalePreset) -> some View {
        let selected = (uiScalePreset == preset)
        return Button {
            uiScalePreset = preset
            preset.save()
        } label: {
            Text(preset.label)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .foregroundColor(selected ? palette.activeFg : palette.textPrimary)
                .background(selected ? palette.activeBg : palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
