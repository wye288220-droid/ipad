import SwiftUI
import UniformTypeIdentifiers
import PDFKit

/// 点击分章书本弹出的章节选择子窗口（默认最近训练章节置顶 + 已做过章节最右端实心绿圆圈计数 + 配套答案绑定 + 手动编辑章节）
public struct BookChapterPickerSheet: View {
    public let paper: PaperRecord
    @ObservedObject public var library: PaperLibrary
    public let palette: ThemePalette
    public let onSelectChapter: (_ chapter: BookChapter, _ forceNewSession: Bool) -> Void
    public let onDismiss: () -> Void

    @State private var recentFirst: Bool = true
    @State private var isEditingChapters: Bool = false
    @State private var draftChapters: [BookChapter] = []
    @State private var showAnswerImporter: Bool = false
    @State private var bannerText: String? = nil

    public init(
        paper: PaperRecord,
        library: PaperLibrary,
        palette: ThemePalette,
        onSelectChapter: @escaping (_ chapter: BookChapter, _ forceNewSession: Bool) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.paper = paper
        self.library = library
        self.palette = palette
        self.onSelectChapter = onSelectChapter
        self.onDismiss = onDismiss
    }

    private var livePaper: PaperRecord {
        library.papers.first(where: { $0.paperHash == paper.paperHash }) ?? paper
    }

