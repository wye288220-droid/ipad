import Foundation
import CoreGraphics
import Combine

/// 画布矩形的 Codable 轻量包装（兼容 JSON / JSONL 持久化）
public struct CanvasRectData: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(_ rect: CGRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: max(1.0, width), height: max(1.0, height))
    }
}

public enum ChatTurnRole: String, Codable, Equatable, Sendable {
    case user
    case assistant
    case system

    public var displayLabel: String {
        switch self {
        case .user: return "我"
        case .assistant: return "AI 导师"
        case .system: return "系统"
        }
    }
}

public struct ChatTurn: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let role: ChatTurnRole
    public let content: String
    public let createdAt: Int64
    public let channelLabel: String
    public let modelLabel: String

    public init(
        id: String = "turn_\(UUID().uuidString.prefix(8))",
        role: ChatTurnRole,
        content: String,
        createdAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
        channelLabel: String,
        modelLabel: String
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.channelLabel = channelLabel
        self.modelLabel = modelLabel
    }
}

public struct QuestionChatThread: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let paperHash: String
    public let paperTitle: String
    public var questionLabel: String
    public var canvasRect: CanvasRectData
    public let createdAt: Int64
    public var updatedAt: Int64
    public var messages: [ChatTurn]

    public init(
        id: String = "thr_\(UUID().uuidString.prefix(8))",
        paperHash: String,
        paperTitle: String,
        questionLabel: String,
        canvasRect: CanvasRectData,
        createdAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
        updatedAt: Int64? = nil,
        messages: [ChatTurn] = []
    ) {
        self.id = id
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.questionLabel = questionLabel
        self.canvasRect = canvasRect
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.messages = messages
    }
}

public struct MistakeLedgerEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let createdAt: Int64
    public let paperHash: String
    public let paperTitle: String
    public let questionLabel: String
    public let moduleTag: String
    public let errorTags: [String]
    public let durationSec: Int
    public let pauseCount: Int
    public let eraseCount: Int
    public let summary: String
    public let takeaway: String

    public init(
        id: String = "led_\(UUID().uuidString.prefix(8))",
        createdAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
        paperHash: String,
        paperTitle: String,
        questionLabel: String,
        moduleTag: String,
        errorTags: [String],
        durationSec: Int,
        pauseCount: Int,
        eraseCount: Int,
        summary: String,
        takeaway: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.questionLabel = questionLabel
        self.moduleTag = moduleTag
        self.errorTags = errorTags
        self.durationSec = durationSec
        self.pauseCount = pauseCount
        self.eraseCount = eraseCount
        self.summary = summary
        self.takeaway = takeaway
    }
}

/// 跨 AI 通用本地学习记忆系统（Documents/ExamPadData/memory/）
/// 彻底解耦单一厂商：同时持久化单题对话流、跨套题错因台账与跨 AI 通用长期学习记忆档案
@MainActor
public final class LearningMemoryStore: ObservableObject {
    public let directoryURL: URL
    public let threadsFileURL: URL
    public let ledgerFileURL: URL
    public let memoryMarkdownURL: URL

    @Published public private(set) var threads: [QuestionChatThread] = []
    @Published public private(set) var ledger: [MistakeLedgerEntry] = []
    @Published public private(set) var userCustomNotes: String = ""
    @Published public private(set) var learnerMemoryMarkdown: String = ""
    private var typeMasterySectionMarkdown: String = ""

    private static let userNotesStartMarker = "<!-- USER_MEMORY_START -->"
    private static let userNotesEndMarker = "<!-- USER_MEMORY_END -->"

    private let prettyEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()
    private let compactEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()
    private let decoder = JSONDecoder()

    public init(directoryURL: URL? = nil) {
        if let custom = directoryURL {
            self.directoryURL = custom
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.directoryURL = docs
                .appendingPathComponent("ExamPadData", isDirectory: true)
                .appendingPathComponent("memory", isDirectory: true)
        }
        self.threadsFileURL = self.directoryURL.appendingPathComponent("threads.json")
        self.ledgerFileURL = self.directoryURL.appendingPathComponent("mistake_ledger.jsonl")
        self.memoryMarkdownURL = self.directoryURL.appendingPathComponent("learner_memory.md")
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        reload()
    }

    public func reload() {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: threadsFileURL),
           let decoded = try? decoder.decode([QuestionChatThread].self, from: data) {
            threads = decoded.sorted { $0.updatedAt > $1.updatedAt }
        } else {
            threads = []
        }

