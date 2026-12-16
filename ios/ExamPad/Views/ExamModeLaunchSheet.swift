import SwiftUI

/// 进入新 PDF 或「新开一轮空白重做」时立即弹出的高对比度三模式选择弹窗（自由刷题 / 严格模考 / 软模考）
public struct ExamModeLaunchSheet: View {
    public let paperTitle: String
    public let pageCount: Int
    public let palette: ThemePalette

    @Binding public var selectedMode: ExamMode
    @Binding public var selectedMinutes: Int

    public let onConfirmStart: (_ mode: ExamMode, _ minutes: Int) -> Void
    public let onCancel: (() -> Void)?

    private let minutePresets: [Int] = [30, 60, 90, 120]

    public init(
        paperTitle: String,
        pageCount: Int,
        palette: ThemePalette,
        selectedMode: Binding<ExamMode>,
        selectedMinutes: Binding<Int>,
        onConfirmStart: @escaping (_ mode: ExamMode, _ minutes: Int) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.paperTitle = paperTitle
        self.pageCount = pageCount
        self.palette = palette
        self._selectedMode = selectedMode
        self._selectedMinutes = selectedMinutes
        self.onConfirmStart = onConfirmStart
        self.onCancel = onCancel
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(palette.theme == .dark ? 0.62 : 0.42)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("选择本次做题模式")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(palette.textPrimary)
                        Text("\(paperTitle) · 共 \(max(1, pageCount)) 页 · 退出返回将自动暂停计时并保存记录")
                            .font(.system(size: 12.5))
                            .foregroundColor(palette.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    if let onCancel {
                        Button {
                            onCancel()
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
                        .accessibilityLabel("关闭模式弹窗")
                    }
                }

                VStack(spacing: 10) {
                    modeOptionCard(
                        mode: .practice,
                        icon: "infinity",
                        subtitle: "不限时，正向记录实际活跃用时，中途返回自动暂停"
                    )
                    modeOptionCard(
                        mode: .strictExam,
                        icon: "lock.clock",
                        subtitle: "严格限定考试时间，倒计时结束自动锁定交卷"
                    )
                    modeOptionCard(
                        mode: .softExam,
                        icon: "alarm",
                        subtitle: "限定参考时间，超时红色提醒但不锁笔可继续作答"
                    )
                }

                if selectedMode != .practice {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("设定限时")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(palette.textSecondary)

                        HStack(spacing: 8) {
                            ForEach(minutePresets, id: \.self) { mins in
                                let isSelected = (selectedMinutes == mins)
                                Button {
                                    selectedMinutes = mins
                                } label: {
                                    Text("\(mins) 分钟")
                                        .font(.system(size: 13, weight: isSelected ? .bold : .medium))
                                        .monospacedDigit()
                                        .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(isSelected ? palette.activeBg : palette.muted)
                                        .cornerRadius(AppTheme.innerRadius)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                                .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("launch_minutes_\(mins)")
                            }
                        }
                    }
                }

                Button {
                    onConfirmStart(selectedMode, selectedMinutes)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                        Text("开始做题")
                            .font(.system(size: 15, weight: .bold))
                    }
                    .foregroundColor(palette.activeFg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(palette.activeBg)
                    .cornerRadius(AppTheme.innerRadius)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("launch_mode_start_btn")
            }
            .padding(22)
            .frame(maxWidth: 520)
            .background(palette.surface)
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(palette.border, lineWidth: 1.5)
            )
            .shadow(color: Color.black.opacity(0.32), radius: 24, x: 0, y: 10)
            .padding(24)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("exam_mode_launch_sheet")
    }

    private func modeOptionCard(mode: ExamMode, icon: String, subtitle: String) -> some View {
        let isSelected = (selectedMode == mode)
        return Button {
            selectedMode = mode
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                    .frame(width: 36, height: 36)
                    .background(isSelected ? palette.activeBg.opacity(0.22) : palette.surface)
                    .cornerRadius(8)

                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.label)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(isSelected ? palette.activeFg.opacity(0.86) : palette.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 6)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundColor(isSelected ? palette.activeFg : palette.textSecondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? palette.activeBg : palette.muted)
            .cornerRadius(AppTheme.innerRadius)
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                    .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("launch_mode_card_\(mode.rawValue)")
    }
}
