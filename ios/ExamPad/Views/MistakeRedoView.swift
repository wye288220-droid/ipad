import SwiftUI
import PencilKit
import PDFKit
import UIKit

/// 空白二刷专用 PKCanvasView（强制浅色墨水映射 + 原生钢笔笔锋 .fountainPen + 每次切题清零不剧透旧草稿）
private struct CleanRedoPKCanvasView: UIViewRepresentable {
    let toolSlot: PenSlot
    let boldColorHex: String
    let appearanceTheme: AppAppearanceTheme
    let nibStyle: PenNibStyle
    let drawingEpoch: Int
    @Binding var shouldClear: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = PencilOnlySettings.isEnabled() ? .pencilOnly : .anyInput
        canvas.minimumZoomScale = 1.0
        canvas.maximumZoomScale = 2.0
        InfiniteExamCanvasView.configurePKCanvasAppearance(canvas)
        canvas.tool = resolveTool()
        context.coordinator.lastEpoch = drawingEpoch
        context.coordinator.lastToolSig = "\(toolSlot.rawValue)_\(boldColorHex)_\(appearanceTheme.rawValue)_\(nibStyle.rawValue)"
        return canvas
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        if context.coordinator.lastEpoch != drawingEpoch || shouldClear {
            uiView.drawing = PKDrawing()
            context.coordinator.lastEpoch = drawingEpoch
            if shouldClear {
                DispatchQueue.main.async { shouldClear = false }
            }
        }
        let sig = "\(toolSlot.rawValue)_\(boldColorHex)_\(appearanceTheme.rawValue)_\(nibStyle.rawValue)"
        if context.coordinator.lastToolSig != sig {
            uiView.tool = resolveTool()
            context.coordinator.lastToolSig = sig
        }
    }

    private func resolveTool() -> PKTool {
        switch toolSlot {
        case .fine:
            return InfiniteExamCanvasView.makeInkingTool(slot: .fine, palette: AppTheme.palette(for: appearanceTheme), nibStyle: nibStyle)
        case .bold:
            return InfiniteExamCanvasView.makeInkingTool(slot: .bold, boldColorHex: boldColorHex, palette: AppTheme.palette(for: appearanceTheme), nibStyle: nibStyle)
        case .highlighter:
            return PKEraserTool(.vector)
        }
    }

    final class Coordinator {
        var lastEpoch: Int = -1
        var lastToolSig: String = ""
    }
}

/// 遗忘曲线 1/3/7 天错题空白二刷工作台（高清原题切片 + 全新空白钢笔草稿区 + 默认折叠防剧透错因）
public struct MistakeRedoView: View {
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var themeSettings: ThemeSettings
    @ObservedObject public var spacedReviewStore: SpacedReviewStore
    public let initialItems: [SpacedReviewItem]

    @State private var queue: [SpacedReviewItem]
    @State private var currentIndex: Int = 0
    @State private var showPreviousHint: Bool = false
    @State private var toolSlot: PenSlot = .fine
    @State private var boldColorHex: String = CanvasConstants.boldPaletteHex[0]
    @State private var nibStyle: PenNibStyle = PenNibStyle.loadSaved()
    @State private var drawingEpoch: Int = 0
    @State private var shouldClearCanvas: Bool = false
    @State private var completedCount: Int = 0
    @State private var croppedQuestionImage: UIImage?
    @Environment(\.dismiss) private var dismiss

