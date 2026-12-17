import SwiftUI
import UniformTypeIdentifiers

private struct RedoLaunchSession: Identifiable {
    let id = UUID()
    let items: [SpacedReviewItem]
}

private struct MistakeBookPreviewPayload: Identifiable {
    let id = UUID()
    let pdfData: Data
    let itemCount: Int
}

/// 主界面 1 · 试卷库：导入 PDF、1/3/7 天错题空白二刷横幅、一键导出错题本 PDF、答案状态与历史场次管理
public struct PapersHomeView: View {
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var themeSettings: ThemeSettings
    @ObservedObject public var answerKeyStore: AnswerKeyStore
    @ObservedObject public var spacedReviewStore: SpacedReviewStore
    public let memoryStore: LearningMemoryStore?

    public let onOpenPaper: (_ record: PaperRecord, _ forceNewSession: Bool) -> Void
    public let onLoadBuiltInMockPaper: () -> Void
    public let onLaunchSpacedRedo: ((_ items: [SpacedReviewItem]) -> Void)?
    public let onManageChapters: ((_ record: PaperRecord) -> Void)?

    @State private var searchText: String = ""
    @State private var showPdfImporter: Bool = false
    @State private var showBackupImporter: Bool = false
    @State private var showFileExporter: Bool = false
    @State private var exportDocument: BinaryExportDocument = BinaryExportDocument()
    @State private var exportFilename: String = "exampad_library_backup.zip"
    @State private var exportContentType: UTType = .zip
    @State private var confirmDeletePaper: PaperRecord?
    @State private var feedbackBanner: String?

    @State private var selectedPaperForAnswerKey: PaperRecord?
    @State private var bindingAnswerToPaperHash: String?
    @State private var showBindAnswerImporter: Bool = false
    @State private var redoLaunchSession: RedoLaunchSession?
    @State private var mistakeBookPayload: MistakeBookPreviewPayload?
    @State private var localChapterPickerPaper: PaperRecord?

