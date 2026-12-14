import Foundation
import CoreGraphics

/// 单题判分分级状态（兼顾对错与行为耗时/擦除隐患）
public enum QuestionGradeStatus: String, Codable, Equatable, Sendable {
    case wrong
    case slowCorrect
    case unanswered
    case correct

    public var label: String {
        switch self {
        case .wrong: return "错题"
        case .slowCorrect: return "卡壳蒙对"
        case .unanswered: return "未作答"
        case .correct: return "稳对"
        }
    }

    public var priorityRank: Int {
        switch self {
        case .wrong: return 0
        case .slowCorrect: return 1
        case .unanswered: return 2
        case .correct: return 3
        }
    }

    public var needsReview: Bool {
        self != .correct
    }
}

/// 单题自动判分明细与画布锚点
public struct QuestionGradeItem: Equatable, Identifiable, Sendable {
    public let questionId: String
    public let questionNumber: Int
    public let questionLabel: String
    public let moduleTag: String
    public let userOption: AnswerOption?
    public let correctOption: AnswerOption
    public let status: QuestionGradeStatus
    public let durationSec: Int
    public let eraseCount: Int
    public let longPauseCount: Int
    public let canvasRect: CodableRect
    public let passageRect: CodableRect?

    public var id: String { questionId }
}

/// 一键交卷自动判分成绩单与优先复盘队列
public struct SessionGradingReport: Equatable, Sendable {
    public let sessionId: String
    public let paperHash: String
    public let paperTitle: String
    public let totalQuestions: Int
    public let answeredCount: Int
    public let correctCount: Int
    public let wrongCount: Int
    public let slowCorrectCount: Int
    public let unansweredCount: Int
    public let accuracyPercent: Double
    public let items: [QuestionGradeItem]
    public let priorityReviewQueue: [QuestionGradeItem]
}

/// 交卷自动判分与行为标错引擎（纯端侧确定性算法，可完整单元测试）
public enum GradingEngine {
    public static let defaultSlowThresholdSec: Int = 90
    public static let defaultEraseThreshold: Int = 2

