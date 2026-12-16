import Foundation
import CoreGraphics
import PDFKit

/// 单道题在 PDF 长卷画布上的空间锚点与题干摘录
public struct PDFQuestionAnchor: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(pageIndex)_\(questionId)" }
    public let questionNumber: Int
    public let questionId: String
    public let pageIndex: Int
    public let canvasRect: CGRect
    public let excerptText: String
    public let passageExcerpt: String?

    public init(
        questionNumber: Int,
        questionId: String,
        pageIndex: Int,
        canvasRect: CGRect,
        excerptText: String,
        passageExcerpt: String? = nil
    ) {
        self.questionNumber = questionNumber
        self.questionId = questionId
        self.pageIndex = pageIndex
        self.canvasRect = canvasRect
        self.excerptText = excerptText
        self.passageExcerpt = passageExcerpt
    }
}

/// 阿拉伯数字与中文数字题号解析器（支持 "第3题"、"第十二题"、"3题"、"Q3" 等）
public enum QuestionNumberParser {
    public static func parseQuestionNumber(from raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // 1. 优先匹配 "第 X 题"（阿拉伯数字）或 "Q12" / "q12" / "X题"
        let arabicPatterns = [
            #"第\s*(\d{1,3})\s*题"#,
            #"\b[Qq]\s*(\d{1,3})\b"#,
            #"(?:^|[^\d])(\d{1,3})\s*题"#
        ]
        for pattern in arabicPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []),
               let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text)),
               match.numberOfRanges >= 2,
               let r = Range(match.range(at: 1), in: text),
               let num = Int(text[r]),
               num >= 1 && num <= 200 {
                return num
            }
        }

        // 2. 匹配中文数字："第一题"、"第十二题"、"第二十三题"、"第一百零一题"
        let cnPattern = #"第\s*([零〇一二两三四五六七八九十百]{1,8})\s*题"#
        if let regex = try? NSRegularExpression(pattern: cnPattern, options: []),
           let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text)),
           match.numberOfRanges >= 2,
           let r = Range(match.range(at: 1), in: text),
           let num = parseChineseInt(String(text[r])),
           num >= 1 && num <= 200 {
            return num
        }

        return nil
    }

    public static func parseChineseInt(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let digitMap: [Character: Int] = [
            "零": 0, "〇": 0,
            "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]

        var total = 0
        var current = 0
        var hasValue = false
        for ch in s {
            if let d = digitMap[ch] {
                current = d
                hasValue = true
            } else if ch == "十" {
                let lhs = current == 0 ? 1 : current
                total += lhs * 10
                current = 0
                hasValue = true
            } else if ch == "百" {
                let lhs = current == 0 ? 1 : current
                total += lhs * 100
                current = 0
                hasValue = true
            } else {
                return nil
            }
        }
        guard hasValue else { return nil }
        return total + current
    }
}

/// 纯 PDFKit 题号锚定与笔迹/停顿/擦除空间归属解析器
public enum PDFQuestionLocator {
    private static let scratchRightPadding: CGFloat = 320.0
    private static let scratchLeftPadding: CGFloat = 240.0

