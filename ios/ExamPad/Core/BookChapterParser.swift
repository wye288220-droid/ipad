import Foundation
import PDFKit
import UIKit

/// 书本/答案 PDF 解析器：自动识别 PDFOutline 目录书签与正则章节标题，并支持按题号检索配套答案 PDF
public enum BookChapterParser {
    public struct AnswerExcerptResult: Equatable, Sendable {
        public let text: String
        public let pageIndex: Int
        public let pageImage: Data?

        public init(text: String, pageIndex: Int, pageImage: Data?) {
            self.text = text
            self.pageIndex = pageIndex
            self.pageImage = pageImage
        }
    }

    public static func parseChapters(fromData pdfData: Data) -> [BookChapter] {
        guard let document = PDFDocument(data: pdfData), document.pageCount > 0 else {
            return []
        }
        return parseChapters(from: document)
    }

    /// 优先读 PDFOutline 书签；无书签且页数 >= 6 时按标题正则切章；单卷模考返回空数组视作无分章书本
    public static func parseChapters(from document: PDFDocument) -> [BookChapter] {
        let totalPages = document.pageCount
        guard totalPages > 0 else { return [] }

        if let outlineRoot = document.outlineRoot {
            let outlineChapters = parseFromOutline(root: outlineRoot, document: document, totalPages: totalPages)
            if outlineChapters.count >= 2 {
                return outlineChapters
            }
        }

        guard totalPages >= 6 else {
            return []
        }

        return parseFromTextHeadings(document: document, totalPages: totalPages)
    }

    private static func parseFromOutline(
        root: PDFOutline,
        document: PDFDocument,
        totalPages: Int
    ) -> [BookChapter] {
        var rawEntries: [(title: String, page: Int)] = []
        let childCount = root.numberOfChildren
        for idx in 0..<childCount {
            guard let child = root.child(at: idx) else { continue }
            let rawTitle = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawTitle.isEmpty else { continue }
            if let page = child.destination?.page {
                let oneBased = document.index(for: page) + 1
                if oneBased >= 1 && oneBased <= totalPages {
                    rawEntries.append((rawTitle, oneBased))
                }
            }
        }
        return buildOrderedChapters(from: rawEntries, totalPages: totalPages)
    }

    private static func parseFromTextHeadings(document: PDFDocument, totalPages: Int) -> [BookChapter] {
        let pattern = #"第[一二三四五六七八九十百0-9]+[章节篇讲模块套]|模块[一二三四五六七八九十0-9]+|专项[一二三四五六七八九十0-9]+|套题[0-9]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return []
        }

        var rawEntries: [(title: String, page: Int)] = []
        var seenTitles = Set<String>()

        for pageIdx in 0..<totalPages {
            guard let page = document.page(at: pageIdx),
                  let text = page.string else { continue }
            let lines = text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(8)

            for line in lines {
                let nsLine = line as NSString
                let range = NSRange(location: 0, length: nsLine.length)
                if regex.firstMatch(in: line, options: [], range: range) != nil {
                    let clean = String(line.prefix(36))
                    if !seenTitles.contains(clean) {
                        seenTitles.insert(clean)
                        rawEntries.append((clean, pageIdx + 1))
                    }
                    break
                }
            }
        }

