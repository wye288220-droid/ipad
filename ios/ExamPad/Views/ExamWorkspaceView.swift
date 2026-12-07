import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PDFKit

/// 二进制导出包装，用于原生 SwiftUI .fileExporter（避免 UIActivityViewController 在 iPad 无 sourceRect 崩溃）
public struct BinaryExportDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.zip, .plainText, .json, .data] }
    public var data: Data

    public init(data: Data = Data()) {
        self.data = data
    }

    public init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// 三段式绝对固定工作区（顶栏 40pt*scale + 中间可分屏画布舞台 + 底栏 50pt*scale，任何状态下 0pt 位移）
public struct ExamWorkspaceView: View {
    @ObservedObject public var store: SessionStore
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var themeSettings: ThemeSettings

    @StateObject private var reportStore = AIReportStore()
    @State private var uiScalePreset: UIScalePreset = UIScalePreset.loadSaved()
    @State private var activeTool: WorkspaceTool = .fine
    @State private var boldColorHex: String = CanvasConstants.boldPaletteHex[0]
    @State private var pencilOnly: Bool = true
    @State private var viewport: CanvasViewport = CanvasViewport()
    @State private var fitTrigger: Int = 0
    @State private var zoomAdjustTrigger: Int = 0
    @State private var requestedZoom: Double = 1.0

    @State private var showSplitPane: Bool = false
    @State private var splitRatio: CGFloat = 0.42
    @State private var floatCards: [PinnedFloatCard] = []

    @State private var showTimerPopover: Bool = false
    @State private var showMorePopover: Bool = false
    @State private var showLibrarySheet: Bool = false
    @State private var showAnswerCardSheet: Bool = false
    @State private var showAIReviewSheet: Bool = false
    @State private var showPdfImporter: Bool = false
    @State private var showBackupImporter: Bool = false

    @State private var showFileExporter: Bool = false
    @State private var exportDocument: BinaryExportDocument = BinaryExportDocument()
    @State private var exportFilename: String = "export.zip"
    @State private var exportContentType: UTType = .zip

    @State private var pendingRecoverySnap: SessionSnapshot?
    @State private var showRecoveryAlert: Bool = false

    @State private var statusText: String = "已就绪：可先拖看试卷，落笔即自动开考"
    @State private var showStatusPill: Bool = true
    @State private var statusHideTask: Task<Void, Never>?

    @State private var clockTickTimer: Timer?
    @State private var timerDisplayText: String = "模考"
    @State private var selectedModeDraft: ExamMode = .strictExam
    @State private var selectedMinutesDraft: Int = 120

