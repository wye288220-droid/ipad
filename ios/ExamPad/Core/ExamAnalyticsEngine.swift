import Foundation
import CoreGraphics

/// 复盘分析范围：整场复盘或单题聚焦复盘
public enum AIReviewScope: Equatable, Hashable, Sendable {
    case fullSession
    case singleQuestion(String)

    public var label: String {
        switch self {
        case .fullSession:
            return "整场复盘"
        case .singleQuestion(let qid):
            return "单题 \(qid.uppercased())"
        }
    }
}

public struct LongPauseEvent: Equatable, Identifiable, Sendable {
    public let eventId: String
    public let questionId: String?
    public let startTs: Int64
    public let endTs: Int64
    public let durationMs: Int64

    public var id: String { eventId }
}

public struct EraseHotspot: Equatable, Identifiable, Sendable {
    public let id: String
    public let rect: [Double]
    public let count: Int
    public let eventIds: [String]
    public let questionId: String?

    public var cgRect: CGRect {
        guard rect.count >= 4 else { return .zero }
        return CGRect(x: rect[0], y: rect[1], width: max(1, rect[2] - rect[0]), height: max(1, rect[3] - rect[1]))
    }
}

public struct AnswerRevision: Equatable, Identifiable, Sendable {
    public let eventId: String
    public let ts: Int64
    public let questionId: String
    public let fromOption: AnswerOption?
    public let toOption: AnswerOption?
    public let withinTimeLimit: Bool

    public var id: String { eventId }
}

public struct QuestionDurationStat: Equatable, Identifiable, Sendable {
    public let questionId: String
    public let durationMs: Int64
    public let segmentCount: Int

    public var id: String { questionId }
}

public struct AnalyticsStrokeItem: Equatable, Identifiable, Sendable {
    public let strokeId: String
    public let eventId: String
    public let questionId: String?
    public let startTs: Int64
    public let endTs: Int64
    public let layer: StrokeLayer
    public let samples: [StrokeSample]
    public let style: StrokeStyleMeta?
    public let isErased: Bool
    public let isUndone: Bool

    public var id: String { strokeId }
}

public struct AnalyticsEraseItem: Equatable, Identifiable, Sendable {
    public let eventId: String
    public let eraseId: String
    public let ts: Int64
    public let questionId: String?
    public let rect: [Double]
    public let erasedStrokeIds: [String]

    public var id: String { eventId }
}

public struct ExamAnalyticsSummary: Equatable, Sendable {
    public let sessionId: String
    public let paperTitle: String
    public let mode: ExamMode
    public let scope: AIReviewScope
    public let totalDurationMs: Int64
    public let questionDurations: [String: Int64]
    public let questionDurationList: [QuestionDurationStat]
    public let activeStrokeCount: Int
    public let erasedStrokeCount: Int
    public let undoCount: Int
    public let crossQuestionEraseCount: Int
    public let longPauses: [LongPauseEvent]
    public let eraseHotspots: [EraseHotspot]
    public let answerRevisions: [AnswerRevision]
    public let finalAnswers: [String: AnswerOption]
    public let strokesInScope: [AnalyticsStrokeItem]
    public let erasesInScope: [AnalyticsEraseItem]
    public let prompt: String
}

