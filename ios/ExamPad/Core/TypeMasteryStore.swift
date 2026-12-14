import Foundation
import Combine

/// 细粒度题型掌握状态机：待攻克 -> 复测中 -> 已理解无误
public enum TypeMasteryStatus: String, Codable, Equatable, CaseIterable, Sendable {
    case unmastered
    case retesting
    case mastered

    public var label: String {
        switch self {
        case .unmastered: return "待攻克"
        case .retesting: return "复测中"
        case .mastered: return "已掌握"
        }
    }
}

/// 单轮同题型复测成绩记录
public struct TypeRetestRound: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let testedAt: Int64
    public let questionCount: Int
    public let correctCount: Int
    public let slowOrErasedCount: Int
    public let accuracyPercent: Double
    public let hadStuckOrError: Bool
    public let bankQids: [String]
    public let summary: String

    public init(
        id: String = "rnd_\(UUID().uuidString.prefix(8))",
        testedAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
        questionCount: Int,
        correctCount: Int,
        slowOrErasedCount: Int = 0,
        accuracyPercent: Double,
        hadStuckOrError: Bool,
        bankQids: [String] = [],
        summary: String = ""
    ) {
        self.id = id
        self.testedAt = testedAt
        self.questionCount = questionCount
        self.correctCount = correctCount
        self.slowOrErasedCount = slowOrErasedCount
        self.accuracyPercent = accuracyPercent
        self.hadStuckOrError = hadStuckOrError
        self.bankQids = bankQids
        self.summary = summary
    }
}

/// 每个细粒度行测题型的掌握进度（持久化于 Documents/ExamPadData/memory/type_mastery.json，同步至 Hub）
public struct TypeMasteryRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var module: String
    public var questionType: String
    public var status: TypeMasteryStatus
    public var sourceErrorCount: Int
    public var retestRound: Int
    public var retestRounds: [TypeRetestRound]
    public var keyInsights: String
    public var usedBankQids: [String]
    public var updatedAt: Int64

    public init(
        id: String? = nil,
        module: String,
        questionType: String,
        status: TypeMasteryStatus = .unmastered,
        sourceErrorCount: Int = 1,
        retestRound: Int? = nil,
        retestRounds: [TypeRetestRound] = [],
        keyInsights: String = "",
        usedBankQids: [String] = [],
        updatedAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    ) {
        let cleanMod = module.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanType = questionType.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id ?? "\(cleanMod.isEmpty ? "综合" : cleanMod)::\(cleanType.isEmpty ? "常规题" : cleanType)"
        self.module = cleanMod.isEmpty ? "资料分析" : cleanMod
        self.questionType = cleanType.isEmpty ? "综合题型" : cleanType
        self.status = status
        self.sourceErrorCount = max(0, sourceErrorCount)
        self.retestRounds = retestRounds
        self.retestRound = retestRound ?? retestRounds.count
        self.keyInsights = keyInsights
        self.usedBankQids = usedBankQids
        self.updatedAt = updatedAt
    }
}

/// 试卷内原位语音与文字复盘讨论档案（作为跨 AI 事实源随记忆同步）
public struct VoiceDiscussionEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let paperHash: String
    public let paperTitle: String
    public let questionId: String
    public let questionLabel: String
    public let module: String
    public let questionType: String
    public let transcript: String
    public let aiDiagnosis: String
    public let createdAt: Int64

    public init(
        id: String = "vd_\(UUID().uuidString.prefix(8))",
        paperHash: String,
        paperTitle: String,
        questionId: String,
        questionLabel: String,
        module: String,
        questionType: String,
        transcript: String,
        aiDiagnosis: String,
        createdAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    ) {
        self.id = id
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.questionId = questionId
        self.questionLabel = questionLabel
        self.module = module
        self.questionType = questionType
        self.transcript = transcript
        self.aiDiagnosis = aiDiagnosis
        self.createdAt = createdAt
    }
}

/// AI 结构化「题型优先」诊断解析结果
public struct ParsedTypeDiagnosis: Equatable, Sendable {
    public let module: String
    public let questionType: String
    public let coreTagLine: String
    public let patternFeature: String
    public let misconception: String
    public let retestHint: String
}