    public init(
        library: PaperLibrary,
        themeSettings: ThemeSettings,
        answerKeyStore: AnswerKeyStore? = nil,
        spacedReviewStore: SpacedReviewStore? = nil,
        memoryStore: LearningMemoryStore? = nil,
        onOpenPaper: @escaping (_ record: PaperRecord, _ forceNewSession: Bool) -> Void,
        onLoadBuiltInMockPaper: @escaping () -> Void,
        onLaunchSpacedRedo: ((_ items: [SpacedReviewItem]) -> Void)? = nil,
        onManageChapters: ((_ record: PaperRecord) -> Void)? = nil
    ) {
        self.library = library
        self.themeSettings = themeSettings
        self.answerKeyStore = answerKeyStore ?? AnswerKeyStore()
        self.spacedReviewStore = spacedReviewStore ?? SpacedReviewStore()
        self.memoryStore = memoryStore
        self.onOpenPaper = onOpenPaper
        self.onLoadBuiltInMockPaper = onLoadBuiltInMockPaper
        self.onLaunchSpacedRedo = onLaunchSpacedRedo
        self.onManageChapters = onManageChapters
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    private var filteredPapers: [PaperRecord] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return library.papers }
        return library.papers.filter { $0.paperTitle.lowercased().contains(kw) }
    }

    public var body: some View {
        let snapshots = library.loadAllSessionSnapshots()

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerToolbar

                spacedReviewBannerCard

                if let feedbackBanner {
                    Text(feedbackBanner)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }

                if filteredPapers.isEmpty {
                    emptyStateCard
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 320, maximum: 500), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(filteredPapers) { paper in
                            paperCard(paper: paper, snapshots: snapshots)
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(palette.canvasBg.ignoresSafeArea())
        .fileImporter(
            isPresented: $showPdfImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            handlePDFImport(result)
        }
        .fileImporter(
            isPresented: $showBackupImporter,
            allowedContentTypes: [.zip, .json],
            allowsMultipleSelection: false
        ) { result in
            handleBackupImport(result)
        }
        .fileImporter(
            isPresented: $showBindAnswerImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            handleBindAnswerImport(result)
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportFilename
        ) { res in
            switch res {
            case .success:
                feedbackBanner = "已导出完整离线备份：\(exportFilename)"
            case .failure(let err):
                feedbackBanner = "导出失败：\(err.localizedDescription)"
            }
        }
        .alert("确认删除该试卷？", isPresented: .constant(confirmDeletePaper != nil)) {
            let assocCount = confirmDeletePaper.map { library.associatedSessionCount(forPaperHash: $0.paperHash) } ?? 0
            if assocCount > 0 {
                Button("仅删试卷（保留 \(assocCount) 场记录）", role: .destructive) {
                    if let p = confirmDeletePaper {
                        try? library.deletePaper(paperHash: p.paperHash, deleteAssociatedSessions: false)
                        feedbackBanner = "已删除试卷（已保留 \(assocCount) 场历史记录）：\(p.paperTitle)"
                    }
                    confirmDeletePaper = nil
                }
                Button("一并删除关联场次（\(assocCount) 场）", role: .destructive) {
                    if let p = confirmDeletePaper {
                        try? library.deletePaper(paperHash: p.paperHash, deleteAssociatedSessions: true)
                        feedbackBanner = "已删除试卷及 \(assocCount) 场记录：\(p.paperTitle)"
                    }
                    confirmDeletePaper = nil
                }
            } else {
                Button("删除", role: .destructive) {
                    if let p = confirmDeletePaper {
                        try? library.deletePaper(paperHash: p.paperHash, deleteAssociatedSessions: false)
                        feedbackBanner = "已从本地库删除：\(p.paperTitle)"
                    }
                    confirmDeletePaper = nil
                }
            }
            Button("取消", role: .cancel) { confirmDeletePaper = nil }
        } message: {
            let assocCount = confirmDeletePaper.map { library.associatedSessionCount(forPaperHash: $0.paperHash) } ?? 0
            if assocCount > 0 {
                Text("\(confirmDeletePaper?.paperTitle ?? "")（关联 \(assocCount) 场作答记录，默认建议保留场次）")
            } else {
                Text(confirmDeletePaper?.paperTitle ?? "")
            }
        }
        .sheet(item: $selectedPaperForAnswerKey) { paper in
            AnswerKeyImportSheet(
                paper: paper,
                library: library,
                answerKeyStore: answerKeyStore,
                palette: palette
            )
        }
        .fullScreenCover(item: $redoLaunchSession) { session in
            MistakeRedoView(
                library: library,
                themeSettings: themeSettings,
                spacedReviewStore: spacedReviewStore,
                initialItems: session.items
            )
        }
        .sheet(item: $mistakeBookPayload) { payload in
            MistakeBookPreviewSheet(
                pdfData: payload.pdfData,
                itemCount: payload.itemCount,
                library: library,
                palette: palette
            ) { importedTitle in
                feedbackBanner = "已将错题本导入本地试卷库：\(importedTitle)"
            }
        }
        .overlay {
            if let cmPaper = localChapterPickerPaper {
                BookChapterPickerSheet(
                    paper: cmPaper,
                    library: library,
                    palette: palette,
                    onSelectChapter: { _, _ in
                        localChapterPickerPaper = nil
                    },
                    onDismiss: {
                        localChapterPickerPaper = nil
                    }
                )
            }
        }
    }

    private var spacedReviewBannerCard: some View {
        let due = spacedReviewStore.dueItems()
        let active = spacedReviewStore.activeItems
        let targetList = due.isEmpty ? active : due
        let s0 = targetList.filter { $0.stage == 0 }.count
        let s1 = targetList.filter { $0.stage == 1 }.count
        let s2 = targetList.filter { $0.stage >= 2 }.count

        return HStack(spacing: 12) {
            Image(systemName: "repeat.circle.fill")
                .font(.system(size: 24))
                .foregroundColor(due.isEmpty ? palette.textSecondary : palette.activeBg)

            VStack(alignment: .leading, spacing: 3) {
                Text(due.isEmpty
                     ? "1/3/7 天错题二刷计划（今日到期 0 题 · 计划内 \(active.count) 题）"
                     : "今日到期错题二刷（\(due.count) 题 · 1/3/7 天计划）")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundColor(palette.textPrimary)

                Text(targetList.isEmpty
                     ? "完成试卷作答并交卷复盘后，可将错题加入 1/3/7 天遗忘曲线空白二刷或导出 A4 错题本 PDF。"
                     : "分阶队列：+1天巩固 \(s0) 题 · +3天强化 \(s1) 题 · +7天验收 \(s2) 题（自动含资料分析完整材料重拼直入主画布）")
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Button {
                    let items = due.isEmpty ? active : due
                    guard !items.isEmpty else {
                        feedbackBanner = "当前暂无待二刷错题，先打开试卷交卷复盘后即可加入计划。"
                        return
                    }
                    if let onLaunchSpacedRedo {
                        onLaunchSpacedRedo(items)
                    } else {
                        redoLaunchSession = RedoLaunchSession(items: items)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pencil.tip.crop.circle")
                        Text("开始空白二刷")
                            .fontWeight(.semibold)
                    }
                    .font(.system(size: 12.5))
                    .foregroundColor(targetList.isEmpty ? palette.textSecondary : palette.activeFg)
                    .padding(.horizontal, 13)
                    .frame(height: 36)
                    .background(targetList.isEmpty ? palette.muted : palette.activeBg)
                    .cornerRadius(AppTheme.innerRadius)
                }
                .buttonStyle(.plain)
                .disabled(targetList.isEmpty)
                .accessibilityIdentifier("start_blank_redo_btn")

                Button {
                    let exportItems = due.isEmpty ? active : due
                    let pdfData = MistakeBookPDFExporter.exportPDFData(
                        items: exportItems,
                        library: library
                    )
                    mistakeBookPayload = MistakeBookPreviewPayload(
                        pdfData: pdfData,
                        itemCount: exportItems.count
                    )
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.richtext")
                        Text("导出错题本 PDF")
                            .fontWeight(.semibold)
                    }
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 13)
                    .frame(height: 36)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("export_mistake_book_btn")
            }
        }
        .padding(14)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(due.isEmpty ? palette.border : palette.activeBg.opacity(0.45), lineWidth: 1.2))
    }

    private var headerToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                titleBlock
                Spacer(minLength: 8)
                searchField.frame(width: 220)
                actionButtonsRow
            }
            .frame(minWidth: 740)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    titleBlock
                    Spacer()
                    actionButtonsRow
                }
                searchField
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("试卷库")
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(palette.textPrimary)
            Text("本地离线 SHA-256 试卷管理 · 点击试卷全屏进入做题工作区")
                .font(.system(size: 12.5))
                .foregroundColor(palette.textSecondary)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundColor(palette.textSecondary)
            TextField("搜索试卷名称...", text: $searchText)
                .font(.system(size: 13))
                .foregroundColor(palette.textPrimary)
                .autocorrectionDisabled(true)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(palette.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.surface)
        .cornerRadius(AppTheme.innerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 8) {
            Menu {
                Button("导出整库流式备份 (.zip)") {
                    exportLibraryBackup()
                }
                Button("从备份恢复 (.zip / .json)") {
                    showBackupImporter = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(palette.textPrimary)
                    .frame(width: 36, height: 36)
                    .background(palette.surface)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
            }
            .accessibilityLabel("备份与恢复")

            Button {
                onLoadBuiltInMockPaper()
            } label: {
                Text("加载内置样卷")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(palette.surface)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                showPdfImporter = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 12.5, weight: .bold))
                    Text("导入 PDF")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(palette.activeFg)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("+ 导入 PDF")
        }
    }

    private func paperCard(paper: PaperRecord, snapshots: [SessionSnapshot]) -> some View {
        let relatedSnaps = snapshots.filter {
            $0.session.paperHash == paper.paperHash || $0.session.paperTitle == paper.paperTitle
        }.sorted { $0.updatedAt > $1.updatedAt }
        let latestSnap = relatedSnaps.first
        let totalDurationSec = relatedSnaps.map(StudyDashboardMetrics.estimateSessionDurationSec).reduce(0, +)
        let statusInfo = resolvePaperStatus(latestSnap: latestSnap)
        let completedCount = library.completionCount(forPaperHash: paper.paperHash)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(paper.paperTitle)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Text("\(paper.pageCount) 页 · \(ByteCountFormatter.string(fromByteCount: Int64(paper.byteLength), countStyle: .file)) · 累计 \(formatDurationShort(totalDurationSec))")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundColor(palette.textSecondary)
                    }

                    HStack(spacing: 6) {
                        if !paper.chapters.isEmpty {
                            Text("共 \(paper.chapters.count) 章")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(palette.activeBg)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(palette.activeBg.opacity(0.12))
                                .cornerRadius(4)
                        }

                        Button {
                            if let onManageChapters {
                                onManageChapters(paper)
                            } else {
                                localChapterPickerPaper = paper
                            }
                        } label: {
                            Text("分章管理")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(palette.textPrimary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(palette.muted)
                                .cornerRadius(4)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.border, lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("manage_chapters_btn_\(paper.paperTitle)")

                        Button {
                            bindingAnswerToPaperHash = paper.paperHash
                            showBindAnswerImporter = true
                        } label: {
                            Text(paper.answerPdfHash != nil ? "已绑答案 · \(paper.answerPdfTitle ?? "答案.pdf")" : "+ 绑定答案 PDF")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(paper.answerPdfHash != nil ? Color(hex: "#15803D") : palette.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(paper.answerPdfHash != nil ? Color(hex: "#16A34A").opacity(0.14) : palette.muted)
                                .cornerRadius(4)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Text(statusInfo.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(statusInfo.fg)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(statusInfo.bg)
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(statusInfo.border, lineWidth: 1))

                    if completedCount >= 1 {
                        ZStack {
                            Circle()
                                .fill(Color(hex: "#16A34A"))
                                .frame(width: 24, height: 24)
                            Text("\(completedCount)")
                                .font(.system(size: 11.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundColor(.white)
                        }
                        .accessibilityIdentifier("paper_green_badge_\(paper.paperTitle)")
                    }
                }
            }

            if let latestSnap {
                HStack(spacing: 8) {
                    Text("最近：\(formatTimestamp(latestSnap.updatedAt))")
                    Text("·")
                    Text("\(latestSnap.session.mode.label)")
                    Text("·")
                    Text("\(latestSnap.events.count) 条笔迹事件")
                }
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundColor(palette.textSecondary)
                .lineLimit(1)
            } else {
                Text("尚未作答 · 点击「进入做题」即刻开启全屏纸面")
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.textSecondary)
            }

            Divider().background(palette.border)

            HStack(spacing: 8) {
                Button {
                    onOpenPaper(paper, false)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: !paper.chapters.isEmpty ? "list.bullet.rectangle" : (latestSnap == nil ? "play.fill" : (latestSnap?.session.endTs == nil ? "pencil.and.outline" : "doc.text.magnifyingglass")))
                            .font(.system(size: 11.5))
                        Text(!paper.chapters.isEmpty ? "选择章节训练" : (latestSnap == nil ? "进入做题" : (latestSnap?.session.endTs == nil ? "继续作答" : "进入复盘")))
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundColor(palette.activeFg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(palette.activeBg)
                    .cornerRadius(AppTheme.innerRadius)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("open_paper_\(paper.paperTitle)")

                Button {
                    onOpenPaper(paper, true)
                } label: {
                    Text("重开新场")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    confirmDeletePaper = paper
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .foregroundColor(AppTheme.destructive)
                        .frame(width: 36, height: 36)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除试卷")
            }
        }
        .padding(14)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.outerRadius)
                .stroke(palette.border, lineWidth: 1)
        )
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(palette.textSecondary)

            Text(library.papers.isEmpty ? "本地试卷库为空" : "没有找到匹配「\(searchText)」的试卷")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(palette.textPrimary)

            Text("你可以从「文件」导入真题 PDF（自动 SHA-256 去重），或直接加载内置 3 页行测样卷体验无缝长纸与钢笔笔锋。")
                .font(.system(size: 12.5))
                .foregroundColor(palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)

            HStack(spacing: 10) {
                Button {
                    showPdfImporter = true
                } label: {
                    Text("+ 导入 PDF 试卷")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 16)
                        .frame(height: 38)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                }
                .buttonStyle(.plain)

                Button {
                    onLoadBuiltInMockPaper()
                } label: {
                    Text("加载内置样卷并开写")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 16)
                        .frame(height: 38)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(36)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func resolvePaperStatus(latestSnap: SessionSnapshot?) -> (label: String, fg: Color, bg: Color, border: Color) {
        guard let latestSnap else {
            return ("未开始", palette.textSecondary, palette.muted, palette.border)
        }
        if latestSnap.session.endTs == nil {
            if palette.theme == .dark {
                return ("进行中", Color(hex: "#FBBF24"), Color(hex: "#F59E0B").opacity(0.18), Color(hex: "#F59E0B").opacity(0.45))
            }
            return ("进行中", AppTheme.overtimeText, AppTheme.overtimeBg, AppTheme.overtimeBorder)
        }
        if palette.theme == .dark {
            return ("已交卷", Color(hex: "#34D399"), Color(hex: "#10B981").opacity(0.16), Color(hex: "#10B981").opacity(0.40))
        }
        return ("已交卷", Color(hex: "#047857"), Color(hex: "#ECFDF5"), Color(hex: "#A7F3D0"))
    }

    private func formatDurationShort(_ secs: Int) -> String {
        if secs <= 0 { return "0 分钟" }
        let mins = secs / 60
        if mins >= 60 {
            let h = mins / 60
            let m = mins % 60
            return m > 0 ? "\(h)h \(m)m" : "\(h)h"
        }
        return mins > 0 ? "\(mins) 分钟" : "\(secs) 秒"
    }

    private func formatTimestamp(_ ms: Int64) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd HH:mm"
        return fmt.string(from: d)
    }

    private func handlePDFImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            feedbackBanner = "无法读取所选 PDF 文件"
            return
        }
        let title = url.lastPathComponent
        let seamless = SeamlessMergeSettings.isEnabled()
        guard let loaded = PDFStripRenderer.loadPaper(pdfData: data, title: title, seamless: seamless) else {
            feedbackBanner = "PDF 解析失败，请确认文件未加密或损坏"
            return
        }
        do {
            let res = try library.importPaper(pdfData: data, title: title, pageCount: loaded.slices.count)
            onOpenPaper(res.record, false)
        } catch {
            feedbackBanner = "导入失败：\(error.localizedDescription)"
        }
    }

    private func exportLibraryBackup() {
        do {
            let archiveURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("exampad_library_backup.zip")
            try library.exportBackupArchive(
                to: archiveURL,
                liveDocsDirURL: LiveDocsStore.shared.directoryURL,
                memoryDirURL: memoryStore?.directoryURL
            )
            exportDocument = BinaryExportDocument(fileURL: archiveURL)
            exportFilename = "exampad_library_backup.zip"
            exportContentType = .zip
            showFileExporter = true
        } catch {
            feedbackBanner = "导出备份失败：\(error.localizedDescription)"
        }
    }

    private func handleBackupImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let summary = try library.importBackupFile(
                at: url,
                liveDocsDirURL: LiveDocsStore.shared.directoryURL,
                memoryDirURL: memoryStore?.directoryURL
            )
            if summary.liveDocsRestored > 0 {
                LiveDocsStore.shared.reload()
            }
            if summary.memoryFilesRestored > 0 {
                memoryStore?.reload()
            }
            let skipNote = summary.skippedNewerSessions > 0 ? "（跳过 \(summary.skippedNewerSessions) 个本地较新场次）" : ""
            feedbackBanner = "已恢复备份：新增试卷 \(summary.papersImported) 份，场次 \(summary.sessionsImported) 场\(skipNote)"
        } catch {
            feedbackBanner = "恢复备份失败：\(error.localizedDescription)"
        }
    }

    private func handleBindAnswerImport(_ result: Result<[URL], Error>) {
        guard let targetHash = bindingAnswerToPaperHash,
              case .success(let urls) = result,
              let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            feedbackBanner = "无法读取答案 PDF 文件"
            return
        }
        do {
            _ = try library.bindAnswerPDF(toPaperHash: targetHash, answerPdfData: data, answerTitle: url.lastPathComponent)
            feedbackBanner = "已绑定配套答案 PDF：\(url.lastPathComponent)"
        } catch {
            feedbackBanner = "绑定答案失败：\(error.localizedDescription)"
        }
        bindingAnswerToPaperHash = nil
    }
}