    public init(
        library: PaperLibrary,
        themeSettings: ThemeSettings,
        spacedReviewStore: SpacedReviewStore,
        initialItems: [SpacedReviewItem]
    ) {
        self.library = library
        self.themeSettings = themeSettings
        self.spacedReviewStore = spacedReviewStore
        self.initialItems = initialItems
        _queue = State(initialValue: initialItems)
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    private var currentItem: SpacedReviewItem? {
        guard currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar

            if let item = currentItem {
                VStack(spacing: 12) {
                    if showPreviousHint {
                        hintRevealCard(item)
                    }

                    questionCropCard(item)

                    blankRedoScratchCard
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomConfirmBar(item)
            } else {
                finishedStateView
            }
        }
        .background(palette.canvasBg.ignoresSafeArea())
        .onAppear {
            nibStyle = PenNibStyle.loadSaved()
            loadCroppedImageForCurrentItem()
        }
        .onChange(of: currentIndex) { _, _ in
            showPreviousHint = false
            drawingEpoch += 1
            loadCroppedImageForCurrentItem()
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if let item = currentItem {
                Text("空白二刷 · 第 \(currentIndex + 1) / \(queue.count) 题")
                    .font(.system(size: 14, weight: .bold))
                    .monospacedDigit()
                    .foregroundColor(palette.textPrimary)

                Text(item.stageBadgeText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.activeFg)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(palette.activeBg)
                    .cornerRadius(6)

                Text(item.moduleTag)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.muted)
                    .cornerRadius(6)
            } else {
                Text("本轮错题二刷已完成")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(palette.textPrimary)
            }

            Spacer()

            if currentItem != nil {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showPreviousHint.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showPreviousHint ? "eye.fill" : "eye.slash")
                        Text(showPreviousHint ? "隐藏上次错因" : "查看上次错因")
                            .fontWeight(.medium)
                    }
                    .font(.system(size: 12))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Button("关闭") {
                dismiss()
            }
            .font(.system(size: 13, weight: .medium))
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.surface)
        .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .bottom)
    }

    private func hintRevealCard(_ item: SpacedReviewItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("上次记录：误选 \(item.wrongOption ?? "未答") · 正确答案 \(item.correctOption) · 已复习 \(item.reviewCount) 次")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(AppTheme.destructive)
            Text(item.errorReason.isEmpty ? "注意先确认题干设问基准与选项量级。" : item.errorReason)
                .font(.system(size: 12))
                .foregroundColor(palette.textPrimary)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.muted)
        .cornerRadius(AppTheme.innerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func questionCropCard(_ item: SpacedReviewItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(item.questionLabel) · 《\(item.paperTitle)》")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                Spacer()
                Text("已隐藏历史草稿与错因提示（防剧透）")
                    .font(.system(size: 11))
                    .foregroundColor(palette.textSecondary)
            }

            if let img = croppedQuestionImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 240)
                    .cornerRadius(6)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(item.questionLabel)（\(item.moduleTag)）")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text("请在下方全新空白草稿区重新推演（完成作答后可点右上角「查看上次错因」核对）。")
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.textSecondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var blankRedoScratchCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("全新空白钢笔演算区")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                Spacer()
                penMiniButton(title: "细笔", active: toolSlot == .fine) { toolSlot = .fine }
                penMiniButton(title: "粗笔", active: toolSlot == .bold) { toolSlot = .bold }
                ForEach(Array(CanvasConstants.boldPaletteHex.enumerated()), id: \.offset) { idx, hex in
                    let disp = palette.boldPaletteHex[idx]
                    Button {
                        boldColorHex = hex
                        toolSlot = .bold
                    } label: {
                        Circle()
                            .fill(Color(hex: disp))
                            .frame(width: 16, height: 16)
                            .overlay(
                                Circle().stroke(
                                    (toolSlot == .bold && boldColorHex == hex) ? palette.activeBg : palette.border,
                                    lineWidth: 1.5
                                )
                            )
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                }
                penMiniButton(title: "擦除", active: toolSlot == .highlighter) { toolSlot = .highlighter }
                Button("清空") {
                    shouldClearCanvas = true
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(AppTheme.destructive)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(palette.muted)
                .cornerRadius(6)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(palette.surface)
            .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .bottom)

            ZStack {
                DotGridBackdrop(dotColor: Color(uiColor: palette.gridDotUI))
                CleanRedoPKCanvasView(
                    toolSlot: toolSlot,
                    boldColorHex: boldColorHex,
                    appearanceTheme: themeSettings.theme,
                    nibStyle: nibStyle,
                    drawingEpoch: drawingEpoch,
                    shouldClear: $shouldClearCanvas
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func penMiniButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundColor(active ? palette.activeFg : palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? palette.activeBg : palette.muted)
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }

    private func bottomConfirmBar(_ item: SpacedReviewItem) -> some View {
        HStack(spacing: 14) {
            Button {
                recordAndAdvance(item: item, mastered: false)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.counterclockwise")
                    Text("仍卡壳（明天再刷）")
                        .fontWeight(.semibold)
                }
                .font(.system(size: 13.5))
                .foregroundColor(AppTheme.destructive)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(AppTheme.destructive.opacity(0.45), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("redo_still_stuck_btn")

            Button {
                recordAndAdvance(item: item, mastered: true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                    Text(item.nextMasteredButtonTitle)
                        .fontWeight(.semibold)
                }
                .font(.system(size: 13.5))
                .foregroundColor(palette.activeFg)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("redo_mastered_btn")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.surface)
        .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .top)
    }

    private var finishedStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 46))
                .foregroundColor(AppTheme.success)
            Text("今日到期的 \(completedCount) 道错题已全部二刷完成！")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(palette.textPrimary)
            Text("艾宾浩斯间隔计划已自动更新（+3 天 / +7 天 / 已掌握）。")
                .font(.system(size: 13))
                .foregroundColor(palette.textSecondary)
            Button {
                dismiss()
            } label: {
                Text("返回试卷库")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(palette.activeFg)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(palette.activeBg)
                    .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func recordAndAdvance(item: SpacedReviewItem, mastered: Bool) {
        _ = try? spacedReviewStore.recordOutcome(itemId: item.id, mastered: mastered)
        completedCount += 1
        currentIndex += 1
    }

    private func loadCroppedImageForCurrentItem() {
        guard let item = currentItem,
              let pdfData = library.loadPaperData(paperHash: item.paperHash),
              let doc = PDFDocument(data: pdfData),
              let loaded = PDFStripRenderer.loadPaper(
                pdfData: pdfData,
                title: item.paperTitle,
                paperHash: item.paperHash,
                seamless: SeamlessMergeSettings.isEnabled()
              ) else {
            croppedQuestionImage = nil
            return
        }
        croppedQuestionImage = PDFStripRenderer.renderRegion(
            document: doc,
            slices: loaded.slices,
            canvasRect: item.canvasRect.cgRect,
            scale: 2.5,
            theme: themeSettings.theme
        )
    }
}

private struct DotGridBackdrop: View {
    let dotColor: Color

    var body: some View {
        Canvas { ctx, size in
            let spacing: CGFloat = 20
            var y: CGFloat = spacing * 0.5
            while y < size.height {
                var x: CGFloat = spacing * 0.5
                while x < size.width {
                    let rect = CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8)
                    ctx.fill(Path(ellipseIn: rect), with: .color(dotColor))
                    x += spacing
                }
                y += spacing
            }
        }
    }
}