    public static func grade(
        sessionId: String,
        paperHash: String,
        paperTitle: String,
        questionIds: [String],
        userAnswers: [String: AnswerOption],
        answerKey: [String: AnswerOption],
        analyticsSummary: ExamAnalyticsSummary?,
        slices: [PDFPageSlice] = [],
        slowThresholdSec: Int = defaultSlowThresholdSec,
        eraseThreshold: Int = defaultEraseThreshold,
        moduleOverrides: [String: String] = [:]
    ) -> SessionGradingReport {
        var combinedIds = Set(answerKey.keys)
        for qid in questionIds where answerKey[qid] != nil {
            combinedIds.insert(qid)
        }
        let sortedIds = combinedIds.sorted { lhs, rhs in
            let ln = AnswerKeyParser.questionNumber(from: lhs) ?? Int.max
            let rn = AnswerKeyParser.questionNumber(from: rhs) ?? Int.max
            if ln != rn { return ln < rn }
            return lhs < rhs
        }

        var erasedStrokesByQid: [String: Int] = [:]
        var eraseEventsByQid: [String: Int] = [:]
        var pauseCountByQid: [String: Int] = [:]
        var strokeRectByQid: [String: CGRect] = [:]

        if let summary = analyticsSummary {
            for stroke in summary.strokesInScope where !stroke.isUndone {
                guard let qid = stroke.questionId else { continue }
                if stroke.isErased {
                    erasedStrokesByQid[qid, default: 0] += 1
                }
                for pt in stroke.samples {
                    let ptRect = CGRect(x: pt.x - 40, y: pt.y - 30, width: 80, height: 60)
                    strokeRectByQid[qid] = strokeRectByQid[qid]?.union(ptRect) ?? ptRect
                }
            }
            for erase in summary.erasesInScope {
                if let qid = erase.questionId {
                    eraseEventsByQid[qid, default: 0] += max(1, erase.erasedStrokeIds.count)
                }
            }
            for pause in summary.longPauses {
                if let qid = pause.questionId {
                    pauseCountByQid[qid, default: 0] += 1
                }
            }
        }
        var eraseCountByQid: [String: Int] = [:]
        for qid in Set(erasedStrokesByQid.keys).union(eraseEventsByQid.keys) {
            eraseCountByQid[qid] = max(erasedStrokesByQid[qid, default: 0], eraseEventsByQid[qid, default: 0])
        }

        var items: [QuestionGradeItem] = []
        items.reserveCapacity(sortedIds.count)

        var correctCount = 0
        var wrongCount = 0
        var slowCorrectCount = 0
        var unansweredCount = 0
        var answeredCount = 0

        for qid in sortedIds {
            guard let correctOpt = answerKey[qid] else { continue }
            let qNum = AnswerKeyParser.questionNumber(from: qid) ?? (items.count + 1)
            let userOpt = userAnswers[qid]
            let durMs = analyticsSummary?.questionDurations[qid] ?? 0
            let durSec = max(0, Int((Double(durMs) / 1000.0).rounded()))
            let erases = eraseCountByQid[qid, default: 0]
            let pauses = pauseCountByQid[qid, default: 0]

            let status: QuestionGradeStatus
            if let chosen = userOpt {
                answeredCount += 1
                if chosen == correctOpt {
                    if durSec >= slowThresholdSec || erases >= eraseThreshold {
                        status = .slowCorrect
                        slowCorrectCount += 1
                    } else {
                        status = .correct
                        correctCount += 1
                    }
                } else {
                    status = .wrong
                    wrongCount += 1
                }
            } else {
                status = .unanswered
                unansweredCount += 1
            }

            let rect = resolveQuestionCanvasRect(
                questionNumber: qNum,
                strokeBox: strokeRectByQid[qid],
                slices: slices
            )
            let moduleTag = moduleOverrides[qid] ?? inferModuleTag(paperTitle: paperTitle, questionNumber: qNum)
            let pRect = resolvePassageCanvasRect(
                questionNumber: qNum,
                moduleTag: moduleTag,
                questionRect: rect,
                slices: slices
            )
            let label = "第 \(qNum) 题"

            items.append(QuestionGradeItem(
                questionId: qid,
                questionNumber: qNum,
                questionLabel: label,
                moduleTag: moduleTag,
                userOption: userOpt,
                correctOption: correctOpt,
                status: status,
                durationSec: durSec,
                eraseCount: erases,
                longPauseCount: pauses,
                canvasRect: CodableRect(rect),
                passageRect: pRect.map { CodableRect($0) }
            ))
        }

        let total = items.count
        let totalRight = correctCount + slowCorrectCount
        let accuracy = total > 0 ? ((Double(totalRight) / Double(total)) * 1000.0).rounded() / 10.0 : 0.0

        let priorityQueue = items
            .filter { $0.status.needsReview }
            .sorted { lhs, rhs in
                if lhs.status.priorityRank != rhs.status.priorityRank {
                    return lhs.status.priorityRank < rhs.status.priorityRank
                }
                if lhs.durationSec != rhs.durationSec {
                    return lhs.durationSec > rhs.durationSec
                }
                if lhs.eraseCount != rhs.eraseCount {
                    return lhs.eraseCount > rhs.eraseCount
                }
                return lhs.questionNumber < rhs.questionNumber
            }

        return SessionGradingReport(
            sessionId: sessionId,
            paperHash: paperHash,
            paperTitle: paperTitle,
            totalQuestions: total,
            answeredCount: answeredCount,
            correctCount: correctCount,
            wrongCount: wrongCount,
            slowCorrectCount: slowCorrectCount,
            unansweredCount: unansweredCount,
            accuracyPercent: accuracy,
            items: items,
            priorityReviewQueue: priorityQueue
        )
    }

    public static func inferModuleTag(paperTitle: String, questionNumber: Int) -> String {
        if paperTitle.contains("言语") { return "言语理解" }
        if paperTitle.contains("判断") { return "判断推理" }
        if paperTitle.contains("数量") && !paperTitle.contains("资料") { return "数量关系" }
        if questionNumber >= 4 && questionNumber <= 10 && paperTitle.contains("模拟行测") {
            return "数量关系"
        }
        return "资料分析"
    }

