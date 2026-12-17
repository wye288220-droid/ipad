import Foundation
import CoreGraphics

public enum StoryboardPhase: String, Codable, Sendable {
    case reading
    case modeling
    case calculation
    case rework
    case answer

    public var label: String {
        switch self {
        case .reading: return "读题找数"
        case .modeling: return "建模卡顿"
        case .calculation: return "草稿计算"
        case .rework: return "涂改返工"
        case .answer: return "选项作答"
        }
    }
}

public struct QuestionSceneStep: Identifiable, Equatable, Sendable {
    public let id: String
    public let stepIndex: Int
    public let startRelSec: Int
    public let endRelSec: Int
    public let phase: StoryboardPhase
    public let summaryText: String
    public let anchorPoint: CGPoint
    public let questionId: String?
    public let pageIndex: Int?

    public var circleSymbol: String {
        SceneStoryboardEngine.circleLabel(for: stepIndex)
    }
}

public struct QuestionTimeBreakdown: Identifiable, Equatable, Sendable {
    public var id: String { questionId }
    public let questionId: String
    public let questionLabel: String
    public let moduleTag: String
    public let pageIndex: Int
    public let totalMs: Int64
    public let readingLocatingMs: Int64
    public let modelingPauseMs: Int64
    public let calculationScratchMs: Int64
    public let reworkEraseMs: Int64
    public let eraseCount: Int
    public let longPauseCount: Int
    public let steps: [QuestionSceneStep]
}

public struct ModuleTimeRadar: Identifiable, Equatable, Sendable {
    public var id: String { moduleTag }
    public let moduleTag: String
    public let questionCount: Int
    public let avgTotalMs: Int64
    public let readingPct: Int
    public let modelingPct: Int
    public let calculationPct: Int
    public let reworkPct: Int
    public let bottleneckDiagnosis: String
}

public struct StoryboardAnalysisResult: Equatable, Sendable {
    public let breakdowns: [QuestionTimeBreakdown]
    public let moduleRadars: [ModuleTimeRadar]
    public let allSteps: [QuestionSceneStep]
    public let radarMarkdown: String
    public let storyboardMarkdown: String
}

/// 纯端侧无感「三段耗时拆解 + 做题场景剧本」分析引擎（零按键、零修改 events.jsonl 契约）
public enum SceneStoryboardEngine {
    public static let modelingPauseThresholdMs: Int64 = 6_000

    public static func circleLabel(for index: Int) -> String {
        let symbols = [
            "①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩",
            "⑪", "⑫", "⑬", "⑭", "⑮", "⑯", "⑰", "⑱", "⑲", "⑳"
        ]
        if index >= 1 && index <= symbols.count {
            return symbols[index - 1]
        }
        return "(\(index))"
    }

    public static func formatTimeRange(startSec: Int, endSec: Int) -> String {
        let s = max(0, startSec)
        let e = max(s, endSec)
        return String(format: "[%02d:%02d–%02d:%02d]", s / 60, s % 60, e / 60, e % 60)
    }