/// 跨 AI 题型掌握与原位语音讨论存储器（唯一事实源：ExamPad 本地 + ExamPad Hub）
@MainActor
public final class TypeMasteryStore: ObservableObject {
    public static let shared = TypeMasteryStore()

    public let directoryURL: URL
    public let masteryFileURL: URL
    public let voiceDiscussionsFileURL: URL

    @Published public private(set) var records: [TypeMasteryRecord] = []
    @Published public private(set) var voiceDiscussions: [VoiceDiscussionEntry] = []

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
            self.directoryURL = docs
                .appendingPathComponent("ExamPadData", isDirectory: true)
                .appendingPathComponent("memory", isDirectory: true)
        }
        self.masteryFileURL = self.directoryURL.appendingPathComponent("type_mastery.json")
        self.voiceDiscussionsFileURL = self.directoryURL.appendingPathComponent("voice_discussions.json")
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        reload()
    }

    public func reload() {
        if let data = try? Data(contentsOf: masteryFileURL),
           let decoded = try? decoder.decode([TypeMasteryRecord].self, from: data) {
            records = decoded.sorted { $0.updatedAt > $1.updatedAt }
        } else {
            records = []
        }

        if let vData = try? Data(contentsOf: voiceDiscussionsFileURL),
           let decodedV = try? decoder.decode([VoiceDiscussionEntry].self, from: vData) {
            voiceDiscussions = decodedV.sorted { $0.createdAt > $1.createdAt }
        } else {
            voiceDiscussions = []
        }
    }

    public func record(forModule module: String, questionType: String) -> TypeMasteryRecord? {
        let key = makeRecordId(module: module, questionType: questionType)
        return records.first(where: { $0.id == key || $0.questionType == questionType })
    }

    public func usedQids(forModule module: String? = nil, questionType: String) -> [String] {
        let cleanType = questionType.trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [String] = []
        var seen = Set<String>()
        for rec in records {
            let typeMatches = cleanType.isEmpty || rec.questionType == cleanType || rec.questionType.contains(cleanType)
            let modMatches = module == nil || module!.isEmpty || rec.module == module!
            if typeMatches && modMatches {
                for qid in rec.usedBankQids where !qid.isEmpty && seen.insert(qid).inserted {
                    out.append(qid)
                }
            }
        }
        return out
    }

    @discardableResult
    public func recordDiagnosis(
        module: String,
        questionType: String,
        insight: String,
        incrementError: Bool = true,
        bankQid: String? = nil,
        now: Date = Date()
    ) throws -> TypeMasteryRecord {
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let id = makeRecordId(module: module, questionType: questionType)
        let cleanInsight = Self.normalizeInsightSnippet(insight)

        if let idx = records.firstIndex(where: { $0.id == id }) {
            var existing = records[idx]
            if incrementError {
                existing.sourceErrorCount += 1
                if existing.status == .mastered {
                    existing.status = .retesting
                }
            }
            if !cleanInsight.isEmpty {
                let cleanOld = Self.normalizeInsightSnippet(existing.keyInsights)
                if cleanOld.isEmpty {
                    existing.keyInsights = cleanInsight
                } else if !cleanOld.contains(cleanInsight) {
                    existing.keyInsights = String("\(cleanInsight)；\(cleanOld)".prefix(320))
                } else {
                    existing.keyInsights = cleanOld
                }
            }
            if let qid = bankQid?.trimmingCharacters(in: .whitespacesAndNewlines), !qid.isEmpty,
               !existing.usedBankQids.contains(qid) {
                existing.usedBankQids.append(qid)
            }
            existing.updatedAt = nowMs
            records[idx] = existing
            records.sort { $0.updatedAt > $1.updatedAt }
            try persistRecords()
            return existing
        }

        let created = TypeMasteryRecord(
            id: id,
            module: module,
            questionType: questionType,
            status: .unmastered,
            sourceErrorCount: incrementError ? 1 : 0,
            retestRound: 0,
            retestRounds: [],
            keyInsights: String(cleanInsight.prefix(320)),
            usedBankQids: bankQid.map { [$0] } ?? [],
            updatedAt: nowMs
        )
        records.insert(created, at: 0)
        try persistRecords()
        return created
    }

    @discardableResult
    public func recordVoiceDiscussion(
        paperHash: String,
        paperTitle: String,
        questionId: String,
        questionLabel: String,
        module: String,
        questionType: String,
        transcript: String,
        aiDiagnosis: String,
        insightSnippet: String? = nil,
        incrementError: Bool = true,
        now: Date = Date()
    ) throws -> VoiceDiscussionEntry {
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let entry = VoiceDiscussionEntry(
            paperHash: paperHash,
            paperTitle: paperTitle,
            questionId: questionId,
            questionLabel: questionLabel,
            module: module,
            questionType: questionType,
            transcript: transcript.trimmingCharacters(in: .whitespacesAndNewlines),
            aiDiagnosis: aiDiagnosis.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: nowMs
        )
        voiceDiscussions.insert(entry, at: 0)
        if voiceDiscussions.count > 120 {
            voiceDiscussions = Array(voiceDiscussions.prefix(120))
        }
        try persistVoiceDiscussions()

        let parsed = Self.parseStructuredDiagnosis(aiDiagnosis, fallbackModule: module, questionLabel: questionLabel)
        let insight = insightSnippet?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalInsight = (insight?.isEmpty == false ? insight! : parsed.misconception)
        _ = try recordDiagnosis(
            module: parsed.module,
            questionType: questionType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? parsed.questionType : questionType,
            insight: finalInsight,
            incrementError: incrementError,
            now: now
        )
        return entry
    }

    /// 交卷后根据同题型复测成绩推进或回退状态机：全对且无卡壳/漏答 -> mastered；否则保持 retesting
    @discardableResult
    public func recordRetestOutcome(
        module: String,
        questionType: String,
        totalCount: Int,
        correctCount: Int,
        slowOrErasedCount: Int,
        bankQids: [String],
        additionalInsight: String? = nil,
        now: Date = Date()
    ) throws -> TypeMasteryRecord {
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let safeTotal = max(1, totalCount)
        let acc = ((Double(correctCount) / Double(safeTotal)) * 1000.0).rounded() / 10.0
        let passedCleanly = (totalCount > 0 && correctCount == totalCount && slowOrErasedCount == 0)
        let round = TypeRetestRound(
            testedAt: nowMs,
            questionCount: totalCount,
            correctCount: correctCount,
            slowOrErasedCount: slowOrErasedCount,
            accuracyPercent: acc,
            hadStuckOrError: !passedCleanly,
            bankQids: bankQids,
            summary: passedCleanly
                ? "复测全对（\(correctCount)/\(totalCount)，无卡壳），已掌握该题型"
                : "复测 \(correctCount)/\(totalCount)（含卡壳 \(slowOrErasedCount) 题），需继续同题型巩固"
        )

        let id = makeRecordId(module: module, questionType: questionType)
        var target: TypeMasteryRecord
        if let idx = records.firstIndex(where: { $0.id == id }) {
            target = records.remove(at: idx)
        } else {
            target = TypeMasteryRecord(
                id: id,
                module: module,
                questionType: questionType,
                status: .retesting,
                sourceErrorCount: 1
            )
        }

        target.retestRounds.append(round)
        target.retestRound = target.retestRounds.count
        for qid in bankQids where !qid.isEmpty && !target.usedBankQids.contains(qid) {
            target.usedBankQids.append(qid)
        }
        if let add = additionalInsight.map({ Self.normalizeInsightSnippet($0) }), !add.isEmpty {
            let cleanOld = Self.normalizeInsightSnippet(target.keyInsights)
            target.keyInsights = cleanOld.isEmpty ? add : String("\(add)；\(cleanOld)".prefix(320))
        }
        target.status = passedCleanly ? .mastered : .retesting
        target.updatedAt = nowMs

        records.insert(target, at: 0)
        try persistRecords()
        return target
    }

    public func statusCounts() -> (unmastered: Int, retesting: Int, mastered: Int) {
        var u = 0, r = 0, m = 0
        for rec in records {
            switch rec.status {
            case .unmastered: u += 1
            case .retesting: r += 1
            case .mastered: m += 1
            }
        }
        return (u, r, m)
    }

    /// 分层精准记忆上下文（仅注入薄弱题型画像 + 当前题型轨迹，节省 Token 且更准）
    public func buildLayeredPromptContext(module: String? = nil, questionType: String? = nil) -> String {
        var lines: [String] = []
        let weak = records.filter { $0.status != .mastered }.prefix(5)
        if !weak.isEmpty {
            let summary = weak.map { "\($0.module)·\($0.questionType)[\($0.status.label)/复测\($0.retestRound)轮]" }.joined(separator: "、")
            lines.append("薄弱题型画像：\(summary)")
        }
        if let qt = questionType?.trimmingCharacters(in: .whitespacesAndNewlines), !qt.isEmpty,
           let matched = record(forModule: module ?? "", questionType: qt) {
            lines.append("当前题型轨迹（\(matched.module)·\(matched.questionType)）：原错 \(matched.sourceErrorCount) 次，已复测 \(matched.retestRound) 轮，状态=\(matched.status.label)，要点：\(matched.keyInsights.isEmpty ? "待沉淀" : matched.keyInsights)")
        }
        if let mod = module?.trimmingCharacters(in: .whitespacesAndNewlines), !mod.isEmpty {
            let recentVoices = voiceDiscussions.filter { $0.module == mod }.prefix(2)
            for vd in recentVoices where !vd.transcript.isEmpty {
                lines.append("近期同类语音复盘（\(vd.questionType)）：\(String(vd.transcript.prefix(90)))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 生成可嵌入 learner_memory.md 的 Markdown 章节
    public func buildMemoryMarkdownSection() -> String {
        guard !records.isEmpty || !voiceDiscussions.isEmpty else { return "" }
        var lines: [String] = []
        lines.append("## 三、细粒度题型掌握进度（TypeMastery 状态机）")
        for rec in records.prefix(12) {
            let latestAcc = rec.retestRounds.last.map { String(format: "%.0f%%", $0.accuracyPercent) } ?? "未复测"
            lines.append("- **[\(rec.status.label)] \(rec.module) · \(rec.questionType)**（原错 \(rec.sourceErrorCount) / 复测 \(rec.retestRound) 轮 / 最近正确率 \(latestAcc)）：\(rec.keyInsights.isEmpty ? "持续关注思路准确性" : rec.keyInsights)")
        }
        if !voiceDiscussions.isEmpty {
            lines.append("")
            lines.append("### 近期试卷内语音思路复盘")
            for vd in voiceDiscussions.prefix(5) {
                let talk = vd.transcript.isEmpty ? "（无语音转写）" : String(vd.transcript.prefix(80))
                lines.append("- **\(vd.questionLabel)** [\(vd.questionType)]：口述「\(talk)」")
            }
        }
        return lines.joined(separator: "\n")
    }

    public func clearAllForTests() throws {
        records.removeAll()
        voiceDiscussions.removeAll()
        try persistRecords()
        try persistVoiceDiscussions()
    }

    /// 从 AI 诊断全文结构化提取【核心题型】、【母题特征与通用解法】、【思路与笔迹共性误区】、【同题型复测建议】
    public nonisolated static func parseStructuredDiagnosis(
        _ text: String,
        fallbackModule: String,
        questionLabel: String
    ) -> ParsedTypeDiagnosis {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)

        func extractSection(_ markers: [String]) -> String {
            for marker in markers {
                guard let startRange = clean.range(of: marker) else { continue }
                let after = String(clean[startRange.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ：:\n\t*#"))
                let nextMarkers = ["【核心题型】", "【母题特征", "【思路与笔迹", "【同题型复测", "\n##", "\n###"]
                var cutIdx = after.endIndex
                for next in nextMarkers where next != marker {
                    if let r = after.range(of: next), r.lowerBound < cutIdx {
                        cutIdx = r.lowerBound
                    }
                }
                let slice = String(after[..<cutIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !slice.isEmpty {
                    return slice
                }
            }
            return ""
        }

        let coreLineRaw = extractSection(["【核心题型】"])
        var resolvedModule = fallbackModule.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedModule.isEmpty { resolvedModule = "资料分析" }
        var resolvedType = ""

        if !coreLineRaw.isEmpty {
            let cleanCore = Self.stripInlineBackticks(coreLineRaw).replacingOccurrences(of: "*", with: "")
            let firstLine = cleanCore.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? cleanCore
            let parts = firstLine
                .replacingOccurrences(of: "|", with: "·")
                .replacingOccurrences(of: "-", with: "·")
                .components(separatedBy: "·")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if parts.count >= 2 {
                resolvedModule = parts[0]
                resolvedType = parts[1]
            } else if let single = parts.first {
                resolvedType = single
            }
        }

        if resolvedType.isEmpty {
            resolvedType = inferTypeFromText(clean + " " + questionLabel, module: resolvedModule)
        }

        let feature = Self.stripInlineBackticks(extractSection(["【母题特征与通用解法】", "【母题特征】", "2. **最短正确解题路径**"]))
        let misconception = Self.stripInlineBackticks(extractSection(["【思路与笔迹共性误区】", "【思路与笔迹】", "1. **思路与实际笔迹偏差对照**"]))
        let retestHint = Self.stripInlineBackticks(extractSection(["【同题型复测建议】", "3. **一句话避坑规则**"]))

        let coreTag = Self.stripInlineBackticks(
            coreLineRaw.isEmpty
                ? "\(resolvedModule) · \(resolvedType)"
                : (coreLineRaw.components(separatedBy: .newlines).first ?? resolvedType)
        ).replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedTypeDiagnosis(
            module: resolvedModule,
            questionType: resolvedType,
            coreTagLine: coreTag,
            patternFeature: feature.isEmpty ? "先定位时间口径与基准，再用百化分或截位估算快速对比选项。" : feature,
            misconception: misconception.isEmpty ? (clean.isEmpty ? "需重点核查审题基准方向与估算边界。" : String(Self.stripInlineBackticks(clean).prefix(160))) : misconception,
            retestHint: retestHint.isEmpty ? "建议抽取 2–3 道同题型真题在画布独立复测确认。" : retestHint
        )
    }

    public nonisolated static func normalizeInsightSnippet(_ raw: String) -> String {
        let stripped = stripInlineBackticks(raw)
        let trimSet = CharacterSet(charactersIn: " \t\n\r。；;，,")
        return stripped.trimmingCharacters(in: trimSet)
    }

    public nonisolated static func stripInlineBackticks(_ raw: String) -> String {
        raw.replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func inferTypeFromText(_ raw: String, module: String = "资料分析") -> String {
        let candidates = [
            "两期比重差", "基期比重", "现期比重", "基期计算", "现期计算",
            "增长量比较", "增长量计算", "混合增长率", "年均增长率", "间隔增长率", "增长率计算",
            "平均数增长率", "两期平均数", "工程问题", "行程问题", "经济利润", "排列组合",
            "概率问题", "几何问题", "削弱质疑", "加强支持", "前提假设", "翻译推理", "真假推理",
            "中心理解", "细节判断", "逻辑填空", "比重差"
        ]
        for c in candidates where raw.contains(c) {
            return c == "比重差" ? "两期比重差" : c
        }
        if module.contains("数量") { return "数学运算" }
        if module.contains("判断") { return "逻辑判断" }
        if module.contains("言语") { return "片段阅读" }
        if module.contains("常识") { return "常识判断" }
        return "基期与比重计算"
    }

    private func makeRecordId(module: String, questionType: String) -> String {
        let m = module.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = questionType.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(m.isEmpty ? "综合" : m)::\(q.isEmpty ? "综合题型" : q)"
    }

    private func persistRecords() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try encoder.encode(records)
        try data.write(to: masteryFileURL, options: .atomic)
    }

    private func persistVoiceDiscussions() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try encoder.encode(voiceDiscussions)
        try data.write(to: voiceDiscussionsFileURL, options: .atomic)
    }
}