    public var body: some View {
        let current = livePaper
        let chapters = library.sortedChapters(for: current, recentFirst: recentFirst)

        ZStack {
            Color.black.opacity(palette.theme == .dark ? 0.62 : 0.42)
                .ignoresSafeArea()
                .onTapGesture {
                    onDismiss()
                }

            VStack(alignment: .leading, spacing: 14) {
                headerRow(current: current)

                controlsRow(current: current)

                if let bannerText {
                    Text(bannerText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                }

                Divider().background(palette.border)

                if isEditingChapters {
                    chapterEditorList(current: current)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(chapters) { ch in
                                chapterRow(ch, paperHash: current.paperHash)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxHeight: 390)
                }
            }
            .padding(20)
            .frame(maxWidth: 640)
            .background(palette.surface)
            .cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(palette.border, lineWidth: 1.4))
            .shadow(color: Color.black.opacity(0.28), radius: 22, x: 0, y: 10)
            .padding(20)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("book_chapter_picker_sheet")
        .fileImporter(
            isPresented: $showAnswerImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            handleAnswerPDFImport(result, paperHash: current.paperHash)
        }
    }

    private func headerRow(current: PaperRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(current.paperTitle)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(palette.textPrimary)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Text("共 \(current.pageCount) 页 · \(current.chapters.count) 个章节")
                        .font(.system(size: 12))
                        .foregroundColor(palette.textSecondary)

                    if let ansTitle = current.answerPdfTitle {
                        Text("已绑答案：\(ansTitle)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(hex: "#15803D"))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(hex: "#16A34A").opacity(0.14))
                            .cornerRadius(4)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(palette.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(palette.muted)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("close_chapter_picker_btn")
        }
    }

    private func controlsRow(current: PaperRecord) -> some View {
        HStack(spacing: 8) {
            Button {
                recentFirst = true
            } label: {
                Text("最近优先")
                    .font(.system(size: 12, weight: recentFirst ? .bold : .medium))
                    .foregroundColor(recentFirst ? palette.activeFg : palette.textPrimary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(recentFirst ? palette.activeBg : palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chapter_sort_recent_btn")

            Button {
                recentFirst = false
            } label: {
                Text("目录顺序")
                    .font(.system(size: 12, weight: !recentFirst ? .bold : .medium))
                    .foregroundColor(!recentFirst ? palette.activeFg : palette.textPrimary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(!recentFirst ? palette.activeBg : palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chapter_sort_catalog_btn")

            Spacer()

            Button {
                showAnswerImporter = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 11))
                    Text(current.answerPdfHash == nil ? "绑定答案 PDF" : "更换答案 PDF")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("bind_answer_pdf_btn")

            Button {
                if isEditingChapters {
                    try? library.updateChapters(forPaperHash: current.paperHash, chapters: draftChapters)
                    isEditingChapters = false
                    bannerText = "已保存自定义章节起止页码"
                } else {
                    draftChapters = current.chapters.sorted { $0.orderIndex < $1.orderIndex }
                    isEditingChapters = true
                }
            } label: {
                Text(isEditingChapters ? "保存章节" : "编辑章节")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(isEditingChapters ? palette.activeFg : palette.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isEditingChapters ? palette.activeBg : palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("edit_chapters_btn")
        }
    }

    private func chapterRow(_ ch: BookChapter, paperHash: String) -> some View {
        let count = library.completionCount(forPaperHash: paperHash, chapterId: ch.id)
        let latest = library.latestSessionSummary(forPaperHash: paperHash, chapterId: ch.id)
        let isPausedOrActive = (latest != nil && latest?.endTs == nil)

        return HStack(spacing: 10) {
            Button {
                onSelectChapter(ch, false)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(ch.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(palette.textPrimary)
                                .lineLimit(1)

                            if isPausedOrActive {
                                Text("⏸ 暂停中")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(Color(hex: "#D97706"))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(hex: "#F59E0B").opacity(0.16))
                                    .cornerRadius(4)
                            }
                        }

                        let spanLabel = ch.startPage == ch.endPage
                            ? "P\(ch.startPage)（共 1 页）"
                            : "P\(ch.startPage)–P\(ch.endPage)（共 \(max(1, ch.endPage - ch.startPage + 1)) 页）"
                        Text(spanLabel + (latest == nil ? " · 未作答" : (latest?.endTs == nil ? " · 点击恢复继续" : " · 点击进入复盘")))
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundColor(palette.textSecondary)
                    }

                    Spacer()

                    if count >= 1 {
                        ZStack {
                            Circle()
                                .fill(Color(hex: "#16A34A"))
                                .frame(width: 26, height: 26)
                            Text("\(count)")
                                .font(.system(size: 12.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundColor(.white)
                        }
                        .accessibilityIdentifier("chapter_green_badge_\(ch.id)")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chapter_row_\(ch.id)")

            if latest != nil {
                Button {
                    onSelectChapter(ch, true)
                } label: {
                    Text("重刷")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func chapterEditorList(current: PaperRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach($draftChapters) { $ch in
                        HStack(spacing: 8) {
                            TextField("章节名", text: $ch.title)
                                .font(.system(size: 12.5))
                                .foregroundColor(palette.textPrimary)
                                .padding(6)
                                .background(palette.muted)
                                .cornerRadius(6)

                            Stepper("始 \(ch.startPage)", value: $ch.startPage, in: 1...max(1, current.pageCount))
                                .font(.system(size: 11.5))
                                .fixedSize()

                            Stepper("终 \(ch.endPage)", value: $ch.endPage, in: ch.startPage...max(ch.startPage, current.pageCount))
                                .font(.system(size: 11.5))
                                .fixedSize()
                        }
                    }
                }
            }
            .frame(maxHeight: 320)

            HStack {
                Button("+ 新增章节") {
                    let nextIdx = draftChapters.count + 1
                    let prevEnd = draftChapters.last?.endPage ?? 0
                    let start = min(max(1, prevEnd + 1), max(1, current.pageCount))
                    draftChapters.append(BookChapter(
                        id: String(format: "ch_%02d", nextIdx),
                        title: "第 \(nextIdx) 章",
                        startPage: start,
                        endPage: max(start, current.pageCount),
                        orderIndex: nextIdx - 1
                    ))
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(palette.activeBg)
                Spacer()
            }
        }
    }

    private func handleAnswerPDFImport(_ result: Result<[URL], Error>, paperHash: String) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            bannerText = "读取答案 PDF 失败"
            return
        }
        do {
            _ = try library.bindAnswerPDF(toPaperHash: paperHash, answerPdfData: data, answerTitle: url.lastPathComponent)
            bannerText = "已绑定配套答案 PDF：\(url.lastPathComponent)"
        } catch {
            bannerText = "绑定答案失败：\(error.localizedDescription)"
        }
    }
}