/// 一键生成的「ExamPad 专属错题复习本 PDF」内置实时渲染预览页（含导入试卷库与系统分享导出）
public struct MistakeBookPreviewSheet: View {
    public let pdfData: Data
    public let itemCount: Int
    @ObservedObject public var library: PaperLibrary
    public let palette: ThemePalette
    public let onImportedToLibrary: (_ title: String) -> Void

    @State private var shareFileURL: URL?
    @State private var statusBanner: String?
    @Environment(\.dismiss) private var dismiss

    public init(
        pdfData: Data,
        itemCount: Int,
        library: PaperLibrary,
        palette: ThemePalette,
        onImportedToLibrary: @escaping (_ title: String) -> Void = { _ in }
    ) {
        self.pdfData = pdfData
        self.itemCount = itemCount
        self.library = library
        self.palette = palette
        self.onImportedToLibrary = onImportedToLibrary
    }

    private var pageCount: Int {
        PDFDocument(data: pdfData)?.pageCount ?? 0
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("标准 A4 排版 · 共 \(pageCount) 页 · \(itemCount) 道错题 · 末页防剧透答案")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(palette.textSecondary)
                    Spacer()
                    Button {
                        importIntoLibrary()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "tray.and.arrow.down.fill")
                            Text("导入本机试卷库")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        exportForSystemShare()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.up")
                            Text("分享 / 打印 PDF")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.surface)
                .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .bottom)

                if let statusBanner {
                    Text(statusBanner)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(AppTheme.success)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.success.opacity(0.10))
                }

                LivePDFDocumentPreview(data: pdfData)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.canvasBg)
            .navigationTitle("ExamPad 专属错题复习本 PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: .constant(shareFileURL != nil), onDismiss: { shareFileURL = nil }) {
                if let url = shareFileURL {
                    MistakeBookShareActivitySheet(items: [url])
                }
            }
        }
    }

    private func importIntoLibrary() {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        let title = "ExamPad_专属错题复习本_\(fmt.string(from: Date())).pdf"
        let pages = max(1, pageCount)
        do {
            let res = try library.importPaper(pdfData: pdfData, title: title, pageCount: pages)
            statusBanner = "已导入本机试卷库：\(res.record.paperTitle)，可直接在试卷库打开重刷"
            onImportedToLibrary(res.record.paperTitle)
        } catch {
            statusBanner = "导入失败：\(error.localizedDescription)"
        }
    }

    private func exportForSystemShare() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExamPad_MistakeBook_\(Int(Date().timeIntervalSince1970)).pdf", isDirectory: false)
        do {
            try pdfData.write(to: tmp, options: .atomic)
            shareFileURL = tmp
        } catch {
            statusBanner = "导出临时 PDF 失败：\(error.localizedDescription)"
        }
    }
}

private struct LivePDFDocumentPreview: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = UIColor(hex: "#F4F4F5")
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.dataRepresentation() != data {
            uiView.document = PDFDocument(data: data)
        }
    }
}

private struct MistakeBookShareActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
