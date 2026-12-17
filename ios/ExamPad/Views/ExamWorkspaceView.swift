import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PDFKit

/// 三段式工作区（顶栏 40pt*scale + 中间可分屏画布舞台 + 底部高热区笔具条，任何状态下 0pt 位移）
public struct ExamWorkspaceView: View {
    static let hapticGenerator = UIImpactFeedbackGenerator(style: .light)

    @ObservedObject public var store: SessionStore
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var themeSettings: ThemeSettings
    @ObservedObject public var memoryStore: LearningMemoryStore
    @ObservedObject public var reportStore: AIReportStore
    @ObservedObject public var answerKeyStore: AnswerKeyStore
    @ObservedObject public var spacedReviewStore: SpacedReviewStore
    @ObservedObject public var typeMasteryStore: TypeMasteryStore
    @Binding public var practiceMetadata: ActivePracticeSessionMetadata
    public var launchBanner: String? = nil
    public var initialQuestionId: String? = nil
    public var openChatOnLaunch: Bool = false
    public var initialShowModeLaunchSheet: Bool = false
    public var onConsumeLaunchOptions: (() -> Void)? = nil
    public var onExitWorkspace: (() -> Void)?

    @State var uiScalePreset: UIScalePreset = UIScalePreset.loadSaved()
    @State var seamlessMerge: Bool = SeamlessMergeSettings.isEnabled()
    @State var activeTool: WorkspaceTool = .fine
    @State var lastDrawingToolBeforeEraser: WorkspaceTool = .fine
    @State var boldColorHex: String = CanvasConstants.boldPaletteHex[0]
    @State var pencilOnly: Bool = PencilOnlySettings.isEnabled()
    @State var nibStyle: PenNibStyle = PenNibStyle.loadSaved()
    @State var showNibStylePicker: Bool = false
    @State var viewport: CanvasViewport = CanvasViewport()
    @State var fitTrigger: Int = 0
    @State var zoomAdjustTrigger: Int = 0
    @State var requestedZoom: Double = 1.0

    @State var showSplitPane: Bool = false
    @State var splitRatio: CGFloat = 0.42
    @State var floatCards: [PinnedFloatCard] = []

    @State var showAIReviewOverlay: Bool = false
    @State var activeChatThreadId: String? = nil
    @State var isSendingInlineChat: Bool = false
    @State var inlineChatError: String? = nil
    @State var inlineChatToast: String? = nil
    @State var focusCanvasRect: CGRect? = nil
    @State var focusTrigger: Int = 0
    @State var aiReviewConfig: AIReviewConfig = AIReviewConfig.loadSaved()

    @State var showTimerPopover: Bool = false
    @State var showMorePopover: Bool = false
    @State var showLibrarySheet: Bool = false
    @State var showAnswerCardSheet: Bool = false
    @State var showAIReviewSheet: Bool = false
    @State var showGradingSheet: Bool = false
    @State var showModeLaunchSheet: Bool = false
    @State var showStoryboardPreviewSheet: Bool = false
    @State var showBoundAnswerSheet: Bool = false
    @State var boundAnswerTitle: String = ""
    @State var boundAnswerQNum: Int = 1
    @State var boundAnswerExcerpt: BookChapterParser.AnswerExcerptResult? = nil
    @State var showPdfImporter: Bool = false
    @State var showBackupImporter: Bool = false

    @State var showFileExporter: Bool = false
    @State var exportDocument: BinaryExportDocument = BinaryExportDocument()
    @State var exportFilename: String = "export.zip"
    @State var exportContentType: UTType = .zip

    @State var pendingRecoverySnap: SessionSnapshot?
    @State var showRecoveryAlert: Bool = false

    @State var statusText: String = "已就绪：可先拖看试卷，落笔即自动开考"
    @State var showStatusPill: Bool = true
    @State var statusHideTask: Task<Void, Never>?