/// 纯端侧坐标行为分析引擎（零网络、零修改 events.jsonl）
public enum ExamAnalyticsEngine {
    public static func analyze(
        sessionId: String,
        paperTitle: String?,
        mode: ExamMode,
        events: [ExamEvent],
        layoutMap: [LayoutBlock],
        strokeStyles: [String: StrokeStyleMeta],
        questionIds: [String],
        scope: AIReviewScope = .fullSession,
        pauseThresholdSec: Int = 30,
        referenceNowTs: Int64? = nil,
        questionAnchors: [PDFQuestionAnchor] = []
    ) -> ExamAnalyticsSummary {
        let replayed = SessionStore.replayEvents(events)
        let thresholdMs = Int64(max(5, pauseThresholdSec)) * 1000
        let cleanTitle = (paperTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? paperTitle!
            : "未命名行测试卷.pdf"

        // 1. 按题切分活跃时段（排除 isRollback == true），累计多段回头重看耗时
        let (sessionTotalMs, durationMap, durationList) = computeQuestionDurations(
            events: events,
            questionIds: questionIds,
            referenceNowTs: referenceNowTs
        )

        // 2. 构建笔迹档案与所属题号索引（优先使用空间 PDFQuestionAnchor 锚定真实题号）
        var strokeOriginQuestion: [String: String] = [:]
        var allStrokeItems: [AnalyticsStrokeItem] = []

        for ev in events {
            if case .strokeAdd(let sid, let sTs, let eTs, let layer, let samples) = ev.payload {
                let resolvedQid = PDFQuestionLocator.resolveQuestionAnchor(forSamples: samples, anchors: questionAnchors)?.questionId
                    ?? ev.activeQuestionId
                if let q = resolvedQid {
                    strokeOriginQuestion[sid] = q
                }
                let isActive = replayed.activeStrokeSet.contains(sid)
                let isUndone = !isActive && replayed.undoneTargetIds.contains(ev.eventId)
                let isErased = !isActive && !isUndone
                allStrokeItems.append(AnalyticsStrokeItem(
                    strokeId: sid,
                    eventId: ev.eventId,
                    questionId: resolvedQid,
                    startTs: sTs,
                    endTs: eTs,
                    layer: layer,
                    samples: samples,
                    style: strokeStyles[sid],
                    isErased: isErased,
                    isUndone: isUndone
                ))
            }
        }

        // 3. 过滤作用域内有效笔迹、软删除笔迹、擦除与撤销事件
        let strokesInScope: [AnalyticsStrokeItem] = allStrokeItems.filter { item in
            guard !item.isUndone else { return false }
            switch scope {
            case .fullSession:
                return true
            case .singleQuestion(let qid):
                return item.questionId == qid
            }
        }
        let activeStrokes = strokesInScope.filter { !$0.isErased }
        let erasedStrokes = strokesInScope.filter { $0.isErased }

        var erasesInScope: [AnalyticsEraseItem] = []
        var crossQuestionEraseCount = 0
        var undoCount = 0
        var targetQuestionByEventId: [String: String?] = [:]
        for ev in events {
            targetQuestionByEventId[ev.eventId] = ev.activeQuestionId
        }

        for ev in events {
            switch ev.payload {
            case .erase(let eraseId, let rect, let erasedIds):
                guard !replayed.undoneTargetIds.contains(ev.eventId) else { continue }
                let belongsToScope: Bool
                switch scope {
                case .fullSession:
                    belongsToScope = true
                case .singleQuestion(let qid):
                    belongsToScope = (ev.activeQuestionId == qid) || erasedIds.contains { strokeOriginQuestion[$0] == qid }
                }
                guard belongsToScope else { continue }

                for sid in erasedIds {
                    if let origQ = strokeOriginQuestion[sid],
                       let curQ = ev.activeQuestionId,
                       origQ != curQ {
                        crossQuestionEraseCount += 1
                    }
                }
                let (rx1, ry1, rx2, ry2) = CanvasCoords.normalizeRect(rect)
                let eraseCgRect = CGRect(x: rx1, y: ry1, width: max(1, rx2 - rx1), height: max(1, ry2 - ry1))
                let eraseQid = PDFQuestionLocator.resolveQuestionAnchor(forRect: eraseCgRect, anchors: questionAnchors)?.questionId
                    ?? erasedIds.compactMap({ strokeOriginQuestion[$0] }).first
                    ?? ev.activeQuestionId
                erasesInScope.append(AnalyticsEraseItem(
                    eventId: ev.eventId,
                    eraseId: eraseId,
                    ts: ev.ts,
                    questionId: eraseQid,
                    rect: [rx1, ry1, rx2, ry2],
                    erasedStrokeIds: erasedIds
                ))

            case .undo(let targetEventId, _):
                let inScope: Bool
                switch scope {
                case .fullSession:
                    inScope = true
                case .singleQuestion(let qid):
                    inScope = (ev.activeQuestionId == qid) || (targetQuestionByEventId[targetEventId] ?? nil) == qid
                }
                if inScope {
                    undoCount += 1
                }

            default:
                break
            }
        }

        // 4. 长停笔检测（相邻有效笔迹间隔 >= pauseThresholdSec * 1000）
        let sortedActive = activeStrokes.sorted { $0.startTs < $1.startTs }
        var longPauses: [LongPauseEvent] = []
        if sortedActive.count >= 2 {
            for i in 1..<sortedActive.count {
                let prev = sortedActive[i - 1]
                let curr = sortedActive[i]
                let gap = curr.startTs - prev.endTs
                if gap >= thresholdMs {
                    longPauses.append(LongPauseEvent(
                        eventId: curr.eventId,
                        questionId: curr.questionId,
                        startTs: prev.endTs,
                        endTs: curr.startTs,
                        durationMs: gap
                    ))
                }
            }
        }

        // 5. 反复擦除热区聚类（矩形相交或中心距 <= 48pt，且次数 >= 2）
        let hotspots = clusterEraseHotspots(erases: erasesInScope, distanceThreshold: 48.0)

        // 6. 答案改选轨迹
        var revisions: [AnswerRevision] = []
        for ev in events {
            if case .answerSelect(let qid, let fromOpt, let toOpt, let within) = ev.payload {
                switch scope {
                case .fullSession:
                    break
                case .singleQuestion(let targetQ):
                    guard qid == targetQ else { continue }
                }
                revisions.append(AnswerRevision(
                    eventId: ev.eventId,
                    ts: ev.ts,
                    questionId: qid,
                    fromOption: fromOpt,
                    toOption: toOpt,
                    withinTimeLimit: within
                ))
            }
        }

        let scopedDurationMs: Int64
        switch scope {
        case .fullSession:
            scopedDurationMs = sessionTotalMs
        case .singleQuestion(let qid):
            scopedDurationMs = durationMap[qid] ?? 0
        }

        let scopedFinalAnswers: [String: AnswerOption]
        switch scope {
        case .fullSession:
            scopedFinalAnswers = replayed.answers
        case .singleQuestion(let qid):
            if let ans = replayed.answers[qid] {
                scopedFinalAnswers = [qid: ans]
            } else {
                scopedFinalAnswers = [:]
            }
        }

        let prompt = buildDiagnosticPrompt(
            sessionId: sessionId,
            paperTitle: cleanTitle,
            mode: mode,
            scope: scope,
            totalDurationMs: scopedDurationMs,
            questionDurationList: durationList,
            activeStrokeCount: activeStrokes.count,
            erasedStrokeCount: erasedStrokes.count,
            undoCount: undoCount,
            crossQuestionEraseCount: crossQuestionEraseCount,
            longPauses: longPauses,
            hotspots: hotspots,
            revisions: revisions,
            finalAnswers: scopedFinalAnswers,
            pauseThresholdSec: pauseThresholdSec,
            events: events,
            layoutCount: layoutMap.count
        )

        return ExamAnalyticsSummary(
            sessionId: sessionId,
            paperTitle: cleanTitle,
            mode: mode,
            scope: scope,
            totalDurationMs: scopedDurationMs,
            questionDurations: durationMap,
            questionDurationList: durationList,
            activeStrokeCount: activeStrokes.count,
            erasedStrokeCount: erasedStrokes.count,
            undoCount: undoCount,
            crossQuestionEraseCount: crossQuestionEraseCount,
            longPauses: longPauses,
            eraseHotspots: hotspots,
            answerRevisions: revisions,
            finalAnswers: scopedFinalAnswers,
            strokesInScope: strokesInScope,
            erasesInScope: erasesInScope,
            prompt: prompt
        )
    }

    private static func computeQuestionDurations(
        events: [ExamEvent],
        questionIds: [String],
        referenceNowTs: Int64?
    ) -> (totalMs: Int64, map: [String: Int64], list: [QuestionDurationStat]) {
        guard !events.isEmpty else {
            return (0, [:], [])
        }
        let sorted = events.sorted { $0.ts < $1.ts }
        let startEvent = sorted.first(where: { $0.type == .sessionStart })
        let startTs = startEvent?.ts ?? sorted.first!.ts
        let endEvent = sorted.last(where: { $0.type == .sessionEnd })
        let endTs = endEvent?.ts ?? max(sorted.last!.ts, referenceNowTs ?? sorted.last!.ts)
        let totalMs = max(0, endTs - startTs)

        var currentQ = startEvent?.activeQuestionId ?? sorted.first?.activeQuestionId ?? questionIds.first ?? "q001"
        var segStartTs = startTs
        var durationByQ: [String: Int64] = [:]
        var segmentsByQ: [String: Int] = [currentQ: 1]

        for ev in sorted {
            if case .questionSwitch(_, let toQ, let isRollback) = ev.payload {
                // 排除回退标记事件，只对真实做题切换分割时间片段
                guard !isRollback else { continue }
                let delta = max(0, ev.ts - segStartTs)
                durationByQ[currentQ, default: 0] += delta
                currentQ = toQ
                segStartTs = ev.ts
                segmentsByQ[toQ, default: 0] += 1
            } else if case .sessionEnd = ev.payload {
                let delta = max(0, ev.ts - segStartTs)
                durationByQ[currentQ, default: 0] += delta
                segStartTs = ev.ts
            }
        }

        if endEvent == nil {
            let tail = max(0, endTs - segStartTs)
            durationByQ[currentQ, default: 0] += tail
        }

        let sortedList = durationByQ.keys.sorted().map { qid in
            QuestionDurationStat(
                questionId: qid,
                durationMs: durationByQ[qid] ?? 0,
                segmentCount: segmentsByQ[qid, default: 1]
            )
        }
        return (totalMs, durationByQ, sortedList)
    }

    private static func clusterEraseHotspots(
        erases: [AnalyticsEraseItem],
        distanceThreshold: Double
    ) -> [EraseHotspot] {
        guard erases.count >= 2 else { return [] }
        let n = erases.count
        var visited = [Bool](repeating: false, count: n)
        var hotspots: [EraseHotspot] = []

        for i in 0..<n where !visited[i] {
            var queue = [i]
            visited[i] = true
            var clusterIndices: [Int] = []

            while !queue.isEmpty {
                let cur = queue.removeFirst()
                clusterIndices.append(cur)
                for j in 0..<n where !visited[j] {
                    if rectsClusterTogether(erases[cur].rect, erases[j].rect, distanceThreshold: distanceThreshold) {
                        visited[j] = true
                        queue.append(j)
                    }
                }
            }

            if clusterIndices.count >= 2 {
                let items = clusterIndices.map { erases[$0] }.sorted { $0.ts < $1.ts }
                var minX = Double.infinity
                var minY = Double.infinity
                var maxX = -Double.infinity
                var maxY = -Double.infinity
                for item in items {
                    let (x1, y1, x2, y2) = CanvasCoords.normalizeRect(item.rect)
                    minX = min(minX, x1)
                    minY = min(minY, y1)
                    maxX = max(maxX, x2)
                    maxY = max(maxY, y2)
                }
                let eIds = items.map(\.eventId)
                let qid = items.compactMap(\.questionId).first
                hotspots.append(EraseHotspot(
                    id: "hs_\(eIds.first ?? UUID().uuidString)",
                    rect: [minX, minY, maxX, maxY],
                    count: items.count,
                    eventIds: eIds,
                    questionId: qid
                ))
            }
        }

        return hotspots.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.id < $1.id
        }
    }

