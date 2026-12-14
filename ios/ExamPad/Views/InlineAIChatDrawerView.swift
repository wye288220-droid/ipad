import SwiftUI
import UIKit

/// 丝滑「边看题 · 边对话」原位 AI 对话抽屉（横屏右置 / 竖屏底置，100% 适配护眼三主题）
public struct InlineAIChatDrawerView: View {
    public let thread: QuestionChatThread
    public let paperThreads: [QuestionChatThread]
    public let config: AIReviewConfig
    public let palette: ThemePalette
    public let memoryEntryCount: Int
    public let isSending: Bool
    public let errorText: String?
    public let toastText: String?
    public let onSelectThread: (QuestionChatThread) -> Void
    public let onSendMessage: (String) -> Void
    public let onThinkingPathAnalysis: ((String) -> Void)?
    public let onSaveToMemory: () -> Void
    public let onSharePromptPack: () -> Void
    public let onPasteReply: (String) -> Void
    public let onOpenSettings: () -> Void
    public let onClose: () -> Void

    @StateObject private var speechRecognizer = VoiceSpeechRecognizer()
    @State private var inputText: String = ""
    @State private var showPasteSheet: Bool = false
    @State private var pasteDraft: String = ""

    private let quickPrompts: [String] = [
        "为什么错？",
        "更快估算",
        "梳理易错陷阱"
    ]

    public init(
        thread: QuestionChatThread,
        paperThreads: [QuestionChatThread],
        config: AIReviewConfig,
        palette: ThemePalette,
        memoryEntryCount: Int,
        isSending: Bool,
        errorText: String?,
        toastText: String?,
        onSelectThread: @escaping (QuestionChatThread) -> Void,
        onSendMessage: @escaping (String) -> Void,
        onThinkingPathAnalysis: ((String) -> Void)? = nil,
        onSaveToMemory: @escaping () -> Void,
        onSharePromptPack: @escaping () -> Void,
        onPasteReply: @escaping (String) -> Void,
        onOpenSettings: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.thread = thread
        self.paperThreads = paperThreads
        self.config = config
        self.palette = palette
        self.memoryEntryCount = memoryEntryCount
        self.isSending = isSending
        self.errorText = errorText
        self.toastText = toastText
        self.onSelectThread = onSelectThread
        self.onSendMessage = onSendMessage
        self.onThinkingPathAnalysis = onThinkingPathAnalysis
        self.onSaveToMemory = onSaveToMemory
        self.onSharePromptPack = onSharePromptPack
        self.onPasteReply = onPasteReply
        self.onOpenSettings = onOpenSettings
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(palette.border)

            if paperThreads.count > 1 {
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

                Text("画布原位锁定中 · 可直接在左侧缩放查看题干与手写草稿")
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
            labelText = config.model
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
            Text("已锚定 PDF 原位框选区域")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(palette.textPrimary)
            Text("系统已自动提取本题框内的题目截图、蓝→红时间着色演算笔迹与你的跨 AI 历史学习记忆。点击下方快捷提问或输入问题即可直接探讨。")
                .font(.system(size: 11.5))
                .foregroundColor(palette.textSecondary)
            Button {
                onSendMessage("请结合本题图、我的时间着色手写演算笔迹和跨 AI 历史记忆，指出卡点与错因并给出更快估算解法。")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                    Text("立即发起本题诊断")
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
        return VStack(alignment: .leading, spacing: 5) {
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

            markdownTextView(turn.content)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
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

                Button {
                    onSaveToMemory()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10))
                        Text("存入学习记忆")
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
            .padding(.horizontal, 12)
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
                            .fill(speechRecognizer.state.isListening ? Color(hex: "#DC2626") : palette.muted)
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                    .stroke(speechRecognizer.state.isListening ? Color(hex: "#EF4444") : palette.border, lineWidth: 1)
                            )
                        Image(systemName: speechRecognizer.state.isListening ? "stop.fill" : "mic.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(speechRecognizer.state.isListening ? .white : palette.textPrimary)
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isSending)
                .accessibilityLabel(speechRecognizer.state.isListening ? "停止语音听写" : "语音输入思路")

                TextField("口述或输入你的解题思路路径...", text: $inputText, axis: .vertical)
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
