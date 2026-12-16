import Foundation

/// 变化趋势折线图切换维度
public enum TrendMetricKind: String, CaseIterable, Identifiable, Sendable {
    case avgQuestionDurationSec
    case avgEraseCount
    case dailyStudyMinutes

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .avgQuestionDurationSec: return "单题平均耗时(秒)"
        case .avgEraseCount: return "单题擦除次数"
        case .dailyStudyMinutes: return "每日刷题时长(分)"
        }
    }

    public var unitSuffix: String {
        switch self {
        case .avgQuestionDurationSec: return "s"
        case .avgEraseCount: return "次"
        case .dailyStudyMinutes: return "m"
        }
    }
}

public struct HeatmapDayCell: Codable, Equatable, Identifiable, Sendable {
    public let dateKey: String
    public let dayLabel: String
    public let monthDayLabel: String
    public let weekdayMondayFirst: Int
    public let sessionCount: Int
    public let studyMinutes: Int
    public let intensityLevel: Int
    public let isToday: Bool

    public var id: String { dateKey }
}

public struct ModuleBreakdownItem: Codable, Equatable, Identifiable, Sendable {
    public let moduleTag: String
    public let questionCount: Int
    public let shareRatio: Double
    public let avgDurationSec: Int
    public let avgEraseCount: Double
    public let topErrorTags: [String]

    public var id: String { moduleTag }
}

public struct TrendPoint: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: Double
}

public struct StudyDashboardMetrics: Equatable, Sendable {
    public let streakDays: Int
    public let checkedInToday: Bool
    public let totalSessions: Int
    public let totalStudyDurationSec: Int
    public let totalMistakeMemories: Int
    public let heatmapDays: [HeatmapDayCell]
    public let moduleBreakdowns: [ModuleBreakdownItem]
    public let trendSeries: [TrendMetricKind: [TrendPoint]]

    public var formattedTotalDuration: String {
        let mins = totalStudyDurationSec / 60
        if mins >= 60 {
            let h = mins / 60
            let m = mins % 60
            return m > 0 ? "\(h)h \(m)m" : "\(h)h"
        }
        if mins > 0 {
            return "\(mins) 分钟"
        }
        return totalStudyDurationSec > 0 ? "\(totalStudyDurationSec) 秒" : "0 分钟"
    }

    /// 纯原生聚合 PaperLibrary 场次快照 + LearningMemoryStore 错因台账（确定性可单测）
    public static func compute(
        snapshots: [SessionSnapshot],
        ledger: [MistakeLedgerEntry],
        calendar: Calendar = Self.defaultCalendar,
        now: Date = Date()
    ) -> StudyDashboardMetrics {
        let todayStart = calendar.startOfDay(for: now)
        let dayFormatter = Self.makeDateFormatter(format: "yyyy-MM-dd", calendar: calendar)
        let monthDayFormatter = Self.makeDateFormatter(format: "MM/dd", calendar: calendar)

        var sessionsByDay: [String: Int] = [:]
        var secondsByDay: [String: Int] = [:]
        var activeDaysSet: Set<String> = []
        var totalDurationSec = 0

        for snap in snapshots {
            let durSec = estimateSessionDurationSec(snap)
            totalDurationSec += durSec
            let anchorMs = snap.session.startTs ?? snap.updatedAt
            let date = Date(timeIntervalSince1970: TimeInterval(anchorMs) / 1000.0)
            let key = dayFormatter.string(from: calendar.startOfDay(for: date))
            sessionsByDay[key, default: 0] += 1
            secondsByDay[key, default: 0] += durSec
            activeDaysSet.insert(key)
        }

        for entry in ledger {
            let date = Date(timeIntervalSince1970: TimeInterval(entry.createdAt) / 1000.0)
            let key = dayFormatter.string(from: calendar.startOfDay(for: date))
            activeDaysSet.insert(key)
            if sessionsByDay[key] == nil {
                secondsByDay[key, default: 0] += max(0, entry.durationSec)
            }
        }

        let todayKey = dayFormatter.string(from: todayStart)
        let checkedInToday = activeDaysSet.contains(todayKey)

        // 连续打卡天数：若今日有记录则从今日往前连数；否则若昨日有记录则从昨日往前连数；否则为 0
        var streak = 0
        var cursorDate: Date? = checkedInToday
            ? todayStart
            : calendar.date(byAdding: .day, value: -1, to: todayStart).flatMap { activeDaysSet.contains(dayFormatter.string(from: $0)) ? $0 : nil }

        while let day = cursorDate {
            let key = dayFormatter.string(from: day)
            guard activeDaysSet.contains(key) else { break }
            streak += 1
            cursorDate = calendar.date(byAdding: .day, value: -1, to: day)
        }

        // 近 28 天热力日历（最旧 -> 最新）
        var heatmap: [HeatmapDayCell] = []
        heatmap.reserveCapacity(28)
        for offset in stride(from: -27, through: 0, by: 1) {
            let dayDate = calendar.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
            let key = dayFormatter.string(from: dayDate)
            let sCount = sessionsByDay[key, default: 0]
            let secs = secondsByDay[key, default: 0]
            let mins = secs > 0 ? max(1, Int((Double(secs) / 60.0).rounded())) : 0
            let isActive = activeDaysSet.contains(key)
            let intensity: Int
            if !isActive {
                intensity = 0
            } else if mins >= 60 || sCount >= 3 {
                intensity = 4
            } else if mins >= 35 || sCount >= 2 {
                intensity = 3
            } else if mins >= 15 {
                intensity = 2
            } else {
                intensity = 1
            }

            let sysWeekday = calendar.component(.weekday, from: dayDate) // 1=Sun, 2=Mon...7=Sat
            let monFirst = ((sysWeekday + 5) % 7) + 1
            let dayNum = calendar.component(.day, from: dayDate)
            heatmap.append(HeatmapDayCell(
                dateKey: key,
                dayLabel: "\(dayNum)",
                monthDayLabel: monthDayFormatter.string(from: dayDate),
                weekdayMondayFirst: monFirst,
                sessionCount: sCount,
                studyMinutes: mins,
                intensityLevel: intensity,
                isToday: offset == 0
            ))
        }

        // 做题类型分布（模块维度）
        let breakdowns = buildModuleBreakdowns(snapshots: snapshots, ledger: ledger)

        // 变化趋势 3 维序列
        let trends = buildTrendSeries(
            snapshots: snapshots,
            ledger: ledger,
            heatmap: heatmap,
            calendar: calendar,
            dayFormatter: dayFormatter,
            monthDayFormatter: monthDayFormatter
        )

        return StudyDashboardMetrics(
            streakDays: streak,
            checkedInToday: checkedInToday,
            totalSessions: snapshots.count,
            totalStudyDurationSec: totalDurationSec,
            totalMistakeMemories: ledger.count,
            heatmapDays: heatmap,
            moduleBreakdowns: breakdowns,
            trendSeries: trends
        )
    }

