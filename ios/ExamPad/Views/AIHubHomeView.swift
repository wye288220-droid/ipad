import SwiftUI
import UIKit

/// 主界面 3 · 模型与记忆：三通道模型配置 + 护眼主题与手写偏好 + 跨 AI 学习记忆与复盘档案
public struct AIHubHomeView: View {
    @ObservedObject public var themeSettings: ThemeSettings
    @ObservedObject public var memoryStore: LearningMemoryStore
    @ObservedObject public var reportStore: AIReportStore

    @State private var config: AIReviewConfig = AIReviewConfig.loadSaved()
    @State private var uiScalePreset: UIScalePreset = UIScalePreset.loadSaved()
    @State private var seamlessMerge: Bool = SeamlessMergeSettings.isEnabled()
    @State private var pencilOnly: Bool = PencilOnlySettings.isEnabled()
    @State private var customNotesDraft: String = ""
    @State private var memoryToast: String?

    public init(
        themeSettings: ThemeSettings,
        memoryStore: LearningMemoryStore,
        reportStore: AIReportStore
    ) {
        self.themeSettings = themeSettings
        self.memoryStore = memoryStore
        self.reportStore = reportStore
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow
                AIConfigEditorView(config: $config, palette: palette, sideBySideThreshold: 640)

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        appearanceAndPenCard
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        crossAIMemoryOverviewCard
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .frame(minWidth: 720)

                    VStack(alignment: .leading, spacing: 14) {
                        appearanceAndPenCard
                        crossAIMemoryOverviewCard
                    }
                }
            }
            .padding(20)
        }
        .background(palette.canvasBg.ignoresSafeArea())
        .onAppear {
            config = AIReviewConfig.loadSaved()
            uiScalePreset = UIScalePreset.loadSaved()
            seamlessMerge = SeamlessMergeSettings.isEnabled()
            pencilOnly = PencilOnlySettings.isEnabled()
            customNotesDraft = memoryStore.userCustomNotes
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("模型与记忆")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(palette.textPrimary)
                Text("集中配置 CLI 网关 / API 直连 / 官方 App 通道，全局护眼主题与跨 AI 通用学习记忆")
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textSecondary)
            }
            Spacer()
            Text("当前通道：\(config.preferredMode.shortLabel)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(palette.activeFg)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
        }
    }

    private var appearanceAndPenCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("护眼主题与全局书写偏好")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(palette.textPrimary)

            VStack(alignment: .leading, spacing: 5) {
                Text("护眼外观（全 App + PDF 纸面同步切换）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 8) {
                    ForEach(AppAppearanceTheme.allCases) { item in
                        let selected = themeSettings.theme == item
                        Button {
                            themeSettings.theme = item
                        } label: {
                            Text(item.label)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .foregroundColor(selected ? palette.activeFg : palette.textPrimary)
                                .background(selected ? palette.activeBg : palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.label)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("工作区栏位缩放比例")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 8) {
                    ForEach(UIScalePreset.allCases) { preset in
                        let selected = uiScalePreset == preset
                        Button {
                            uiScalePreset = preset
                            preset.save()
                        } label: {
                            Text(preset.label)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .foregroundColor(selected ? palette.activeFg : palette.textPrimary)
                                .background(selected ? palette.activeBg : palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider().background(palette.border)

            Toggle("仅 Apple Pencil 写（手指单指直拖画布）", isOn: $pencilOnly)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .tint(palette.activeBg)
                .onChange(of: pencilOnly) { _, val in
                    PencilOnlySettings.setEnabled(val)
                }

            Toggle("无缝融合成一整张纸（自动去页码裁白边）", isOn: $seamlessMerge)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .tint(palette.activeBg)
                .onChange(of: seamlessMerge) { _, val in
                    SeamlessMergeSettings.setEnabled(val)
                }
        }
        .padding(14)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var crossAIMemoryOverviewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("跨 AI 学习记忆与历史复盘")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text("单题对话 \(memoryStore.threads.count) 题 · 错因台账 \(memoryStore.ledger.count) 条 · 历史报告 \(reportStore.reports.count) 份")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundColor(palette.textSecondary)
                }
                Spacer()
                Button("复制全部记忆") {
                    UIPasteboard.general.string = memoryStore.learnerMemoryMarkdown
                    memoryToast = "已复制 learner_memory.md 到剪贴板"
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                .buttonStyle(.plain)
            }

            HStack {
                Text("个人置顶备考规律（每次 AI 对话自动注入）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                Spacer()
                Button("保存记忆") {
                    try? memoryStore.saveUserCustomNotes(customNotesDraft)
                    memoryToast = "已保存个人备考记忆"
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(palette.activeFg)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(palette.activeBg)
                .cornerRadius(AppTheme.innerRadius)
                .buttonStyle(.plain)
            }

            TextEditor(text: $customNotesDraft)
                .font(.system(size: 12))
                .foregroundColor(palette.textPrimary)
                .scrollContentBackground(.hidden)
                .frame(height: 66)
                .padding(6)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

            if let latest = memoryStore.ledger.first {
                VStack(alignment: .leading, spacing: 3) {
                    Text("最近错因台账：\(latest.moduleTag) · \(latest.questionLabel)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Text(latest.takeaway)
                        .font(.system(size: 11))
                        .foregroundColor(palette.textSecondary)
                        .lineLimit(2)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
            }

            if let memoryToast {
                Text(memoryToast)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.textPrimary)
            }
        }
        .padding(14)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }
}