    public static func analyze(
        events: [ExamEvent],
        layoutMap: [LayoutBlock],
        strokeStyles: [String: StrokeStyleMeta],
        questionAnchors: [PDFQuestionAnchor] = [],
        questionIds: [String] = []
    ) -> StoryboardAnalysisResult {
        guard !events.isEmpty else {
            return StoryboardAnalysisResult(
                breakdowns: [],
                moduleRadars: [],
                allSteps: [],
                radarMarkdown: "- 暂无足够做题时序数据（进入画布落笔作答后将自动拆解三段耗时）。",
                storyboardMarkdown: "- 暂无做题场景剧本记录。"
            )
        }

        let sorted = events.sorted { $0.ts < $1.ts }
        let replayed = SessionStore.replayEvents(sorted)
        let sessionStartTs = sorted.first(where: { $0.type == .sessionStart })?.ts ?? sorted.first!.ts

        // 将所有笔迹/擦除/视口/作答事件按所属题号聚合（优先使用 PDFQuestionLocator 坐标锚定）
        struct TimedAction {
            enum Kind {
                case stroke(id: String, startTs: Int64, endTs: Int64, layer: StrokeLayer, samples: [StrokeSample], isErased: Bool, isUndone: Bool)
                case erase(id: String, ts: Int64, rect: CGRect, erasedCount: Int)
                case viewport(ts: Int64, zoom: Double, oy: Double)
                case answer(ts: Int64, option: AnswerOption?)
            }
            let ts: Int64
            let endTs: Int64
            let questionId: String
            let pageIndex: Int
            let kind: Kind
        }

        var actionsByQ: [String: [TimedAction]] = [:]
        var anchorByQid: [String: PDFQuestionAnchor] = [:]
        for anchor in questionAnchors {
            anchorByQid[anchor.questionId] = anchor
        }

        func resolvePageIndex(y: Double) -> Int {
            for block in layoutMap where block.canvasRect.count >= 4 {
                if y >= block.canvasRect[1] - 40 && y <= block.canvasRect[3] + 40 {
                    return block.pageIndex
                }
            }
            return layoutMap.first?.pageIndex ?? 1
        }

        var lastActiveQ = questionAnchors.first?.questionId ?? questionIds.first ?? "q001"
        var lastKnownPage = layoutMap.first?.pageIndex ?? 1

        for ev in sorted {
            switch ev.payload {
            case .strokeAdd(let sid, let sTs, let eTs, let layer, let samples):
                let anchor = PDFQuestionLocator.resolveQuestionAnchor(forSamples: samples, anchors: questionAnchors)
                let qid = anchor?.questionId ?? ev.activeQuestionId ?? lastActiveQ
                let midY = samples.first?.y ?? 0
                let pIdx = anchor?.pageIndex ?? resolvePageIndex(y: midY)
                lastActiveQ = qid
                lastKnownPage = pIdx
                let isActive = replayed.activeStrokeSet.contains(sid)
                let isUndone = !isActive && replayed.undoneTargetIds.contains(ev.eventId)
                let isErased = !isActive && !isUndone
                actionsByQ[qid, default: []].append(TimedAction(
                    ts: sTs,
                    endTs: max(sTs, eTs),
                    questionId: qid,
                    pageIndex: pIdx,
                    kind: .stroke(id: sid, startTs: sTs, endTs: eTs, layer: layer, samples: samples, isErased: isErased, isUndone: isUndone)
                ))

            case .erase(let eid, let rectArr, let erasedIds):
                guard !replayed.undoneTargetIds.contains(ev.eventId) else { continue }
                let (x1, y1, x2, y2) = CanvasCoords.normalizeRect(rectArr)
                let cgRect = CGRect(x: x1, y: y1, width: max(1, x2 - x1), height: max(1, y2 - y1))
                let anchor = PDFQuestionLocator.resolveQuestionAnchor(forRect: cgRect, anchors: questionAnchors)
                let qid = anchor?.questionId ?? ev.activeQuestionId ?? lastActiveQ
                let pIdx = anchor?.pageIndex ?? resolvePageIndex(y: cgRect.midY)
                actionsByQ[qid, default: []].append(TimedAction(
                    ts: ev.ts,
                    endTs: ev.ts + 800,
                    questionId: qid,
                    pageIndex: pIdx,
                    kind: .erase(id: eid, ts: ev.ts, rect: cgRect, erasedCount: erasedIds.count)
                ))

            case .viewportChange(let zoom, _, let oy):
                let centerY = max(0, -oy / max(0.2, zoom)) + 300
                let matchedAnchor = questionAnchors.first { abs(Double($0.canvasRect.midY) - centerY) <= 280 }
                let qid = matchedAnchor?.questionId ?? ev.activeQuestionId ?? lastActiveQ
                let pIdx = matchedAnchor?.pageIndex ?? resolvePageIndex(y: centerY)
                actionsByQ[qid, default: []].append(TimedAction(
                    ts: ev.ts,
                    endTs: ev.ts,
                    questionId: qid,
                    pageIndex: pIdx,
                    kind: .viewport(ts: ev.ts, zoom: zoom, oy: oy)
                ))

            case .answerSelect(let qid, _, let toOpt, _):
                let pIdx = anchorByQid[qid]?.pageIndex ?? lastKnownPage
                actionsByQ[qid, default: []].append(TimedAction(
                    ts: ev.ts,
                    endTs: ev.ts + 400,
                    questionId: qid,
                    pageIndex: pIdx,
                    kind: .answer(ts: ev.ts, option: toOpt)
                ))

            case .questionSwitch(_, let toQ, _):
                lastActiveQ = toQ

            default:
                break
            }
        }

        // 确定需要输出的题号顺序（有动作的题优先按出现时间/题号排序）
        let orderedQids = actionsByQ.keys.sorted { lhs, rhs in
            let lAnchor = anchorByQid[lhs]?.questionNumber
            let rAnchor = anchorByQid[rhs]?.questionNumber
            if let ln = lAnchor, let rn = rAnchor, ln != rn {
                return ln < rn
            }
            let lt = actionsByQ[lhs]?.first?.ts ?? 0
            let rt = actionsByQ[rhs]?.first?.ts ?? 0
            return lt < rt
        }

        var breakdowns: [QuestionTimeBreakdown] = []
        var allSteps: [QuestionSceneStep] = []
        var globalStepIndex = 1
        var prevQuestionEndTs: Int64 = sessionStartTs

        for qid in orderedQids {
            let qActions = (actionsByQ[qid] ?? []).sorted { $0.ts < $1.ts }
            guard !qActions.isEmpty else { continue }

            let anchor = anchorByQid[qid]
            let qNum = anchor?.questionNumber ?? AnswerKeyParser.questionNumber(from: qid)
            let qLabel = qNum.map { "第 \($0) 题" } ?? qid.uppercased()
            let moduleTag = detectModuleTag(excerpt: anchor?.excerptText ?? "", passage: anchor?.passageExcerpt)
            let pageIndex = anchor?.pageIndex ?? qActions.first?.pageIndex ?? 1

            var readingMs: Int64 = 0
            var modelingMs: Int64 = 0
            var calcMs: Int64 = 0
            var reworkMs: Int64 = 0
            var eraseEventsCount = 0
            var longPauseCount = 0

            // 找出首次进入草稿演算/重算的边界时间戳
            let firstScratchOrFormulaTs: Int64 = qActions.first { act in
                if case .stroke(_, _, _, let layer, _, _, let isUndone) = act.kind, !isUndone {
                    return layer == .scratch
                }
                return false
            }?.ts ?? Int64.max

            var cursorTs = max(prevQuestionEndTs, sessionStartTs)
            if let firstTs = qActions.first?.ts, firstTs > cursorTs {
                let leadGap = min(120_000, firstTs - cursorTs)
                if leadGap >= modelingPauseThresholdMs && firstTs >= firstScratchOrFormulaTs {
                    let readPart = min(leadGap / 2, 12_000)
                    readingMs += readPart
                    modelingMs += max(0, leadGap - readPart)
                } else {
                    readingMs += leadGap
                }
                cursorTs = firstTs
            }

            // 聚合成 3–8 个语义场景步骤
            var qSteps: [QuestionSceneStep] = []
            var lastStepEndTs: Int64 = cursorTs

            // 辅助分组容器
            var idx = 0
            while idx < qActions.count {
                let act = qActions[idx]
                let gap = max(0, act.ts - cursorTs)

                switch act.kind {
                case .viewport(let ts, let zoom, _):
                    // 合并连续翻页/缩放操作
                    var endIdx = idx
                    while endIdx + 1 < qActions.count,
                          case .viewport = qActions[endIdx + 1].kind,
                          qActions[endIdx + 1].ts - qActions[endIdx].ts <= 6_000 {
                        endIdx += 1
                    }
                    let sliceDuration = max(1_500, gap + (qActions[endIdx].ts - ts))
                    readingMs += sliceDuration
                    let pt = anchor.map { CGPoint(x: $0.canvasRect.minX + 44, y: $0.canvasRect.minY + 34) }
                        ?? CGPoint(x: 680, y: 360)
                    let startRel = Int(max(0, (ts - sessionStartTs) / 1000))
                    let endRel = Int(max(Int64(startRel + 1), (qActions[endIdx].ts + 1_200 - sessionStartTs) / 1000))
                    if qSteps.count < 7 && sliceDuration >= 2_500 {
                        qSteps.append(QuestionSceneStep(
                            id: "\(qid)_step_\(globalStepIndex)",
                            stepIndex: globalStepIndex,
                            startRelSec: startRel,
                            endRelSec: endRel,
                            phase: .reading,
                            summaryText: String(format: "浏览/缩放第 %d 页材料定位数据（%.1fx）", pageIndex, zoom),
                            anchorPoint: pt,
                            questionId: qid,
                            pageIndex: pageIndex
                        ))
                        globalStepIndex += 1
                    }
                    cursorTs = max(cursorTs, qActions[endIdx].endTs)
                    idx = endIdx + 1

                case .erase(_, let ts, let rect, let erasedCount):
                    var endIdx = idx
                    var totalErasedStrokes = erasedCount
                    while endIdx + 1 < qActions.count,
                          case .erase(_, _, _, let nextCnt) = qActions[endIdx + 1].kind,
                          qActions[endIdx + 1].ts - qActions[endIdx].ts <= 8_000 {
                        endIdx += 1
                        totalErasedStrokes += nextCnt
                    }
                    eraseEventsCount += (endIdx - idx + 1)
                    if gap >= modelingPauseThresholdMs {
                        longPauseCount += 1
                        modelingMs += gap
                    } else {
                        calcMs += gap
                    }
                    let extraRework = (qActions[endIdx].endTs - ts) + min(gap, 4_000)
                    reworkMs += extraRework
                    calcMs += (qActions[endIdx].endTs - ts)

                    let startRel = Int(max(0, (min(ts, lastStepEndTs) - sessionStartTs) / 1000))
                    let endRel = Int(max(Int64(startRel + 1), (qActions[endIdx].endTs - sessionStartTs) / 1000))
                    let pt = CGPoint(x: rect.midX, y: rect.minY)
                    qSteps.append(QuestionSceneStep(
                        id: "\(qid)_step_\(globalStepIndex)",
                        stepIndex: globalStepIndex,
                        startRelSec: startRel,
                        endRelSec: endRel,
                        phase: .rework,
                        summaryText: "擦除 \(totalErasedStrokes) 笔推翻重算\(gap >= modelingPauseThresholdMs ? "（停顿 \(gap / 1000)s 修正思路）" : "")",
                        anchorPoint: pt,
                        questionId: qid,
                        pageIndex: pageIndex
                    ))
                    globalStepIndex += 1
                    cursorTs = max(cursorTs, qActions[endIdx].endTs)
                    lastStepEndTs = cursorTs
                    idx = endIdx + 1

                case .stroke(_, let sTs, let eTs, let layer, let samples, _, let isUndone):
                    if isUndone {
                        idx += 1
                        continue
                    }
                    // 若该笔前有 >= 6s 长停顿，先归入建模卡顿耗时与卡顿步骤
                    if gap >= modelingPauseThresholdMs {
                        longPauseCount += 1
                        modelingMs += gap
                        let pt = samples.first.map { CGPoint(x: $0.x - 14, y: $0.y - 24) }
                            ?? anchor.map { CGPoint(x: $0.canvasRect.midX, y: $0.canvasRect.minY + 40) }
                            ?? CGPoint(x: 700, y: 400)
                        let pStart = Int(max(0, (cursorTs - sessionStartTs) / 1000))
                        let pEnd = Int(max(Int64(pStart + 1), (sTs - sessionStartTs) / 1000))
                        qSteps.append(QuestionSceneStep(
                            id: "\(qid)_step_\(globalStepIndex)",
                            stepIndex: globalStepIndex,
                            startRelSec: pStart,
                            endRelSec: pEnd,
                            phase: .modeling,
                            summaryText: "停笔 \(max(1, Int(gap / 1000)))s（读题定位母式 / 转换思路）",
                            anchorPoint: pt,
                            questionId: qid,
                            pageIndex: pageIndex
                        ))
                        globalStepIndex += 1
                    } else if sTs < firstScratchOrFormulaTs && layer == .onQuestion {
                        readingMs += gap
                    } else {
                        calcMs += gap
                    }

                    // 聚类同一图层连续落笔（间隔 < 6s）
                    var endIdx = idx
                    var strokeCount = 1
                    var clusterLastTs = max(sTs, eTs)
                    var firstSample = samples.first
                    while endIdx + 1 < qActions.count,
                          case .stroke(_, let nsTs, let neTs, let nLayer, let nSamples, _, let nUndone) = qActions[endIdx + 1].kind,
                          !nUndone,
                          nLayer == layer,
                          (nsTs - clusterLastTs) < modelingPauseThresholdMs {
                        endIdx += 1
                        strokeCount += 1
                        if firstSample == nil { firstSample = nSamples.first }
                        clusterLastTs = max(clusterLastTs, neTs)
                    }

                    let drawDur = max(600, clusterLastTs - sTs)
                    if layer == .onQuestion && sTs <= firstScratchOrFormulaTs {
                        readingMs += drawDur
                    } else {
                        calcMs += drawDur
                    }

                    let phase: StoryboardPhase = (layer == .onQuestion && sTs <= firstScratchOrFormulaTs) ? .reading : .calculation
                    let desc = phase == .reading
                        ? "在题干/材料区圈画关键词与数据 \(strokeCount) 笔"
                        : "在\(layer == .scratch ? "右侧草稿区" : "演算空白区")连续列式推演 \(strokeCount) 笔"

                    let anchorPt = firstSample.map { CGPoint(x: $0.x, y: $0.y) }
                        ?? anchor.map { CGPoint(x: $0.canvasRect.minX + 60, y: $0.canvasRect.midY) }
                        ?? CGPoint(x: 720, y: 460)
                    let stStartRel = Int(max(0, (sTs - sessionStartTs) / 1000))
                    let stEndRel = Int(max(Int64(stStartRel + 1), (clusterLastTs - sessionStartTs) / 1000))
                    qSteps.append(QuestionSceneStep(
                        id: "\(qid)_step_\(globalStepIndex)",
                        stepIndex: globalStepIndex,
                        startRelSec: stStartRel,
                        endRelSec: stEndRel,
                        phase: phase,
                        summaryText: desc,
                        anchorPoint: anchorPt,
                        questionId: qid,
                        pageIndex: pageIndex
                    ))
                    globalStepIndex += 1
                    cursorTs = max(cursorTs, clusterLastTs)
                    lastStepEndTs = cursorTs
                    idx = endIdx + 1

                case .answer(let ts, let opt):
                    calcMs += gap + 500
                    let aStart = Int(max(0, (ts - sessionStartTs) / 1000))
                    let lastStrokePt = qActions.reversed().compactMap { action -> CGPoint? in
                        if case .stroke(_, _, _, _, let s, _, let undone) = action.kind, !undone, let p = s.last {
                            return CGPoint(x: p.x + 18, y: p.y)
                        }
                        return nil
                    }.first
                    let pt = lastStrokePt
                        ?? anchor.map { CGPoint(x: $0.canvasRect.minX + 180, y: $0.canvasRect.maxY - 34) }
                        ?? CGPoint(x: 820, y: 600)
                    qSteps.append(QuestionSceneStep(
                        id: "\(qid)_step_\(globalStepIndex)",
                        stepIndex: globalStepIndex,
                        startRelSec: aStart,
                        endRelSec: aStart + 1,
                        phase: .answer,
                        summaryText: "回到题面确定作答\(opt.map { "（选 \($0.rawValue)）" } ?? "")",
                        anchorPoint: pt,
                        questionId: qid,
                        pageIndex: pageIndex
                    ))
                    globalStepIndex += 1
                    cursorTs = max(cursorTs, ts + 500)
                    lastStepEndTs = cursorTs
                    idx += 1
                }
            }

            // 保证至少有清晰可归因的总时长
            let activeSum = readingMs + modelingMs + calcMs
            let qFirstTs = qActions.first?.ts ?? sessionStartTs
            let qLastTs = qActions.last?.endTs ?? qFirstTs
            let totalMs = max(activeSum, max(1_000, qLastTs - min(prevQuestionEndTs, qFirstTs)))
            if readingMs == 0 && modelingMs == 0 && calcMs == 0 {
                calcMs = totalMs
            } else if activeSum < totalMs {
                readingMs += (totalMs - activeSum)
            }
            let normalizedTotal = max(1, readingMs + modelingMs + calcMs)

            // 控制每题最多 8 步，超长则合并相邻同阶段计算步
            let compactSteps = compactQuestionSteps(qSteps, maxSteps: 8)
            allSteps.append(contentsOf: compactSteps)

            breakdowns.append(QuestionTimeBreakdown(
                questionId: qid,
                questionLabel: qLabel,
                moduleTag: moduleTag,
                pageIndex: pageIndex,
                totalMs: normalizedTotal,
                readingLocatingMs: readingMs,
                modelingPauseMs: modelingMs,
                calculationScratchMs: calcMs,
                reworkEraseMs: reworkMs,
                eraseCount: eraseEventsCount,
                longPauseCount: longPauseCount,
                steps: compactSteps
            ))

            prevQuestionEndTs = max(prevQuestionEndTs, qLastTs)
        }

        let radars = computeModuleRadars(breakdowns: breakdowns)
        let radarMD = buildRadarMarkdown(radars: radars, breakdowns: breakdowns)
        let storyboardMD = buildStoryboardMarkdown(breakdowns: breakdowns)

        return StoryboardAnalysisResult(
            breakdowns: breakdowns,
            moduleRadars: radars,
            allSteps: allSteps,
            radarMarkdown: radarMD,
            storyboardMarkdown: storyboardMD
        )
    }

