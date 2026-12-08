import Foundation
import Combine

public typealias CodableRect = CanvasRectData

/// 艾宾浩斯 1 / 3 / 7 天遗忘曲线错题二刷条目（存 Documents/ExamPadData/spaced_review/items.json）
public struct SpacedReviewItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let paperHash: String
    public let paperTitle: String
    public let questionId: String
    public let questionLabel: String
    public let moduleTag: String
    public var canvasRect: CodableRect
    public var passageRect: CodableRect?
    public var materialText: String?
    public var materialImagesBase64: [String]?
    public var stemText: String?
    public var optionsMap: [String: String]?
    public var questionType: String?
    public var wrongOption: String?
    public var correctOption: String
    public var errorReason: String
    /// 0: +1天巩固, 1: +3天强化, 2: +7天验收, 3: 已掌握（移出到期队列）
    public var stage: Int
    public var dueAt: Int64
    public var lastReviewedAt: Int64?
    public var reviewCount: Int
    public let createdAt: Int64

    public var isMastered: Bool { stage >= 3 }

    public var stageBadgeText: String {
        switch stage {
        case 0: return "+1 天巩固"
        case 1: return "+3 天强化"
        case 2: return "+7 天验收"
        default: return "已掌握"
        }
    }

    public var nextMasteredButtonTitle: String {
        switch stage {
        case 0: return "做对了（推进至 +3 天）"
        case 1: return "做对了（推进至 +7 天）"
        default: return "做对了（标记已掌握）"
        }
    }

    public init(
        id: String = "sr_\(UUID().uuidString.prefix(8))",
        paperHash: String,
        paperTitle: String,
        questionId: String,
        questionLabel: String,
        moduleTag: String,
        canvasRect: CodableRect,
        passageRect: CodableRect? = nil,
        materialText: String? = nil,
        materialImagesBase64: [String]? = nil,
        stemText: String? = nil,
        optionsMap: [String: String]? = nil,
        questionType: String? = nil,
        wrongOption: String? = nil,
        correctOption: String,
        errorReason: String = "",
        stage: Int = 0,
        dueAt: Int64,
        lastReviewedAt: Int64? = nil,
        reviewCount: Int = 0,
        createdAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    ) {
        self.id = id
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.questionId = questionId
        self.questionLabel = questionLabel
        self.moduleTag = moduleTag
        self.canvasRect = canvasRect
        self.passageRect = passageRect
        self.materialText = materialText
        self.materialImagesBase64 = materialImagesBase64
        self.stemText = stemText
        self.optionsMap = optionsMap
        self.questionType = questionType
        self.wrongOption = wrongOption
        self.correctOption = correctOption
        self.errorReason = errorReason
        self.stage = stage
        self.dueAt = dueAt
        self.lastReviewedAt = lastReviewedAt
        self.reviewCount = reviewCount
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.paperHash = try c.decode(String.self, forKey: .paperHash)
        self.paperTitle = try c.decode(String.self, forKey: .paperTitle)
        self.questionId = try c.decode(String.self, forKey: .questionId)
        self.questionLabel = try c.decode(String.self, forKey: .questionLabel)
        self.moduleTag = try c.decode(String.self, forKey: .moduleTag)
        self.canvasRect = try c.decode(CodableRect.self, forKey: .canvasRect)
        self.passageRect = try c.decodeIfPresent(CodableRect.self, forKey: .passageRect)
        self.materialText = try c.decodeIfPresent(String.self, forKey: .materialText)
        self.materialImagesBase64 = try c.decodeIfPresent([String].self, forKey: .materialImagesBase64)
        self.stemText = try c.decodeIfPresent(String.self, forKey: .stemText)
        self.optionsMap = try c.decodeIfPresent([String: String].self, forKey: .optionsMap)
        self.questionType = try c.decodeIfPresent(String.self, forKey: .questionType)
        self.wrongOption = try c.decodeIfPresent(String.self, forKey: .wrongOption)
        self.correctOption = try c.decode(String.self, forKey: .correctOption)
        self.errorReason = try c.decodeIfPresent(String.self, forKey: .errorReason) ?? ""
        self.stage = try c.decodeIfPresent(Int.self, forKey: .stage) ?? 0
        self.dueAt = try c.decode(Int64.self, forKey: .dueAt)
        self.lastReviewedAt = try c.decodeIfPresent(Int64.self, forKey: .lastReviewedAt)
        self.reviewCount = try c.decodeIfPresent(Int.self, forKey: .reviewCount) ?? 0
        self.createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
    }
}

/// 遗忘曲线 1/3/7 天错题空白二刷调度与持久化引擎
@MainActor
public final class SpacedReviewStore: ObservableObject {
    public static let oneDayMs: Int64 = 24 * 60 * 60 * 1000
    public let directoryURL: URL
    public let itemsFileURL: URL

    @Published public private(set) var items: [SpacedReviewItem] = []

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()
    private let decoder = JSONDecoder()

    public init(directoryURL: URL? = nil) {
        if let custom = directoryURL {
            self.directoryURL = custom
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.directoryURL = docs.appendingPathComponent("ExamPadData/spaced_review", isDirectory: true)
        }
        self.itemsFileURL = self.directoryURL.appendingPathComponent("items.json", isDirectory: false)
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        load()
    }

