import SwiftUI
import UIKit

/// 丝滑「左 PDF · 右 AI」分屏语音与列式讲解抽屉（横屏右置 / 竖屏底置，100% 适配护眼三主题）
public struct InlineAIChatDrawerView: View {
    public let thread: QuestionChatThread
    public let paperThreads: [QuestionChatThread]
    public let questionAnchors: [PDFQuestionAnchor]
    public let selectedQuestionNumber: Int?
    public let config: AIReviewConfig
    public let palette: ThemePalette
    public let memoryEntryCount: Int
    public let isSending: Bool
    public let errorText: String?
    public let toastText: String?
    public let onSelectThread: (QuestionChatThread) -> Void
    public let onSelectQuestionAnchor: ((PDFQuestionAnchor) -> Void)?
    public let onSendMessage: (String) -> Void
    public let onThinkingPathAnalysis: ((String) -> Void)?
    public let onSaveToMemory: () -> Void
    public let onSharePromptPack: () -> Void
    public let onPasteReply: (String) -> Void
    public let onOpenSettings: () -> Void
    public let onClose: () -> Void
    public let hasBoundAnswerPDF: Bool
    public let onViewAnswerPDF: (() -> Void)?
    public let onSaveMethodToLiveDoc: ((String) -> Void)?
    public let onShareReviewPDFToAIApp: (() -> Void)?

    @StateObject private var speechRecognizer = VoiceSpeechRecognizer()
    @State private var inputText: String = ""
    @State private var showPasteSheet: Bool = false
    @State private var pasteDraft: String = ""

    private let quickPrompts: [String] = [
        "第1题怎么讲",
        "列式子推导",
        "更快估算",
        "梳理易错陷阱"
    ]