    public static func estimateSessionDurationSec(_ snap: SessionSnapshot) -> Int {
        if let activeMs = snap.session.accumulatedActiveMs {
            return min(6 * 3600, Int((Double(max(0, activeMs)) / 1000.0).rounded()))
        }
        guard let start = snap.session.startTs else { return 0 }
        let lastEventTs = snap.events.map(\.ts).max() ?? start
        let endAnchor = snap.session.endTs ?? max(lastEventTs, snap.updatedAt)
        let diffMs = max(0, endAnchor - start)
        return min(6 * 3600, Int((Double(diffMs) / 1000.0).rounded()))
    }

    private static func buildModuleBreakdowns(
        snapshots: [SessionSnapshot],
        ledger: [MistakeLedgerEntry]
    ) -> [ModuleBreakdownItem] {
        if !ledger.isEmpty {
            var grouped: [String: [MistakeLedgerEntry]] = [:]
            for entry in ledger {
                let tag = entry.moduleTag.trimmingCharacters(in: .whitespacesAndNewlines)
                grouped[tag.isEmpty ? "通用模块" : tag, default: []].append(entry)
            }
            let total = Double(max(1, ledger.count))
            return grouped.map { moduleTag, items in
                let avgDur = Int((Double(items.map(\.durationSec).reduce(0, +)) / Double(items.count)).rounded())
                let avgErase = Double(items.map(\.eraseCount).reduce(0, +)) / Double(items.count)
                var tagFreq: [String: Int] = [:]
                for item in items {
                    for t in item.errorTags where !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        tagFreq[t, default: 0] += 1
                    }
                }
                let topTags = tagFreq.sorted {
                    if $0.value != $1.value { return $0.value > $1.value }
                    return $0.key < $1.key
                }.prefix(2).map(\.key)

                return ModuleBreakdownItem(
                    moduleTag: moduleTag,
                    questionCount: items.count,
                    shareRatio: Double(items.count) / total,
                    avgDurationSec: avgDur,
                    avgEraseCount: (avgErase * 10.0).rounded() / 10.0,
                    topErrorTags: topTags
                )
            }
            .sorted {
                if $0.questionCount != $1.questionCount { return $0.questionCount > $1.questionCount }
                return $0.moduleTag < $1.moduleTag
            }
        }