    private static func rectsClusterTogether(_ a: [Double], _ b: [Double], distanceThreshold: Double) -> Bool {
        let (ax1, ay1, ax2, ay2) = CanvasCoords.normalizeRect(a)
        let (bx1, by1, bx2, by2) = CanvasCoords.normalizeRect(b)
        let intersects = ax1 <= bx2 && ax2 >= bx1 && ay1 <= by2 && ay2 >= by1
        if intersects { return true }
        let acx = (ax1 + ax2) / 2.0
        let acy = (ay1 + ay2) / 2.0
        let bcx = (bx1 + bx2) / 2.0
        let bcy = (by1 + by2) / 2.0
        return hypot(acx - bcx, acy - bcy) <= distanceThreshold
    }

    private static func buildDiagnosticPrompt(
        sessionId: String,
        paperTitle: String,
        mode: ExamMode,
        scope: AIReviewScope,
        totalDurationMs: Int64,
        questionDurationList: [QuestionDurationStat],
        activeStrokeCount: Int,
        erasedStrokeCount: Int,
        undoCount: Int,
        crossQuestionEraseCount: Int,
        longPauses: [LongPauseEvent],
        hotspots: [EraseHotspot],
        revisions: [AnswerRevision],
        finalAnswers: [String: AnswerOption],
        pauseThresholdSec: Int,
        events: [ExamEvent],
        layoutCount: Int
    ) -> String {
        let sessionStartTs = events.first(where: { $0.type == .sessionStart })?.ts ?? events.first?.ts ?? 0
        func relSec(_ ts: Int64) -> String {
            let s = max(0, Double(ts - sessionStartTs) / 1000.0)
            return String(format: "%.1fs", s)
        }
        func fmtDur(_ ms: Int64) -> String {
            let totalSec = max(0, Int((Double(ms) / 1000.0).rounded()))
            let m = totalSec / 60
            let s = totalSec % 60
            return m > 0 ? "\(m)分\(s)秒" : "\(s)秒"
        }

        var lines: [String] = []
        lines.append("你是资深公务员行测（资料分析 / 数量关系 / 判断推理 / 言语理解）与申论解题诊断专家。")
        lines.append("请结合附带的时间着色手写叠加图（笔迹颜色从早期蓝色 `#2563EB` 过渡到中期紫色 `#7C3AED` 再到收尾橙红色 `#DC2626`；灰色虚线为已被擦除笔迹；红色虚线框 `擦×N` 为反复涂改热区）与下列精确行为日志，对本次做题表现进行深度复盘。")
        lines.append("")
        lines.append("## 一、场次与做题行为摘要")
        lines.append("- 试卷名称：\(paperTitle)（共 \(max(1, layoutCount)) 页）")
        lines.append("- 场次编号：\(sessionId) · 模式：\(mode.label) · 复盘范围：\(scope.label)")
        lines.append("- 累计用时：\(fmtDur(totalDurationMs))（\(totalDurationMs) ms）")
        lines.append("- 笔迹指标：有效笔迹 \(activeStrokeCount) 笔 · 软删除擦除 \(erasedStrokeCount) 笔 · 撤销 \(undoCount) 次 · 跨题擦除 \(crossQuestionEraseCount) 笔")

        if !questionDurationList.isEmpty {
            let filteredDurations: [QuestionDurationStat]
            switch scope {
            case .fullSession:
                filteredDurations = questionDurationList
            case .singleQuestion(let qid):
                filteredDurations = questionDurationList.filter { $0.questionId == qid }
            }
            if !filteredDurations.isEmpty {
                let qSummary = filteredDurations.prefix(15).map { stat in
                    "\(stat.questionId.uppercased()): \(fmtDur(stat.durationMs))（进入 \(stat.segmentCount) 段）"
                }.joined(separator: "；")
                lines.append("- 分题耗时：\(qSummary)")
            }
        }

        lines.append("")
        lines.append("## 二、卡点与犹豫信号")
        if longPauses.isEmpty {
            lines.append("- 长停笔（阈值 >= \(pauseThresholdSec)s）：无明显卡顿")
        } else {
            lines.append("- 长停笔（阈值 >= \(pauseThresholdSec)s，共 \(longPauses.count) 次）：")
            for p in longPauses.prefix(12) {
                let qLabel = p.questionId?.uppercased() ?? "未标定题号"
                lines.append("  - [\(p.eventId)] \(qLabel) 在 \(relSec(p.startTs))–\(relSec(p.endTs)) 停笔 \(fmtDur(p.durationMs))")
            }
        }

        if hotspots.isEmpty {
            lines.append("- 反复擦除热区（聚类次数 >= 2）：无明显反复涂改")
        } else {
            lines.append("- 反复擦除热区（共 \(hotspots.count) 处）：")
            for h in hotspots.prefix(8) {
                let qLabel = h.questionId?.uppercased() ?? "画布区域"
                let r = h.rect.map { String(format: "%.0f", $0) }.joined(separator: ",")
                lines.append("  - \(qLabel) 区域 [\(r)] 反复擦除 \(h.count) 次（事件：\(h.eventIds.joined(separator: ", "))）")
            }
        }

        if revisions.isEmpty {
            lines.append("- 选项改选记录：暂无答题卡选答记录（纯手写草稿卷请直接识读图中圆圈/对勾与算式）")
        } else {
            let revStr = revisions.prefix(20).map { r in
                let f = r.fromOption?.rawValue ?? "空"
                let t = r.toOption?.rawValue ?? "空"
                let flag = r.withinTimeLimit ? "" : "[超时]"
                return "\(r.questionId.uppercased())(\(relSec(r.ts))): \(f)->\(t)\(flag)"
            }.joined(separator: "；")
            lines.append("- 选项改选序列：\(revStr)")
        }

        if !finalAnswers.isEmpty {
            let ansStr = finalAnswers.keys.sorted().map { "\($0.uppercased())=\(finalAnswers[$0]?.rawValue ?? "-")" }.joined(separator: ", ")
            lines.append("- 最终提交选项：\(ansStr)")
        }

        lines.append("")
        lines.append("## 三、请严格按「题型优先」结构化格式输出简体中文复盘结论")
        lines.append("1. **【核心题型】**：先精确判定所属行测模块与二级/三级题型标签（如 `资料分析 · 两期比重差`、`资料分析 · 基期计算`、`数量关系 · 工程问题`、`判断推理 · 削弱质疑`）。")
        lines.append("2. **【母题特征与通用解法】**：总结怎么一眼识别这类母题及考场标准速算/破题步骤（含截位直除、百化分或口算技巧）。")
        lines.append("3. **【思路与笔迹共性误区】**：结合图片中的蓝→紫→红书写演变顺序、长停笔时间戳与反复擦除热区，指出我在哪一步看错条件、算错基准或时间分配失衡。")
        lines.append("4. **【同题型复测建议】**：给出 1 句 28 字内防错口诀与推荐抽取的同题型复测关键词。")
        return lines.joined(separator: "\n")
    }

