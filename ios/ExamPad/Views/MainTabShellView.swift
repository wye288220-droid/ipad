import SwiftUI

public enum MainShellTab: String, CaseIterable, Identifiable {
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

    @State private var selectedTab: MainShellTab = .papers
    @State private var isWorkspacePresented: Bool = false

    public init(
        store: SessionStore,
        library: PaperLibrary,
        themeSettings: ThemeSettings,
        memoryStore: LearningMemoryStore,
        reportStore: AIReportStore
    ) {
        self.store = store
        self.library = library
        self.themeSettings = themeSettings
        self.memoryStore = memoryStore
        self.reportStore = reportStore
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
                                onOpenPaper: { record, forceNew in
                                    openPaperInWorkspace(record: record, forceNewSession: forceNew)
                                },
                                onLoadBuiltInMockPaper: {
                                    openBuiltInMockPaperInWorkspace()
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
                                themeSettings: themeSettings,
                                memoryStore: memoryStore,
                                reportStore: reportStore
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    bottomMainTabBar
                }
                .background(palette.canvasBg.ignoresSafeArea())
                .transition(.opacity)
            }
        }
        .onAppear {
            UITestDemoSeeder.seedIfNeeded(library: library, memoryStore: memoryStore, themeSettings: themeSettings)
        }
    }

    private var bottomMainTabBar: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 4)
            ForEach(MainShellTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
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
                    .frame(minWidth: 120, height: 42)
                    .padding(.horizontal, 16)
                    .background(isSelected ? palette.activeBg : Color.clear)
                    .cornerRadius(AppTheme.innerRadius)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.label)
            }
            Spacer(minLength: 4)
        }
        .frame(height: 58)
        .padding(.bottom, 2)
        .background(palette.surface.ignoresSafeArea(edges: .bottom))
        .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .top)
    }

    private func openPaperInWorkspace(record: PaperRecord, forceNewSession: Bool) {
        let seamless = SeamlessMergeSettings.isEnabled()
        guard let pdfData = library.loadPaperData(paperHash: record.paperHash),
              let loaded = PDFStripRenderer.loadPaper(
                pdfData: pdfData,
                title: record.paperTitle,
                paperHash: record.paperHash,
                seamless: seamless
              ) else {
            return
        }

        if store.startTs != nil {
            store.flush(force: true)
            try? library.saveSessionSnapshot(store.makeSnapshot())
        }

        if !forceNewSession,
           let latestSummary = library.sessions
            .filter({ $0.paperHash == record.paperHash || $0.paperTitle == record.paperTitle })
            .sorted(by: { $0.updatedAt > $1.updatedAt })
            .first(where: { $0.endTs == nil }),
           let snap = library.loadSessionSnapshot(sessionId: latestSummary.sessionId) {
            try? store.persistence.saveSnapshot(snap)
            store.applySnapshot(snap, loadedPDF: loaded)
        } else {
            try? store.persistence.clearSnapshot()
            store.startFreshPaperSession(mode: .strictExam, timeLimitMs: 120 * 60 * 1000, loaded: loaded)
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            isWorkspacePresented = true
        }
    }

    private func openBuiltInMockPaperInWorkspace() {
        let seamless = SeamlessMergeSettings.isEnabled()
        let data = MockExamPDFGenerator.generateMockPaperData()
        guard let loaded = PDFStripRenderer.loadPaper(
            pdfData: data,
            title: "模拟行测样卷.pdf",
            seamless: seamless
        ) else { return }
        if let res = try? library.importPaper(pdfData: data, title: loaded.paperTitle, pageCount: loaded.slices.count) {
            openPaperInWorkspace(record: res.record, forceNewSession: false)
            return
        }
        store.startFreshPaperSession(mode: .strictExam, timeLimitMs: 120 * 60 * 1000, loaded: loaded)
        withAnimation(.easeInOut(duration: 0.22)) {
            isWorkspacePresented = true
        }
    }
}
