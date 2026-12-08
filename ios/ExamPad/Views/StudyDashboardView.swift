import SwiftUI

/// 主界面 2 · 学情统计：KPI 卡片 + 近 28 天打卡热力日历 + 做题类型分布 + 纯原生 SwiftUI Canvas 趋势折线图
public struct StudyDashboardView: View {
    @ObservedObject public var library: PaperLibrary
    @ObservedObject public var memoryStore: LearningMemoryStore
    @ObservedObject public var themeSettings: ThemeSettings

    @State private var selectedTrend: TrendMetricKind = .avgQuestionDurationSec

    public init(
        library: PaperLibrary,
        memoryStore: LearningMemoryStore,
        themeSettings: ThemeSettings
    ) {
        self.library = library
        self.memoryStore = memoryStore
        self.themeSettings = themeSettings
    }

    private var palette: ThemePalette {
        themeSettings.palette
    }

    public var body: some View {
        let snapshots = library.loadAllSessionSnapshots()
        let metrics = StudyDashboardMetrics.compute(
            snapshots: snapshots,
            ledger: memoryStore.ledger
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                headerRow(metrics: metrics)
                kpiGrid(metrics: metrics)

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        heatmapCard(metrics: metrics)
                            .frame(maxWidth: .infinity)
                        moduleBreakdownCard(metrics: metrics)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(minWidth: 740)

                    VStack(alignment: .leading, spacing: 8) {
                        heatmapCard(metrics: metrics)
                        moduleBreakdownCard(metrics: metrics)
                    }
                }

                trendChartCard(metrics: metrics)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .background(palette.canvasBg.ignoresSafeArea())
    }

