import SwiftUI
import UniformTypeIdentifiers
import PDFKit

private struct MarkdownExportDoc: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let s = String(data: data, encoding: .utf8) {
            self.text = s
        } else {
            self.text = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// 主界面 3「外置活文档三件套（随时热更新 · 换 AI 秒接管）」管理卡片
public struct LiveDocsEditorCard: View {
    @ObservedObject public var liveDocs: LiveDocsStore
    @ObservedObject public var memoryStore: LearningMemoryStore
    public let palette: ThemePalette

    @State private var selectedKind: LiveDocKind = .personaPrompt
    @State private var editorText: String = ""
    @State private var showMdImporter: Bool = false
    @State private var showMdExporter: Bool = false
    @State private var exportDoc: MarkdownExportDoc = MarkdownExportDoc()
    @State private var toastText: String? = nil

    public init(
        liveDocs: LiveDocsStore = .shared,
        memoryStore: LearningMemoryStore,
        palette: ThemePalette
    ) {
        self.liveDocs = liveDocs
        self.memoryStore = memoryStore
        self.palette = palette
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("外置活文档三件套（随时热更新 · 换 AI 秒接管）")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text(selectedKind.subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(palette.textSecondary)
                }
                Spacer()
                Button("复制交接上下文") {
                    try? liveDocs.saveDoc(selectedKind, content: editorText)
                    let ctx = liveDocs.buildInjectedContext(memoryContext: memoryStore.learnerMemoryMarkdown)
                    UIPasteboard.general.string = ctx
                    toastText = "已复制「讲解协议 + 母式库 + 实时进度」到剪贴板，可直粘给外部官方 App"
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(palette.activeFg)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
                .buttonStyle(.plain)
                .accessibilityIdentifier("copy_live_docs_handoff_btn")
            }

            HStack(spacing: 6) {
                ForEach(LiveDocKind.allCases) { kind in
                    let isSelected = (selectedKind == kind)
                    Button {
                        try? liveDocs.saveDoc(selectedKind, content: editorText)
                        selectedKind = kind
                        editorText = liveDocs.content(for: kind)
                    } label: {
                        Text(kind.shortLabel)
                            .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                    .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("live_doc_tab_\(kind.rawValue)")
                }
            }

            TextEditor(text: $editorText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(palette.textPrimary)
                .scrollContentBackground(.hidden)
                .frame(height: 108)
                .padding(7)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

            HStack(spacing: 8) {
                Button("保存更新") {
                    do {
                        try liveDocs.saveDoc(selectedKind, content: editorText)
                        toastText = "已保存 \(selectedKind.filename)"
                    } catch {
                        toastText = "保存失败：\(error.localizedDescription)"
                    }
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(palette.activeFg)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
                .buttonStyle(.plain)
                .accessibilityIdentifier("save_live_doc_btn")

                Button("导入 .md 替换") {
                    showMdImporter = true
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                .buttonStyle(.plain)
                .accessibilityIdentifier("import_live_doc_btn")

                Button("导出 .md") {
                    exportDoc = MarkdownExportDoc(text: editorText)
                    showMdExporter = true
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                .buttonStyle(.plain)

                Spacer()

                let snapCount = liveDocs.listRollbackSnapshots(for: selectedKind).count
                Button("回滚上一版(\(snapCount))") {
                    if (try? liveDocs.rollbackLatestSnapshot(for: selectedKind)) == true {
                        editorText = liveDocs.content(for: selectedKind)
                        toastText = "已回滚 \(selectedKind.filename) 至上一保存版本"
                    } else {
                        toastText = "暂无可回滚的历史快照"
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(snapCount > 0 ? palette.textPrimary : palette.textSecondary)
                .disabled(snapCount == 0)
                .buttonStyle(.plain)
                .accessibilityIdentifier("rollback_live_doc_btn")

                Button("重置模板") {
                    try? liveDocs.resetDocToTemplate(selectedKind)
                    editorText = liveDocs.content(for: selectedKind)
                    toastText = "已恢复 \(selectedKind.filename) 默认极简模板"
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(palette.textSecondary)
                .buttonStyle(.plain)
            }

            if let toastText {
                Text(toastText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(hex: "#15803D"))
            }
        }
        .padding(9)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live_docs_editor_card")
        .onAppear {
            liveDocs.reload()
            editorText = liveDocs.content(for: selectedKind)
        }
        .fileImporter(
            isPresented: $showMdImporter,
            allowedContentTypes: [.plainText, .text],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                toastText = "读取 .md 文件失败"
                return
            }
            do {
                try liveDocs.importMarkdown(for: selectedKind, data: data)
                editorText = liveDocs.content(for: selectedKind)
                toastText = "已热更新导入：\(url.lastPathComponent)"
            } catch {
                toastText = "导入失败：\(error.localizedDescription)"
            }
        }
        .fileExporter(
            isPresented: $showMdExporter,
            document: exportDoc,
            contentType: .plainText,
            defaultFilename: selectedKind.filename
        ) { res in
            if case .success = res {
                toastText = "已导出 \(selectedKind.filename)"
            }
        }
    }
}

/// 简洁的 CLI 网关（电脑 Codex/ChatGPT 订阅）与外部官方 App 复盘连接指引卡片/弹窗
public struct CLIGatewayAndAppGuideSheet: View {
    public let palette: ThemePalette
    @Environment(\.dismiss) private var dismiss

    public init(palette: ThemePalette) {
        self.palette = palette
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    guideSection(
                        title: "1. 电脑 CLI 订阅网关（复用电脑 Codex / ChatGPT 订阅，0 API 费用）",
                        body: """
                        • Apple iPadOS 系统沙盒禁止本地直接运行命令行子进程；但可在 Windows 电脑开启内置网关后直连。
                        • 在电脑项目目录执行：`.\\cli_gateway\\start_windows.ps1`
                        • 同 Wi-Fi 下 Gateway URL 填 `http://<电脑局域网IP>:8788`；出门跨网请填 Tailscale 私人内网 `http://100.x.x.x:8788`，首次请求弹出「本地网络」权限时请务必点允许（输入口令点「测试 /health」即通）。
                        """
                    )
                    guideSection(
                        title: "2. 纯 iPad 独立直连（国内免翻墙 / 挂 VPN）",
                        body: """
                        • 国内直连免翻墙推荐：**Kimi**（`https://api.moonshot.cn/v1`，原生支持看 PDF 底板图）或 **DeepSeek**（`https://api.deepseek.com/v1`，需在开放平台充值 API 余额）。
                        • 挂 VPN 推荐：**Gemini 原生**（看图最强）或 **OpenAI 兼容 / OpenRouter**。保存后自动激活「API 直连」通道。
                        """
                    )
                    guideSection(
                        title: "3. 外部官方 App 零成本复盘（ChatGPT / Gemini / Claude App）",
                        body: """
                        • 交卷后点击「导出含底板复盘包 (ZIP)」，把其中的 `annotated_review.pdf` 与 `README_FOR_AI.md` 直接发进官方 App。
                        • 内含原卷 PDF 底板 + 蓝→红笔迹 + ①②③ 场景步骤角标 + 三段耗时 + 你的活文档三件套，换任何新模型都能一轮接管上下文。
                        """
                    )
                }
                .padding(16)
            }
            .background(palette.canvasBg.ignoresSafeArea())
            .navigationTitle("CLI 网关与 AI 复盘连接指引")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func guideSection(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundColor(palette.textPrimary)
            Text(body)
                .font(.system(size: 12))
                .foregroundColor(palette.textSecondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }
}

/// 复盘底板与场景剧本预览弹窗（直观展示 PDF 原页 + 蓝→红笔迹 + ①②③ 角标 + 停 Xs 气泡 + 三段耗时拆解摘要）
public struct AnnotatedStoryboardPreviewSheet: View {
    public let paperTitle: String
    public let annotatedPages: [RenderedOverlayPage]
    public let storyboard: StoryboardAnalysisResult
    public let palette: ThemePalette
    public let onExportZip: (() -> Void)?
    public let onDismiss: () -> Void

    public init(
        paperTitle: String,
        annotatedPages: [RenderedOverlayPage],
        storyboard: StoryboardAnalysisResult,
        palette: ThemePalette,
        onExportZip: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.paperTitle = paperTitle
        self.annotatedPages = annotatedPages
        self.storyboard = storyboard
        self.palette = palette
        self.onExportZip = onExportZip
        self.onDismiss = onDismiss
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    radarSummaryCard

                    if let firstPage = annotatedPages.first {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("PDF 原页底板 + 蓝→红笔迹 + ①②③ 场景序号 + 停顿气泡（第 \(firstPage.pageIndex) 页）")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(palette.textPrimary)
                            Image(uiImage: firstPage.image)
                                .resizable()
                                .scaledToFit()
                                .cornerRadius(AppTheme.innerRadius)
                                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                        }
                        .padding(10)
                        .background(palette.surface)
                        .cornerRadius(AppTheme.outerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
                    }

                    if !storyboard.breakdowns.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("时间轴场景剧本（与上图 ① ② ③ 角标严格对齐）")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundColor(palette.textPrimary)
                            ForEach(storyboard.breakdowns) { bd in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(bd.questionLabel)（\(bd.moduleTag)）· 总 \(max(1, bd.totalMs / 1000))s = 读题 \(bd.readingLocatingMs / 1000)s + 建模 \(bd.modelingPauseMs / 1000)s + 计算 \(bd.calculationScratchMs / 1000)s")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(palette.textPrimary)
                                    ForEach(bd.steps) { st in
                                        Text("\(st.circleSymbol) \(SceneStoryboardEngine.formatTimeRange(startSec: st.startRelSec, endSec: st.endRelSec)) [\(st.phase.label)] \(st.summaryText)")
                                            .font(.system(size: 11))
                                            .foregroundColor(palette.textSecondary)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                            }
                        }
                        .padding(10)
                        .background(palette.surface)
                        .cornerRadius(AppTheme.outerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
                    }
                }
                .padding(14)
            }
            .background(palette.canvasBg.ignoresSafeArea())
            .navigationTitle("底板与场景剧本复盘 · \(paperTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { onDismiss() }
                        .accessibilityIdentifier("close_storyboard_preview_btn")
                }
                if let onExportZip {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("导出 ZIP 包") { onExportZip() }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("annotated_storyboard_preview_sheet")
    }

    private var radarSummaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("无感三段能力耗时拆解摘要（零按键自动采集）")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundColor(palette.textPrimary)
            ForEach(storyboard.moduleRadars) { radar in
                HStack(spacing: 8) {
                    Text(radar.moduleTag)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(palette.activeBg)
                        .cornerRadius(4)
                    Text("读题找数 \(radar.readingPct)% · 建模卡顿 \(radar.modelingPct)% · 草稿计算 \(radar.calculationPct)% ｜ \(radar.bottleneckDiagnosis)")
                        .font(.system(size: 11))
                        .foregroundColor(palette.textPrimary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.activeBg.opacity(0.45), lineWidth: 1.2))
    }
}

/// 配套答案 PDF 对照弹窗（支持上一页 / 下一页 / 跳页与将当前扫描或排版答案页直接发给 AI）
public struct AnswerPDFViewerSheet: View {
    public let bookTitle: String
    public let answerTitle: String
    public let questionNumber: Int
    public let excerpt: BookChapterParser.AnswerExcerptResult
    public let answerPDFData: Data?
    public let palette: ThemePalette
    public let onSendPageToAI: ((_ pageIndex: Int, _ pageImage: Data?, _ pageText: String) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var currentPageIndex: Int
    @State private var totalPages: Int
    @State private var pageJumpInput: String
    @State private var currentPageText: String
    @State private var currentPageImage: Data?

    public init(
        bookTitle: String,
        answerTitle: String,
        questionNumber: Int,
        excerpt: BookChapterParser.AnswerExcerptResult,
        answerPDFData: Data? = nil,
        palette: ThemePalette,
        onSendPageToAI: ((_ pageIndex: Int, _ pageImage: Data?, _ pageText: String) -> Void)? = nil
    ) {
        self.bookTitle = bookTitle
        self.answerTitle = answerTitle
        self.questionNumber = questionNumber
        self.excerpt = excerpt
        self.answerPDFData = answerPDFData
        self.palette = palette
        self.onSendPageToAI = onSendPageToAI
        let initialRendered = answerPDFData.flatMap { BookChapterParser.renderAnswerPage(answerPDFData: $0, pageIndex: excerpt.pageIndex) }
        _currentPageIndex = State(initialValue: initialRendered?.pageIndex ?? excerpt.pageIndex)
        _totalPages = State(initialValue: initialRendered?.totalPages ?? max(1, excerpt.pageIndex))
        _pageJumpInput = State(initialValue: "\(initialRendered?.pageIndex ?? excerpt.pageIndex)")
        _currentPageText = State(initialValue: excerpt.text)
        _currentPageImage = State(initialValue: initialRendered?.pageImage ?? excerpt.pageImage)
    }

    private func navigateToPage(_ targetPage: Int) {
        guard let answerPDFData,
              let loaded = BookChapterParser.renderAnswerPage(answerPDFData: answerPDFData, pageIndex: targetPage) else {
            return
        }
        currentPageIndex = loaded.pageIndex
        totalPages = loaded.totalPages
        pageJumpInput = "\(loaded.pageIndex)"
        currentPageText = loaded.text
        currentPageImage = loaded.pageImage
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("《\(bookTitle)》· 配套答案：\(answerTitle)（第 \(questionNumber) 题 · 第 \(currentPageIndex) / \(totalPages) 页）")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(palette.textSecondary)

                    HStack(spacing: 8) {
                        Button("上一页") {
                            navigateToPage(currentPageIndex - 1)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(currentPageIndex > 1 ? palette.textPrimary : palette.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                        .disabled(answerPDFData == nil || currentPageIndex <= 1)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("answer_prev_page_btn")

                        Button("下一页") {
                            navigateToPage(currentPageIndex + 1)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(currentPageIndex < totalPages ? palette.textPrimary : palette.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                        .disabled(answerPDFData == nil || currentPageIndex >= totalPages)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("answer_next_page_btn")

                        HStack(spacing: 4) {
                            TextField("页", text: $pageJumpInput)
                                .keyboardType(.numberPad)
                                .frame(width: 44)
                                .multilineTextAlignment(.center)
                                .font(.system(size: 12, weight: .medium))
                                .padding(.vertical, 4)
                                .background(palette.surface)
                                .cornerRadius(5)
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(palette.border, lineWidth: 0.8))

                            Button("跳页") {
                                if let num = Int(pageJumpInput.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                    navigateToPage(num)
                                }
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(palette.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(palette.muted)
                            .cornerRadius(5)
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("answer_jump_page_btn")
                        }
                        .disabled(answerPDFData == nil)

                        Spacer()

                        if let onSendPageToAI {
                            Button {
                                onSendPageToAI(currentPageIndex, currentPageImage, currentPageText)
                                dismiss()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "paperplane.fill")
                                        .font(.system(size: 11))
                                    Text("用当前答案页发给 AI")
                                        .font(.system(size: 12, weight: .bold))
                                }
                                .foregroundColor(palette.activeFg)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(palette.activeBg)
                                .cornerRadius(AppTheme.innerRadius)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("send_current_answer_page_ai_btn")
                        }
                    }

                    if let imgData = currentPageImage, let uiImg = UIImage(data: imgData) {
                        Image(uiImage: uiImg)
                            .resizable()
                            .scaledToFit()
                            .cornerRadius(AppTheme.innerRadius)
                            .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                    }

                    Text(currentPageText)
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.textPrimary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.surface)
                        .cornerRadius(AppTheme.innerRadius)
                }
                .padding(14)
            }
            .background(palette.canvasBg.ignoresSafeArea())
            .navigationTitle("第 \(questionNumber) 题参考答案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