    @State var clockTickTimer: Timer?
    @State var timerDisplayText: String = "模考"
    @State var selectedModeDraft: ExamMode = .strictExam
    @State var selectedMinutesDraft: Int = 120
    @State var selectedVoiceQuestionNumber: Int? = nil
    @State var lastStageSize: CGSize = CGSize(width: 780, height: 820)

    // v1.7 画布内原位语音复盘与同题型复测状态
    @StateObject var inlineVoiceRecognizer = VoiceSpeechRecognizer()
    @State var isInlineVoiceComposerOpen: Bool = false
    @State var inlineVoiceDraft: String = ""
    @State var inlineVoiceCard: InlineVoiceCardModel? = nil
    @State var isSendingInlineVoice: Bool = false
    @State var inlineVoiceError: String? = nil
    @State var isLoadingTypeRetest: Bool = false

    public init(
        store: SessionStore,
        library: PaperLibrary,
        themeSettings: ThemeSettings,
        memoryStore: LearningMemoryStore,
        reportStore: AIReportStore,
        answerKeyStore: AnswerKeyStore? = nil,
        spacedReviewStore: SpacedReviewStore? = nil,
        typeMasteryStore: TypeMasteryStore? = nil,
        practiceMetadata: Binding<ActivePracticeSessionMetadata>? = nil,
        launchBanner: String? = nil,
        initialQuestionId: String? = nil,
        openChatOnLaunch: Bool = false,
        initialShowModeLaunchSheet: Bool = false,
        onConsumeLaunchOptions: (() -> Void)? = nil,
        onExitWorkspace: (() -> Void)? = nil
    ) {
        self.store = store
        self.library = library
        self.themeSettings = themeSettings
        self.memoryStore = memoryStore
        self.reportStore = reportStore
        self.answerKeyStore = answerKeyStore ?? AnswerKeyStore()
        self.spacedReviewStore = spacedReviewStore ?? SpacedReviewStore()
        self.typeMasteryStore = typeMasteryStore ?? TypeMasteryStore.shared
        self._practiceMetadata = practiceMetadata ?? .constant(ActivePracticeSessionMetadata())
        self.launchBanner = launchBanner
        self.initialQuestionId = initialQuestionId
        self.openChatOnLaunch = openChatOnLaunch
        self.initialShowModeLaunchSheet = initialShowModeLaunchSheet
        self.onConsumeLaunchOptions = onConsumeLaunchOptions
        self.onExitWorkspace = onExitWorkspace
    }

    var palette: ThemePalette {
        themeSettings.palette
    }

    var isAnySheetPresented: Bool {
        showGradingSheet || showAIReviewSheet || showLibrarySheet || showAnswerCardSheet || showModeLaunchSheet || showStoryboardPreviewSheet || showBoundAnswerSheet
    }