        if let rawLedger = try? String(contentsOf: ledgerFileURL, encoding: .utf8) {
            var entries: [MistakeLedgerEntry] = []
            for line in rawLedger.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      let data = trimmed.data(using: .utf8),
                      let entry = try? decoder.decode(MistakeLedgerEntry.self, from: data) else {
                    continue
                }
                entries.append(entry)
            }
            ledger = entries.sorted { $0.createdAt > $1.createdAt }
        } else {
            ledger = []
        }

        if fm.fileExists(atPath: memoryMarkdownURL.path),
           let md = try? String(contentsOf: memoryMarkdownURL, encoding: .utf8) {
            userCustomNotes = Self.extractUserNotes(from: md)
            learnerMemoryMarkdown = md
        } else {
            userCustomNotes = "记录我的常见易错点与提速口诀（任何 AI 均会自动读取此档案）。"
            rebuildAndSaveMemoryMarkdown()
        }
    }

    public func threadsForPaper(paperHash: String?) -> [QuestionChatThread] {
        guard let paperHash, !paperHash.isEmpty else {
            return threads
        }
        return threads.filter { $0.paperHash == paperHash }
    }

    /// 创建或聚焦既有重合框选区域的单题讨论线程
    @discardableResult
    public func createOrFocusThread(
        paperHash: String,
        paperTitle: String,
        questionLabel: String? = nil,
        canvasRect: CGRect,
        initialMessage: ChatTurn? = nil
    ) -> QuestionChatThread {
        let center = CGPoint(x: canvasRect.midX, y: canvasRect.midY)
        if let idx = threads.firstIndex(where: { thr in
            thr.paperHash == paperHash &&
            (thr.canvasRect.cgRect.contains(center) || thr.canvasRect.cgRect.intersects(canvasRect.insetBy(dx: 12, dy: 12)))
        }) {
            var existing = threads[idx]
            existing.updatedAt = nowMs()
            if let initialMessage {
                existing.messages.append(initialMessage)
            }
            threads[idx] = existing
            threads.sort { $0.updatedAt > $1.updatedAt }
            try? persistThreads()
            return existing
        }

        let samePaperCount = threads.filter { $0.paperHash == paperHash }.count
        let resolvedLabel: String
        if let q = questionLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            resolvedLabel = q
        } else {
            resolvedLabel = "第 \(samePaperCount + 1) 题批注"
        }

        var msgs: [ChatTurn] = []
        if let initialMessage {
            msgs.append(initialMessage)
        }
        let newThread = QuestionChatThread(
            paperHash: paperHash,
            paperTitle: paperTitle,
            questionLabel: resolvedLabel,
            canvasRect: CanvasRectData(canvasRect),
            createdAt: nowMs(),
            updatedAt: nowMs(),
            messages: msgs
        )
        threads.insert(newThread, at: 0)
        try? persistThreads()
        rebuildAndSaveMemoryMarkdown()
        return newThread
    }

    @discardableResult
    public func appendTurn(
        threadId: String,
        role: ChatTurnRole,
        content: String,
        channelLabel: String,
        modelLabel: String
    ) throws -> QuestionChatThread? {
        guard let idx = threads.firstIndex(where: { $0.id == threadId }) else {
            return nil
        }
        let turn = ChatTurn(
            role: role,
            content: content,
            createdAt: nowMs(),
            channelLabel: channelLabel,
            modelLabel: modelLabel
        )
        threads[idx].messages.append(turn)
        threads[idx].updatedAt = turn.createdAt
        let updated = threads[idx]
        threads.sort { $0.updatedAt > $1.updatedAt }
        try persistThreads()
        return updated
    }

    public func deleteThread(id: String) throws {
        threads.removeAll { $0.id == id }
        try persistThreads()
        rebuildAndSaveMemoryMarkdown()
    }

    public func addLedgerEntry(_ entry: MistakeLedgerEntry) throws {
        ledger.removeAll { $0.id == entry.id }
        ledger.insert(entry, at: 0)
        try persistLedger()
        rebuildAndSaveMemoryMarkdown()
    }

    public func updateTypeMasteryMarkdownSection(_ section: String) {
        typeMasterySectionMarkdown = section.trimmingCharacters(in: .whitespacesAndNewlines)
        rebuildAndSaveMemoryMarkdown()
    }

    public func saveUserCustomNotes(_ notes: String) throws {
        userCustomNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        rebuildAndSaveMemoryMarkdown()
        try persistMemoryMarkdown()
    }

    public func saveFullLearnerMemoryMarkdown(_ rawMarkdown: String) throws {
        let cleaned = rawMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let extracted = Self.extractUserNotes(from: cleaned)
        if !extracted.isEmpty {
            userCustomNotes = extracted
        }
        learnerMemoryMarkdown = cleaned + "\n"
        try persistMemoryMarkdown()
    }

    /// 供任何 AI 通道注入的跨厂商全盘历史学习记忆摘要
    public func buildCrossAIContext(for thread: QuestionChatThread? = nil, maxChars: Int = 2400) -> String {
        var parts: [String] = []
        parts.append("【跨 AI 长期学习记忆档案（已解耦模型，请直接接续诊断）】")

        let notes = userCustomNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            parts.append("1. 考生个人备考笔记：\n\(notes)")
        }

        if !ledger.isEmpty {
            let tagCounts = topErrorTags(limit: 5)
            let tagSummary = tagCounts.map { "\($0.tag)(\($0.count)次)" }.joined(separator: "、")
            let avgSec = ledger.reduce(0) { $0 + $1.durationSec } / max(1, ledger.count)
            parts.append("2. 跨套题错因统计（累计 \(ledger.count) 题，均值 \(avgSec)s/题）：高频错因 Top5 = \(tagSummary.isEmpty ? "暂无标签" : tagSummary)")

            let recentLines = ledger.prefix(5).map { item in
                "- [\(item.moduleTag)] \(item.questionLabel) (\(item.durationSec)s, 停\(item.pauseCount)次, 擦\(item.eraseCount)次)：\(item.summary)｜避坑：\(item.takeaway)"
            }
            parts.append("3. 近期错因台账：\n" + recentLines.joined(separator: "\n"))
        } else {
            parts.append("2. 跨套题错因台账：暂无历史入库记录。")
        }

        if let thread {
            parts.append("4. 当前原位框选焦点：《\(thread.paperTitle)》· \(thread.questionLabel)（坐标 x=\(Int(thread.canvasRect.x)), y=\(Int(thread.canvasRect.y)), w=\(Int(thread.canvasRect.width)), h=\(Int(thread.canvasRect.height))）")
            if !thread.messages.isEmpty {
                let historyPreview = thread.messages.suffix(4).map { turn in
                    let clipped = String(turn.content.replacingOccurrences(of: "\n", with: " ").prefix(160))
                    return "- [\(turn.role.displayLabel) / \(turn.modelLabel)] \(clipped)"
                }
                parts.append("5. 本题既有讨论轨迹（无论由哪个 AI 回答，请直接承接）：\n" + historyPreview.joined(separator: "\n"))
            }
        }

        let joined = parts.joined(separator: "\n\n")
        if joined.count <= maxChars {
            return joined
        }
        return String(joined.prefix(max(64, maxChars - 16))) + "\n…（记忆已按上限截断）"
    }

    public func topErrorTags(limit: Int = 5) -> [(tag: String, count: Int)] {
        var freq: [String: Int] = [:]
        for item in ledger {
            for tag in item.errorTags where !tag.isEmpty {
                freq[tag, default: 0] += 1
            }
        }
        return freq
            .sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            .prefix(limit)
            .map { (tag: $0.key, count: $0.value) }
    }

    private func rebuildAndSaveMemoryMarkdown() {
        var lines: [String] = []
        lines.append("# ExamPad 跨 AI 通用长期学习记忆档案")
        lines.append("")
        lines.append("## 一、个人置顶备考记忆（可自由编辑）")
        lines.append(Self.userNotesStartMarker)
        lines.append(userCustomNotes)
        lines.append(Self.userNotesEndMarker)
        lines.append("")
        lines.append("## 二、自动汇总错因与行为画像（跨套题统计）")
        lines.append("- 累计入库错题数：\(ledger.count) 条 · 已记录单题原位讨论：\(threads.count) 题")

        if !ledger.isEmpty {
            let avgSec = ledger.reduce(0) { $0 + $1.durationSec } / max(1, ledger.count)
            let avgErase = Double(ledger.reduce(0) { $0 + $1.eraseCount }) / Double(max(1, ledger.count))
            lines.append(String(format: "- 平均单题耗时：%ds · 平均涂改擦除：%.1f 次", avgSec, avgErase))
            let tops = topErrorTags(limit: 5)
            if !tops.isEmpty {
                lines.append("- 高频错因 Top 5：" + tops.map { "`\($0.tag)` (\($0.count)次)" }.joined(separator: " / "))
            }
            lines.append("")
            lines.append("### 近期典型错因与避坑清单")
            for item in ledger.prefix(8) {
                lines.append("- **\(item.questionLabel)** [\(item.moduleTag)]（\(item.durationSec)s / 停笔\(item.pauseCount) / 擦\(item.eraseCount)）：\(item.summary) → 避坑：\(item.takeaway)")
            }
        } else {
            lines.append("- 暂无错因台账，在画布批注或复盘后点击「存入学习记忆」即可自动沉淀。")
        }

        if !typeMasterySectionMarkdown.isEmpty {
            lines.append("")
            lines.append(typeMasterySectionMarkdown)
        }

        learnerMemoryMarkdown = lines.joined(separator: "\n") + "\n"
        try? persistMemoryMarkdown()
    }

    private static func extractUserNotes(from markdown: String) -> String {
        if let startRange = markdown.range(of: userNotesStartMarker),
           let endRange = markdown.range(of: userNotesEndMarker),
           startRange.upperBound <= endRange.lowerBound {
            return markdown[startRange.upperBound..<endRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private func persistThreads() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try prettyEncoder.encode(threads)
        try data.write(to: threadsFileURL, options: .atomic)
    }

    private func persistLedger() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var out = ""
        for item in ledger {
            let data = try compactEncoder.encode(item)
            if let line = String(data: data, encoding: .utf8) {
                out += line + "\n"
            }
        }
        try Data(out.utf8).write(to: ledgerFileURL, options: .atomic)
    }

    private func persistMemoryMarkdown() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try Data(learnerMemoryMarkdown.utf8).write(to: memoryMarkdownURL, options: .atomic)
    }

    private func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    }
}