        guard rawEntries.count >= 2 else {
            return []
        }
        return buildOrderedChapters(from: rawEntries, totalPages: totalPages)
    }

    private static func buildOrderedChapters(
        from entries: [(title: String, page: Int)],
        totalPages: Int
    ) -> [BookChapter] {
        var uniqueByPage: [Int: String] = [:]
        for entry in entries {
            if uniqueByPage[entry.page] == nil {
                uniqueByPage[entry.page] = entry.title
            }
        }
        let sortedPages = uniqueByPage.keys.sorted()
        guard sortedPages.count >= 2 else { return [] }

        var chapters: [BookChapter] = []
        for (idx, startPage) in sortedPages.enumerated() {
            let nextStart = (idx + 1 < sortedPages.count) ? sortedPages[idx + 1] : (totalPages + 1)
            let endPage = max(startPage, min(totalPages, nextStart - 1))
            let title = uniqueByPage[startPage] ?? "第 \(idx + 1) 章"
            chapters.append(BookChapter(
                id: String(format: "ch_%02d", idx + 1),
                title: title,
                startPage: startPage,
                endPage: endPage,
                orderIndex: idx
            ))
        }
        return chapters
    }

    /// 从绑定的配套答案 PDF 中定位指定题号的解析文本与对应页面渲染图
    public static func extractAnswerExcerpt(
        answerPDFData: Data,
        questionNumber: Int
    ) -> AnswerExcerptResult? {
        guard questionNumber >= 1,
              let document = PDFDocument(data: answerPDFData),
              document.pageCount > 0 else {
            return nil
        }

        let patterns = [
            "第\\s*\(questionNumber)\\s*题",
            "【\\s*第?\\s*\(questionNumber)\\s*题?\\s*】",
            "(?m)^\\s*\(questionNumber)\\s*[\\.、．\\)）]"
        ]

        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let rawText = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }

            let nsText = rawText as NSString
            var matchLoc: Int?
            for pat in patterns {
                if let regex = try? NSRegularExpression(pattern: pat, options: []),
                   let m = regex.firstMatch(in: rawText, options: [], range: NSRange(location: 0, length: nsText.length)) {
                    matchLoc = m.range.location
                    break
                }
            }
            guard let startLoc = matchLoc else { continue }

            let tailStart = startLoc
            let searchAfter = min(nsText.length, startLoc + 6)
            var endLoc = min(nsText.length, startLoc + 1000)

            let nextNum = questionNumber + 1
            let nextPatterns = [
                "第\\s*\(nextNum)\\s*题",
                "【\\s*第?\\s*\(nextNum)\\s*题?\\s*】",
                "(?m)^\\s*\(nextNum)\\s*[\\.、．\\)）]"
            ]
            if searchAfter < nsText.length {
                let tailRange = NSRange(location: searchAfter, length: nsText.length - searchAfter)
                for np in nextPatterns {
                    if let nRegex = try? NSRegularExpression(pattern: np, options: []),
                       let nm = nRegex.firstMatch(in: rawText, options: [], range: tailRange) {
                        endLoc = min(endLoc, nm.range.location)
                    }
                }
            }

            let sliceRange = NSRange(location: tailStart, length: max(0, endLoc - tailStart))
            let excerpt = nsText.substring(with: sliceRange).trimmingCharacters(in: .whitespacesAndNewlines)
            let imageData = renderAnswerPageJPEG(page: page)
            return AnswerExcerptResult(
                text: excerpt.isEmpty ? rawText : excerpt,
                pageIndex: idx + 1,
                pageImage: imageData
            )
        }

        // 兜底：未正则命中精确题号时返回第 1 页答案内容
        if let firstPage = document.page(at: 0) {
            let text = (firstPage.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return AnswerExcerptResult(
                text: text.isEmpty ? "已绑定答案 PDF（请参考附带答案页图像）" : String(text.prefix(1000)),
                pageIndex: 1,
                pageImage: renderAnswerPageJPEG(page: firstPage)
            )
        }
        return nil
    }

    public struct AnswerPageContent: Sendable {
        public let totalPages: Int
        public let pageIndex: Int
        public let text: String
        public let pageImage: Data?
    }

    public static func renderAnswerPage(answerPDFData: Data, pageIndex: Int) -> AnswerPageContent? {
        guard let document = PDFDocument(data: answerPDFData), document.pageCount > 0 else {
            return nil
        }
        let clamped = min(max(1, pageIndex), document.pageCount)
        guard let page = document.page(at: clamped - 1) else {
            return nil
        }
        let raw = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let display = raw.isEmpty ? "扫描版答案页 P\(clamped)（请查看上方页面图像或发给 AI 解析）" : raw
        return AnswerPageContent(
            totalPages: document.pageCount,
            pageIndex: clamped,
            text: String(display.prefix(1600)),
            pageImage: renderAnswerPageJPEG(page: page)
        )
    }

    public static func renderAnswerPageJPEG(page: PDFPage, maxLongEdge: CGFloat = 1200.0) -> Data? {
        let box = page.bounds(for: .mediaBox)
        let w = max(100.0, box.width)
        let h = max(100.0, box.height)
        let scale = min(2.0, maxLongEdge / max(w, h))
        let outSize = CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: outSize, format: format)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: outSize))
            cg.saveGState()
            cg.translateBy(x: 0, y: outSize.height)
            cg.scaleBy(x: scale, y: -scale)
            cg.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }
        return img.jpegData(compressionQuality: 0.82)
    }
}
