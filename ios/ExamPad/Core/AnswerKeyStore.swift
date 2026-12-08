import Foundation
import Combine
import PDFKit

/// 单份试卷的标准答案持久化模型（存 Documents/ExamPadData/answer_keys/<paperHash>.json，绝不污染 events.jsonl）
public struct AnswerKeyRecord: Codable, Equatable, Identifiable, Sendable {
    public let paperHash: String
    public let paperTitle: String
    public let answers: [String: String]
    public let sourceHint: String
    public let updatedAt: Int64

    public var id: String { paperHash }

    public var typedAnswers: [String: AnswerOption] {
        var out: [String: AnswerOption] = [:]
        for (qid, raw) in answers {
            if let opt = AnswerOption(rawValue: raw.uppercased()) {
                out[qid] = opt
            }
        }
        return out
    }

    public init(
        paperHash: String,
        paperTitle: String,
        answers: [String: String],
        sourceHint: String = "文本录入",
        updatedAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    ) {
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.answers = answers
        self.sourceHint = sourceHint
        self.updatedAt = updatedAt
    }
}

/// 智能答案解析器：支持「1-5 ACBDC」「1.A 2、B」「ACBDC」及 PDF 尾页参考答案提取
public enum AnswerKeyParser {
    public static func questionId(for number: Int) -> String {
        String(format: "q%03d", max(1, number))
    }

    public static func questionNumber(from questionId: String) -> Int? {
        let digits = questionId.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "q", with: "")
        return Int(digits)
    }

    public static func parse(_ rawText: String) -> [String: AnswerOption] {
        let normalizedText = rawText
            .replacingOccurrences(of: "～", with: "~")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "、", with: ".")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "，", with: " ")

        var result: [String: AnswerOption] = [:]
        var consumedRanges: [NSRange] = []

        // 1. 分组范围：如 "1-5 ACBDC", "6~10: B D A C A"
        let groupPattern = #"(\d{1,3})\s*[-~]\s*(\d{1,3})\s*[:.)]?\s*([A-Da-d](?:\s*[A-Da-d])*)"#
        if let groupRegex = try? NSRegularExpression(pattern: groupPattern) {
            let fullRange = NSRange(normalizedText.startIndex..<normalizedText.endIndex, in: normalizedText)
            for match in groupRegex.matches(in: normalizedText, range: fullRange) {
                guard match.numberOfRanges >= 4,
                      let r1 = Range(match.range(at: 1), in: normalizedText),
                      let r2 = Range(match.range(at: 2), in: normalizedText),
                      let r3 = Range(match.range(at: 3), in: normalizedText),
                      let startNum = Int(normalizedText[r1]),
                      let endNum = Int(normalizedText[r2]),
                      startNum >= 1, endNum >= startNum else { continue }

                let letters = normalizedText[r3]
                    .uppercased()
                    .filter { "ABCD".contains($0) }
                let maxMapCount = min(letters.count, (endNum - startNum) + 1)
                for (offset, ch) in letters.prefix(maxMapCount).enumerated() {
                    if let opt = AnswerOption(rawValue: String(ch)) {
                        result[questionId(for: startNum + offset)] = opt
                    }
                }
                consumedRanges.append(match.range)
            }
        }

        // 剔除已消费的分段区，避免二次按单个题号误匹配
        var residual = normalizedText
        for range in consumedRanges.sorted(by: { $0.location > $1.location }) {
            if let swiftRange = Range(range, in: residual) {
                residual.replaceSubrange(swiftRange, with: " ")
            }
        }

        // 2. 题号分隔：如 "1.A 2.C 3)B 4:D 5 A"
        let itemPattern = #"(?:^|[\s,;(/|])(\d{1,3})\s*[.):]?\s*([A-Da-d])(?=$|[\s,;)\]/|.\d])"#
        if let itemRegex = try? NSRegularExpression(pattern: itemPattern) {
            let resRange = NSRange(residual.startIndex..<residual.endIndex, in: residual)
            for match in itemRegex.matches(in: residual, range: resRange) {
                guard match.numberOfRanges >= 3,
                      let rNum = Range(match.range(at: 1), in: residual),
                      let rOpt = Range(match.range(at: 2), in: residual),
                      let num = Int(residual[rNum]),
                      num >= 1, num <= 300,
                      let opt = AnswerOption(rawValue: String(residual[rOpt]).uppercased()) else { continue }
                result[questionId(for: num)] = opt
            }
        }

        if !result.isEmpty {
            return result
        }

        // 3. 纯字母紧凑串回退：如 "ACBDCBDACA" 或 "A C B D A"
        let trimmed = normalizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        let lettersOnly = trimmed.uppercased().filter { "ABCD".contains($0) }
        let nonAllowedChars = trimmed.uppercased().filter { !("ABCD \t\r\n,;".contains($0)) }
        if !lettersOnly.isEmpty && nonAllowedChars.isEmpty {
            for (idx, ch) in lettersOnly.enumerated() {
                if let opt = AnswerOption(rawValue: String(ch)) {
                    result[questionId(for: idx + 1)] = opt
                }
            }
        }

        return result
    }

    /// 扫描 PDF 末尾最多 2 页文本层，定位「参考答案 / 标准答案」区块提取答案
    public static func extractFromPDF(document: PDFDocument) -> [String: AnswerOption] {
        let count = document.pageCount
        guard count > 0 else { return [:] }
        let startIdx = max(0, count - 2)
        let markers = ["参考答案", "标准答案", "答案解析", "答案"]

        for pageIdx in stride(from: count - 1, through: startIdx, by: -1) {
            guard let pageText = document.page(at: pageIdx)?.string, !pageText.isEmpty else { continue }
            for marker in markers {
                if let markerRange = pageText.range(of: marker) {
                    let snippet = String(pageText[markerRange.lowerBound...])
                    let parsed = parse(snippet)
                    if !parsed.isEmpty {
                        return parsed
                    }
                }
            }
        }
        return [:]
    }

    public static func formatCompactSummary(_ answers: [String: AnswerOption]) -> String {
        let sorted = answers.compactMap { qid, opt -> (Int, AnswerOption)? in
            guard let num = questionNumber(from: qid) else { return nil }
            return (num, opt)
        }.sorted { $0.0 < $1.0 }
        return sorted.map { "\($0.0).\($0.1.rawValue)" }.joined(separator: " ")
    }
}

