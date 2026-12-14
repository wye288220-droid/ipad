import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PDFKit

/// 三段式工作区（顶栏 40pt*scale + 中间可分屏画布舞台 + 底部高热区笔具条，任何状态下 0pt 位移）
public struct ExamWorkspaceView: View {
    private static let hapticGenerator = UIImpactFeedbackGenerator(style: .light)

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
    public var onConsumeLaunchOptions: (() -> Void)? = nil
    public var onExitWorkspace: (() -> Void)?

    @State private var uiScalePreset: UIScalePreset = UIScalePreset.loadSaved()
    @State private var seamlessMerge: Bool = SeamlessMergeSettings.isEnabled()
    @State private var activeTool: WorkspaceTool = .fine
    @State private var boldColorHex: String = CanvasConstants.boldPaletteHex[0]
    @State private var pencilOnly: Bool = PencilOnlySettings.isEnabled()
    @State private var nibStyle: PenNibStyle = PenNibStyle.loadSaved()
    @State private var showNibStylePicker: Bool = false
    @State private var viewport: CanvasViewport = CanvasViewport()
    @State var fitTrigger: Int = 0
    @State private var zoomAdjustTrigger: Int = 0
    @State private var requestedZoom: Double = 1.0

    @State private var showSplitPane: Bool = false
    @State private var splitRatio: CGFloat = 0.42
    @State private var floatCards: [PinnedFloatCard] = []

    @State private var showAIReviewOverlay: Bool = false
    @State var activeChatThreadId: String? = nil
    @State private var isSendingInlineChat: Bool = false
    @State private var inlineChatError: String? = nil
    @State private var inlineChatToast: String? = nil
    @State private var focusCanvasRect: CGRect? = nil
    @State private var focusTrigger: Int = 0
    @State var aiReviewConfig: AIReviewConfig = AIReviewConfig.loadSaved()

    @State private var showTimerPopover: Bool = false
    @State private var showMorePopover: Bool = false
    @State private var showLibrarySheet: Bool = false
    @State private var showAnswerCardSheet: Bool = false
    @State private var showAIReviewSheet: Bool = false
    @State private var showGradingSheet: Bool = false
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
        self.onConsumeLaunchOptions = onConsumeLaunchOptions
        self.onExitWorkspace = onExitWorkspace
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    private var isAnySheetPresented: Bool {
        showGradingSheet || showAIReviewSheet || showLibrarySheet || showAnswerCardSheet
    }