        guard !snapshots.isEmpty else { return [] }
        let totalSecs = snapshots.map(estimateSessionDurationSec).reduce(0, +)
        let qCount = max(snapshots.count, snapshots.map { max(1, $0.questionIds.count) }.reduce(0, +))
        let totalErases = snapshots.reduce(0) { acc, snap in
            acc + snap.events.filter {
                if case .erase = $0.payload { return true }
                return false
            }.count
        }
        return [
            ModuleBreakdownItem(
                moduleTag: "行测综合练习",
                questionCount: qCount,
                shareRatio: 1.0,
                avgDurationSec: max(1, totalSecs / max(1, qCount)),
                avgEraseCount: ((Double(totalErases) / Double(max(1, qCount))) * 10.0).rounded() / 10.0,
                topErrorTags: ["暂未记录 AI 错因"]
            )
        ]
    }

    private static func buildTrendSeries(
        snapshots: [SessionSnapshot],
        ledger: [MistakeLedgerEntry],
        heatmap: [HeatmapDayCell],
        calendar: Calendar,
        dayFormatter: DateFormatter,
        monthDayFormatter: DateFormatter
    ) -> [TrendMetricKind: [TrendPoint]] {
        let dailyPoints: [TrendPoint] = heatmap.suffix(10).map { cell in
            TrendPoint(id: "day_\(cell.dateKey)", label: cell.monthDayLabel, value: Double(cell.studyMinutes))
        }

        let sortedLedger = ledger.sorted { $0.createdAt < $1.createdAt }
        var durationPoints: [TrendPoint] = []
        var erasePoints: [TrendPoint] = []

        if !sortedLedger.isEmpty {
            // 按日分组；如果全在同一天则按逐题序列展示变化
            var dayBuckets: [String: (label: String, items: [MistakeLedgerEntry])] = [:]
            var orderedKeys: [String] = []
            for item in sortedLedger {
                let date = Date(timeIntervalSince1970: TimeInterval(item.createdAt) / 1000.0)
                let key = dayFormatter.string(from: calendar.startOfDay(for: date))
                if dayBuckets[key] == nil {
                    orderedKeys.append(key)
                    dayBuckets[key] = (monthDayFormatter.string(from: date), [])
                }
                dayBuckets[key]?.items.append(item)
            }

            if orderedKeys.count >= 2 {
                for key in orderedKeys.suffix(10) {
                    guard let bucket = dayBuckets[key] else { continue }
                    let avgDur = Double(bucket.items.map(\.durationSec).reduce(0, +)) / Double(bucket.items.count)
                    let avgErase = Double(bucket.items.map(\.eraseCount).reduce(0, +)) / Double(bucket.items.count)
                    durationPoints.append(TrendPoint(id: "dur_\(key)", label: bucket.label, value: (avgDur * 10).rounded() / 10))
                    erasePoints.append(TrendPoint(id: "era_\(key)", label: bucket.label, value: (avgErase * 10).rounded() / 10))
                }
            } else {
                for (idx, item) in sortedLedger.suffix(10).enumerated() {
                    let lbl = "第\(idx + 1)题"
                    durationPoints.append(TrendPoint(id: "dur_\(item.id)", label: lbl, value: Double(item.durationSec)))
                    erasePoints.append(TrendPoint(id: "era_\(item.id)", label: lbl, value: Double(item.eraseCount)))
                }
            }
        } else if !snapshots.isEmpty {
            let sortedSnaps = snapshots.sorted { ($0.session.startTs ?? $0.updatedAt) < ($1.session.startTs ?? $1.updatedAt) }
            for (idx, snap) in sortedSnaps.suffix(10).enumerated() {
                let dur = estimateSessionDurationSec(snap)
                let qDiv = max(1, snap.questionIds.count)
                let eraseCnt = snap.events.filter {
                    if case .erase = $0.payload { return true }
                    return false
                }.count
                let anchorMs = snap.session.startTs ?? snap.updatedAt
                let lbl = monthDayFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(anchorMs) / 1000.0))
                durationPoints.append(TrendPoint(id: "sd_\(idx)", label: lbl, value: Double(dur / qDiv)))
                erasePoints.append(TrendPoint(id: "se_\(idx)", label: lbl, value: Double(eraseCnt) / Double(qDiv)))
            }
        }

        return [
            .avgQuestionDurationSec: durationPoints,
            .avgEraseCount: erasePoints,
            .dailyStudyMinutes: dailyPoints
        ]
    }

    public static let defaultCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "zh_CN")
        cal.firstWeekday = 2
        return cal
    }()

    public static func makeDateFormatter(format: String, calendar: Calendar) -> DateFormatter {
        let fmt = DateFormatter()
        fmt.calendar = calendar
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = format
        return fmt
    }
}