    public static func resolveQuestionCanvasRect(
        questionNumber: Int,
        strokeBox: CGRect?,
        slices: [PDFPageSlice]
    ) -> CGRect {
        if let first = slices.first {
            // 优先匹配内置行测样卷标准题目区域，其次按题号在对应页面分栏定位
            let s0Top = first.canvasCGRect.minY - CGFloat(first.trimTop)
            let leftX = first.canvasCGRect.minX + 42
            let blockW = max(320, first.canvasCGRect.width - 84)
            if questionNumber == 1 {
                return CGRect(x: leftX, y: s0Top + 484, width: blockW, height: 204)
            }
            if questionNumber == 2 {
                return CGRect(x: leftX, y: s0Top + 684, width: blockW, height: 204)
            }
            if slices.count >= 2 {
                let s1 = slices[1]
                let s1Top = s1.canvasCGRect.minY - CGFloat(s1.trimTop)
                if questionNumber == 3 {
                    return CGRect(x: leftX, y: s1Top + 120, width: blockW, height: 210)
                }
                if questionNumber == 4 {
                    return CGRect(x: leftX, y: s1Top + 340, width: blockW, height: 210)
                }
                if questionNumber == 5 {
                    return CGRect(x: leftX, y: s1Top + 560, width: blockW, height: 210)
                }
            }
            let pageIdx = min(max(0, slices.count - 1), max(0, (questionNumber - 1) / 3))
            let targetSlice = slices[pageIdx]
            let slotInPage = CGFloat((questionNumber - 1) % 3)
            let bandH = max(180, targetSlice.canvasCGRect.height / 3.2)
            return CGRect(
                x: targetSlice.canvasCGRect.minX + 36,
                y: targetSlice.canvasCGRect.minY + slotInPage * bandH,
                width: max(320, targetSlice.canvasCGRect.width - 72),
                height: bandH
            )
        }
        if let strokeBox, strokeBox.width > 40 {
            return strokeBox.insetBy(dx: -40, dy: -40)
        }
        return CGRect(x: 616, y: 480, width: 762, height: 210)
    }

    /// 资料分析题目自动绑定上方完整材料区（含文字段落与统计表）
    public static func resolvePassageCanvasRect(
        questionNumber: Int,
        moduleTag: String,
        questionRect: CGRect,
        slices: [PDFPageSlice]
    ) -> CGRect? {
        guard moduleTag.contains("资料"), let first = slices.first else {
            return nil
        }
        let s0Top = first.canvasCGRect.minY - CGFloat(first.trimTop)
        let leftX = first.canvasCGRect.minX + 42
        let blockW = max(320, first.canvasCGRect.width - 84)

        // 若题目就在第 1 页且上方留有材料区域，直接截取上方材料文字+表格
        if questionRect.minY <= first.canvasCGRect.maxY + 40 {
            let matTop = s0Top + 112
            let availableH = questionRect.minY - matTop - 10
            if availableH >= 120 {
                return CGRect(x: leftX, y: matTop, width: blockW, height: min(350, availableH))
            }
        }

        // 若为跨页材料题（例如第 3 题延续第 1 页资料分析材料），绑定所在页上方或第 1 页材料区
        if let ownerSlice = slices.first(where: { $0.canvasCGRect.intersects(questionRect) }),
           ownerSlice.block.pageIndex > 1 {
            let ownerTop = ownerSlice.canvasCGRect.minY - CGFloat(ownerSlice.trimTop)
            let spaceAbove = questionRect.minY - (ownerTop + 110)
            if spaceAbove >= 180 {
                return CGRect(x: leftX, y: ownerTop + 110, width: blockW, height: min(350, spaceAbove - 10))
            }
        }

        if questionNumber <= 4 {
            return CGRect(x: leftX, y: s0Top + 112, width: blockW, height: 344)
        }
        return nil
    }
}
