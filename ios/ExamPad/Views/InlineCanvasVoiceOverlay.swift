import SwiftUI

/// 画布内原位悬浮语音复盘返回的结构化题型诊断卡片模型
public struct InlineVoiceCardModel: Equatable, Identifiable, Sendable {
    public let id: String
    public let threadId: String
    public let questionId: String
    public let questionLabel: String
    public let module: String
    public let questionType: String
    public let userTranscript: String
    public let coreTagLine: String
    public let patternFeature: String
    public let misconception: String
    public let retestHint: String
    public let materialAttached: Bool
    public var isCollapsed: Bool = false

    public init(
        id: String = UUID().uuidString,
        threadId: String,
        questionId: String,
        questionLabel: String,
        module: String,
        questionType: String,
        userTranscript: String,
        coreTagLine: String,
        patternFeature: String,
        misconception: String,
        retestHint: String,
        materialAttached: Bool,
        isCollapsed: Bool = false
    ) {
        self.id = id
        self.threadId = threadId
        self.questionId = questionId
        self.questionLabel = questionLabel
        self.module = module
        self.questionType = questionType
        self.userTranscript = userTranscript
        self.coreTagLine = coreTagLine
        self.patternFeature = patternFeature
        self.misconception = misconception
        self.retestHint = retestHint
        self.materialAttached = materialAttached
        self.isCollapsed = isCollapsed
    }
}

/// 试卷画布内右下角原位悬浮语音复盘入口 + 实时听写编辑条 + 贴边题型级诊断轻浮卡
public struct InlineCanvasVoiceOverlay: View {
    @ObservedObject public var speechRecognizer: VoiceSpeechRecognizer
    public let palette: ThemePalette
    public let stageSize: CGSize

    @Binding public var isComposerOpen: Bool
    @Binding public var draftTranscript: String
    @Binding public var card: InlineVoiceCardModel?
    public let isSending: Bool
    public let isLoadingRetest: Bool
    public let errorText: String?

    public let onTapStartVoice: () -> Void
    public let onSendDiagnosis: () -> Void
    public let onContinueFollowUp: () -> Void
    public let onExpandDrawer: () -> Void
    public let onLaunchTypeRetest: (_ module: String, _ questionType: String) -> Void

    public var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if let currentCard = card, !isComposerOpen {
                diagnosisCard(currentCard)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if isComposerOpen {
                composerBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                floatingTriggerCapsule
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 16)
        .padding(.bottom, 14)
        .onDisappear {
            speechRecognizer.stopListening()
        }
    }

    private var floatingTriggerCapsule: some View {
        let isRecording = speechRecognizer.state.isListening || speechRecognizer.state == .requestingPermission
        return Button {
            onTapStartVoice()
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(isRecording ? AppTheme.destructive : palette.activeFg.opacity(0.9))
                    .frame(width: 8, height: 8)
                Image(systemName: isRecording ? "waveform" : "mic.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(isRecording ? "录音中…" : "语音复盘")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(isRecording ? .white : palette.activeFg)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(isRecording ? AppTheme.destructive : palette.activeBg)
            .cornerRadius(20)
            .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("canvas_inline_voice_btn")
        .accessibilityLabel("画布内语音复盘")
    }

    private var composerBar: some View {
        let isRecording = speechRecognizer.state.isListening || speechRecognizer.state == .requestingPermission
        let boxWidth = min(460, max(300, stageSize.width - 32))

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isRecording ? AppTheme.destructive : palette.activeBg)
                    .frame(width: 9, height: 9)
                Text(isRecording ? "正在原位听写你的思路…" : "画布内语音复盘（可直接编辑后发给 AI）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                    .lineLimit(1)

                Spacer()

                Button {
                    speechRecognizer.toggleListening(existingText: draftTranscript) { text in
                        draftTranscript = text
                    }
                } label: {
                    Text(isRecording ? "停止录音" : "开始/继续录音")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isRecording ? .white : palette.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(isRecording ? AppTheme.destructive : palette.muted)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Button {
                    speechRecognizer.stopListening()
                    isComposerOpen = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(palette.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起语音输入")
            }

            if case .unavailable(let hint) = speechRecognizer.state {
                Text(hint)
                    .font(.system(size: 10.5))
                    .foregroundColor(palette.textSecondary)
            }

            TextEditor(text: $draftTranscript)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 62)
                .background(palette.canvasBg)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                .accessibilityIdentifier("inline_voice_input")

            if let errorText {
                Text(errorText)
                    .font(.system(size: 11))
                    .foregroundColor(AppTheme.destructive)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Text("自动附带当前题干、完整资料材料及蓝→红笔迹")
                    .font(.system(size: 10.5))
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(1)

                Spacer()

                Button {
                    speechRecognizer.stopListening()
                    onSendDiagnosis()
                } label: {
                    HStack(spacing: 5) {
                        if isSending {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(isSending ? "AI 分析题型中..." : "AI 题型诊断")
                            .fontWeight(.semibold)
                    }
                    .font(.system(size: 12))
                    .foregroundColor(palette.activeFg)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.activeBg)
                    .cornerRadius(AppTheme.innerRadius)
                }
                .buttonStyle(.plain)
                .disabled(isSending)
                .accessibilityIdentifier("inline_voice_send_btn")
            }
        }
        .padding(12)
        .frame(width: boxWidth)
        .background(palette.surface.opacity(0.97))
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1.2))
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 4)
    }

    private func diagnosisCard(_ c: InlineVoiceCardModel) -> some View {
        let cardWidth = min(400, max(310, stageSize.width * 0.36))

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("【核心题型】\(c.module) · \(c.questionType)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(palette.activeFg)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.activeBg)
                    .cornerRadius(5)
                    .lineLimit(1)

                if c.materialAttached {
                    Text("含完整材料")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(AppTheme.success)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(AppTheme.success.opacity(0.12))
                        .cornerRadius(4)
                }

                Spacer()

                Button {
                    card?.isCollapsed.toggle()
                } label: {
                    Image(systemName: c.isCollapsed ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(palette.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)

                Button {
                    card = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(palette.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }

            if !c.isCollapsed {
                if !c.userTranscript.isEmpty {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(palette.activeBg)
                            .padding(.top, 2)
                        Text("「\(c.userTranscript)」")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(palette.textSecondary)
                            .lineLimit(2)
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.muted)
                    .cornerRadius(6)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("【母题特征与通用解法】")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(palette.textPrimary)
                    Text(c.patternFeature)
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("【思路与笔迹共性误区】")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(AppTheme.destructive)
                    Text(c.misconception)
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    Button {
                        onContinueFollowUp()
                    } label: {
                        Text("继续追问")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(palette.textPrimary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(palette.muted)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inline_voice_followup_btn")

                    Button {
                        onExpandDrawer()
                    } label: {
                        Text("多轮抽屉")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(palette.textPrimary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(palette.muted)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inline_voice_drawer_btn")

                    Spacer()

                    Button {
                        onLaunchTypeRetest(c.module, c.questionType)
                    } label: {
                        HStack(spacing: 4) {
                            if isLoadingRetest {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(isLoadingRetest ? "拼卷中..." : "同题型复测")
                                .fontWeight(.bold)
                        }
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.activeBg)
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingRetest)
                    .accessibilityIdentifier("inline_type_retest_btn")
                }
            }
        }
        .padding(11)
        .frame(width: cardWidth)
        .background(palette.surface.opacity(0.97))
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.activeBg.opacity(0.35), lineWidth: 1.2))
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inline_voice_diagnosis_card")
    }
}