    private static func compactQuestionSteps(_ steps: [QuestionSceneStep], maxSteps: Int) -> [QuestionSceneStep] {
        guard steps.count > maxSteps else { return steps }
        var kept = Array(steps.prefix(maxSteps - 1))
        if let last = steps.last {
            kept.append(last)
        }
        return kept
    }

    private static func detectModuleTag(excerpt: String, passage: String?) -> String {
        let joined = "\(excerpt) \(passage ?? "")"
        if joined.contains("比重") || joined.contains("增长率") || joined.contains("亿元") || joined.contains("同比") || joined.contains("百分点") {
            return "资料分析"
        }
        if joined.contains("甲、乙") || joined.contains("公里") || joined.contains("效率") || joined.contains("概率") || joined.contains("多少元") {
            return "数量关系"
        }
        if joined.contains("削弱") || joined.contains("加强") || joined.contains("推出") || joined.contains("图形") {
            return "判断推理"
        }
        if joined.contains("这段文字") || joined.contains("填入画横线") || joined.contains("旨在") {
            return "言语理解"
        }
        return "综合行测"
    }

    private static func computeModuleRadars(breakdowns: [QuestionTimeBreakdown]) -> [ModuleTimeRadar] {
        guard !breakdowns.isEmpty else { return [] }
        let grouped = Dictionary(grouping: breakdowns, by: \.moduleTag)
        return grouped.keys.sorted().compactMap { tag in
            guard let items = grouped[tag], !items.isEmpty else { return nil }
            let count = items.count
            let totalSum = items.map(\.totalMs).reduce(0, +)
            let readSum = items.map(\.readingLocatingMs).reduce(0, +)
            let modelSum = items.map(\.modelingPauseMs).reduce(0, +)
            let calcSum = items.map(\.calculationScratchMs).reduce(0, +)
            let reworkSum = items.map(\.reworkEraseMs).reduce(0, +)
            let denom = max(Int64(1), readSum + modelSum + calcSum)

            let rPct = Int((Double(readSum) * 100.0 / Double(denom)).rounded())
            let mPct = Int((Double(modelSum) * 100.0 / Double(denom)).rounded())
            let cPct = max(0, 100 - rPct - mPct)
            let rwPct = Int(min(100.0, (Double(reworkSum) * 100.0 / Double(denom)).rounded()))

            let diagnosis: String
            if mPct >= rPct && mPct >= cPct && mPct >= 25 {
                diagnosis = "瓶颈：建模卡顿偏高 (\(mPct)%) → 建议强化「母式→变式」无算式快识训练"
            } else if rPct >= mPct && rPct >= cPct {
                diagnosis = "瓶颈：读题找数占比偏高 (\(rPct)%) → 建议强化「结构圈画只找数不算」限时训练"
            } else if rwPct >= 20 {
                diagnosis = "瓶颈：草稿计算返工多 (\(cPct)% 耗时 / 返工 \(rwPct)%) → 建议强化「按选项间距定有效数字」工程估算"
            } else {
                diagnosis = "瓶颈：草稿计算占比最高 (\(cPct)%) → 建议强化「2–3 步工程误差预算估算」避开硬算"
            }

            return ModuleTimeRadar(
                moduleTag: tag,
                questionCount: count,
                avgTotalMs: totalSum / Int64(count),
                readingPct: rPct,
                modelingPct: mPct,
                calculationPct: cPct,
                reworkPct: rwPct,
                bottleneckDiagnosis: diagnosis
            )
        }
    }