    public init(store: SessionStore, library: PaperLibrary, themeSettings: ThemeSettings) {
        self.store = store
        self.library = library
        self.themeSettings = themeSettings
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    public var body: some View {
        let scale = uiScalePreset.factor
        VStack(spacing: 0) {
            topCommandBar(scale: scale)

            GeometryReader { geo in
                let isLandscape = geo.size.width >= geo.size.height
                ZStack(alignment: .topLeading) {
                    if showSplitPane {
                        splitLayout(stageSize: geo.size, isLandscape: isLandscape)
                    } else {
                        mainCanvasStage(stageSize: geo.size)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            penDockBar(scale: scale)
        }
        .background(palette.canvasBg.ignoresSafeArea())
        .onAppear {
            setupLifecycle()
        }
        .onDisappear {
            clockTickTimer?.invalidate()
        }
        .fileImporter(
            isPresented: $showPdfImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            handlePDFImportResult(result)
        }
        .fileImporter(
            isPresented: $showBackupImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleBackupImportResult(result)
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportFilename
        ) { res in
            switch res {
            case .success:
                flashStatus("已导出：\(exportFilename)")
            case .failure(let err):
                flashStatus("导出失败：\(err.localizedDescription)")
            }
        }
        .sheet(isPresented: $showLibrarySheet) {
            PaperLibrarySheet(
                library: library,
                currentSessionId: store.sessionId,
                onLoadPaper: { record in
                    loadStoredPaper(record, forceNewSession: true)
                    showLibrarySheet = false
                },
                onResumeSession: { summary in
                    resumeStoredSession(summary)
                    showLibrarySheet = false
                },
                onExportSessionZip: { summary in
                    exportZipFromSummary(summary)
                },
                onExportBackup: {
                    exportLibraryBackup()
                },
                onImportBackup: {
                    showLibrarySheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showBackupImporter = true
                    }
                }
            )
        }
        .sheet(isPresented: $showAnswerCardSheet) {
            OptionalAnswerCardSheet(store: store, palette: palette) { qid in
                let res = store.switchToQuestion(qid, isRollback: false)
                if res.isOK {
                    flashStatus("已切换至 \(qid.uppercased())")
                }
            }
        }
        .sheet(isPresented: $showAIReviewSheet) {
            AIReviewSheetView(store: store, reportStore: reportStore, themeSettings: themeSettings)
        }
        .alert("发现未结束场次", isPresented: $showRecoveryAlert) {
            Button("丢弃并新建", role: .destructive) {
                try? store.persistence.clearSnapshot()
                pendingRecoverySnap = nil
                loadInitialPaperIfEmpty()
            }
            Button("恢复上次场次") {
                if let snap = pendingRecoverySnap {
                    restoreFromSnapshot(snap)
                }
                pendingRecoverySnap = nil
            }
        } message: {
            if let snap = pendingRecoverySnap {
                Text("场次 \(snap.session.sessionId)（已记录 \(snap.events.count) 条事件）尚未交卷，是否恢复继续作答？")
            } else {
                Text("是否恢复上次未完成场次？")
            }
        }
    }

    // MARK: - 顶部固定命令栏（严格不随试卷状态增减元素，按钮定宽 0pt 防微移）
    private func topCommandBar(scale: CGFloat) -> some View {
        let iconSize = AppTheme.topIconSize(scale: scale)
        let btnHeight = 28.0 * scale
        let fontSize = 11.5 * scale

        return HStack(spacing: 8) {
            HStack(spacing: 2) {
                topButton(
                    icon: .importDoc,
                    label: "导入",
                    isActive: false,
                    iconSize: iconSize,
                    fixedWidth: 58.0 * scale,
                    height: btnHeight,
                    fontSize: fontSize,
                    scale: scale
                ) {
                    showPdfImporter = true
                }
                hairlineSep(scale: scale)
                topButton(
                    icon: .library,
                    label: "试卷库",
                    isActive: false,
                    iconSize: iconSize,
                    fixedWidth: 72.0 * scale,
                    height: btnHeight,
                    fontSize: fontSize,
                    scale: scale
                ) {
                    library.reload()
                    showLibrarySheet = true
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                Button {
                    selectedModeDraft = store.mode
                    showTimerPopover.toggle()
                } label: {
                    Text(timerDisplayText)
                        .font(.system(size: fontSize, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(timerForegroundColor)
                        .frame(width: 68.0 * scale, height: btnHeight)
                        .background(timerBackgroundColor)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                .stroke(timerBorderColor, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showTimerPopover) {
                    timerPopoverContent
                }

                hairlineSep(scale: scale)

                let isOffCenter = CanvasCoords.isPaperOffCenter(
                    viewport: viewport,
                    layoutMap: store.layoutMap,
                    screenWidth: Double(UIScreen.main.bounds.width),
                    screenHeight: Double(UIScreen.main.bounds.height)
                )

                topButton(
                    icon: .fitPaper,
                    label: "归位",
                    isActive: isOffCenter,
                    iconSize: iconSize,
                    fixedWidth: 58.0 * scale,
                    height: btnHeight,
                    fontSize: fontSize,
                    scale: scale
                ) {
                    fitTrigger += 1
                    flashStatus("已回到试卷居中视角")
                }

                topButton(
                    icon: .splitPane,
                    label: "分屏",
                    isActive: showSplitPane,
                    iconSize: iconSize,
                    fixedWidth: 58.0 * scale,
                    height: btnHeight,
                    fontSize: fontSize,
                    scale: scale
                ) {
                    showSplitPane.toggle()
                }

                topButton(
                    icon: .pinFloat,
                    label: "浮窗",
                    isActive: activeTool == .pinFloat,
                    iconSize: iconSize,
                    fixedWidth: 58.0 * scale,
                    height: btnHeight,
                    fontSize: fontSize,
                    scale: scale
                ) {
                    if activeTool == .pinFloat {
                        activeTool = .fine
                        flashStatus("已切回细笔")
                    } else {
                        activeTool = .pinFloat
                        flashStatus("请在画布上拖拽框选需要钉住的区域")
                    }
                }

                Button {
                    showMorePopover.toggle()
                } label: {
                    HugeIconView(.more, size: iconSize)
                        .foregroundColor(palette.textPrimary)
                        .frame(width: btnHeight, height: btnHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多")
                .popover(isPresented: $showMorePopover) {
                    morePopoverContent
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: AppTheme.topBarHeight(scale: scale))
        .background(palette.surface)
        .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .bottom)
    }

    // MARK: - 中间画布与分屏舞台
    @ViewBuilder
    private func splitLayout(stageSize: CGSize, isLandscape: Bool) -> some View {
        if isLandscape {
            let leftW = max(240, min(stageSize.width - 260, stageSize.width * splitRatio))
            HStack(spacing: 0) {
                ReferenceSplitPane(loadedPDF: store.loadedPDF, appearanceTheme: themeSettings.theme) {
                    showSplitPane = false
                }
                .frame(width: leftW)

                Rectangle()
                    .fill(palette.border)
                    .frame(width: 8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .fill(palette.textSecondary.opacity(0.45))
                            .frame(width: 3, height: 34)
                    )
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { val in
                                let next = (leftW + val.translation.width) / max(1, stageSize.width)
                                splitRatio = min(0.68, max(0.24, next))
                            }
                    )

                mainCanvasStage(stageSize: CGSize(width: stageSize.width - leftW - 8, height: stageSize.height))
            }
        } else {
            let topH = max(180, min(stageSize.height - 220, stageSize.height * splitRatio))
            VStack(spacing: 0) {
                ReferenceSplitPane(loadedPDF: store.loadedPDF, appearanceTheme: themeSettings.theme) {
                    showSplitPane = false
                }
                .frame(height: topH)

                Rectangle()
                    .fill(palette.border)
                    .frame(height: 8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .fill(palette.textSecondary.opacity(0.45))
                            .frame(width: 34, height: 3)
                    )
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { val in
                                let next = (topH + val.translation.height) / max(1, stageSize.height)
                                splitRatio = min(0.65, max(0.22, next))
                            }
                    )

                mainCanvasStage(stageSize: CGSize(width: stageSize.width, height: stageSize.height - topH - 8))
            }
        }
    }

    private func mainCanvasStage(stageSize: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            InfiniteExamCanvasView(
                store: store,
                activeTool: activeTool,
                boldColorHex: boldColorHex,
                pencilOnly: pencilOnly,
                appearanceTheme: themeSettings.theme,
                viewport: $viewport,
                fitTrigger: fitTrigger,
                zoomAdjustTrigger: zoomAdjustTrigger,
                requestedZoom: requestedZoom,
                onSelectFloatRect: { canvasRect in
                    let newCard = PinnedFloatCard(
                        canvasRect: canvasRect,
                        origin: CGPoint(x: 24, y: 24),
                        size: CGSize(
                            width: min(360, max(220, stageSize.width * 0.42)),
                            height: min(260, max(160, stageSize.height * 0.36))
                        )
                    )
                    floatCards.append(newCard)
                    activeTool = .fine
                    flashStatus("已钉住参考浮窗（可拖拽移动和缩放大小）")
                },
                onStatusMessage: { msg in
                    flashStatus(msg)
                }
            )

            ForEach($floatCards) { $card in
                PinnedFloatOverlay(
                    card: $card,
                    paper: store.loadedPDF,
                    stageSize: stageSize,
                    appearanceTheme: themeSettings.theme
                ) {
                    floatCards.removeAll { $0.id == card.id }
                }
            }

            if showStatusPill {
                HStack {
                    Spacer()
                    Text(statusText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                        .shadow(color: Color.black.opacity(0.12), radius: 4, x: 0, y: 2)
                    Spacer()
                }
                .padding(.top, 10)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }

    // MARK: - 底部固定笔具条（严格居中固定排列 + 常驻粗笔三色点）
    private func penDockBar(scale: CGFloat) -> some View {
        let iconSize = AppTheme.dockIconSize(scale: scale)
        let btnW = 46.0 * scale
        let btnH = 40.0 * scale
        let fontSize = 10.5 * scale

        return HStack(spacing: 0) {
            Spacer(minLength: 4)
            HStack(spacing: 3.0 * scale) {
                dockButton(
                    icon: .hand,
                    label: "拖动",
                    isActive: activeTool == .hand,
                    tipColor: nil,
                    iconSize: iconSize,
                    width: btnW,
                    height: btnH,
                    fontSize: fontSize
                ) {
                    activeTool = .hand
                }

                dockButton(
                    icon: .finePen,
                    label: "细笔",
                    isActive: activeTool == .fine,
                    tipColor: palette.finePenColor,
                    iconSize: iconSize,
                    width: btnW,
                    height: btnH,
                    fontSize: fontSize
                ) {
                    activeTool = .fine
                }

                HStack(spacing: 4) {
                    dockButton(
                        icon: .boldPen,
                        label: "粗笔",
                        isActive: activeTool == .bold,
                        tipColor: Color(uiColor: palette.boldColorUI(canonicalHex: boldColorHex)),
                        iconSize: iconSize,
                        width: btnW,
                        height: btnH,
                        fontSize: fontSize
                    ) {
                        activeTool = .bold
                    }

                    HStack(spacing: 4) {
                        ForEach(Array(CanvasConstants.boldPaletteHex.enumerated()), id: \.offset) { idx, canonicalHex in
                            let displayHex = palette.boldPaletteHex[idx]
                            Button {
                                boldColorHex = canonicalHex
                                activeTool = .bold
                            } label: {
                                Circle()
                                    .fill(Color(hex: displayHex))
                                    .frame(width: 12, height: 12)
                                    .overlay(Circle().stroke(palette.surface, lineWidth: 1.5))
                                    .overlay(
                                        Circle().stroke(
                                            boldColorHex == canonicalHex ? palette.activeBg : palette.border,
                                            lineWidth: boldColorHex == canonicalHex ? 1.5 : 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                            .stroke(palette.border, lineWidth: 1)
                    )
                }

                dockButton(
                    icon: .highlighter,
                    label: "荧光",
                    isActive: activeTool == .highlighter,
                    tipColor: Color(hex: "#FACC15"),
                    iconSize: iconSize,
                    width: btnW,
                    height: btnH,
                    fontSize: fontSize
                ) {
                    activeTool = .highlighter
                }

                dockButton(
                    icon: .eraser,
                    label: "擦除",
                    isActive: activeTool == .eraser,
                    tipColor: nil,
                    iconSize: iconSize,
                    width: btnW,
                    height: btnH,
                    fontSize: fontSize
                ) {
                    activeTool = .eraser
                }

                Rectangle()
                    .fill(palette.border)
                    .frame(width: 1, height: 26.0 * scale)
                    .padding(.horizontal, 2.0 * scale)

                dockButton(
                    icon: .undo,
                    label: "撤销",
                    isActive: false,
                    tipColor: nil,
                    iconSize: iconSize,
                    width: btnW,
                    height: btnH,
                    fontSize: fontSize
                ) {
                    let res = store.undo()
                    if res.isOK {
                        store.flush(force: false)
                        flashStatus("已撤销上一步操作")
                    } else {
                        flashStatus("没有可撤销的步骤")
                    }
                }
            }
            Spacer(minLength: 4)
        }
        .frame(height: AppTheme.bottomBarHeight(scale: scale))
        .background(palette.surface)
        .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .top)
    }

    // MARK: - Popover 弹窗
    private var timerPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("模考模式与交卷")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(palette.textPrimary)

            Picker("模式", selection: $selectedModeDraft) {
                ForEach(ExamMode.allCases, id: \.self) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .disabled(store.startTs != nil)
            .onChange(of: selectedModeDraft) { _, newMode in
                store.configureMode(newMode, minutes: selectedMinutesDraft)
            }

            if selectedModeDraft != .practice && store.startTs == nil {
                HStack {
                    Text("限时")
                        .font(.system(size: 12))
                        .foregroundColor(palette.textSecondary)
                    Spacer()
                    ForEach([60, 90, 120], id: \.self) { mins in
                        Button("\(mins)m") {
                            selectedMinutesDraft = mins
                            store.configureMode(selectedModeDraft, minutes: mins)
                        }
                        .buttonStyle(.bordered)
                        .tint(selectedMinutesDraft == mins ? palette.activeBg : palette.textSecondary)
                    }
                }
            }

            HStack(spacing: 8) {
                if store.startTs == nil {
                    Button {
                        store.configureMode(selectedModeDraft, minutes: selectedMinutesDraft)
                        _ = store.start()
                        store.flush(force: true)
                        saveCurrentSessionToLibrary()
                        showTimerPopover = false
                        flashStatus("已开始计时（支持直接落笔写题）")
                    } label: {
                        Text("开始计时")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.activeBg)
                } else if !store.ended {
                    Button(role: .destructive) {
                        _ = store.end(reason: .manual)
                        store.flush(force: true)
                        saveCurrentSessionToLibrary()
                        try? store.persistence.clearSnapshot()
                        showTimerPopover = false
                        flashStatus("已交卷锁定，可前往「更多」导出 ZIP")
                    } label: {
                        Text("提前交卷")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    VStack(spacing: 8) {
                        Text("本场已交卷（只读锁定）")
                            .font(.system(size: 12))
                            .foregroundColor(palette.textSecondary)
                        Button {
                            showTimerPopover = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                showAIReviewSheet = true
                            }
                        } label: {
                            Text("立即 AI 复盘")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.activeBg)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(14)
        .frame(width: 290)
        .background(palette.surface)
    }

    private var morePopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("护眼主题（白天 / 米黄 / 黑夜）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 6) {
                    ForEach(AppAppearanceTheme.allCases) { item in
                        Button {
                            themeSettings.theme = item
                        } label: {
                            Text(item.label)
                                .font(.system(size: 12, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .foregroundColor(themeSettings.theme == item ? palette.activeFg : palette.textPrimary)
                                .background(themeSettings.theme == item ? palette.activeBg : palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("界面比例（极小 / 紧凑 / 标准）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 6) {
                    ForEach(UIScalePreset.allCases) { preset in
                        Button {
                            uiScalePreset = preset
                            preset.save()
                        } label: {
                            Text(preset.label)
                                .font(.system(size: 12, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .foregroundColor(uiScalePreset == preset ? palette.activeFg : palette.textPrimary)
                                .background(uiScalePreset == preset ? palette.activeBg : palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            HStack {
                Text("画布缩放")
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Button("-") {
                    requestedZoom = CanvasCoords.clampZoom(viewport.zoom - 0.2)
                    zoomAdjustTrigger += 1
                }
                .buttonStyle(.bordered)
                Button("\(Int((viewport.zoom * 100).rounded()))%") {
                    requestedZoom = 1.0
                    zoomAdjustTrigger += 1
                }
                .buttonStyle(.bordered)
                Button("+") {
                    requestedZoom = CanvasCoords.clampZoom(viewport.zoom + 0.2)
                    zoomAdjustTrigger += 1
                }
                .buttonStyle(.bordered)
            }

            Toggle("仅 Apple Pencil 写（笔指分离）", isOn: $pencilOnly)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .tint(palette.activeBg)

            Divider()

            VStack(spacing: 6) {
                Button {
                    showMorePopover = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        showAIReviewSheet = true
                    }
                } label: {
                    HStack {
                        Image(systemName: "sparkles")
                            .font(.system(size: 13))
                            .frame(width: 18)
                        Text("AI 复盘与设置")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11))
                    }
                    .foregroundColor(palette.activeFg)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 8)
                    .background(palette.activeBg)
                    .cornerRadius(AppTheme.innerRadius)
                }
                .buttonStyle(.plain)

                menuActionRow("可选答题卡 (1–135)", systemImage: "list.number") {
                    showMorePopover = false
                    showAnswerCardSheet = true
                }
                menuActionRow("导出完整 ZIP", systemImage: "archivebox") {
                    showMorePopover = false
                    exportCurrentZip()
                }
                menuActionRow("导出 events.jsonl", systemImage: "doc.plaintext") {
                    showMorePopover = false
                    exportCurrentJsonl()
                }
                menuActionRow("加载内置模拟卷", systemImage: "doc.text") {
                    showMorePopover = false
                    loadBuiltInMockPaper()
                }
                menuActionRow("清除恢复缓存", systemImage: "trash", isDestructive: true) {
                    try? store.persistence.clearSnapshot()
                    showMorePopover = false
                    flashStatus("已清除未完成场次恢复缓存")
                }
            }

            Divider()

            Text(String(format: "视口缩放 %.2fx · 事件 %d 条 · 激活笔迹 %d", viewport.zoom, store.events.count, store.state.activeStrokes.count))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundColor(palette.textSecondary)
        }
        .padding(14)
        .frame(width: 280)
        .background(palette.surface)
    }

    // MARK: - 小组件辅助
    private func topButton(
        icon: HugeIconKind,
        label: String,
        isActive: Bool,
        iconSize: CGFloat,
        fixedWidth: CGFloat,
        height: CGFloat,
        fontSize: CGFloat,
        scale: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5.0 * scale) {
                HugeIconView(icon, size: iconSize)
                Text(label)
                    .font(.system(size: fontSize, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(isActive ? palette.activeFg : palette.textPrimary)
            .frame(width: fixedWidth, height: height)
            .background(isActive ? palette.activeBg : Color.clear)
            .cornerRadius(AppTheme.innerRadius)
        }
        .buttonStyle(.plain)
    }

    private func dockButton(
        icon: HugeIconKind,
        label: String,
        isActive: Bool,
        tipColor: Color?,
        iconSize: CGFloat,
        width: CGFloat,
        height: CGFloat,
        fontSize: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 2) {
                    HugeIconView(icon, size: iconSize)
                    Text(label)
                        .font(.system(size: fontSize, weight: isActive ? .semibold : .medium))
                }
                .frame(minWidth: width, minHeight: height, maxHeight: height)

                if let tipColor {
                    Circle()
                        .fill(tipColor)
                        .frame(width: 5, height: 5)
                        .overlay(Circle().stroke(palette.surface.opacity(0.85), lineWidth: 1))
                        .padding(4)
                }
            }
            .foregroundColor(isActive ? palette.activeFg : palette.textPrimary)
            .background(isActive ? palette.activeBg : Color.clear)
            .cornerRadius(AppTheme.innerRadius)
        }
        .buttonStyle(.plain)
    }

    private func hairlineSep(scale: CGFloat) -> some View {
        Rectangle()
            .fill(palette.border)
            .frame(width: 1, height: 18.0 * scale)
            .padding(.horizontal, 3)
    }

    private func menuActionRow(
        _ title: String,
        systemImage: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: systemImage)
                    .font(.system(size: 13))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
            }
            .foregroundColor(isDestructive ? AppTheme.destructive : palette.textPrimary)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(palette.muted)
            .cornerRadius(AppTheme.innerRadius)
        }
        .buttonStyle(.plain)
    }

    private var timerForegroundColor: Color {
        if store.locked || store.ended { return AppTheme.destructive }
        if store.startTs != nil && !store.isWithinTimeLimit() { return AppTheme.overtimeText }
        return palette.textPrimary
    }

    private var timerBackgroundColor: Color {
        if store.locked || store.ended { return AppTheme.lockedBg }
        if store.startTs != nil && !store.isWithinTimeLimit() { return AppTheme.overtimeBg }
        return palette.muted
    }

    private var timerBorderColor: Color {
        if store.locked || store.ended { return AppTheme.lockedBorder }
        if store.startTs != nil && !store.isWithinTimeLimit() { return AppTheme.overtimeBorder }
        return palette.border
    }

    // MARK: - 业务与文件导入导出逻辑
    private func setupLifecycle() {
        clockTickTimer?.invalidate()
        clockTickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in
                tickClock()
            }
        }

        if let pending = SessionStore.hasPendingRecovery(persistence: store.persistence),
           store.events.isEmpty {
            pendingRecoverySnap = pending
            showRecoveryAlert = true
        } else {
            loadInitialPaperIfEmpty()
        }
    }

    private func tickClock() {
        _ = store.checkTimeLimit()
        if store.startTs == nil {
            timerDisplayText = store.mode == .practice ? "自由" : "模考"
            return
        }
        if store.ended {
            timerDisplayText = "已交卷"
            return
        }
        let displayMs: Int64
        if let rem = store.remainingMs() {
            displayMs = rem
        } else {
            displayMs = store.elapsedMs()
        }
        let totalSec = max(0, Int(displayMs / 1000))
        let mins = totalSec / 60
        let secs = totalSec % 60
        timerDisplayText = String(format: "%02d:%02d", mins, secs)

        // 30 秒节流增量落盘
        let flushRes = store.flush(force: false, intervalMs: 30_000)
        if flushRes.flushed > 0 {
            saveCurrentSessionToLibrary()
        }
    }

    private func loadInitialPaperIfEmpty() {
        if store.loadedPDF != nil { return }
        if let latest = library.papers.first {
            loadStoredPaper(latest, forceNewSession: false)
        } else {
            loadBuiltInMockPaper()
        }
    }

    private func loadBuiltInMockPaper() {
        let data = MockExamPDFGenerator.generateMockPaperData()
        guard let loaded = PDFStripRenderer.loadPaper(pdfData: data, title: "模拟行测样卷.pdf") else { return }
        _ = try? library.importPaper(pdfData: data, title: loaded.paperTitle, pageCount: loaded.slices.count)
        store.setPaper(
            paperHash: loaded.paperHash,
            paperTitle: loaded.paperTitle,
            layoutMap: loaded.layoutMap,
            questionIds: (1...5).map { String(format: "q%03d", $0) },
            loadedPDF: loaded
        )
        fitTrigger += 1
        flashStatus("已加载内置模拟行测样卷（3 页，可直接落笔开考）")
    }

    private func loadStoredPaper(_ record: PaperRecord, forceNewSession: Bool) {
        guard let pdfData = library.loadPaperData(paperHash: record.paperHash),
              let loaded = PDFStripRenderer.loadPaper(pdfData: pdfData, title: record.paperTitle, paperHash: record.paperHash) else {
            flashStatus("无法读取本地 PDF：\(record.paperTitle)")
            return
        }
        if forceNewSession && store.startTs != nil {
            saveCurrentSessionToLibrary()
            resetStoreForNewPaper(loaded: loaded)
        } else {
            store.setPaper(
                paperHash: loaded.paperHash,
                paperTitle: loaded.paperTitle,
                layoutMap: loaded.layoutMap,
                loadedPDF: loaded
            )
        }
        fitTrigger += 1
        flashStatus("已打开试卷：\(record.paperTitle)")
    }

    private func resetStoreForNewPaper(loaded: LoadedPDFPaper) {
        let limitMs: Int64? = selectedModeDraft == .practice ? nil : Int64(selectedMinutesDraft) * 60 * 1000
        store.startFreshPaperSession(
            mode: selectedModeDraft,
            timeLimitMs: limitMs,
            loaded: loaded
        )
    }

    private func resumeStoredSession(_ summary: SessionSummary) {
        guard let snap = library.loadSessionSnapshot(sessionId: summary.sessionId) else {
            flashStatus("场次记录读取失败")
            return
        }
        restoreFromSnapshot(snap)
        flashStatus("已载入场次：\(summary.sessionId)")
    }

    private func restoreFromSnapshot(_ snap: SessionSnapshot) {
        var loaded: LoadedPDFPaper?
        if let hash = snap.session.paperHash,
           let pdfData = library.loadPaperData(paperHash: hash) {
            loaded = PDFStripRenderer.loadPaper(
                pdfData: pdfData,
                title: snap.session.paperTitle ?? "已保存试卷.pdf",
                paperHash: hash
            )
        }
        saveCurrentSessionToLibrary()
        try? store.persistence.saveSnapshot(snap)
        store.applySnapshot(snap, loadedPDF: loaded)
        selectedModeDraft = store.mode
        fitTrigger += 1
    }

    private func saveCurrentSessionToLibrary() {
        guard store.startTs != nil else { return }
        try? library.saveSessionSnapshot(store.makeSnapshot())
    }

    private func handlePDFImportResult(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            flashStatus("无法读取所选 PDF 文件")
            return
        }
        let title = url.lastPathComponent
        guard let loaded = PDFStripRenderer.loadPaper(pdfData: data, title: title) else {
            flashStatus("PDF 解析失败，请确认文件未加密损坏")
            return
        }
        do {
            let res = try library.importPaper(pdfData: data, title: title, pageCount: loaded.slices.count)
            store.setPaper(
                paperHash: res.record.paperHash,
                paperTitle: res.record.paperTitle,
                layoutMap: loaded.layoutMap,
                loadedPDF: loaded
            )
            fitTrigger += 1
            flashStatus(res.deduplicated ? "已打开本地试卷库中的同一份试卷（SHA-256 去重）" : "导入成功：\(title)（\(loaded.slices.count) 页）")
        } catch {
            flashStatus("入库失败：\(error.localizedDescription)")
        }
    }

    private func handleBackupImportResult(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            flashStatus("备份文件读取失败")
            return
        }
        do {
            let counts = try library.importBackupData(data)
            flashStatus("已恢复备份：新增试卷 \(counts.papersImported) 份，场次 \(counts.sessionsImported) 场")
        } catch {
            flashStatus("备份恢复失败：\(error.localizedDescription)")
        }
    }

    private func exportCurrentZip() {
        do {
            let zipData = try store.exportZipData()
            exportDocument = BinaryExportDocument(data: zipData)
            exportFilename = "\(store.sessionId).zip"
            exportContentType = .zip
            showFileExporter = true
        } catch {
            flashStatus("ZIP 打包失败：\(error.localizedDescription)")
        }
    }

    private func exportCurrentJsonl() {
        do {
            let data = try store.exportEventsJsonlData()
            exportDocument = BinaryExportDocument(data: data)
            exportFilename = "\(store.sessionId).events.jsonl"
            exportContentType = .plainText
            showFileExporter = true
        } catch {
            flashStatus("JSONL 导出失败：\(error.localizedDescription)")
        }
    }

    private func exportZipFromSummary(_ summary: SessionSummary) {
        guard let snap = library.loadSessionSnapshot(sessionId: summary.sessionId) else { return }
        let tempStore = SessionStore.fromSnapshot(snap)
        if let zipData = try? tempStore.exportZipData() {
            showLibrarySheet = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                exportDocument = BinaryExportDocument(data: zipData)
                exportFilename = "\(summary.sessionId).zip"
                exportContentType = .zip
                showFileExporter = true
            }
        }
    }

    private func exportLibraryBackup() {
        do {
            let data = try library.exportBackupData()
            showLibrarySheet = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                exportDocument = BinaryExportDocument(data: data)
                exportFilename = "exampad_library_backup.json"
                exportContentType = .json
                showFileExporter = true
            }
        } catch {
            flashStatus("备份导出失败：\(error.localizedDescription)")
        }
    }

    private func flashStatus(_ text: String) {
        statusText = text
        withAnimation(.easeInOut(duration: 0.2)) {
            showStatusPill = true
        }
        statusHideTask?.cancel()
        statusHideTask = Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.28)) {
                    showStatusPill = false
                }
            }
        }
    }
}

// MARK: - 可选答题卡弹窗（默认关闭，支持 1–135 扩展与回退）
private struct OptionalAnswerCardSheet: View {
    @ObservedObject var store: SessionStore
    let palette: ThemePalette
    let onSelectQuestion: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Text("当前：\(store.activeQuestionId.uppercased())")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Spacer()
                    ForEach(AnswerOption.allCases, id: \.self) { opt in
                        let selected = store.state.answers[store.activeQuestionId] == opt
                        Button(opt.rawValue) {
                            _ = store.selectAnswer(opt)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundColor(selected ? palette.activeFg : palette.textPrimary)
                        .background(selected ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                }
                .padding(.horizontal)

                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                        ForEach(store.questionIds, id: \.self) { qid in
                            let isCur = store.activeQuestionId == qid
                            let ans = store.state.answers[qid]
                            Button {
                                onSelectQuestion(qid)
                            } label: {
                                VStack(spacing: 2) {
                                    Text(qid.replacingOccurrences(of: "q", with: ""))
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                    Text(ans?.rawValue ?? "—")
                                        .font(.system(size: 10))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .foregroundColor(isCur ? palette.activeFg : palette.textPrimary)
                                .background(isCur ? palette.activeBg : (ans != nil ? palette.muted : palette.surface))
                                .cornerRadius(AppTheme.innerRadius)
                                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                HStack {
                    Button("扩展至 135 题") {
                        store.ensureQuestionCount(atLeast: 135)
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("长按回退当前题记录") {
                        _ = store.switchToQuestion(store.activeQuestionId, isRollback: true)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
            }
            .navigationTitle("可选答题卡与题号导航")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 本地试卷库与历史场次弹窗
private struct PaperLibrarySheet: View {
    @ObservedObject var library: PaperLibrary
    let currentSessionId: String
    let onLoadPaper: (PaperRecord) -> Void
    let onResumeSession: (SessionSummary) -> Void
    let onExportSessionZip: (SessionSummary) -> Void
    let onExportBackup: () -> Void
    let onImportBackup: () -> Void

    @State private var confirmDeletePaper: PaperRecord?
    @State private var confirmDeleteSession: SessionSummary?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("本地试卷库（SHA-256 指纹去重）") {
                    if library.papers.isEmpty {
                        Text("暂无已保存 PDF 试卷")
                            .foregroundColor(AppTheme.textSecondary)
                    } else {
                        ForEach(library.papers) { paper in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(paper.paperTitle)
                                        .font(.system(size: 14, weight: .semibold))
                                    Text("\(paper.pageCount) 页 · \(ByteCountFormatter.string(fromByteCount: Int64(paper.byteLength), countStyle: .file))")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(AppTheme.textSecondary)
                                }
                                Spacer()
                                Button("开卷") { onLoadPaper(paper) }
                                    .buttonStyle(.bordered)
                                Button(role: .destructive) {
                                    confirmDeletePaper = paper
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                Section("历史做题场次") {
                    if library.sessions.isEmpty {
                        Text("暂无历史场次记录")
                            .foregroundColor(AppTheme.textSecondary)
                    } else {
                        ForEach(library.sessions) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.paperTitle ?? item.sessionId)
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text("\(item.mode.label) · \(item.status) · \(item.eventCount) 事件")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(AppTheme.textSecondary)
                                }
                                Spacer()
                                if item.sessionId != currentSessionId {
                                    Button("续做") { onResumeSession(item) }
                                        .buttonStyle(.bordered)
                                }
                                Button("ZIP") { onExportSessionZip(item) }
                                    .buttonStyle(.bordered)
                                Button(role: .destructive) {
                                    confirmDeleteSession = item
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                Section("本机离线备份与迁移") {
                    Button("导出完整备份 (.json)", action: onExportBackup)
                    Button("从备份文件恢复 (.json)", action: onImportBackup)
                }
            }
            .navigationTitle("本地试卷库与场次")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .alert("确认删除试卷？", isPresented: .constant(confirmDeletePaper != nil)) {
                Button("取消", role: .cancel) { confirmDeletePaper = nil }
                Button("删除", role: .destructive) {
                    if let p = confirmDeletePaper {
                        try? library.deletePaper(paperHash: p.paperHash)
                    }
                    confirmDeletePaper = nil
                }
            } message: {
                Text(confirmDeletePaper?.paperTitle ?? "")
            }
            .alert("确认删除场次记录？", isPresented: .constant(confirmDeleteSession != nil)) {
                Button("取消", role: .cancel) { confirmDeleteSession = nil }
                Button("删除", role: .destructive) {
                    if let s = confirmDeleteSession {
                        try? library.deleteSession(sessionId: s.sessionId)
                    }
                    confirmDeleteSession = nil
                }
            } message: {
                Text(confirmDeleteSession?.sessionId ?? "")
            }
        }
    }
}