    public static func extractAnchors(
        document: PDFDocument,
        slices: [PDFPageSlice]
    ) -> [PDFQuestionAnchor] {
        guard !slices.isEmpty else { return [] }
        var anchors: [PDFQuestionAnchor] = []
        var carryOverPassage: String? = nil

        // 支持行首 "第 1 题"、"第1题"、"1."、"1、"、"1．"、"1)"、"1）"
        let linePattern = #"^\s*(?:第\s*(\d{1,3})\s*题|(\d{1,3})\s*[\.、．\)）](?!\d))"#
        let lineRegex = try? NSRegularExpression(pattern: linePattern, options: [.anchorsMatchLines])

        for slice in slices {
            let pageIndex = slice.block.pageIndex
            let pdfIdx = max(0, pageIndex - 1)
            guard let page = document.page(at: pdfIdx) else { continue }
            let rawText = page.string ?? ""
            let cleanedPageText = stripPageFooter(from: rawText)
            guard !cleanedPageText.isEmpty, let lineRegex else { continue }

            let nsText = cleanedPageText as NSString
            let matches = lineRegex.matches(
                in: cleanedPageText,
                options: [],
                range: NSRange(location: 0, length: nsText.length)
            )

            struct RawMatch {
                let number: Int
                let range: NSRange
                let topCanvasY: CGFloat
            }

            let mediaBox = page.bounds(for: .mediaBox)
            let sRect = slice.canvasCGRect
            let scaleFactor = sRect.width / max(1.0, mediaBox.width)

            var parsedMatches: [RawMatch] = []
            var seenNumbersOnPage = Set<Int>()

            for m in matches {
                let groupRange: NSRange
                if m.range(at: 1).location != NSNotFound {
                    groupRange = m.range(at: 1)
                } else if m.range(at: 2).location != NSNotFound {
                    groupRange = m.range(at: 2)
                } else {
                    continue
                }
                let numStr = nsText.substring(with: groupRange)
                guard let qNum = Int(numStr), qNum >= 1, qNum <= 200 else { continue }
                guard !seenNumbersOnPage.contains(qNum) else { continue }

                // 过滤年份/序号误判（例如 "2025 年" 不会命中，但防止 "20." 后无题干的短页眉）
                let afterLoc = m.range.location + m.range.length
                let tailPreview = nsText.substring(with: NSRange(
                    location: afterLoc,
                    length: min(24, max(0, nsText.length - afterLoc))
                )).trimmingCharacters(in: .whitespacesAndNewlines)
                if tailPreview.isEmpty && m.range(at: 1).location == NSNotFound {
                    continue
                }

                seenNumbersOnPage.insert(qNum)

                let topCanvasY: CGFloat
                if let selection = page.selection(for: m.range) {
                    let pdfBounds = selection.bounds(for: page)
                    if !pdfBounds.isEmpty && pdfBounds.height > 0 {
                        let rawY = sRect.maxY - (pdfBounds.maxY - mediaBox.minY - CGFloat(slice.trimBottom)) * scaleFactor
                        topCanvasY = min(sRect.maxY - 24, max(sRect.minY, rawY))
                    } else {
                        let ratio = CGFloat(m.range.location) / CGFloat(max(1, nsText.length))
                        topCanvasY = sRect.minY + sRect.height * ratio
                    }
                } else {
                    let ratio = CGFloat(m.range.location) / CGFloat(max(1, nsText.length))
                    topCanvasY = sRect.minY + sRect.height * ratio
                }

                parsedMatches.append(RawMatch(number: qNum, range: m.range, topCanvasY: topCanvasY))
            }

            if parsedMatches.isEmpty {
                // 若整页无题号但含有资料分析材料，保留给后续页继承
                if let detectedMat = extractPassageCandidate(from: cleanedPageText) {
                    carryOverPassage = detectedMat
                }
                continue
            }

            parsedMatches.sort { $0.topCanvasY < $1.topCanvasY }

            // 提取第一题之前的页面材料（如资料分析文字+表格）
            let preQuestionText = nsText.substring(to: parsedMatches[0].range.location)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let pagePassage = extractPassageCandidate(from: preQuestionText)
            let activePassage: String?
            if let pagePassage {
                activePassage = pagePassage
                carryOverPassage = pagePassage
            } else if cleanedPageText.contains("资料分析") || cleanedPageText.contains("材料") {
                activePassage = carryOverPassage
            } else {
                activePassage = nil
            }

            for idx in 0..<parsedMatches.count {
                let curr = parsedMatches[idx]
                let nextTopY: CGFloat = (idx + 1 < parsedMatches.count)
                    ? max(curr.topCanvasY + 56.0, parsedMatches[idx + 1].topCanvasY - 8.0)
                    : sRect.maxY
                let qTopY = max(sRect.minY, curr.topCanvasY - 8.0)
                let qHeight = max(56.0, nextTopY - qTopY)
                let rect = CGRect(
                    x: sRect.minX,
                    y: qTopY,
                    width: sRect.width + scratchRightPadding,
                    height: qHeight
                )

                let textStart = curr.range.location
                let textEnd = (idx + 1 < parsedMatches.count) ? parsedMatches[idx + 1].range.location : nsText.length
                let rawExcerpt = nsText.substring(with: NSRange(location: textStart, length: max(0, textEnd - textStart)))
                let excerpt = cleanExcerpt(rawExcerpt, maxChars: 1200)

                anchors.append(PDFQuestionAnchor(
                    questionNumber: curr.number,
                    questionId: String(format: "q%03d", curr.number),
                    pageIndex: pageIndex,
                    canvasRect: rect,
                    excerptText: excerpt,
                    passageExcerpt: activePassage
                ))
            }
        }

        return anchors
    }