    public var body: some View {
        let scale = uiScalePreset.factor
        VStack(spacing: 0) {
            topCommandBar(scale: scale)

            GeometryReader { geo in
                let isLandscape = geo.size.width >= geo.size.height
                let activeThread = activeChatThreadId.flatMap { id in
                    memoryStore.threads.first(where: { $0.id == id })
                }
                let drawerW: CGFloat = (activeThread != nil && isLandscape) ? min(460, max(350, (geo.size.width * 0.42).rounded())) : 0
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

                                inlineChatDrawer(activeThread: activeThread)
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

                                inlineChatDrawer(activeThread: activeThread)
                                    .frame(width: geo.size.width, height: drawerH)
                                    .transition(.move(edge: .bottom))
                            }
                        }
                    }
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.86), value: activeChatThreadId)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            penDockBar(scale: scale)
        }
        .background(palette.canvasBg.ignoresSafeArea())
        .onAppear {
            Self.hapticGenerator.prepare()
            setupLifecycle()
        }
        .onChange(of: pencilOnly) { _, newValue in
            PencilOnlySettings.setEnabled(newValue)
        }
        .onDisappear {
            clockTickTimer?.invalidate()
            inlineVoiceRecognizer.stopListening()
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

    @ViewBuilder
    private func inlineChatDrawer(activeThread: QuestionChatThread) -> some View {
        InlineAIChatDrawerView(
            thread: activeThread,
            paperThreads: memoryStore.threadsForPaper(paperHash: store.paperHash),
            config: aiReviewConfig,
            palette: palette,
            memoryEntryCount: memoryStore.ledger.count,
            isSending: isSendingInlineChat,
            errorText: inlineChatError,
            toastText: inlineChatToast,
            onSelectThread: { chosen in
                focusThread(chosen)
            },
            onSendMessage: { msg in
                sendInlineChatMessage(msg, thread: activeThread)
            },
            onThinkingPathAnalysis: { userPath in
                sendThinkingPathAnalysis(userPath: userPath, thread: activeThread)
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

            if activeChatThreadId == nil && !isAnySheetPresented {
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
                        flashStatus("已交卷锁定，可查看判分或导出 ZIP")
                        HubSyncService.shared.triggerAutoSyncIfEnabled(
                            library: library,
                            memoryStore: memoryStore,
                            latestQuestionId: store.activeQuestionId,
                            dueReviewCount: spacedReviewStore.dueItems().count
                        )
                        if answerKeyStore.record(for: store.paperHash) != nil {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                showGradingSheet = true
                            }
                        }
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
                                showGradingSheet = true
                            }
                        } label: {
                            Text("答案与自动判分")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.activeBg)
                        Button {
                            showTimerPopover = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                showAIReviewSheet = true
                            }
                        } label: {
                            Text("立即 AI 复盘")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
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
                    Text("笔锋手感（无笔锋 / 轻笔锋 / 钢笔锋）")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(palette.textSecondary)
                    HStack(spacing: 6) {
                        ForEach(PenNibStyle.allCases) { style in
                            Button {
                                nibStyle = style
                                style.save()
                                flashStatus("已切换笔锋：\(style.label)")
                            } label: {
                                Text(style.label)
                                    .font(.system(size: 12, weight: nibStyle == style ? .semibold : .medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .foregroundColor(nibStyle == style ? palette.activeFg : palette.textPrimary)
                                    .background(nibStyle == style ? palette.activeBg : palette.muted)
                                    .cornerRadius(AppTheme.innerRadius)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("more_nib_\(style.rawValue)")
                        }
                    }
                    Text(nibStyle.shortSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundColor(palette.textSecondary)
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

                Toggle("无缝融合成一整张纸", isOn: $seamlessMerge)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                    .tint(palette.activeBg)
                    .onChange(of: seamlessMerge) { _, newValue in
                        SeamlessMergeSettings.setEnabled(newValue)
                        reloadCurrentPaperSeamless(newValue)
                    }

                Divider()

                VStack(spacing: 6) {
                    Button {
                        showMorePopover = false
                        activeTool = .aiAnnotate
                        flashStatus("请在 PDF 上拖拽框选题目发起原位 AI 复盘")
                    } label: {
                        HStack {
                            Image(systemName: "text.bubble")
                                .font(.system(size: 13))
                                .frame(width: 18)
                            Text("在 PDF 上框选提问 / 批改")
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "viewfinder")
                                .font(.system(size: 11))
                        }
                        .foregroundColor(palette.activeFg)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)

                    menuActionRow("打开原位语音对话", systemImage: "mic.fill") {
                        showMorePopover = false
                        let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
                        if let existing = memoryStore.threadsForPaper(paperHash: pHash).first {
                            focusThread(existing)
                        } else {
                            let s0 = store.loadedPDF?.slices.first
                            let baseTop = (s0?.canvasCGRect.minY ?? 40.0) - (s0?.trimTop ?? 14.0)
                            handleAIAnnotateSelection(canvasRect: CGRect(x: 616, y: baseTop + 487, width: 762, height: 200))
                        }
                    }

                    Toggle("画布复盘叠加层", isOn: $showAIReviewOverlay)
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.textPrimary)
                        .tint(palette.activeBg)
                        .padding(.vertical, 2)

                    menuActionRow("AI 复盘工作台与设置", systemImage: "sparkles") {
                        showMorePopover = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            showAIReviewSheet = true
                        }
                    }

                    menuActionRow("答案与自动判分", systemImage: "checkmark.seal") {
                        showMorePopover = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            showGradingSheet = true
                        }
                    }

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
        }
        .frame(width: 290)
        .frame(maxHeight: 540)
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
        let minW = max(54.0, width)
        let minH = max(44.0, height)
        return Button(action: action) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 2) {
                    HugeIconView(icon, size: iconSize)
                    Text(label)
                        .font(.system(size: fontSize, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                }
                .frame(minWidth: minW, minHeight: minH, maxHeight: minH)

                if let tipColor {
                    Circle()
                        .fill(tipColor)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(palette.surface.opacity(0.85), lineWidth: 1))
                        .padding(4)
                }
            }
            .foregroundColor(isActive ? palette.activeFg : palette.textPrimary)
            .background(isActive ? palette.activeBg : Color.clear)
            .cornerRadius(AppTheme.innerRadius)
            .contentShape(Rectangle())
        }
        .buttonStyle(InstantDockButtonStyle())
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
        aiReviewConfig = AIReviewConfig.loadSaved()
        pencilOnly = PencilOnlySettings.isEnabled()
        seamlessMerge = SeamlessMergeSettings.isEnabled()
        nibStyle = PenNibStyle.loadSaved()
        selectedModeDraft = store.mode
        tickClock()

        clockTickTimer?.invalidate()
        clockTickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in
                tickClock()
            }
        }

        if store.loadedPDF != nil {
            fitTrigger += 1
            applyDeepLinkLaunchOptionsIfNeeded()
            if ProcessInfo.processInfo.arguments.contains("-UITestV17SeedDemo"),
               inlineVoiceCard == nil,
               practiceMetadata.context == .regularPaper {
                seedInlineVoiceCardForUITestIfNeeded()
            }
            return
        }

        if let pending = SessionStore.hasPendingRecovery(persistence: store.persistence),
           store.events.isEmpty {
            pendingRecoverySnap = pending
            showRecoveryAlert = true
        } else {
            loadInitialPaperIfEmpty()
        }
        applyDeepLinkLaunchOptionsIfNeeded()
    }

    private func applyDeepLinkLaunchOptionsIfNeeded() {
        let qid = initialQuestionId
        let openChat = openChatOnLaunch
        let banner = launchBanner

        if let qid, !qid.isEmpty {
            _ = store.switchToQuestion(qid, isRollback: false)
            if let slice = store.loadedPDF?.slices.first {
                let top = max(0, slice.canvasCGRect.minY - slice.trimTop)
                let rect = CGRect(x: 616, y: top + 460, width: 762, height: 220)
                focusCanvasRect = rect
                focusTrigger += 1
            }
        }
        if openChat {
            let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
            let existingThreads = memoryStore.threadsForPaper(paperHash: pHash)
            if let matched = existingThreads.first {
                focusThread(matched)
            } else {
                let s0 = store.loadedPDF?.slices.first
                let baseTop = (s0?.canvasCGRect.minY ?? 40.0) - (s0?.trimTop ?? 14.0)
                let rect = CGRect(x: 616, y: baseTop + 487, width: 762, height: 200)
                handleAIAnnotateSelection(canvasRect: rect)
            }
        }
        if let banner, !banner.isEmpty {
            flashStatus(banner, durationSeconds: 6.5)
        }
        onConsumeLaunchOptions?()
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
        guard let loaded = PDFStripRenderer.loadPaper(pdfData: data, title: "模拟行测样卷.pdf", seamless: seamlessMerge) else { return }
        _ = try? library.importPaper(pdfData: data, title: loaded.paperTitle, pageCount: loaded.slices.count)
        store.setPaper(
            paperHash: loaded.paperHash,
            paperTitle: loaded.paperTitle,
            layoutMap: loaded.layoutMap,
            questionIds: (1...5).map { String(format: "q%03d", $0) },
            loadedPDF: loaded
        )
        seedDemoMemoryIfUITesting(loaded: loaded)
        fitTrigger += 1
        flashStatus("已加载内置模拟行测样卷（3 页，可直接落笔开考）")
    }

    private func loadStoredPaper(_ record: PaperRecord, forceNewSession: Bool) {
        guard let pdfData = library.loadPaperData(paperHash: record.paperHash),
              let loaded = PDFStripRenderer.loadPaper(pdfData: pdfData, title: record.paperTitle, paperHash: record.paperHash, seamless: seamlessMerge) else {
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
        seedDemoMemoryIfUITesting(loaded: loaded)
        fitTrigger += 1
        flashStatus("已打开试卷：\(record.paperTitle)")
    }

    private func reloadCurrentPaperSeamless(_ enabled: Bool) {
        guard let existing = store.loadedPDF,
              let reloaded = PDFStripRenderer.loadPaper(
                pdfData: existing.pdfData,
                title: existing.paperTitle,
                paperHash: existing.paperHash,
                seamless: enabled
              ) else { return }
        store.setPaper(
            paperHash: reloaded.paperHash,
            paperTitle: reloaded.paperTitle,
            layoutMap: reloaded.layoutMap,
            loadedPDF: reloaded
        )
        fitTrigger += 1
        flashStatus(enabled ? "已开启无缝去页码长纸模式" : "已恢复原页边距分段视图")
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
                paperHash: hash,
                seamless: seamlessMerge
            )
        }
        saveCurrentSessionToLibrary()
        try? store.persistence.saveSnapshot(snap)
        store.applySnapshot(snap, loadedPDF: loaded)
        selectedModeDraft = store.mode
        fitTrigger += 1
    }

    func saveCurrentSessionToLibrary() {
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
        guard let loaded = PDFStripRenderer.loadPaper(pdfData: data, title: title, seamless: seamlessMerge) else {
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

    func flashStatus(_ text: String, durationSeconds: Double = 2.2) {
        statusText = text
        withAnimation(.easeInOut(duration: 0.2)) {
            showStatusPill = true
        }
        statusHideTask?.cancel()
        statusHideTask = Task {
            let sleepNs = UInt64(max(0.5, durationSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: sleepNs)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.28)) {
                    showStatusPill = false
                }
            }
        }
    }

    // MARK: - 原位画布 AI 批注与跨 AI 对话联动
    private func computePauseCapsulesForOverlay() -> [CanvasPauseCapsuleItem] {
        guard showAIReviewOverlay else { return [] }
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec
        )
        return summary.longPauses.compactMap { pause in
            guard let match = summary.strokesInScope.first(where: { $0.eventId == pause.eventId }),
                  let firstPt = match.samples.first else {
                return nil
            }
            let sec = Int((Double(pause.durationMs) / 1000.0).rounded())
            return CanvasPauseCapsuleItem(
                id: pause.id,
                text: "⏸ 停笔\(sec)s",
                canvasPoint: CGPoint(x: firstPt.x, y: firstPt.y)
            )
        }
    }

    func focusThread(_ thread: QuestionChatThread) {
        inlineChatError = nil
        inlineChatToast = nil
        focusCanvasRect = thread.canvasRect.cgRect
        focusTrigger += 1
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            activeChatThreadId = thread.id
        }
    }

    private func handleAIAnnotateSelection(canvasRect: CGRect) {
        activeTool = .fine
        aiReviewConfig = AIReviewConfig.loadSaved()
        let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
        let pTitle = store.paperTitle ?? store.loadedPDF?.paperTitle ?? "模拟行测样卷.pdf"

        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: pTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec
        )
        let expanded = canvasRect.insetBy(dx: -24, dy: -20)
        let localStrokes = summary.strokesInScope.filter { st in
            !st.isUndone && st.samples.contains { expanded.contains(CGPoint(x: $0.x, y: $0.y)) }
        }
        let activeCount = localStrokes.filter { !$0.isErased }.count
        let erasedCount = localStrokes.filter { $0.isErased }.count
        let hotspotCount = summary.eraseHotspots.filter { $0.cgRect.intersects(expanded) }.count

        let quickDiag = "端侧原位扫描：框选区含有效笔迹 \(activeCount) 笔、擦除 \(erasedCount) 笔、热区 \(hotspotCount) 处。已加载跨 AI 长期记忆档案（\(memoryStore.ledger.count) 条），可直接点下方发送追问。"
        let thread = memoryStore.createOrFocusThread(
            paperHash: pHash,
            paperTitle: pTitle,
            questionLabel: nil,
            canvasRect: canvasRect,
            initialMessage: nil
        )
        var targetThread = thread
        if targetThread.messages.isEmpty {
            targetThread = (try? memoryStore.appendTurn(
                threadId: thread.id,
                role: .system,
                content: quickDiag,
                channelLabel: "端侧原位扫描",
                modelLabel: "ExamAnalyticsEngine"
            )) ?? thread
        }
        focusThread(targetThread)
        flashStatus("已锁定 \(targetThread.questionLabel)，侧边 AI 对话抽屉已展开")
    }

    private func startVoiceReviewFromGrading(_ item: QuestionGradeItem) {
        _ = store.switchToQuestion(item.questionId, isRollback: false)
        let pHash = store.paperHash ?? store.loadedPDF?.paperHash ?? "default_paper"
        let pTitle = store.paperTitle ?? store.loadedPDF?.paperTitle ?? "模拟行测样卷.pdf"
        let thread = memoryStore.createOrFocusThread(
            paperHash: pHash,
            paperTitle: pTitle,
            questionLabel: "\(item.questionLabel) · \(item.moduleTag)",
            canvasRect: item.canvasRect.cgRect,
            initialMessage: nil
        )
        let summaryLine = "自动判分上下文：\(item.questionLabel)（\(item.status.label)），你的选择：\(item.userOption?.rawValue ?? "未答")，正确答案：\(item.correctOption.rawValue)，耗时 \(item.durationSec)s / 擦除 \(item.eraseCount) 次。请点左下角麦克风口述思路路径或直接提问分析偏差。"
        let updated = (try? memoryStore.appendTurn(
            threadId: thread.id,
            role: .system,
            content: summaryLine,
            channelLabel: "自动判分联动",
            modelLabel: "GradingEngine"
        )) ?? thread
        focusThread(updated)
        flashStatus("已定位 \(item.questionLabel)，可直接语音对照复盘")
    }

    private func sendThinkingPathAnalysis(userPath: String, thread: QuestionChatThread) {
        aiReviewConfig = AIReviewConfig.loadSaved()
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec
        )
        let expanded = thread.canvasRect.cgRect.insetBy(dx: -24, dy: -20)
        let localStrokes = summary.strokesInScope.filter { st in
            !st.isUndone && st.samples.contains { expanded.contains(CGPoint(x: $0.x, y: $0.y)) }
        }
        let activeCount = localStrokes.filter { !$0.isErased }.count
        let erasedCount = localStrokes.filter { $0.isErased }.count
        let hotspotCount = summary.eraseHotspots.filter { $0.cgRect.intersects(expanded) }.count
        let digest = "有效笔迹 \(activeCount) 笔 · 擦除 \(erasedCount) 笔 · 热区 \(hotspotCount) 处"
        let memCtx = memoryStore.buildCrossAIContext(for: thread)

        let cleanPath = userPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayMsg = cleanPath.isEmpty
            ? "【思路路径对照】请结合蓝→红笔迹时序与擦除热区，还原我的思路偏差与最短解法。"
            : "【思路路径对照】\(cleanPath)"
        let fullPrompt = ExamAnalyticsEngine.buildThinkingPathPrompt(
            userPath: cleanPath,
            digest: digest,
            questionLabel: thread.questionLabel,
            memoryContext: memCtx,
            summary: summary
        )
        sendInlineChatMessage(displayMsg, promptOverride: fullPrompt, thread: thread)
    }

    private func sendInlineChatMessage(_ text: String, promptOverride: String? = nil, thread: QuestionChatThread) {
        aiReviewConfig = AIReviewConfig.loadSaved()
        let channelLabel = aiReviewConfig.preferredMode.shortLabel
        let modelLabel: String
        switch aiReviewConfig.preferredMode {
        case .cliGateway: modelLabel = aiReviewConfig.cliBackend.label
        case .apiDirect: modelLabel = aiReviewConfig.model
        case .subscriptionShare: modelLabel = "官方 App"
        }

        let updatedThread = (try? memoryStore.appendTurn(
            threadId: thread.id,
            role: .user,
            content: text,
            channelLabel: channelLabel,
            modelLabel: modelLabel
        )) ?? thread

        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds,
            pauseThresholdSec: aiReviewConfig.pauseThresholdSec
        )
        let overlayImages: [Data]
        if let regionPage = StrokeOverlayRenderer.renderRegionOverlay(
            paper: store.loadedPDF,
            canvasRect: updatedThread.canvasRect.cgRect,
            summary: summary,
            questionLabel: updatedThread.questionLabel
        ) {
            overlayImages = [regionPage.jpegData]
        } else {
            overlayImages = []
        }
        let memoryCtx = memoryStore.buildCrossAIContext(for: updatedThread)

        isSendingInlineChat = true
        inlineChatError = nil
        inlineChatToast = nil
        let service = AIReviewService()
        let cfg = aiReviewConfig
        let promptToSend = promptOverride ?? text

        Task { @MainActor in
            do {
                let reply = try await service.sendChatTurn(
                    config: cfg,
                    thread: thread,
                    userMessage: promptToSend,
                    overlayImages: overlayImages,
                    memoryContext: memoryCtx
                )
                _ = try? memoryStore.appendTurn(
                    threadId: updatedThread.id,
                    role: .assistant,
                    content: reply,
                    channelLabel: channelLabel,
                    modelLabel: modelLabel
                )
                HubSyncService.shared.triggerAutoSyncIfEnabled(
                    library: library,
                    memoryStore: memoryStore,
                    latestQuestionId: store.activeQuestionId
                )
            } catch {
                inlineChatError = error.localizedDescription
            }
            isSendingInlineChat = false
        }
    }

    // v1.7 内联语音复盘与同题型复测扩展见 ExamWorkspaceView+V17.swift

    private func saveThreadToMemory(_ thread: QuestionChatThread) {
        let lastAssistant = thread.messages.last(where: { $0.role == .assistant })?.content
            ?? thread.messages.last?.content
            ?? "原位框选题目行为分析待巩固"
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: store.sessionId,
            paperTitle: store.paperTitle,
            mode: store.mode,
            events: store.events,
            layoutMap: store.layoutMap,
            strokeStyles: store.strokeStyles,
            questionIds: store.questionIds
        )
        let durationSec = max(15, Int((Double(summary.totalDurationMs) / 1000.0).rounded()))
        let entry = MistakeLedgerEntry(
            paperHash: thread.paperHash,
            paperTitle: thread.paperTitle,
            questionLabel: thread.questionLabel,
            moduleTag: "资料分析/数量",
            errorTags: ["计算截位偏差", "停笔卡点"],
            durationSec: durationSec,
            pauseCount: summary.longPauses.count,
            eraseCount: summary.erasedStrokeCount,
            summary: String(lastAssistant.replacingOccurrences(of: "\n", with: " ").prefix(90)),
            takeaway: "优先判别选项量级与截位精度，连续卡顿 >30s 先标疑跳过。"
        )
        try? memoryStore.addLedgerEntry(entry)
        inlineChatToast = "已沉淀至错因台账并更新跨 AI 长期记忆档案"
        HubSyncService.shared.triggerAutoSyncIfEnabled(
            library: library,
            memoryStore: memoryStore,
            latestQuestionId: store.activeQuestionId
        )
    }

    private func shareThreadForOfficialApp(_ thread: QuestionChatThread) {
        let ctx = memoryStore.buildCrossAIContext(for: thread)
        let text = "\(ctx)\n\n请针对《\(thread.paperTitle)》的「\(thread.questionLabel)」继续分析我的演算过程与提速方案。"
        UIPasteboard.general.string = text
        inlineChatToast = "已复制题目背景与跨 AI 记忆，可直接在 ChatGPT / Gemini 粘贴提问"
    }

    private func importReplyIntoThread(_ reply: String, thread: QuestionChatThread) {
        _ = try? memoryStore.appendTurn(
            threadId: thread.id,
            role: .assistant,
            content: reply,
            channelLabel: "官方 App",
            modelLabel: "订阅粘贴导入"
        )
        inlineChatToast = "已将官方 App 回复保存至当前题目对话"
        HubSyncService.shared.triggerAutoSyncIfEnabled(
            library: library,
            memoryStore: memoryStore,
            latestQuestionId: store.activeQuestionId
        )
    }

    // MARK: - 笔锋手感快选浮条（底栏复点已选笔具弹出，0pt 影响底栏高度/宽度）
    private var nibStyleQuickPickerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "pencil.tip")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.activeBg)
                Text("笔锋手感选择（下一笔立即生效 · 随时切换实写对比）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showNibStylePicker = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(palette.textSecondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                ForEach(PenNibStyle.allCases) { style in
                    let isSelected = (nibStyle == style)
                    Button {
                        nibStyle = style
                        style.save()
                        Self.hapticGenerator.impactOccurred()
                        withAnimation(.easeOut(duration: 0.16)) {
                            showNibStylePicker = false
                        }
                        flashStatus("已切换笔锋：\(style.label)（\(style.shortSubtitle)）")
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 4) {
                                Text(style.label)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(palette.activeFg)
                                }
                            }

                            nibStrokeSampleView(for: style, foreground: isSelected ? palette.activeFg : palette.textPrimary)
                                .frame(height: 16)

                            Text(style.shortSubtitle)
                                .font(.system(size: 10))
                                .foregroundColor(isSelected ? palette.activeFg.opacity(0.88) : palette.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(isSelected ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("nib_quick_\(style.rawValue)")
                }
            }
        }
        .padding(11)
        .frame(maxWidth: 520)
        .background(palette.surface.opacity(0.98))
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1.2))
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nib_style_quick_picker")
    }

    @ViewBuilder
    private func nibStrokeSampleView(for style: PenNibStyle, foreground: Color) -> some View {
        Canvas { ctx, size in
            let midY = size.height * 0.52
            let w = size.width
            switch style {
            case .monoline:
                var p = Path()
                p.move(to: CGPoint(x: 4, y: midY + 2))
                p.addCurve(
                    to: CGPoint(x: w - 4, y: midY - 1),
                    control1: CGPoint(x: w * 0.35, y: midY - 5),
                    control2: CGPoint(x: w * 0.65, y: midY + 4)
                )
                ctx.stroke(p, with: .color(foreground), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            case .pen:
                var top = Path()
                top.move(to: CGPoint(x: 4, y: midY + 1.5))
                top.addCurve(
                    to: CGPoint(x: w - 4, y: midY - 1.5),
                    control1: CGPoint(x: w * 0.35, y: midY - 6),
                    control2: CGPoint(x: w * 0.68, y: midY + 3)
                )
                ctx.stroke(top, with: .color(foreground), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: 2.5, y: midY, width: 3, height: 3)), with: .color(foreground))
                ctx.fill(Path(ellipseIn: CGRect(x: w - 5.5, y: midY - 3, width: 3, height: 3)), with: .color(foreground))
            case .fountainPen:
                var ribbon = Path()
                ribbon.move(to: CGPoint(x: 4, y: midY + 2))
                ribbon.addCurve(
                    to: CGPoint(x: w - 4, y: midY - 2),
                    control1: CGPoint(x: w * 0.32, y: midY - 8),
                    control2: CGPoint(x: w * 0.68, y: midY + 2)
                )
                ribbon.addLine(to: CGPoint(x: w - 4, y: midY - 1.2))
                ribbon.addCurve(
                    to: CGPoint(x: 4, y: midY + 2.8),
                    control1: CGPoint(x: w * 0.68, y: midY + 6.5),
                    control2: CGPoint(x: w * 0.32, y: midY - 2.5)
                )
                ribbon.closeSubpath()
                ctx.fill(ribbon, with: .color(foreground))
            }
        }
    }

    // UI 测试种子数据见 ExamWorkspaceView+V17.swift
}