    private static func buildRadarMarkdown(radars: [ModuleTimeRadar], breakdowns: [QuestionTimeBreakdown]) -> String {
        guard !breakdowns.isEmpty else {
            return "- 暂无足够做题时序数据。"
        }
        var lines: [String] = []
        let totalRead = breakdowns.map(\.readingLocatingMs).reduce(0, +)
        let totalModel = breakdowns.map(\.modelingPauseMs).reduce(0, +)
        let totalCalc = breakdowns.map(\.calculationScratchMs).reduce(0, +)
        let totalRework = breakdowns.map(\.reworkEraseMs).reduce(0, +)
        let denom = max(Int64(1), totalRead + totalModel + totalCalc)
        let rPct = Int((Double(totalRead) * 100.0 / Double(denom)).rounded())
        let mPct = Int((Double(totalModel) * 100.0 / Double(denom)).rounded())
        let cPct = max(0, 100 - rPct - mPct)

        lines.append("- **整场三段能力耗时总分布**：读题找数 `\(totalRead / 1000)s (\(rPct)%)` · 建模卡顿 `\(totalModel / 1000)s (\(mPct)%)` · 草稿计算 `\(totalCalc / 1000)s (\(cPct)%)`（其中涂改返工占 `\(totalRework / 1000)s`）")
        for radar in radars {
            lines.append("- **\(radar.moduleTag)**（\(radar.questionCount) 题 · 题均 \(radar.avgTotalMs / 1000)s）：读题 \(radar.readingPct)% / 建模 \(radar.modelingPct)% / 计算 \(radar.calculationPct)%｜\(radar.bottleneckDiagnosis)")
        }
        return lines.joined(separator: "\n")
    }