    public static func populateLayoutMap(_ layoutMap: [LayoutBlock], anchors: [PDFQuestionAnchor]) -> [LayoutBlock] {
        guard !anchors.isEmpty else { return layoutMap }
        return layoutMap.map { block in
            var qids: [String] = []
            var seen = Set<String>()
            for anchor in anchors where anchor.pageIndex == block.pageIndex {
                if seen.insert(anchor.questionId).inserted {
                    qids.append(anchor.questionId)
                }
            }
            if qids.isEmpty {
                return block
            }
            return LayoutBlock(
                blockId: block.blockId,
                source: block.source,
                pageIndex: block.pageIndex,
                canvasRect: block.canvasRect,
                role: block.role,
                passageId: block.passageId,
                questionIds: qids
            )
        }
    }

    public static func resolveQuestionAnchor(
        forSamples samples: [StrokeSample],
        anchors: [PDFQuestionAnchor]
    ) -> PDFQuestionAnchor? {
        guard !samples.isEmpty, !anchors.isEmpty else { return nil }
        let count = Double(samples.count)
        let cx = samples.reduce(0.0) { $0 + $1.x } / count
        let cy = samples.reduce(0.0) { $0 + $1.y } / count
        return resolveQuestionAnchor(forPoint: CGPoint(x: cx, y: cy), anchors: anchors)
    }

    public static func resolveQuestionAnchor(
        forPoint point: CGPoint,
        anchors: [PDFQuestionAnchor]
    ) -> PDFQuestionAnchor? {
        guard !anchors.isEmpty else { return nil }

        // 1. 优先命中题目区或右侧草稿演算带 [minX - 240, maxX]
        let expandedMatches = anchors.filter { anchor in
            let r = anchor.canvasRect
            let xOk = point.x >= (r.minX - scratchLeftPadding) && point.x <= r.maxX
            let yOk = point.y >= r.minY && point.y <= r.maxY
            return xOk && yOk
        }
        if let exact = expandedMatches.min(by: { abs($0.canvasRect.midY - point.y) < abs($1.canvasRect.midY - point.y) }) {
            return exact
        }

        // 2. 退化按 Y 轴垂直区间命中（支持左侧更宽草稿区或跨行偏差）
        let bandMatches = anchors.filter { point.y >= $0.canvasRect.minY - 12 && point.y <= $0.canvasRect.maxY + 12 }
        if let byY = bandMatches.min(by: { abs($0.canvasRect.midY - point.y) < abs($1.canvasRect.midY - point.y) }) {
            return byY
        }

        // 3. 最近中线距离兜底
        return anchors.min(by: {
            let dy0 = abs($0.canvasRect.midY - point.y)
            let dy1 = abs($1.canvasRect.midY - point.y)
            return dy0 < dy1
        })
    }

    public static func resolveQuestionAnchor(
        forRect rect: CGRect,
        anchors: [PDFQuestionAnchor]
    ) -> PDFQuestionAnchor? {
        guard !anchors.isEmpty else { return nil }
        if let intersecting = anchors
            .filter({ $0.canvasRect.insetBy(dx: -scratchLeftPadding, dy: 0).intersects(rect) })
            .max(by: {
                let i0 = $0.canvasRect.insetBy(dx: -scratchLeftPadding, dy: 0).intersection(rect)
                let i1 = $1.canvasRect.insetBy(dx: -scratchLeftPadding, dy: 0).intersection(rect)
                return (i0.width * i0.height) < (i1.width * i1.height)
            }) {
            return intersecting
        }
        return resolveQuestionAnchor(forPoint: CGPoint(x: rect.midX, y: rect.midY), anchors: anchors)
    }

    private static func stripPageFooter(from text: String) -> String {
        var lines = text.components(separatedBy: .newlines)
        let footerPattern = #"^\s*[—\-–·\s]*第\s*\d+\s*[/／]\s*\d+\s*页[—\-–·\s]*$"#
        guard let regex = try? NSRegularExpression(pattern: footerPattern, options: []) else {
            return text
        }
        while let last = lines.last {
            let trimmed = last.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                lines.removeLast()
                continue
            }
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if regex.firstMatch(in: trimmed, options: [], range: range) != nil {
                lines.removeLast()
            } else {
                break
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func extractPassageCandidate(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 40 else { return nil }
        if trimmed.contains("资料分析") || trimmed.contains("【") || trimmed.contains("同比增长") || trimmed.contains("万亿元") {
            return cleanExcerpt(trimmed, maxChars: 1200)
        }
        return nil
    }

    private static func cleanExcerpt(_ raw: String, maxChars: Int) -> String {
        let normalized = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if normalized.count <= maxChars {
            return normalized
        }
        return String(normalized.prefix(maxChars)) + "…"
    }
}