    public init(
        thread: QuestionChatThread,
        paperThreads: [QuestionChatThread],
        questionAnchors: [PDFQuestionAnchor] = [],
        selectedQuestionNumber: Int? = nil,
        config: AIReviewConfig,
        palette: ThemePalette,
        memoryEntryCount: Int,
        isSending: Bool,
        errorText: String?,
        toastText: String?,
        onSelectThread: @escaping (QuestionChatThread) -> Void,
        onSelectQuestionAnchor: ((PDFQuestionAnchor) -> Void)? = nil,
        onSendMessage: @escaping (String) -> Void,
        onThinkingPathAnalysis: ((String) -> Void)? = nil,
        onSaveToMemory: @escaping () -> Void,
        onSharePromptPack: @escaping () -> Void,
        onPasteReply: @escaping (String) -> Void,
        onOpenSettings: @escaping () -> Void,
        onClose: @escaping () -> Void,
        hasBoundAnswerPDF: Bool = false,
        onViewAnswerPDF: (() -> Void)? = nil,
        onSaveMethodToLiveDoc: ((String) -> Void)? = nil,
        onShareReviewPDFToAIApp: (() -> Void)? = nil
    ) {
        self.thread = thread
        self.paperThreads = paperThreads
        self.questionAnchors = questionAnchors
        self.selectedQuestionNumber = selectedQuestionNumber
        self.config = config
        self.palette = palette
        self.memoryEntryCount = memoryEntryCount
        self.isSending = isSending
        self.errorText = errorText
        self.toastText = toastText
        self.onSelectThread = onSelectThread
        self.onSelectQuestionAnchor = onSelectQuestionAnchor
        self.onSendMessage = onSendMessage
        self.onThinkingPathAnalysis = onThinkingPathAnalysis
        self.onSaveToMemory = onSaveToMemory
        self.onSharePromptPack = onSharePromptPack
        self.onPasteReply = onPasteReply
        self.onOpenSettings = onOpenSettings
        self.onClose = onClose
        self.hasBoundAnswerPDF = hasBoundAnswerPDF
        self.onViewAnswerPDF = onViewAnswerPDF
        self.onSaveMethodToLiveDoc = onSaveMethodToLiveDoc
        self.onShareReviewPDFToAIApp = onShareReviewPDFToAIApp
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(palette.border)

            if !questionAnchors.isEmpty {
                questionAnchorBar
                Divider().background(palette.border)
            } else if paperThreads.count > 1 {
                threadSwitcherBar
                Divider().background(palette.border)
            }

            messagesScrollBody

            if let toastText, !toastText.isEmpty {
                inlineBanner(toastText, isError: false)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
            if case .unavailable(let speechErr) = speechRecognizer.state {
                inlineBanner(speechErr, isError: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
            if speechRecognizer.state.isListening {
                voiceListeningBanner
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
            if let errorText, !errorText.isEmpty {
                inlineBanner(errorText, isError: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }

            quickPromptBar
            Divider().background(palette.border)
            composerBar
        }
        .background(palette.surface)
        .onDisappear {
            speechRecognizer.stopListening()
        }
        .sheet(isPresented: $showPasteSheet) {
            pasteModalView
        }
    }

    // MARK: - 顶栏
    private var headerBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(thread.questionLabel)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                        .lineLimit(1)

                    channelBadge

                    memoryBadge
                }

                Text("左 PDF 原卷可缩放对照 · 语音/文字问「第几题怎么讲」自动定位列式")
                    .font(.system(size: 10.5))
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(palette.textPrimary)
                    .frame(width: 28, height: 28)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换 AI 通道与记忆")

            Button {
                onClose()
            } label: {
                Text("收起")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                            .stroke(palette.border, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.surface)
    }

    private var channelBadge: some View {
        let labelText: String
        switch config.preferredMode {
        case .cliGateway:
            labelText = "CLI · \(config.cliBackend.label)"
        case .apiDirect:
            labelText = "API · \(config.model)"
        case .subscriptionShare:
            labelText = "官方 App"
        }
        return Text(labelText)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(palette.activeFg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.activeBg)
            .cornerRadius(4)
            .lineLimit(1)
            .accessibilityIdentifier("ai_drawer_channel_badge")
    }

    private var memoryBadge: some View {
        Text("记忆已注入(\(memoryEntryCount))")
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundColor(palette.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.muted)
            .cornerRadius(4)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.border, lineWidth: 0.8))
            .lineLimit(1)
    }

    private var questionAnchorBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("题号定位:")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                if hasBoundAnswerPDF {
                    Button {
                        onViewAnswerPDF?()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 10))
                            Text("查看答案页")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(hex: "#15803D"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(hex: "#16A34A").opacity(0.14))
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: "#16A34A").opacity(0.45), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("view_bound_answer_btn")
                }
                ForEach(questionAnchors) { anchor in
                    let isSelected = (selectedQuestionNumber == anchor.questionNumber)
                    Button {
                        onSelectQuestionAnchor?(anchor)
                    } label: {
                        Text("第\(anchor.questionNumber)题")
                            .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                            .monospacedDigit()
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(12)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ai_question_pill_\(anchor.questionNumber)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(palette.canvasBg.opacity(0.65))
    }

    private var threadSwitcherBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(paperThreads) { item in
                    let isSelected = item.id == thread.id
                    Button {
                        onSelectThread(item)
                    } label: {
                        Text("\(item.questionLabel) (\(item.messages.count))")
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(palette.canvasBg.opacity(0.6))
    }

    // MARK: - 多轮对话流
    private var messagesScrollBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if thread.messages.isEmpty {
                        emptyPromptCard
                    } else {
                        ForEach(thread.messages) { turn in
                            messageBubble(turn)
                                .id(turn.id)
                        }
                    }

                    if isSending {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.85)
                            Text("正在发送题图、笔迹时序与跨 AI 记忆分析中...")
                                .font(.system(size: 12))
                                .foregroundColor(palette.textSecondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .id("sending_indicator")
                    }
                }
                .padding(12)
            }
            .background(palette.canvasBg)
            .onChange(of: thread.messages.count) { _, _ in
                if let last = thread.messages.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var emptyPromptCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("左 PDF · 右 AI 语音列式复盘")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(palette.textPrimary)
            Text("直接点击下方大号麦克风语音说「第 3 题怎么讲」，或点击上方题号胶囊，系统会自动把左侧 PDF 定位到该题并附带 PDF 底板与手写笔迹，右侧逐行清晰列式子讲解。")
                .font(.system(size: 11.5))
                .foregroundColor(palette.textSecondary)
            Button {
                let targetNum = selectedQuestionNumber ?? questionAnchors.first?.questionNumber ?? 1
                onSendMessage("请结合第 \(targetNum) 题的 PDF 原题与我的蓝→红手写演算笔迹，逐行列式子给出解题步骤并指出卡点。")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                    Text("立即发起本题列式诊断")
                        .fontWeight(.semibold)
                }
                .font(.system(size: 12))
                .foregroundColor(palette.activeFg)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
            }
            .buttonStyle(.plain)
            .disabled(isSending)
        }
        .padding(12)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private func messageBubble(_ turn: ChatTurn) -> some View {
        let isUser = turn.role == .user
        let isSystem = turn.role == .system
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(turn.role.displayLabel)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(isUser ? palette.activeFg : palette.textPrimary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(isUser ? palette.activeBg : palette.muted)
                    .cornerRadius(4)

                Text("\(turn.channelLabel) · \(turn.modelLabel)")
                    .font(.system(size: 10.5))
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(1)

                Spacer()

                Text(formatTime(turn.createdAt))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundColor(palette.textSecondary)
            }

            richMessageContentView(turn.content)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if turn.role == .assistant, let onSaveMethodToLiveDoc {
                HStack {
                    Spacer()
                    Button {
                        onSaveMethodToLiveDoc(turn.content)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5))
                            Text("沉淀母式")
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(palette.activeBg)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(palette.activeBg.opacity(0.12))
                        .cornerRadius(10)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("deposit_mother_formula_btn")
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSystem ? palette.muted.opacity(0.75) : palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.outerRadius)
                .stroke(isUser ? palette.activeBg.opacity(0.45) : palette.border, lineWidth: 1)
        )
    }

    // MARK: - 快捷追问与写入记忆栏
    private var quickPromptBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    triggerThinkingPathAction()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("思路路径对照分析")
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.activeFg)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.theme == .dark ? Color(hex: "#3B82F6") : Color(hex: "#1D4ED8"))
                    .cornerRadius(12)
                }
                .buttonStyle(.plain)
                .disabled(isSending)
                .accessibilityLabel("思路路径对照分析")

                ForEach(quickPrompts, id: \.self) { q in
                    quickPromptButton(for: q)
                }

                if let onShareReviewPDFToAIApp {
                    Button {
                        onShareReviewPDFToAIApp()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 10))
                            Text("分享PDF给AI")
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(palette.muted)
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("drawer_share_review_pdf_btn")
                }

                Button {
                    onSaveToMemory()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10))
                        Text("存记忆")
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.activeFg)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.activeBg)
                    .cornerRadius(12)
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 12)
            .padding(.trailing, 28)
            .padding(.vertical, 7)
        }
        .background(palette.surface)
    }

    private func quickPromptButton(for q: String) -> some View {
        Button {
            if config.preferredMode == .subscriptionShare {
                inputText = q
                onSharePromptPack()
            } else {
                onSendMessage(q)
            }
        } label: {
            Text(q)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(palette.muted)
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(isSending)
    }

    private func triggerThinkingPathAction() {
        speechRecognizer.stopListening()
        let pathText = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        inputText = ""
        if config.preferredMode == .subscriptionShare {
            if let onThinkingPathAnalysis {
                onThinkingPathAnalysis(pathText)
            }
            onSharePromptPack()
        } else if let onThinkingPathAnalysis {
            onThinkingPathAnalysis(pathText)
        } else {
            let fallback = pathText.isEmpty
                ? "请结合题干、我的蓝→红笔迹时序和反复擦除点，还原我的思路偏差、给出最短正确路径与一句话避坑规则。"
                : pathText
            onSendMessage(fallback)
        }
    }

    private var voiceListeningBanner: some View {
        Button {
            speechRecognizer.stopListening()
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: "#EF4444"))
                    .frame(width: 9, height: 9)
                    .scaleEffect(1.0 + speechRecognizer.audioLevel * 0.45)
                Text("正在听写思路…点此停止")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Image(systemName: "waveform")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(hex: "#EF4444"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(hex: "#EF4444").opacity(0.12))
            .cornerRadius(AppTheme.innerRadius)
            .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(Color(hex: "#EF4444").opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 底部输入栏
    private var composerBar: some View {
        VStack(spacing: 6) {
            if config.preferredMode == .subscriptionShare {
                HStack(spacing: 6) {
                    Button {
                        onSharePromptPack()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.up")
                            Text("复制图与记忆分享官方 App")
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundColor(palette.activeFg)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)

                    Button {
                        pasteDraft = ""
                        showPasteSheet = true
                    } label: {
                        Text("粘贴回复入库")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .foregroundColor(palette.textPrimary)
                            .background(palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Button {
                    speechRecognizer.toggleListening(existingText: inputText) { updated in
                        inputText = updated
                    }
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                            .fill(speechRecognizer.state.isListening ? Color(hex: "#DC2626") : palette.activeBg)
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                    .stroke(speechRecognizer.state.isListening ? Color(hex: "#EF4444") : palette.activeBg, lineWidth: 1)
                            )
                        Image(systemName: speechRecognizer.state.isListening ? "stop.fill" : "mic.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(speechRecognizer.state.isListening ? .white : palette.activeFg)
                    }
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isSending)
                .accessibilityIdentifier("ai_drawer_voice_mic_btn")
                .accessibilityLabel(speechRecognizer.state.isListening ? "停止语音听写" : "语音提问第几题")

                TextField("语音或输入「第3题怎么讲」，AI 自动定位并列式讲解...", text: $inputText, axis: .vertical)
                    .lineLimit(1...3)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

                Button {
                    speechRecognizer.stopListening()
                    let msg = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !msg.isEmpty else { return }
                    inputText = ""
                    if config.preferredMode == .subscriptionShare {
                        onSharePromptPack()
                    } else {
                        onSendMessage(msg)
                    }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 28))
                        .foregroundColor(
                            inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending
                            ? palette.textSecondary.opacity(0.45)
                            : palette.activeBg
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending)
                .accessibilityLabel("发送追问")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surface)
    }

    private func inlineBanner(_ text: String, isError: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(isError ? AppTheme.destructive : palette.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(isError ? AppTheme.lockedBg.opacity(0.3) : palette.muted)
            .cornerRadius(AppTheme.innerRadius)
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                    .stroke(isError ? AppTheme.lockedBorder : palette.border, lineWidth: 1)
            )
    }

    private var pasteModalView: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("将官方 App 的回复粘贴后保存到当前题目讨论")
                        .font(.system(size: 12))
                        .foregroundColor(palette.textSecondary)
                    Spacer()
                    Button("剪贴板读取") {
                        if let s = UIPasteboard.general.string { pasteDraft = s }
                    }
                    .font(.system(size: 12, weight: .medium))
                }
                TextEditor(text: $pasteDraft)
                    .font(.system(size: 13))
                    .foregroundColor(palette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                Button {
                    let clean = pasteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    onPasteReply(clean)
                    showPasteSheet = false
                } label: {
                    Text("追加至本题讨论")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundColor(palette.activeFg)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .background(palette.canvasBg.ignoresSafeArea())
            .navigationTitle("导入本题 AI 回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPasteSheet = false }
                }
            }
        }
    }

    private enum MessageBlockSegment: Identifiable {
        case prose(id: Int, text: String)
        case formula(id: Int, title: String, lines: [String])

        var id: Int {
            switch self {
            case .prose(let id, _): return id
            case .formula(let id, _, _): return id
            }
        }
    }

    private func parseMessageSegments(_ raw: String) -> [MessageBlockSegment] {
        let allLines = raw.components(separatedBy: .newlines)
        var segments: [MessageBlockSegment] = []
        var proseBuffer: [String] = []
        var formulaBuffer: [String] = []
        var formulaTitle = "列式步骤"
        var inFence = false
        var segId = 0

        func flushProse() {
            let joined = proseBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                segments.append(.prose(id: segId, text: joined))
                segId += 1
            }
            proseBuffer.removeAll()
        }

        func flushFormula() {
            let cleaned = formulaBuffer.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !cleaned.isEmpty {
                segments.append(.formula(id: segId, title: formulaTitle, lines: cleaned))
                segId += 1
            }
            formulaBuffer.removeAll()
            formulaTitle = "列式步骤"
        }

        let formulaPrefixes = ["列式：", "列式:", "算式：", "算式:", "公式：", "公式:", "代入：", "代入:", "直除：", "直除:"]

        for line in allLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inFence {
                    flushProse()
                    flushFormula()
                    inFence = true
                    let tag = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                    formulaTitle = (tag.isEmpty || tag == "formula" || tag == "math") ? "列式步骤" : "列式步骤 · \(tag)"
                } else {
                    inFence = false
                    flushFormula()
                }
                continue
            }

            if inFence {
                formulaBuffer.append(line)
                continue
            }

            if formulaPrefixes.contains(where: { trimmed.hasPrefix($0) }) {
                flushProse()
                formulaBuffer.append(trimmed)
            } else {
                if !formulaBuffer.isEmpty {
                    flushFormula()
                }
                proseBuffer.append(line)
            }
        }
        flushFormula()
        flushProse()
        return segments
    }

    @ViewBuilder
    private func richMessageContentView(_ raw: String) -> some View {
        let segments = parseMessageSegments(raw)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(segments) { seg in
                switch seg {
                case .prose(_, let text):
                    markdownTextView(text)
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.textPrimary)
                case .formula(_, let title, let lines):
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Image(systemName: "function")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(palette.activeBg)
                            Text(title)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(palette.activeBg)
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, fLine in
                            Text(fLine)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(palette.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(
                        HStack(spacing: 0) {
                            Rectangle()
                                .fill(palette.activeBg)
                                .frame(width: 3.5)
                            Spacer()
                        }
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.innerRadius))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                            .stroke(palette.border, lineWidth: 1)
                    )
                    .accessibilityIdentifier("formula_step_card")
                }
            }
        }
    }

    @ViewBuilder
    private func markdownTextView(_ raw: String) -> some View {
        if let attr = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            Text(attr)
        } else {
            Text(raw)
        }
    }

    private func formatTime(_ ms: Int64) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0))
    }
}
