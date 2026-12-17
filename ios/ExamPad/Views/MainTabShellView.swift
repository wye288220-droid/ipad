import SwiftUI

public enum MainShellTab: String, CaseIterable, Identifiable, Hashable {
    case papers
    case dashboard
    case aiHub

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .papers: return "试卷库"
        case .dashboard: return "学情统计"
        case .aiHub: return "模型与记忆"
        }
    }

    public var systemImage: String {
        switch self {
        case .papers: return "doc.text.fill"
        case .dashboard: return "chart.xyaxis.line"
        case .aiHub: return "cpu"
        }
    }
}

/// ExamPad v1.4 三主界面外壳（试卷库 / 学情统计 / 模型与记忆），点击试卷推入全屏做题工作区
public struct MainTabShellView: View {
    @ObservedObject public var store: SessionStore
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var themeSettings: ThemeSettings
    @ObservedObject public var memoryStore: LearningMemoryStore
    @ObservedObject public var reportStore: AIReportStore
    @ObservedObject public var answerKeyStore: AnswerKeyStore
    @ObservedObject public var spacedReviewStore: SpacedReviewStore
    @ObservedObject public var typeMasteryStore: TypeMasteryStore
    @ObservedObject private var deepLinkState = DeepLinkState.shared

    @State private var selectedTab: MainShellTab = .papers
    @State private var isWorkspacePresented: Bool = false
    @State private var workspaceLaunchBanner: String? = nil
    @State private var workspaceInitialQuestionId: String? = nil
    @State private var workspaceOpenChatOnLaunch: Bool = false
    @State private var workspaceShouldShowModeSheet: Bool = false
    @State private var workspacePracticeMetadata: ActivePracticeSessionMetadata = ActivePracticeSessionMetadata()
    @State private var chapterPickerPaper: PaperRecord? = nil