    private func headerRow(metrics: StudyDashboardMetrics) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("学情统计")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(palette.textPrimary)
                Text("自动汇总本地作答记录、打卡日历与跨 AI 错因台账")
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textSecondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(metrics.checkedInToday ? Color(hex: "#10B981") : palette.textSecondary)
                    .frame(width: 8, height: 8)
                Text(metrics.checkedInToday ? "今日已打卡" : "今日待打卡")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(palette.surface)
            .cornerRadius(AppTheme.innerRadius)
            .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
        }
    }

    private func kpiGrid(metrics: StudyDashboardMetrics) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                kpiCardsContent(metrics: metrics)
            }
            .frame(minWidth: 680)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12)
                ],
                spacing: 10
            ) {
                kpiCardsContent(metrics: metrics)
            }
        }
    }

    @ViewBuilder
    private func kpiCardsContent(metrics: StudyDashboardMetrics) -> some View {
        kpiCard(title: "连续打卡", value: "\(metrics.streakDays) 天", foot: metrics.checkedInToday ? "保持每日节奏" : "今日完成 1 题即可延续")
        kpiCard(title: "累计刷题场次", value: "\(metrics.totalSessions) 场", foot: "涵盖模考与自由练习")
        kpiCard(title: "累计刷题时长", value: metrics.formattedTotalDuration, foot: "单调时钟精准统计")
        kpiCard(title: "错题记忆档案", value: "\(metrics.totalMistakeMemories) 条", foot: "按模块持续沉淀防错规律")
    }

    private func kpiCard(title: String, value: String, foot: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(palette.textSecondary)
            Text(value)
                .font(.system(size: 22, weight: .bold))
                .monospacedDigit()
                .foregroundColor(palette.textPrimary)
            Text(foot)
                .font(.system(size: 11))
                .foregroundColor(palette.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    // MARK: - 打卡热力日历（近 28 天按周一到周日严格对齐）
    private func heatmapCard(metrics: StudyDashboardMetrics) -> some View {
        let firstWeekday = metrics.heatmapDays.first?.weekdayMondayFirst ?? 1
        let leadingPad = max(0, firstWeekday - 1)
        let weekdayHeaders = ["一", "二", "三", "四", "五", "六", "日"]

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("近 28 天打卡与用时日历")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Text("活跃 \(metrics.heatmapDays.filter { $0.intensityLevel > 0 }.count) / 28 天")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(palette.textSecondary)
            }

            HStack(spacing: 5) {
                ForEach(weekdayHeaders, id: \.self) { wd in
                    Text(wd)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.textSecondary)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 4) {
                ForEach(0..<leadingPad, id: \.self) { _ in
                    Color.clear
                        .frame(height: 22)
                }
                ForEach(metrics.heatmapDays) { cell in
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(heatmapFillColor(level: cell.intensityLevel))
                        Text(cell.dayLabel)
                            .font(.system(size: 11, weight: cell.isToday ? .bold : .medium))
                            .monospacedDigit()
                            .foregroundColor(heatmapTextColor(level: cell.intensityLevel))
                    }
                    .frame(height: 22)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(cell.isToday ? Color(hex: "#2563EB") : palette.border.opacity(0.6), lineWidth: cell.isToday ? 1.8 : 0.8)
                    )
                }
            }

            HStack(spacing: 6) {
                Spacer()
                Text("少")
                    .font(.system(size: 10.5))
                    .foregroundColor(palette.textSecondary)
                ForEach(0...4, id: \.self) { lvl in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(heatmapFillColor(level: lvl))
                        .frame(width: 13, height: 13)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.border.opacity(0.6), lineWidth: 0.6))
                }
                Text("多")
                    .font(.system(size: 10.5))
                    .foregroundColor(palette.textSecondary)
            }
        }
        .padding(12)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    // MARK: - 做题类型与模块分布
    private func moduleBreakdownCard(metrics: StudyDashboardMetrics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("做题类型分布（按模块与错因）")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Text("\(metrics.moduleBreakdowns.count) 类模块")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundColor(palette.textSecondary)
            }

            if metrics.moduleBreakdowns.isEmpty {
                VStack(spacing: 6) {
                    Text("暂无模块统计记录")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.textPrimary)
                    Text("完成做题或将 AI 复盘结论存入学习记忆后，会自动归纳各题型平均耗时与高频错因。")
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(metrics.moduleBreakdowns.prefix(4)) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.moduleTag)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(palette.textPrimary)
                                Text("\(item.questionCount) 题 · 均耗 \(item.avgDurationSec)s · 擦除 \(String(format: "%.1f", item.avgEraseCount)) 次")
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundColor(palette.textSecondary)
                                Spacer()
                                Text("\(Int((item.shareRatio * 100).rounded()))%")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundColor(palette.textPrimary)
                            }

                            GeometryReader { barGeo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(palette.muted)
                                        .frame(height: 8)
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(palette.theme == .dark ? Color(hex: "#60A5FA") : palette.activeBg)
                                        .frame(width: max(8, barGeo.size.width * CGFloat(item.shareRatio)), height: 8)
                                }
                            }
                            .frame(height: 8)

                            if !item.topErrorTags.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(item.topErrorTags, id: \.self) { tag in
                                        Text(tag)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(palette.textSecondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(palette.muted)
                                            .cornerRadius(4)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    // MARK: - 变化趋势折线图（纯原生 SwiftUI Canvas + Path）
    private func trendChartCard(metrics: StudyDashboardMetrics) -> some View {
        let points = metrics.trendSeries[selectedTrend] ?? []
        let accentColor = palette.theme == .dark ? Color(hex: "#60A5FA") : Color(hex: "#2563EB")

        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("变化趋势曲线")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Spacer()
                    trendPickerButtons
                }
                .frame(minWidth: 640)

                VStack(alignment: .leading, spacing: 8) {
                    Text("变化趋势曲线")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    trendPickerButtons
                }
            }

            if points.isEmpty {
                Text("暂无足够趋势点，完成更多场次或题目复盘后自动绘制曲线。")
                    .font(.system(size: 12))
                    .foregroundColor(palette.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                let rawMax = points.map(\.value).max() ?? 10
                let yMax = max(selectedTrend == .avgEraseCount ? 4.0 : 10.0, (rawMax * 1.18).rounded(.up))

                VStack(spacing: 6) {
                    Canvas { ctx, size in
                        let leftPad: CGFloat = 38
                        let rightPad: CGFloat = 18
                        let topPad: CGFloat = 18
                        let bottomPad: CGFloat = 14
                        let plotW = max(10, size.width - leftPad - rightPad)
                        let plotH = max(10, size.height - topPad - bottomPad)

                        // 水平参考虚线与 Y 轴刻度
                        for step in 0...3 {
                            let frac = CGFloat(step) / 3.0
                            let y = topPad + plotH * (1.0 - frac)
                            var grid = Path()
                            grid.move(to: CGPoint(x: leftPad, y: y))
                            grid.addLine(to: CGPoint(x: leftPad + plotW, y: y))
                            ctx.stroke(
                                grid,
                                with: .color(palette.border.opacity(0.85)),
                                style: StrokeStyle(lineWidth: 1, dash: step == 0 ? [] : [4, 4])
                            )

                            let labelVal = yMax * Double(frac)
                            let labelStr = labelVal >= 10 || labelVal == 0
                                ? "\(Int(labelVal.rounded()))"
                                : String(format: "%.1f", labelVal)
                            ctx.draw(
                                Text(labelStr)
                                    .font(.system(size: 10))
                                    .monospacedDigit()
                                    .foregroundColor(palette.textSecondary),
                                at: CGPoint(x: 18, y: y),
                                anchor: .center
                            )
                        }

                        let coords: [CGPoint] = points.enumerated().map { idx, pt in
                            let xFrac = points.count > 1 ? CGFloat(idx) / CGFloat(points.count - 1) : 0.5
                            let yFrac = CGFloat(min(1.0, max(0.0, pt.value / yMax)))
                            return CGPoint(
                                x: leftPad + xFrac * plotW,
                                y: topPad + plotH * (1.0 - yFrac)
                            )
                        }

                        if coords.count >= 2 {
                            var area = Path()
                            area.move(to: CGPoint(x: coords[0].x, y: topPad + plotH))
                            for pt in coords {
                                area.addLine(to: pt)
                            }
                            area.addLine(to: CGPoint(x: coords.last!.x, y: topPad + plotH))
                            area.closeSubpath()
                            ctx.fill(area, with: .color(accentColor.opacity(0.14)))

                            var line = Path()
                            line.move(to: coords[0])
                            for pt in coords.dropFirst() {
                                line.addLine(to: pt)
                            }
                            ctx.stroke(
                                line,
                                with: .color(accentColor),
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                            )
                        }

                        for (idx, pt) in coords.enumerated() {
                            let dotRect = CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
                            ctx.fill(Path(ellipseIn: dotRect), with: .color(accentColor))
                            ctx.stroke(Path(ellipseIn: dotRect), with: .color(palette.surface), lineWidth: 1.5)

                            let val = points[idx].value
                            let valText = (val.rounded() == val) ? "\(Int(val))" : String(format: "%.1f", val)
                            ctx.draw(
                                Text(valText)
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundColor(palette.textPrimary),
                                at: CGPoint(x: pt.x, y: max(8, pt.y - 12)),
                                anchor: .center
                            )
                        }
                    }
                    .frame(height: 106)

                    // X 轴日期/题目标签
                    HStack(spacing: 4) {
                        ForEach(points) { pt in
                            Text(pt.label)
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundColor(palette.textSecondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.leading, 32)
                    .padding(.trailing, 10)
                }
            }
        }
        .padding(10)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var trendPickerButtons: some View {
        HStack(spacing: 6) {
            ForEach(TrendMetricKind.allCases, id: \.self) { kind in
                trendPickerButton(for: kind)
            }
        }
    }

    private func trendPickerButton(for kind: TrendMetricKind) -> some View {
        let isSelected = (selectedTrend == kind)
        return Button {
            selectedTrend = kind
        } label: {
            Text(kind.label)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? palette.activeBg : palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func heatmapFillColor(level: Int) -> Color {
        if level <= 0 {
            return palette.muted
        }
        if palette.theme == .dark {
            switch level {
            case 1: return Color(hex: "#064E3B")
            case 2: return Color(hex: "#047857")
            case 3: return Color(hex: "#10B981")
            default: return Color(hex: "#34D399")
            }
        } else {
            switch level {
            case 1: return Color(hex: "#D1FAE5")
            case 2: return Color(hex: "#6EE7B7")
            case 3: return Color(hex: "#10B981")
            default: return Color(hex: "#047857")
            }
        }
    }

    private func heatmapTextColor(level: Int) -> Color {
        if level >= 3 {
            return palette.theme == .dark ? Color(hex: "#09090B") : Color.white
        }
        return level > 0 ? palette.textPrimary : palette.textSecondary
    }
}
