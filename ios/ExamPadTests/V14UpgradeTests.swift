import XCTest
import PencilKit
import UIKit
@testable import ExamPad

final class V14UpgradeTests: XCTestCase {
    // 1. v1.4 StudyDashboardMetrics：连续打卡、28天热力日历、模块分布与三维度趋势曲线单测
    func testStudyDashboardMetricsStreakHeatmapModulesAndTrends() throws {
        var cal = StudyDashboardMetrics.defaultCalendar
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15, minute: 0))!

        func makeSnap(id: String, daysAgo: Int, durationMin: Int, qCount: Int = 3, erases: Int = 1) -> SessionSnapshot {
            let day = cal.date(byAdding: .day, value: -daysAgo, to: now)!
            let startMs = Int64((day.timeIntervalSince1970 * 1000.0).rounded())
            let endMs = startMs + Int64(durationMin * 60 * 1000)
            let meta = SessionMeta(
                sessionId: id,
                mode: .practice,
                startTs: startMs,
                endTs: endMs,
                endReason: .manual,
                timeLimitMs: nil,
                paperHash: "hash_\(id)",
                paperTitle: "测试卷_\(id).pdf",
                layoutMap: [],
                strokeStyles: [:],
                answerInputMode: "handwriting_ai"
            )
            var evs: [ExamEvent] = [
                ExamEvent(eventId: "s_\(id)", seq: 1, ts: startMs, type: .sessionStart, payload: .sessionStart(mode: .practice, timeLimitMs: nil))
            ]
            for idx in 0..<erases {
                evs.append(ExamEvent(
                    eventId: "er_\(id)_\(idx)",
                    seq: idx + 2,
                    ts: startMs + Int64((idx + 1) * 10_000),
                    type: .erase,
                    payload: .erase(eraseId: "e_\(idx)", rect: [0, 0, 10, 10], erasedStrokeIds: ["st_\(idx)"])
                ))
            }
            evs.append(ExamEvent(eventId: "end_\(id)", seq: evs.count + 1, ts: endMs, type: .sessionEnd, payload: .sessionEnd(reason: .manual)))
            return SessionSnapshot(
                session: meta,
                questionIds: (1...qCount).map { String(format: "q%03d", $0) },
                events: evs,
                flushedAtTs: endMs,
                updatedAt: endMs
            )
        }

        // 连续 4 天（0, -1, -2, -3），断一天后 -5 还有 1 场（不计入当前连续天数）
        let snaps = [
            makeSnap(id: "s0", daysAgo: 0, durationMin: 30),
            makeSnap(id: "s1", daysAgo: 1, durationMin: 40),
            makeSnap(id: "s2", daysAgo: 2, durationMin: 20),
            makeSnap(id: "s3", daysAgo: 3, durationMin: 70),
            makeSnap(id: "s5", daysAgo: 5, durationMin: 25)
        ]

        func ledgerAt(daysAgo: Int, module: String, dur: Int, erases: Int, tag: String) -> MistakeLedgerEntry {
            let day = cal.date(byAdding: .day, value: -daysAgo, to: now)!
            let ts = Int64((day.timeIntervalSince1970 * 1000.0).rounded())
            return MistakeLedgerEntry(
                createdAt: ts,
                paperHash: "hash_1",
                paperTitle: "测试卷.pdf",
                questionLabel: "第 1 题",
                moduleTag: module,
                errorTags: [tag],
                durationSec: dur,
                pauseCount: 1,
                eraseCount: erases,
                summary: "摘要",
                takeaway: "要点"
            )
        }

        let ledger = [
            ledgerAt(daysAgo: 2, module: "资料分析", dur: 70, erases: 3, tag: "方向看反"),
            ledgerAt(daysAgo: 1, module: "资料分析", dur: 50, erases: 1, tag: "截位偏差"),
            ledgerAt(daysAgo: 1, module: "数量关系", dur: 90, erases: 2, tag: "未设特值"),
            ledgerAt(daysAgo: 0, module: "判断推理", dur: 40, erases: 0, tag: "因果倒置")
        ]

        let metrics = StudyDashboardMetrics.compute(
            snapshots: snaps,
            ledger: ledger,
            calendar: cal,
            now: now
        )

        XCTAssertEqual(metrics.streakDays, 4)
        XCTAssertTrue(metrics.checkedInToday)
        XCTAssertEqual(metrics.totalSessions, 5)
        XCTAssertEqual(metrics.totalStudyDurationSec, (30 + 40 + 20 + 70 + 25) * 60)
        XCTAssertEqual(metrics.totalMistakeMemories, 4)

        XCTAssertEqual(metrics.heatmapDays.count, 28)
        XCTAssertEqual(metrics.heatmapDays.last?.isToday, true)
        XCTAssertGreaterThan(metrics.heatmapDays.last?.intensityLevel ?? 0, 0)
        // day -3 had 70m -> level 4
        XCTAssertEqual(metrics.heatmapDays[24].intensityLevel, 4)
        // day -4 had no activity -> level 0
        XCTAssertEqual(metrics.heatmapDays[23].intensityLevel, 0)

        XCTAssertEqual(metrics.moduleBreakdowns.count, 3)
        XCTAssertEqual(metrics.moduleBreakdowns.first?.moduleTag, "资料分析")
        XCTAssertEqual(metrics.moduleBreakdowns.first?.questionCount, 2)
        XCTAssertEqual(metrics.moduleBreakdowns.first?.avgDurationSec, 60)
        XCTAssertEqual(metrics.moduleBreakdowns.first?.shareRatio ?? 0, 0.5, accuracy: 0.001)

        XCTAssertEqual(metrics.trendSeries[.avgQuestionDurationSec]?.count, 3)
        XCTAssertEqual(metrics.trendSeries[.avgEraseCount]?.count, 3)
        XCTAssertEqual(metrics.trendSeries[.dailyStudyMinutes]?.count, 10)
        XCTAssertEqual(metrics.trendSeries[.dailyStudyMinutes]?.last?.value, 30)

        // 若今日暂无打卡但昨日有打卡，连续天数仍保留昨日为止的连续记录；两者都无则归 0
        let yesterdayOnly = StudyDashboardMetrics.compute(
            snapshots: [makeSnap(id: "sy", daysAgo: 1, durationMin: 15)],
            ledger: [],
            calendar: cal,
            now: now
        )
        XCTAssertEqual(yesterdayOnly.streakDays, 1)
        XCTAssertFalse(yesterdayOnly.checkedInToday)

        let brokenStreak = StudyDashboardMetrics.compute(
            snapshots: [makeSnap(id: "sb", daysAgo: 2, durationMin: 15)],
            ledger: [],
            calendar: cal,
            now: now
        )
        XCTAssertEqual(brokenStreak.streakDays, 0)
    }

    // 2. v1.4 黑夜模式 PKCanvasView 禁用隐式反色 + 原生 .fountainPen 钢笔笔锋与 JSONL 契约零污染单测
    @MainActor
    func testDarkModePKCanvasOverrideFountainPenAndSchemaCleanliness() throws {
        let canvas = PKCanvasView()
        InfiniteExamCanvasView.configurePKCanvasAppearance(canvas)
        XCTAssertEqual(canvas.overrideUserInterfaceStyle, .light, "必须显式锁为 .light 防止黑夜模式二次反白变黑")

        let darkPalette = AppTheme.palette(for: .dark)
        let fineTool = InfiniteExamCanvasView.makeInkingTool(slot: .fine, boldColorHex: "#111827", palette: darkPalette)
        XCTAssertEqual(fineTool.inkType, .fountainPen)
        XCTAssertEqual(fineTool.width, 2.2, accuracy: 0.01)

        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(fineTool.color.getRed(&r, green: &g, blue: &b, alpha: &a))
        XCTAssertGreaterThan(r, 0.85, "黑夜细笔必须是高亮度柔白墨色，不可变黑")
        XCTAssertGreaterThan(g, 0.85)
        XCTAssertGreaterThan(b, 0.85)

        let boldWhiteTool = InfiniteExamCanvasView.makeInkingTool(slot: .bold, boldColorHex: "#111827", palette: darkPalette)
        XCTAssertEqual(boldWhiteTool.inkType, .fountainPen)
        XCTAssertEqual(boldWhiteTool.width, 4.2, accuracy: 0.01)
        XCTAssertTrue(boldWhiteTool.color.getRed(&r, green: &g, blue: &b, alpha: &a))
        XCTAssertGreaterThan(r, 0.90, "黑夜粗笔选择白点后必须是真实纯白")
        XCTAssertGreaterThan(g, 0.90)
        XCTAssertGreaterThan(b, 0.90)

        let store = SessionStore(mode: .practice, timeLimitMs: nil)
        let samples = [
            StrokeSample(ts: 1000, x: 700, y: 200, f: 0.25),
            StrokeSample(ts: 1020, x: 720, y: 204, f: 0.70),
            StrokeSample(ts: 1040, x: 745, y: 208, f: 1.15),
            StrokeSample(ts: 1060, x: 770, y: 210, f: 1.00),
            StrokeSample(ts: 1080, x: 795, y: 214, f: 0.55),
            StrokeSample(ts: 1100, x: 815, y: 218, f: 0.20)
        ]
        let style = PenSlot.bold.defaultStyle(boldColorHex: "#111827")
        XCTAssertTrue(store.addStroke(samples: samples, style: style).isOK)

        let rec = try XCTUnwrap(store.state.activeStrokes.first)
        let pkStroke = try XCTUnwrap(InfiniteExamCanvasView.buildPKStroke(from: rec, style: style, palette: darkPalette))
        XCTAssertEqual(pkStroke.ink.inkType, .fountainPen)
        XCTAssertTrue(pkStroke.ink.color.getRed(&r, green: &g, blue: &b, alpha: &a))
        XCTAssertGreaterThan(r, 0.90)

        // 起笔与收笔锥度应显著细于中段压感加粗处（钢笔笔锋）
        let startW = pkStroke.path[0].size.width
        let midW = pkStroke.path[2].size.width
        let endW = pkStroke.path[5].size.width
        XCTAssertLessThan(startW, midW)
        XCTAssertLessThan(endW, midW)

        // 验证 events.jsonl 不含任何 UI 主题色或 PencilKit 内部字段
        let jsonl = String(data: try store.exportEventsJsonlData(), encoding: .utf8) ?? ""
        XCTAssertFalse(jsonl.contains("fountainPen"))
        XCTAssertFalse(jsonl.contains("#F4F4F5"))
        XCTAssertFalse(jsonl.contains("overrideUserInterfaceStyle"))
    }
}