    private static func buildStoryboardMarkdown(breakdowns: [QuestionTimeBreakdown]) -> String {
        guard !breakdowns.isEmpty else { return "- 暂无做题场景剧本记录。" }
        var lines: [String] = []
        for bd in breakdowns {
            let totalSec = max(1, Int((Double(bd.totalMs) / 1000.0).rounded()))
            let rSec = max(0, Int((Double(bd.readingLocatingMs) / 1000.0).rounded()))
            let mSec = max(0, Int((Double(bd.modelingPauseMs) / 1000.0).rounded()))
            let cSec = max(0, Int((Double(bd.calculationScratchMs) / 1000.0).rounded()))
            let rwSec = max(0, Int((Double(bd.reworkEraseMs) / 1000.0).rounded()))
            let rPct = Int((Double(bd.readingLocatingMs) * 100.0 / Double(max(1, bd.totalMs))).rounded())
            let mPct = Int((Double(bd.modelingPauseMs) * 100.0 / Double(max(1, bd.totalMs))).rounded())
            let cPct = max(0, 100 - rPct - mPct)

            lines.append("#### \(bd.questionLabel)（\(bd.moduleTag) · 第 \(bd.pageIndex) 页）")
            lines.append("- **三段耗时拆解**：总 \(totalSec)s = 读题找数 \(rSec)s (\(rPct)%) + 建模卡顿 \(mSec)s (\(mPct)%) + 草稿计算 \(cSec)s (\(cPct)%，含擦除 \(bd.eraseCount) 次 / 返工约 \(rwSec)s)")
            if !bd.steps.isEmpty {
                lines.append("- **时间轴场景剧本（与 PDF 底板 ①②③ 角标一一对应）**：")
                for step in bd.steps {
                    let timeStr = formatTimeRange(startSec: step.startRelSec, endSec: step.endRelSec)
                    lines.append("  - \(step.circleSymbol) \(timeStr) [\(step.phase.label)] \(step.summaryText)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}