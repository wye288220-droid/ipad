import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PDFKit

extension ExamWorkspaceView {
    // MARK: - Popover 弹窗
    var timerPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("模考模式与交卷")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(palette.textPrimary)

            HStack(spacing: 6) {
                ForEach(ExamMode.allCases, id: \.self) { m in
                    let isSelected = (selectedModeDraft == m)
                    Button {
                        guard store.startTs == nil else { return }
                        selectedModeDraft = m
                        store.configureMode(m, minutes: selectedMinutesDraft)
                    } label: {
                        Text(m.label)
                            .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                            .lineLimit(1)
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                    .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.startTs != nil)
                    .opacity(store.startTs != nil && !isSelected ? 0.55 : 1.0)
                }
            }

            if selectedModeDraft != .practice && store.startTs == nil {
                HStack(spacing: 6) {
                    Text("限时")
                        .font(.system(size: 12))
                        .foregroundColor(palette.textSecondary)
                    Spacer()
                    ForEach([30, 60, 90, 120], id: \.self) { mins in
                        let isSelected = (selectedMinutesDraft == mins)
                        Button {
                            selectedMinutesDraft = mins
                            store.configureMode(selectedModeDraft, minutes: mins)
                        } label: {
                            Text("\(mins)m")
                                .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                                .monospacedDigit()
                                .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(isSelected ? palette.activeBg : palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                        .stroke(isSelected ? palette.activeBg : palette.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(spacing: 8) {
                if store.startTs == nil {
                    Button {
                        store.configureMode(selectedModeDraft, minutes: selectedMinutesDraft)
                        _ = store.start()
                        store.flush(force: true)
                        saveCurrentSessionToLibrary()
                        showTimerPopover = false
                        tickClock()
                        flashStatus("已开始计时（支持直接落笔写题）")
                    } label: {
                        Text("开始计时")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(palette.activeFg)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(palette.activeBg)
                            .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)
                } else if !store.ended {
                    Text(store.isPaused ? "计时已暂停（返回或落笔会自动续计）" : "计时进行中 · 退出返回将自动暂停")
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.textSecondary)

                    HStack(spacing: 8) {
                        Button {
                            if store.isPaused {
                                store.resumeTimer()
                                flashStatus("已继续计时")
                            } else {
                                store.pauseTimer()
                                flashStatus("已暂停计时")
                            }
                            store.flush(force: true)
                            saveCurrentSessionToLibrary()
                            tickClock()
                            showTimerPopover = false
                        } label: {
                            Text(store.isPaused ? "继续计时" : "暂停计时")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(store.isPaused ? palette.activeFg : palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(store.isPaused ? palette.activeBg : palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                        .stroke(store.isPaused ? palette.activeBg : palette.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            _ = store.end(reason: .manual)
                            store.flush(force: true)
                            saveCurrentSessionToLibrary()
                            try? store.persistence.clearSnapshot()
                            let sb = SceneStoryboardEngine.analyze(
                                events: store.events,
                                layoutMap: store.layoutMap,
                                strokeStyles: store.strokeStyles,
                                questionAnchors: store.loadedPDF?.questionAnchors ?? [],
                                questionIds: store.questionIds
                            )
                            let chLabel = store.chapterTitle.map { "\(store.paperTitle ?? "当前书本") · \($0)" }
                            LiveDocsStore.shared.refreshProgressState(
                                library: library,
                                typeMasteryStore: typeMasteryStore,
                                recentBreakdowns: sb.breakdowns,
                                latestChapterLabel: chLabel
                            )
                            showTimerPopover = false
                            tickClock()
                            flashStatus("已交卷，右下角可开启「左 PDF 右 AI」语音复盘或导出复盘包", durationSeconds: 3.5)
                            HubSyncService.shared.triggerAutoSyncIfEnabled(
                                library: library,
                                memoryStore: memoryStore,
                                latestQuestionId: store.activeQuestionId,
                                dueReviewCount: spacedReviewStore.dueItems().count
                            )
                        } label: {
                            Text("提前交卷")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(AppTheme.destructive)
                                .cornerRadius(AppTheme.innerRadius)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("early_submit_btn")
                    }
                } else {
                    VStack(spacing: 8) {
                        Text("本场已交卷（只读复盘态 · 笔迹已完整保留）")
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.textSecondary)

                        Button {
                            showTimerPopover = false
                            openSplitPDFAndAIReview()
                        } label: {
                            Text("打开左 PDF 右 AI 复盘")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(palette.activeFg)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(palette.activeBg)
                                .cornerRadius(AppTheme.innerRadius)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("open_split_ai_btn")

                        Button {
                            showTimerPopover = false
                            shareAnnotatedReviewPDFForAIApp()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("一键分享复盘 PDF 给 AI App")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundColor(palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                    .stroke(palette.border, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("share_review_pdf_ai_btn")

                        Button {
                            showTimerPopover = false
                            exportCurrentZip()
                        } label: {
                            Text("导出含底板复盘包 (ZIP)")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                        .stroke(palette.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            showTimerPopover = false
                            startNewBlankRedoRound()
                        } label: {
                            Text("新开一轮空白重做")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.innerRadius)
                                        .stroke(palette.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(palette.surface)
    }

    var morePopoverContent: some View {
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

                HStack(spacing: 6) {
                    Text("画布缩放")
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.textPrimary)
                    Spacer()
                    Button {
                        requestedZoom = CanvasCoords.clampZoom(viewport.zoom - 0.2)
                        zoomAdjustTrigger += 1
                    } label: {
                        Text("-")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(palette.textPrimary)
                            .frame(width: 30, height: 28)
                            .background(palette.muted)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        requestedZoom = 1.0
                        zoomAdjustTrigger += 1
                    } label: {
                        Text("\(Int((viewport.zoom * 100).rounded()))%")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundColor(palette.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(palette.muted)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        requestedZoom = CanvasCoords.clampZoom(viewport.zoom + 0.2)
                        zoomAdjustTrigger += 1
                    } label: {
                        Text("+")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(palette.textPrimary)
                            .frame(width: 30, height: 28)
                            .background(palette.muted)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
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
                        if store.ended {
                            openSplitPDFAndAIReview()
                        } else {
                            flashStatus("请先交卷后再进行 AI 复盘")
                        }
                    } label: {
                        HStack {
                            Image(systemName: "rectangle.split.2x1")
                                .font(.system(size: 13))
                                .frame(width: 18)
                            Text("打开左 PDF 右 AI 语音复盘")
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "mic.fill")
                                .font(.system(size: 11))
                        }
                        .foregroundColor(palette.activeFg)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)

                    Toggle("画布复盘叠加层", isOn: $showAIReviewOverlay)
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.textPrimary)
                        .tint(palette.activeBg)
                        .padding(.vertical, 2)

                    menuActionRow("底板与场景剧本预览", systemImage: "doc.text.image") {
                        showMorePopover = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            showStoryboardPreviewSheet = true
                        }
                    }

                    menuActionRow("AI 复盘工作台与设置", systemImage: "sparkles") {
                        showMorePopover = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            showAIReviewSheet = true
                        }
                    }

                    menuActionRow("新开一轮空白重做", systemImage: "arrow.counterclockwise") {
                        showMorePopover = false
                        startNewBlankRedoRound()
                    }

                    menuActionRow("可选答题卡 (1–135)", systemImage: "list.number") {
                        showMorePopover = false
                        showAnswerCardSheet = true
                    }
                    menuActionRow("导出含底板复盘包 (ZIP)", systemImage: "archivebox") {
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
    func topButton(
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

    func dockButton(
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

    func hairlineSep(scale: CGFloat) -> some View {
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

    var timerForegroundColor: Color {
        if store.locked || store.ended { return AppTheme.destructive }
        if store.startTs != nil && !store.isWithinTimeLimit() { return AppTheme.overtimeText }
        return palette.textPrimary
    }

    var timerBackgroundColor: Color {
        if store.locked || store.ended { return AppTheme.lockedBg }
        if store.startTs != nil && !store.isWithinTimeLimit() { return AppTheme.overtimeBg }
        return palette.muted
    }

    var timerBorderColor: Color {
        if store.locked || store.ended { return AppTheme.lockedBorder }
        if store.startTs != nil && !store.isWithinTimeLimit() { return AppTheme.overtimeBorder }
        return palette.border
    }

    // MARK: - 业务与文件导入导出逻辑
    func setupLifecycle() {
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

        if initialShowModeLaunchSheet {
            showModeLaunchSheet = true
        }

        if store.loadedPDF != nil {
            fitTrigger += 1
            applyDeepLinkLaunchOptionsIfNeeded()
            if ProcessInfo.processInfo.arguments.contains("-UITestV17SeedDemo"),
               inlineVoiceCard == nil,
               practiceMetadata.context == .regularPaper {
                seedInlineVoiceCardForUITestIfNeeded()
            } else if store.ended && !initialShowModeLaunchSheet {
                flashStatus("已恢复历史作答记录（只读复盘态 · 右下角或菜单可开启左 PDF 右 AI 复盘）", durationSeconds: 3.2)
            } else if store.isPaused && !store.ended && !initialShowModeLaunchSheet {
                flashStatus("已恢复上次进度（计时已暂停 · 落笔或点计时器继续）", durationSeconds: 3.0)
            }
            if ProcessInfo.processInfo.arguments.contains("-UITestV20StoryboardPreview") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    showStoryboardPreviewSheet = true
                }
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

    func tickClock() {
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
        if store.isPaused {
            timerDisplayText = String(format: "⏸ %02d:%02d", mins, secs)
        } else {
            timerDisplayText = String(format: "%02d:%02d", mins, secs)
        }

        // 30 秒节流增量落盘
        let flushRes = store.flush(force: false, intervalMs: 30_000)
        if flushRes.flushed > 0 {
            saveCurrentSessionToLibrary()
        }
    }

    func loadInitialPaperIfEmpty() {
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

    func loadStoredPaper(_ record: PaperRecord, forceNewSession: Bool) {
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

    func resumeStoredSession(_ summary: SessionSummary) {
        guard let snap = library.loadSessionSnapshot(sessionId: summary.sessionId) else {
            flashStatus("场次记录读取失败")
            return
        }
        restoreFromSnapshot(snap)
        flashStatus("已载入场次：\(summary.sessionId)")
    }

    func restoreFromSnapshot(_ snap: SessionSnapshot) {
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

    func handlePDFImportResult(_ result: Result<[URL], Error>) {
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

    func handleBackupImportResult(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let summary = try library.importBackupFile(
                at: url,
                liveDocsDirURL: LiveDocsStore.shared.directoryURL,
                memoryDirURL: memoryStore.directoryURL
            )
            if summary.liveDocsRestored > 0 {
                LiveDocsStore.shared.reload()
            }
            if summary.memoryFilesRestored > 0 {
                memoryStore.reload()
            }
            let skipNote = summary.skippedNewerSessions > 0 ? "（跳过 \(summary.skippedNewerSessions) 个本地较新场次）" : ""
            flashStatus("已恢复备份：新增试卷 \(summary.papersImported) 份，场次 \(summary.sessionsImported) 场\(skipNote)")
        } catch {
            flashStatus("备份恢复失败：\(error.localizedDescription)")
        }
    }

    func shareAnnotatedReviewPDFForAIApp() {
        do {
            let memCtx = memoryStore.learnerMemoryMarkdown
            let liveCtx = LiveDocsStore.shared.buildInjectedContext(memoryContext: memCtx)
            let pkg = try store.buildReviewSharePackage(
                liveDocsContext: liveCtx,
                answerExcerptProvider: { qNum in boundAnswerExcerptText(for: qNum) }
            )
            UIPasteboard.general.string = pkg.readmeMarkdown

            var activityItems: [Any] = []
            let tmpDir = FileManager.default.temporaryDirectory
            if let pdfData = pkg.annotatedPDFData {
                let pdfURL = tmpDir.appendingPathComponent("annotated_review.pdf")
                try pdfData.write(to: pdfURL, options: .atomic)
                activityItems.append(pdfURL)
            } else {
                let mdURL = tmpDir.appendingPathComponent("README_FOR_AI.md")
                try Data(pkg.readmeMarkdown.utf8).write(to: mdURL, options: .atomic)
                activityItems.append(mdURL)
            }

            presentSystemActivityShare(items: activityItems)
            let statusNote = pkg.annotatedPDFData != nil
                ? "已复制 README_FOR_AI.md 到剪贴板，请在分享面板直发 annotated_review.pdf 给 ChatGPT / Gemini"
                : "已复制完整复盘导读与 README_FOR_AI.md，可直接在 AI App 粘贴"
            inlineChatToast = statusNote
            flashStatus(statusNote, durationSeconds: 3.0)
        } catch {
            flashStatus("准备复盘分享失败：\(error.localizedDescription)")
        }
    }

    private func presentSystemActivityShare(items: [Any]) {
        guard !items.isEmpty else { return }
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first,
              var topVC = keyWindow.rootViewController else {
            return
        }
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        let activityVC = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let pop = activityVC.popoverPresentationController {
            pop.sourceView = topVC.view
            pop.sourceRect = CGRect(
                x: topVC.view.bounds.midX,
                y: max(60, topVC.view.bounds.minY + 120),
                width: 1,
                height: 1
            )
            pop.permittedArrowDirections = [.up]
        }
        topVC.present(activityVC, animated: true)
    }

    func exportCurrentZip() {
        do {
            let memCtx = memoryStore.learnerMemoryMarkdown
            let liveCtx = LiveDocsStore.shared.buildInjectedContext(memoryContext: memCtx)
            let zipData = try store.exportZipData(
                liveDocsContext: liveCtx,
                answerExcerptProvider: { qNum in boundAnswerExcerptText(for: qNum) }
            )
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

    func exportZipFromSummary(_ summary: SessionSummary) {
        guard let snap = library.loadSessionSnapshot(sessionId: summary.sessionId) else { return }
        var loaded: LoadedPDFPaper?
        if let hash = snap.session.paperHash,
           let pdfData = library.loadPaperData(paperHash: hash) {
            let chapterRange: ClosedRange<Int>? = {
                guard let cid = snap.session.chapterId,
                      let paper = library.papers.first(where: { $0.paperHash == hash }),
                      let chapter = paper.chapters.first(where: { $0.id == cid }) else {
                    return nil
                }
                return chapter.startPage...chapter.endPage
            }()
            loaded = PDFStripRenderer.loadPaper(
                pdfData: pdfData,
                title: snap.session.paperTitle ?? "试卷.pdf",
                paperHash: hash,
                seamless: seamlessMerge,
                pageRange: chapterRange
            )
        }
        let tempStore = SessionStore.fromSnapshot(snap)
        if let loaded {
            tempStore.applySnapshot(snap, loadedPDF: loaded)
        }
        let memCtx = memoryStore.learnerMemoryMarkdown
        let liveCtx = LiveDocsStore.shared.buildInjectedContext(memoryContext: memCtx)
        if let zipData = try? tempStore.exportZipData(
            liveDocsContext: liveCtx,
            answerExcerptProvider: { qNum in boundAnswerExcerptText(for: qNum) }
        ) {
            showLibrarySheet = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                exportDocument = BinaryExportDocument(data: zipData)
                exportFilename = "\(summary.sessionId).zip"
                exportContentType = .zip
                showFileExporter = true
            }
        }
    }

    func exportLibraryBackup() {
        do {
            let archiveURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("exampad_library_backup.zip")
            try library.exportBackupArchive(
                to: archiveURL,
                liveDocsDirURL: LiveDocsStore.shared.directoryURL,
                memoryDirURL: memoryStore.directoryURL
            )
            showLibrarySheet = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                exportDocument = BinaryExportDocument(fileURL: archiveURL)
                exportFilename = "exampad_library_backup.zip"
                exportContentType = .zip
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
}