    public var body: some View {
        let scale = uiScalePreset.factor
        ZStack {
            VStack(spacing: 0) {
                topCommandBar(scale: scale)

                GeometryReader { geo in
                    let isLandscape = geo.size.width >= geo.size.height
                    let activeThread = activeChatThreadId.flatMap { id in
                        memoryStore.threads.first(where: { $0.id == id })
                    }
                    let drawerW: CGFloat = (activeThread != nil && isLandscape) ? max(360, (geo.size.width * 0.45).rounded()) : 0
                    let drawerH: CGFloat = (activeThread != nil && !isLandscape) ? min(440, max(280, (geo.size.height * 0.46).rounded())) : 0
                    let stageSize = CGSize(
                        width: isLandscape ? max(280, geo.size.width - (activeThread != nil ? drawerW + 1 : 0)) : geo.size.width,
                        height: isLandscape ? geo.size.height : max(240, geo.size.height - (activeThread != nil ? drawerH + 1 : 0))
                    )

                    Group {
                        if isLandscape {
                            HStack(spacing: 0) {
                                canvasOrSplitStage(stageSize: stageSize, isLandscape: true)
                                    .frame(width: stageSize.width, height: stageSize.height)

                                if let activeThread {
                                    Rectangle()
                                        .fill(palette.border)
                                        .frame(width: 1)

                                    inlineChatDrawer(activeThread: activeThread, stageSize: stageSize)
                                        .frame(width: drawerW, height: geo.size.height)
                                        .transition(.move(edge: .trailing))
                                }
                            }
                        } else {
                            VStack(spacing: 0) {
                                canvasOrSplitStage(stageSize: stageSize, isLandscape: false)
                                    .frame(width: stageSize.width, height: stageSize.height)

                                if let activeThread {
                                    Rectangle()
                                        .fill(palette.border)
                                        .frame(height: 1)

                                    inlineChatDrawer(activeThread: activeThread, stageSize: stageSize)
                                        .frame(width: geo.size.width, height: drawerH)
                                        .transition(.move(edge: .bottom))
                                }
                            }
                        }
                    }
                    .animation(.spring(response: 0.32, dampingFraction: 0.86), value: activeChatThreadId)
                    .onAppear {
                        lastStageSize = stageSize
                    }
                    .onChange(of: stageSize) { _, nextSize in
                        lastStageSize = nextSize
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                penDockBar(scale: scale)
            }

            if showModeLaunchSheet {
                ExamModeLaunchSheet(
                    paperTitle: store.paperTitle ?? store.loadedPDF?.paperTitle ?? "新导入试卷.pdf",
                    pageCount: store.loadedPDF?.slices.count ?? 1,
                    palette: palette,
                    selectedMode: $selectedModeDraft,
                    selectedMinutes: $selectedMinutesDraft,
                    onConfirmStart: { chosenMode, chosenMinutes in
                        selectedModeDraft = chosenMode
                        selectedMinutesDraft = chosenMinutes
                        store.configureMode(chosenMode, minutes: chosenMinutes)
                        if store.startTs == nil {
                            _ = store.start()
                            store.flush(force: true)
                            saveCurrentSessionToLibrary()
                        }
                        showModeLaunchSheet = false
                        tickClock()
                        flashStatus("已开启「\(chosenMode.label)」模式，退出返回将自动暂停计时")
                    },
                    onCancel: {
                        showModeLaunchSheet = false
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(50)
            }
        }
        .background(palette.canvasBg.ignoresSafeArea())
        .onAppear {
            Self.hapticGenerator.prepare()
            setupLifecycle()
        }
        .onChange(of: pencilOnly) { _, newValue in
            PencilOnlySettings.setEnabled(newValue)
        }
        .onChange(of: store.events.count) { _, _ in
            if store.events.last?.type == .strokeAdd, showStatusPill, statusText.contains("已就绪") {
                withAnimation(.easeOut(duration: 0.15)) {
                    showStatusPill = false
                }
            }
        }
        .onDisappear {
            clockTickTimer?.invalidate()
            inlineVoiceRecognizer.stopListening()
            if store.startTs != nil && !store.ended {
                store.pauseTimer()
                store.flush(force: true)
                saveCurrentSessionToLibrary()
            }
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
            allowedContentTypes: [.zip, .json],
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
        .sheet(isPresented: $showAIReviewSheet, onDismiss: {
            aiReviewConfig = AIReviewConfig.loadSaved()
        }) {
            AIReviewSheetView(
                store: store,
                reportStore: reportStore,
                memoryStore: memoryStore,
                themeSettings: themeSettings
            )
        }
        .sheet(isPresented: $showStoryboardPreviewSheet) {
            let preview = buildStoryboardPreviewData()
            AnnotatedStoryboardPreviewSheet(
                paperTitle: store.paperTitle ?? "模拟试卷",
                annotatedPages: preview.pages,
                storyboard: preview.storyboard,
                palette: palette,
                onExportZip: {
                    showStoryboardPreviewSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        exportCurrentZip()
                    }
                },
                onDismiss: {
                    showStoryboardPreviewSheet = false
                }
            )
        }
        .sheet(isPresented: $showBoundAnswerSheet) {
            if let excerpt = boundAnswerExcerpt {
                let ansData = (store.paperHash ?? store.loadedPDF?.paperHash)
                    .flatMap { library.loadAnswerPDFData(forPaperHash: $0) }
                AnswerPDFViewerSheet(
                    bookTitle: store.paperTitle ?? "当前书本",
                    answerTitle: boundAnswerTitle,
                    questionNumber: boundAnswerQNum,
                    excerpt: excerpt,
                    answerPDFData: ansData,
                    palette: palette,
                    onSendPageToAI: { pageIndex, pageImage, pageText in
                        sendAnswerPageToInlineAI(
                            pageIndex: pageIndex,
                            pageImage: pageImage,
                            pageText: pageText
                        )
                    }
                )
            }
        }
        .sheet(isPresented: $showGradingSheet) {
            GradingSheetView(
                store: store,
                library: library,
                memoryStore: memoryStore,
                answerKeyStore: answerKeyStore,
                spacedReviewStore: spacedReviewStore,
                typeMasteryStore: typeMasteryStore,
                practiceMetadata: $practiceMetadata,
                palette: palette,
                onStartVoiceReview: { item in
                    startVoiceReviewFromGrading(item)
                },
                onLaunchTypeRetest: { module, qType in
                    launchTypeRetestIntoMainCanvas(module: module, questionType: qType)
                },
                onAfterEnqueue: {
                    HubSyncService.shared.triggerAutoSyncIfEnabled(
                        library: library,
                        memoryStore: memoryStore,
                        latestQuestionId: store.activeQuestionId,
                        dueReviewCount: spacedReviewStore.dueItems().count,
                        typeMasteryStore: typeMasteryStore
                    )
                }
            )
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
                if let onExitWorkspace {
                    Button {
                        Self.hapticGenerator.impactOccurred()
                        if store.startTs != nil && !store.ended {
                            store.pauseTimer()
                        }
                        store.flush(force: true)
                        saveCurrentSessionToLibrary()
                        library.reload()
                        onExitWorkspace()
                    } label: {
                        HStack(spacing: 4.0 * scale) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: max(11.5, 12.0 * scale), weight: .semibold))
                            Text("返回")
                                .font(.system(size: max(12.0, fontSize), weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(palette.textPrimary)
                        .frame(width: max(66.0, 72.0 * scale), height: max(30.0, btnHeight))
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                .stroke(palette.border, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(InstantDockButtonStyle())
                    .accessibilityLabel("返回")
                } else {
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .foregroundColor(timerForegroundColor)
                        .frame(width: 74.0 * scale, height: btnHeight)
                        .background(timerBackgroundColor)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                .stroke(timerBorderColor, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("workspace_timer_btn")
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

    @ViewBuilder
    private func inlineChatDrawer(activeThread: QuestionChatThread, stageSize: CGSize) -> some View {
        let anchors = store.loadedPDF?.questionAnchors ?? []
        InlineAIChatDrawerView(
            thread: activeThread,
            paperThreads: memoryStore.threadsForPaper(paperHash: store.paperHash),
            questionAnchors: anchors,
            selectedQuestionNumber: selectedVoiceQuestionNumber,
            config: aiReviewConfig,
            palette: palette,
            memoryEntryCount: memoryStore.ledger.count,
            isSending: isSendingInlineChat,
            errorText: inlineChatError,
            toastText: inlineChatToast,
            onSelectThread: { chosen in
                focusThread(chosen)
            },
            onSelectQuestionAnchor: { anchor in
                selectQuestionAnchorInDrawer(anchor)
            },
            onSendMessage: { msg in
                sendInlineChatMessage(msg, thread: activeThread, stageSize: stageSize)
            },
            onThinkingPathAnalysis: { userPath in
                sendThinkingPathAnalysis(userPath: userPath, thread: activeThread, stageSize: stageSize)
            },
            onSaveToMemory: {
                saveThreadToMemory(activeThread)
            },
            onSharePromptPack: {
                shareThreadForOfficialApp(activeThread)
            },
            onPasteReply: { replyText in
                importReplyIntoThread(replyText, thread: activeThread)
            },
            onOpenSettings: {
                showAIReviewSheet = true
            },
            onClose: {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    activeChatThreadId = nil
                }
            },
            hasBoundAnswerPDF: currentPaperHasBoundAnswerPDF,
            onViewAnswerPDF: {
                openBoundAnswerViewer()
            },
            onSaveMethodToLiveDoc: { replyText in
                depositMotherFormula(replyContent: replyText, thread: activeThread)
            },
            onShareReviewPDFToAIApp: {
                shareAnnotatedReviewPDFForAIApp()
            }
        )
    }

    // MARK: - 中间画布与分屏舞台
    @ViewBuilder
    private func canvasOrSplitStage(stageSize: CGSize, isLandscape: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            if showSplitPane {
                splitLayout(stageSize: stageSize, isLandscape: isLandscape)
            } else {
                mainCanvasStage(stageSize: stageSize)
            }
        }
    }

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
        let paperThreads = memoryStore.threadsForPaper(paperHash: store.paperHash)
        let pinItems: [CanvasAnnotationPinItem] = paperThreads.map { thr in
            CanvasAnnotationPinItem(
                id: thr.id,
                label: thr.questionLabel,
                badgeDetail: "\(thr.messages.count)",
                canvasRect: thr.canvasRect.cgRect,
                isSelected: thr.id == activeChatThreadId
            )
        }
        let pauseItems = computePauseCapsulesForOverlay()

        return ZStack(alignment: .topLeading) {
            InfiniteExamCanvasView(
                store: store,
                activeTool: activeTool,
                boldColorHex: boldColorHex,
                pencilOnly: pencilOnly,
                appearanceTheme: themeSettings.theme,
                nibStyle: nibStyle,
                viewport: $viewport,
                fitTrigger: fitTrigger,
                zoomAdjustTrigger: zoomAdjustTrigger,
                requestedZoom: requestedZoom,
                annotationPins: pinItems,
                pauseCapsules: pauseItems,
                showAIReviewOverlay: showAIReviewOverlay,
                focusCanvasRect: focusCanvasRect,
                focusTrigger: focusTrigger,
                targetStageWidth: stageSize.width,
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
                onSelectAIAnnotateRect: { canvasRect in
                    handleAIAnnotateSelection(canvasRect: canvasRect)
                },
                onTapAnnotationPin: { threadId in
                    if let thr = memoryStore.threads.first(where: { $0.id == threadId }) {
                        focusThread(thr)
                    }
                },
                onStatusMessage: { msg in
                    flashStatus(msg)
                },
                onTogglePencilEraser: {
                    let res = InfiniteExamCanvasView.toggledToolForPencilDoubleTap(
                        currentTool: activeTool,
                        lastDrawingTool: lastDrawingToolBeforeEraser
                    )
                    lastDrawingToolBeforeEraser = res.rememberedDrawingTool
                    if res.nextTool != activeTool {
                        activeTool = res.nextTool
                        showNibStylePicker = false
                        Self.hapticGenerator.impactOccurred()
                        let name = res.nextTool == .eraser ? "擦除" : (res.nextTool == .bold ? "粗笔" : (res.nextTool == .highlighter ? "荧光笔" : "细笔"))
                        flashStatus("Apple Pencil 双击切换：\(name)", durationSeconds: 1.4)
                    }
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
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                        .shadow(color: Color.black.opacity(0.14), radius: 5, x: 0, y: 2)
                    Spacer()
                }
                .padding(.top, 10)
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if store.ended && activeChatThreadId == nil && !isAnySheetPresented {
                InlineCanvasVoiceOverlay(
                    speechRecognizer: inlineVoiceRecognizer,
                    palette: palette,
                    stageSize: stageSize,
                    isComposerOpen: $isInlineVoiceComposerOpen,
                    draftTranscript: $inlineVoiceDraft,
                    card: $inlineVoiceCard,
                    isSending: isSendingInlineVoice,
                    isLoadingRetest: isLoadingTypeRetest,
                    errorText: inlineVoiceError,
                    onTapStartVoice: { startOrToggleInlineVoice() },
                    onSendDiagnosis: { sendInlineVoiceDiagnosis() },
                    onContinueFollowUp: { continueInlineVoiceFollowUp() },
                    onExpandDrawer: { expandInlineVoiceCardIntoDrawer() },
                    onLaunchTypeRetest: { mod, qType in launchTypeRetestIntoMainCanvas(module: mod, questionType: qType) }
                )
            }

            if showNibStylePicker && !isAnySheetPresented {
                Color.black.opacity(0.001)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showNibStylePicker = false
                        }
                    }

                nibStyleQuickPickerBar
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - 底部固定笔具条（已彻底移除「拖动」按钮，HIG 大热区 + 18pt 大色点 + 触感反馈）
    private func penDockBar(scale: CGFloat) -> some View {
        let iconSize = max(20.0, AppTheme.dockIconSize(scale: scale))
        let btnW = max(54.0, 58.0 * scale)
        let btnH = max(44.0, 48.0 * scale)
        let fontSize = max(10.5, 11.0 * scale)

        return HStack(spacing: 0) {
            Spacer(minLength: 4)
            HStack(spacing: 6.0 * scale) {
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
                    Self.hapticGenerator.impactOccurred()
                    if activeTool == .fine {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            showNibStylePicker.toggle()
                        }
                    } else {
                        activeTool = .fine
                        showNibStylePicker = false
                    }
                }
                .accessibilityIdentifier("dock_fine_pen_btn")

                HStack(spacing: 6) {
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
                        Self.hapticGenerator.impactOccurred()
                        if activeTool == .bold {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                showNibStylePicker.toggle()
                            }
                        } else {
                            activeTool = .bold
                            showNibStylePicker = false
                        }
                    }
                    .accessibilityIdentifier("dock_bold_pen_btn")

                    HStack(spacing: 2) {
                        ForEach(Array(CanvasConstants.boldPaletteHex.enumerated()), id: \.offset) { idx, canonicalHex in
                            let displayHex = palette.boldPaletteHex[idx]
                            let isSelectedColor = (boldColorHex == canonicalHex)
                            Button {
                                boldColorHex = canonicalHex
                                activeTool = .bold
                                showNibStylePicker = false
                                Self.hapticGenerator.impactOccurred()
                            } label: {
                                Circle()
                                    .fill(Color(hex: displayHex))
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().stroke(palette.surface, lineWidth: 1.5))
                                    .overlay(
                                        Circle().stroke(
                                            isSelectedColor ? palette.activeBg : palette.border,
                                            lineWidth: isSelectedColor ? 2.0 : 1.0
                                        )
                                    )
                                    .frame(width: 34, height: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(InstantDockButtonStyle())
                            .accessibilityLabel(idx == 0 ? "粗笔蓝色" : (idx == 1 ? "粗笔红色" : "粗笔主墨色"))
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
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
                    showNibStylePicker = false
                    Self.hapticGenerator.impactOccurred()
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
                    showNibStylePicker = false
                    Self.hapticGenerator.impactOccurred()
                }

                Rectangle()
                    .fill(palette.border)
                    .frame(width: 1, height: 28.0 * scale)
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
                    showNibStylePicker = false
                    Self.hapticGenerator.impactOccurred()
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
        .opacity(isAnySheetPresented ? 0.0 : 1.0)
        .allowsHitTesting(!isAnySheetPresented)
        .frame(height: AppTheme.bottomBarHeight(scale: scale))
        .padding(.bottom, 2)
        .background(palette.surface.ignoresSafeArea(edges: .bottom))
        .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .top)
    }

    // Popovers, lifecycle helpers -> ExamWorkspaceView+Popovers.swift
    // Split AI, formula review, nib picker -> ExamWorkspaceView+SplitAI.swift
    // Inline voice & type retest -> ExamWorkspaceView+V17.swift
}
