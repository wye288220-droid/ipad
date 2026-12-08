import SwiftUI
import UniformTypeIdentifiers

/// 主界面 1 · 试卷库：导入 PDF、搜索筛选、状态徽标与历史场次管理，点击试卷即全屏推入做题工作区
public struct PapersHomeView: View {
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var themeSettings: ThemeSettings

    public let onOpenPaper: (_ record: PaperRecord, _ forceNewSession: Bool) -> Void
    public let onLoadBuiltInMockPaper: () -> Void

    @State private var searchText: String = ""
    @State private var showPdfImporter: Bool = false
    @State private var showBackupImporter: Bool = false
    @State private var showFileExporter: Bool = false
    @State private var exportDocument: BinaryExportDocument = BinaryExportDocument()
    @State private var exportFilename: String = "exampad_library_backup.json"
    @State private var confirmDeletePaper: PaperRecord?
    @State private var feedbackBanner: String?

    public init(
        library: PaperLibrary,
        themeSettings: ThemeSettings,
        onOpenPaper: @escaping (_ record: PaperRecord, _ forceNewSession: Bool) -> Void,
        onLoadBuiltInMockPaper: @escaping () -> Void
    ) {
        self.library = library
        self.themeSettings = themeSettings
        self.onOpenPaper = onOpenPaper
        self.onLoadBuiltInMockPaper = onLoadBuiltInMockPaper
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
            VStack(alignment: .leading, spacing: 16) {
                headerToolbar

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
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleBackupImport(result)
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument,
            contentType: .json,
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
            Button("取消", role: .cancel) { confirmDeletePaper = nil }
            Button("删除", role: .destructive) {
                if let p = confirmDeletePaper {
                    try? library.deletePaper(paperHash: p.paperHash)
                    feedbackBanner = "已从本地库删除：\(p.paperTitle)"
                }
                confirmDeletePaper = nil
            }
        } message: {
            Text(confirmDeletePaper?.paperTitle ?? "")
        }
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
                Button("导出完整备份 (.json)") {
                    exportLibraryBackup()
                }
                Button("从备份文件恢复 (.json)") {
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

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(paper.paperTitle)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("\(paper.pageCount) 页 · \(ByteCountFormatter.string(fromByteCount: Int64(paper.byteLength), countStyle: .file)) · 累计 \(formatDurationShort(totalDurationSec))")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundColor(palette.textSecondary)
                }

                Spacer(minLength: 6)

                Text(statusInfo.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(statusInfo.fg)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(statusInfo.bg)
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(statusInfo.border, lineWidth: 1))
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
                        Image(systemName: latestSnap != nil && latestSnap?.session.endTs == nil ? "pencil.and.outline" : "play.fill")
                            .font(.system(size: 11.5))
                        Text(latestSnap != nil && latestSnap?.session.endTs == nil ? "继续作答" : "进入做题")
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
            let data = try library.exportBackupData()
            exportDocument = BinaryExportDocument(data: data)
            exportFilename = "exampad_library_backup.json"
            showFileExporter = true
        } catch {
            feedbackBanner = "导出备份失败：\(error.localizedDescription)"
        }
    }

    private func handleBackupImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            feedbackBanner = "备份文件读取失败"
            return
        }
        do {
            let counts = try library.importBackupData(data)
            feedbackBanner = "已恢复备份：新增试卷 \(counts.papersImported) 份，场次 \(counts.sessionsImported) 场"
        } catch {
            feedbackBanner = "恢复备份失败：\(error.localizedDescription)"
        }
    }
}