    public func load() {
        guard FileManager.default.fileExists(atPath: itemsFileURL.path),
              let data = try? Data(contentsOf: itemsFileURL),
              let decoded = try? decoder.decode([SpacedReviewItem].self, from: data) else {
            items = []
            return
        }
        items = decoded
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try encoder.encode(items)
        try data.write(to: itemsFileURL, options: .atomic)
    }

    public func dueItems(asOf now: Date = Date()) -> [SpacedReviewItem] {
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        return items
            .filter { !$0.isMastered && $0.dueAt <= nowMs }
            .sorted { lhs, rhs in
                if lhs.dueAt != rhs.dueAt { return lhs.dueAt < rhs.dueAt }
                return lhs.questionLabel < rhs.questionLabel
            }
    }

    public var activeItems: [SpacedReviewItem] {
        items.filter { !$0.isMastered }.sorted { $0.dueAt < $1.dueAt }
    }

    @discardableResult
    public func upsertItem(_ item: SpacedReviewItem) throws -> SpacedReviewItem {
        if let idx = items.firstIndex(where: { $0.id == item.id || ($0.paperHash == item.paperHash && $0.questionId == item.questionId && !$0.isMastered) }) {
            items[idx] = item
        } else {
            items.append(item)
        }
        try persist()
        return item
    }

    /// 将判分队列中的错题（及可选卡壳/未答题）加入 1/3/7 天二刷计划
    @discardableResult
    public func enqueueFromGrading(
        _ report: SessionGradingReport,
        includeSlowCorrect: Bool = true,
        includeUnanswered: Bool = true,
        dueImmediately: Bool = false,
        memoryLedger: [MistakeLedgerEntry] = [],
        now: Date = Date()
    ) throws -> Int {
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let initialDue = dueImmediately ? nowMs : (nowMs + Self.oneDayMs)

        let targets = report.priorityReviewQueue.filter { item in
            switch item.status {
            case .wrong: return true
            case .slowCorrect: return includeSlowCorrect
            case .unanswered: return includeUnanswered
            case .correct: return false
            }
        }

        var addedCount = 0
        for g in targets {
            let matchedReason = memoryLedger.first {
                $0.paperHash == report.paperHash &&
                ($0.questionLabel.contains("第 \(g.questionNumber) 题") || $0.questionLabel.lowercased().contains(g.questionId.lowercased()))
            }?.takeaway

            let fallbackReason: String
            switch g.status {
            case .wrong:
                fallbackReason = "原判错题（误选 \(g.userOption?.rawValue ?? "未答") → 正解 \(g.correctOption.rawValue)，耗时 \(g.durationSec)s / 擦除 \(g.eraseCount) 次）"
            case .slowCorrect:
                fallbackReason = "原判卡壳蒙对（耗时 \(g.durationSec)s / 擦除 \(g.eraseCount) 次，需提速巩固）"
            case .unanswered:
                fallbackReason = "原卷漏答未作答（正解 \(g.correctOption.rawValue)）"
            case .correct:
                fallbackReason = ""
            }

            let reasonText = matchedReason ?? fallbackReason

            if let idx = items.firstIndex(where: { $0.paperHash == report.paperHash && $0.questionId == g.questionId && !$0.isMastered }) {
                var existing = items[idx]
                existing.wrongOption = g.userOption?.rawValue
                existing.correctOption = g.correctOption.rawValue
                existing.canvasRect = g.canvasRect
                if let pRect = g.passageRect {
                    existing.passageRect = pRect
                }
                if existing.errorReason.isEmpty {
                    existing.errorReason = reasonText
                }
                if dueImmediately && existing.dueAt > nowMs {
                    existing.dueAt = nowMs
                }
                items[idx] = existing
            } else {
                let entry = SpacedReviewItem(
                    paperHash: report.paperHash,
                    paperTitle: report.paperTitle,
                    questionId: g.questionId,
                    questionLabel: g.questionLabel,
                    moduleTag: g.moduleTag,
                    canvasRect: g.canvasRect,
                    passageRect: g.passageRect,
                    wrongOption: g.userOption?.rawValue,
                    correctOption: g.correctOption.rawValue,
                    errorReason: reasonText,
                    stage: 0,
                    dueAt: initialDue,
                    createdAt: nowMs
                )
                items.append(entry)
                addedCount += 1
            }
        }

        if !targets.isEmpty {
            try persist()
        }
        return addedCount
    }

    /// 记录一次空白二刷结果：mastered = true 时按 1 -> 3 -> 7 天 -> 已掌握推进；false 重置回 stage 0 (+1天)
    @discardableResult
    public func recordOutcome(
        itemId: String,
        mastered: Bool,
        now: Date = Date()
    ) throws -> SpacedReviewItem? {
        guard let idx = items.firstIndex(where: { $0.id == itemId }) else {
            return nil
        }
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        var item = items[idx]
        item.lastReviewedAt = nowMs
        item.reviewCount += 1

        if mastered {
            switch item.stage {
            case 0:
                item.stage = 1
                item.dueAt = nowMs + (3 * Self.oneDayMs)
            case 1:
                item.stage = 2
                item.dueAt = nowMs + (7 * Self.oneDayMs)
            default:
                item.stage = 3
                item.dueAt = nowMs
            }
        } else {
            item.stage = 0
            item.dueAt = nowMs + Self.oneDayMs
        }

        items[idx] = item
        try persist()
        return item
    }

    public func delete(itemId: String) throws {
        items.removeAll { $0.id == itemId }
        try persist()
    }

    public func clearAll() throws {
        items.removeAll()
        try persist()
    }
}