    public init(
        store: SessionStore,
        library: PaperLibrary,
        themeSettings: ThemeSettings,
        memoryStore: LearningMemoryStore,
        reportStore: AIReportStore,
        answerKeyStore: AnswerKeyStore? = nil,
        spacedReviewStore: SpacedReviewStore? = nil,
        typeMasteryStore: TypeMasteryStore? = nil
    ) {
        self.store = store
        self.library = library
        self.themeSettings = themeSettings
        self.memoryStore = memoryStore
        self.reportStore = reportStore
        self.answerKeyStore = answerKeyStore ?? AnswerKeyStore()
        self.spacedReviewStore = spacedReviewStore ?? SpacedReviewStore()
        self.typeMasteryStore = typeMasteryStore ?? TypeMasteryStore.shared
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    public var body: some View {
        ZStack {
            if isWorkspacePresented {
                ExamWorkspaceView(
                    store: store,
                    library: library,
                    themeSettings: themeSettings,
                    memoryStore: memoryStore,
                    reportStore: reportStore,
                    answerKeyStore: answerKeyStore,
                    spacedReviewStore: spacedReviewStore,
                    typeMasteryStore: typeMasteryStore,
                    practiceMetadata: $workspacePracticeMetadata,
                    launchBanner: workspaceLaunchBanner,
                    initialQuestionId: workspaceInitialQuestionId,
                    openChatOnLaunch: workspaceOpenChatOnLaunch,
                    initialShowModeLaunchSheet: workspaceShouldShowModeSheet,
                    onConsumeLaunchOptions: {
                        workspaceLaunchBanner = nil
                        workspaceInitialQuestionId = nil
                        workspaceOpenChatOnLaunch = false
                        workspaceShouldShowModeSheet = false
                    },
                    onExitWorkspace: {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            isWorkspacePresented = false
                        }
                    }
                )
                .transition(.move(edge: .trailing))
            } else {
                VStack(spacing: 0) {
                    Group {
                        switch selectedTab {
                        case .papers:
                            PapersHomeView(
                                library: library,
                                themeSettings: themeSettings,
                                answerKeyStore: answerKeyStore,
                                spacedReviewStore: spacedReviewStore,
                                onOpenPaper: { record, forceNew in
                                    if !forceNew && !record.chapters.isEmpty {
                                        chapterPickerPaper = record
                                    } else {
                                        openPaperInWorkspace(record: record, forceNewSession: forceNew, chapter: nil)
                                    }
                                },
                                onLoadBuiltInMockPaper: {
                                    openBuiltInMockPaperInWorkspace()
                                },
                                onLaunchSpacedRedo: { dueItems in
                                    launchSpacedRedoInMainWorkspace(items: dueItems)
                                }
                            )
                        case .dashboard:
                            StudyDashboardView(
                                library: library,
                                memoryStore: memoryStore,
                                themeSettings: themeSettings
                            )
                        case .aiHub:
                            AIHubHomeView(
                                library: library,
                                themeSettings: themeSettings,
                                memoryStore: memoryStore,
                                reportStore: reportStore,
                                typeMasteryStore: typeMasteryStore
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    bottomMainTabBar
                }
                .background(palette.canvasBg.ignoresSafeArea())
                .transition(.opacity)
            }

            if let pickerPaper = chapterPickerPaper {
                BookChapterPickerSheet(
                    paper: pickerPaper,
                    library: library,
                    palette: palette,
                    onSelectChapter: { chosenChapter, forceNew in
                        chapterPickerPaper = nil
                        openPaperInWorkspace(record: pickerPaper, forceNewSession: forceNew, chapter: chosenChapter)
                    },
                    onDismiss: {
                        chapterPickerPaper = nil
                    }
                )
                .zIndex(45)
                .transition(.opacity)
            }
        }
        .onAppear {
            UITestDemoSeeder.seedIfNeeded(
                library: library,
                memoryStore: memoryStore,
                themeSettings: themeSettings,
                answerKeyStore: answerKeyStore,
                spacedReviewStore: spacedReviewStore,
                typeMasteryStore: typeMasteryStore
            )
            consumePendingDeepLinkIfNeeded()
            if ProcessInfo.processInfo.arguments.contains("-UITestV19DarkLaunchModal") {
                themeSettings.theme = .dark
                if let firstPaper = library.papers.first {
                    openPaperInWorkspace(record: firstPaper, forceNewSession: true)
                } else {
                    openBuiltInMockPaperInWorkspace(forceNewSession: true)
                }
            }
        }
        .onChange(of: deepLinkState.pendingRoute) { _, _ in
            consumePendingDeepLinkIfNeeded()
            if ProcessInfo.processInfo.arguments.contains("-UITestV19DarkLaunchModal") {
                themeSettings.theme = .dark
                if let firstPaper = library.papers.first {
                    openPaperInWorkspace(record: firstPaper, forceNewSession: true)
                } else {
                    openBuiltInMockPaperInWorkspace(forceNewSession: true)
                }
            }
        }
    }

    private func consumePendingDeepLinkIfNeeded() {
        guard let route = deepLinkState.consumePendingRoute() else { return }
        handleDeepLinkRoute(route)
    }

    private func handleDeepLinkRoute(_ route: ExamDeepLinkRoute) {
        library.reload()
        switch route {
        case .dashboard:
            withAnimation(.easeInOut(duration: 0.2)) {
                isWorkspacePresented = false
                selectedTab = .dashboard
            }
        case .models:
            withAnimation(.easeInOut(duration: 0.2)) {
                isWorkspacePresented = false
                selectedTab = .aiHub
            }
        case .continueLast:
            workspaceLaunchBanner = "已通过快捷指令恢复上次做题进度"
            workspaceInitialQuestionId = nil
            workspaceOpenChatOnLaunch = false
            openLatestOrMockPaper(preferToday: false)
        case .todayTask:
            workspaceLaunchBanner = "今日任务已就绪，可直接落笔开考"
            workspaceInitialQuestionId = nil
            workspaceOpenChatOnLaunch = false
            openLatestOrMockPaper(preferToday: true)
        case .openPaper(let paperHash, let questionId, let openChat):
            workspaceInitialQuestionId = questionId
            workspaceOpenChatOnLaunch = openChat
            workspaceLaunchBanner = questionId.map { "已定位至 \($0.uppercased())" } ?? "已打开目标试卷"
            if let paperHash,
               let target = library.papers.first(where: { $0.paperHash == paperHash || $0.paperHash.hasPrefix(paperHash) }) {
                openPaperInWorkspace(record: target, forceNewSession: false)
            } else {
                openLatestOrMockPaper(preferToday: false)
            }
        }
    }

    private func openLatestOrMockPaper(preferToday: Bool) {
        if preferToday {
            let todayStart = StudyDashboardMetrics.defaultCalendar.startOfDay(for: Date())
            let todayMs = Int64((todayStart.timeIntervalSince1970 * 1000.0).rounded())
            if let todaySession = library.sessions
                .filter({ $0.endTs == nil && $0.updatedAt >= todayMs })
                .sorted(by: { $0.updatedAt > $1.updatedAt })
                .first,
               let record = library.papers.first(where: { $0.paperHash == todaySession.paperHash || $0.paperTitle == todaySession.paperTitle }) {
                openPaperInWorkspace(record: record, forceNewSession: false)
                return
            }
        }
        if let activeSession = library.sessions
            .filter({ $0.endTs == nil })
            .sorted(by: { $0.updatedAt > $1.updatedAt })
            .first,
           let record = library.papers.first(where: { $0.paperHash == activeSession.paperHash || $0.paperTitle == activeSession.paperTitle }) {
            openPaperInWorkspace(record: record, forceNewSession: false)
            return
        }
        if let firstPaper = library.papers.first {
            openPaperInWorkspace(record: firstPaper, forceNewSession: false)
            return
        }
        openBuiltInMockPaperInWorkspace()
    }

    private var bottomMainTabBar: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 4)
            ForEach(MainShellTab.allCases, id: \.self) { tab in
                mainTabButton(for: tab)
            }
            Spacer(minLength: 4)
        }
        .frame(height: 58)
        .padding(.bottom, 2)
        .background(palette.surface.ignoresSafeArea(edges: .bottom))
        .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .top)
    }

    private func mainTabButton(for tab: MainShellTab) -> some View {
        let isSelected = (selectedTab == tab)
        return Button {
            selectedTab = tab
            if tab == .papers || tab == .dashboard {
                library.reload()
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 14, weight: .semibold))
                Text(tab.label)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
            }
            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
            .frame(minWidth: 120)
            .frame(height: 42)
            .padding(.horizontal, 16)
            .background(isSelected ? palette.activeBg : Color.clear)
            .cornerRadius(AppTheme.innerRadius)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.label)
    }

    private func openPaperInWorkspace(
        record: PaperRecord,
        forceNewSession: Bool,
        chapter: BookChapter? = nil
    ) {
        let seamless = SeamlessMergeSettings.isEnabled()
        let pageRange: ClosedRange<Int>? = chapter.map { $0.startPage...$0.endPage }
        guard let pdfData = library.loadPaperData(paperHash: record.paperHash),
              let loaded = PDFStripRenderer.loadPaper(
                pdfData: pdfData,
                title: record.paperTitle,
                paperHash: record.paperHash,
                seamless: seamless,
                pageRange: pageRange
              ) else {
            return
        }

        if store.startTs != nil {
            store.flush(force: true)
            try? library.saveSessionSnapshot(store.makeSnapshot())
        }

        workspacePracticeMetadata = ActivePracticeSessionMetadata(context: .regularPaper)

        let preferredSummary = library.latestSessionSummary(
            forPaperHash: record.paperHash,
            chapterId: chapter?.id
        )

        if !forceNewSession,
           let targetSummary = preferredSummary,
           let snap = library.loadSessionSnapshot(sessionId: targetSummary.sessionId) {
            try? store.persistence.saveSnapshot(snap)
            store.applySnapshot(snap, loadedPDF: loaded)
            workspaceShouldShowModeSheet = false
            if snap.session.endTs != nil {
                workspaceLaunchBanner = "已恢复历史做题笔迹（只读复盘态 · 可开启左 PDF 右 AI 讲解或重开新轮）"
            }
        } else {
            try? store.persistence.clearSnapshot()
            store.startFreshPaperSession(
                mode: .practice,
                timeLimitMs: nil,
                loaded: loaded,
                chapterId: chapter?.id,
                chapterTitle: chapter?.title
            )
            workspaceShouldShowModeSheet = true
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            isWorkspacePresented = true
        }
    }

    private func openBuiltInMockPaperInWorkspace(forceNewSession: Bool = false) {
        let seamless = SeamlessMergeSettings.isEnabled()
        let data = MockExamPDFGenerator.generateMockPaperData()
        guard let loaded = PDFStripRenderer.loadPaper(
            pdfData: data,
            title: "模拟行测样卷.pdf",
            seamless: seamless
        ) else { return }
        if let res = try? library.importPaper(pdfData: data, title: loaded.paperTitle, pageCount: loaded.slices.count) {
            openPaperInWorkspace(record: res.record, forceNewSession: forceNewSession)
            return
        }
        try? store.persistence.clearSnapshot()
        workspacePracticeMetadata = ActivePracticeSessionMetadata(context: .regularPaper)
        store.startFreshPaperSession(mode: .practice, timeLimitMs: nil, loaded: loaded)
        workspaceShouldShowModeSheet = true
        withAnimation(.easeInOut(duration: 0.22)) {
            isWorkspacePresented = true
        }
    }

    private func launchSpacedRedoInMainWorkspace(items: [SpacedReviewItem]) {
        let assembled = PracticePDFAssembler.assembleFromSpacedReview(
            items: items,
            library: library,
            title: "到期错题空白二刷卷（含完整材料）"
        )
        guard let loaded = PDFStripRenderer.loadPaper(
            pdfData: assembled.pdfData,
            title: assembled.title,
            seamless: true
        ) else { return }

        if store.startTs != nil {
            store.flush(force: true)
            try? library.saveSessionSnapshot(store.makeSnapshot())
        }

        workspacePracticeMetadata = ActivePracticeSessionMetadata(
            context: .spacedRedo(itemIds: items.map(\.id), title: assembled.title),
            questionTypesByQid: assembled.questionTypesByQid,
            moduleByQid: assembled.moduleByQid,
            bankQidsByQid: [:],
            spacedItemIdsByQid: assembled.spacedItemIdsByQid
        )
        _ = try? library.importPaper(pdfData: assembled.pdfData, title: assembled.title, pageCount: assembled.pageCount)
        if !assembled.answerKey.isEmpty {
            try? answerKeyStore.save(
                paperHash: loaded.paperHash,
                paperTitle: assembled.title,
                answers: assembled.answerKey,
                sourceHint: "二刷拼卷自动挂载"
            )
        }

        try? store.persistence.clearSnapshot()
        workspaceLaunchBanner = "已无缝重拼 \(items.count) 题（含资料分析完整材料），直接在主画布演算并交卷复盘"
        workspaceInitialQuestionId = nil
        workspaceOpenChatOnLaunch = false
        workspaceShouldShowModeSheet = false
        workspacePracticeMetadata = ActivePracticeSessionMetadata(
            context: .spacedRedo(itemIds: items.map(\.id), title: assembled.title),
            questionTypesByQid: assembled.questionTypesByQid,
            moduleByQid: assembled.moduleByQid,
            bankQidsByQid: [:],
            spacedItemIdsByQid: assembled.spacedItemIdsByQid
        )
        store.startFreshPaperSession(
            mode: .practice,
            timeLimitMs: nil,
            loaded: loaded,
            questionIds: assembled.questionIds
        )
        withAnimation(.easeInOut(duration: 0.22)) {
            isWorkspacePresented = true
        }
    }
}