/// 试卷标准答案本地存储（Documents/ExamPadData/answer_keys/）
@MainActor
public final class AnswerKeyStore: ObservableObject {
    public let directoryURL: URL
    @Published public private(set) var keysByPaperHash: [String: AnswerKeyRecord] = [:]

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
            self.directoryURL = docs.appendingPathComponent("ExamPadData/answer_keys", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        loadAll()
    }

    public func loadAll() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            keysByPaperHash = [:]
            return
        }
        var loaded: [String: AnswerKeyRecord] = [:]
        for url in urls where url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url),
               let record = try? decoder.decode(AnswerKeyRecord.self, from: data) {
                loaded[record.paperHash] = record
            }
        }
        keysByPaperHash = loaded
    }

    public func record(for paperHash: String?) -> AnswerKeyRecord? {
        guard let paperHash, !paperHash.isEmpty else { return nil }
        return keysByPaperHash[paperHash]
    }

    public func answerCount(for paperHash: String?) -> Int {
        record(for: paperHash)?.answers.count ?? 0
    }

    @discardableResult
    public func save(
        paperHash: String,
        paperTitle: String,
        answers: [String: AnswerOption],
        sourceHint: String = "文本录入"
    ) throws -> AnswerKeyRecord {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var rawDict: [String: String] = [:]
        for (qid, opt) in answers {
            rawDict[qid] = opt.rawValue
        }
        let rec = AnswerKeyRecord(
            paperHash: paperHash,
            paperTitle: paperTitle,
            answers: rawDict,
            sourceHint: sourceHint
        )
        let data = try encoder.encode(rec)
        let fileURL = directoryURL.appendingPathComponent("\(paperHash).json", isDirectory: false)
        try data.write(to: fileURL, options: .atomic)
        keysByPaperHash[paperHash] = rec
        return rec
    }

    public func delete(paperHash: String) throws {
        let fileURL = directoryURL.appendingPathComponent("\(paperHash).json", isDirectory: false)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        keysByPaperHash.removeValue(forKey: paperHash)
    }
}