    /// 构造「题型优先 + 口述/文字解题思路路径 vs 实际蓝→红笔迹时间线（资料分析附完整材料）」对照诊断 Prompt
    public static func buildThinkingPathPrompt(
        userPath: String,
        digest: String,
        questionLabel: String,
        memoryContext: String,
        summary: ExamAnalyticsSummary? = nil,
        typeMasteryContext: String? = nil,
        materialIncludedHint: String? = nil
    ) -> String {
        let cleanPath = userPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDigest = digest.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMemory = memoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTypeCtx = (typeMasteryContext ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = []
        lines.append("请以**行测母题题型**为核心，对我在《\(questionLabel)》上的**口述/文字解题思路路径**与**附带原题/完整材料图片及蓝→红时序手写笔迹**做精准题型诊断：")
        if let hint = materialIncludedHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            lines.append("- 上下文说明：\(hint)")
        }
        lines.append("")
        lines.append("### 一、我的自述解题思路路径")
        lines.append(cleanPath.isEmpty ? "（未单独输入补充思路，请主要依据笔迹演变顺序与擦除热区反推我的实际解题链路。）" : cleanPath)

        if !cleanDigest.isEmpty || summary != nil {
            lines.append("")
            lines.append("### 二、端侧时间线与笔迹信号")
            if !cleanDigest.isEmpty {
                lines.append("- 原位摘要：\(cleanDigest)")
            }
            if let s = summary {
                lines.append("- 全局计数：有效笔迹 \(s.activeStrokeCount) 笔 · 擦除 \(s.erasedStrokeCount) 笔 · 撤销 \(s.undoCount) 次 · 长停笔 \(s.longPauses.count) 次 · 擦除热区 \(s.eraseHotspots.count) 处")
                if !s.longPauses.isEmpty {
                    let pauseDesc = s.longPauses.prefix(5).map { p in
                        let sec = String(format: "%.1fs", Double(p.durationMs) / 1000.0)
                        return "\(p.questionId?.uppercased() ?? questionLabel) 停笔 \(sec)"
                    }.joined(separator: "；")
                    lines.append("- 长停笔明细：\(pauseDesc)")
                }
                if !s.eraseHotspots.isEmpty {
                    let hsDesc = s.eraseHotspots.prefix(4).map { hs in
                        "\(hs.questionId?.uppercased() ?? questionLabel) 区域擦×\(hs.count)"
                    }.joined(separator: "；")
                    lines.append("- 反复擦除热区：\(hsDesc)")
                }
            }
        }

        if !cleanTypeCtx.isEmpty || !cleanMemory.isEmpty {
            lines.append("")
            lines.append("### 三、分层跨 AI 题型记忆")
            if !cleanTypeCtx.isEmpty {
                lines.append(cleanTypeCtx)
            }
            if !cleanMemory.isEmpty {
                lines.append(cleanMemory)
            }
        }

        lines.append("")
        lines.append("### 请严格按以下「题型优先 + 独立列式步骤」结构输出清晰讲解")
        lines.append("- **【核心题型】**：明确写出 `模块 · 细粒度题型`（例如 `资料分析 · 两期比重差`、`数量关系 · 工程问题`）。")
        lines.append("- **【列式步骤】**：凡涉及计算、推理或数据对比的题目，**必须使用独立 ```` ```formula ```` 代码块（或以 `列式：` 开头的独立行）逐行列出公式、代入数据、约分/截位直除过程与最终答案**，严禁把算式挤在长段落里。")
        lines.append("- **【母题特征与通用解法】**：说明 **最短正确解题路径**（识别特征 + 考场最少步数速算口诀）。")
        lines.append("- **【思路与笔迹共性误区】**：做**思路与实际笔迹偏差对照**，结合原题 PDF 与实际笔迹/停顿反应，指出哪一步想对却算错、漏看材料条件或被干扰项诱导。")
        lines.append("- **【同题型复测建议】**：提炼 1 条不超过 28 字的 **一句话避坑规则**。")
        return lines.joined(separator: "\n")
    }

    /// v1.9 分屏对话强制系统提示词（PDF 题干结合笔迹 + 独立列式步骤块）
    public static func buildFormulaReviewSystemPrompt(memoryContext: String) -> String {
        let trimmedCtx = memoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        parts.append("""
        你是 ExamPad 考公行测专属复盘导师。请严格遵守以下教学输出规范：
        1. 必须结合附带的 PDF 原题题干/材料与考生手写笔迹（蓝→紫→红时间顺序、停顿时长、涂改次数）做针对性点评，切勿脱离原题泛泛而谈。
        2. 凡涉及数学计算、资料分析、数量关系或逻辑推导的题目，必须使用独立「列式步骤」块（用 ```formula 代码块包裹，或以 `列式：` / `代入：` / `直除：` 开头的独立行）逐行列出：
           - 核心公式
           - 代入真实数据
           - 约分 / 截位直除 / 百化分估算过程
           - 最终答案与选项
           严禁把算式和数字挤在长段落里。
        """)
        if !trimmedCtx.isEmpty {
            parts.append("以下是独立保存在本地的跨 AI 长期学习记忆，请你直接承接分析（严禁重复索要已有背景）：\n\n\(trimmedCtx)")
        }
        return parts.joined(separator: "\n\n")
    }
}
