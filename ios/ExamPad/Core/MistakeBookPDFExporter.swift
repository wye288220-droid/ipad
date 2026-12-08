import Foundation
import UIKit
import PDFKit

/// 纯原生 A4 错题本 PDF 导出器（UIGraphicsPDFRenderer，零第三方依赖，正文含约 220pt 空白演算区，尾页独立防剧透答案解析）
public enum MistakeBookPDFExporter {
    public static let a4PageSize = CGSize(width: 595.0, height: 842.0)

    /// 导出标准 A4 专属错题复习本 PDF Data（保证至少 2 页：正文 + 尾页参考答案）
    @MainActor
    public static func exportPDFData(
        items: [SpacedReviewItem],
        library: PaperLibrary?,
        title: String = "ExamPad 专属错题复习本",
        generatedAt: Date = Date()
    ) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: a4PageSize), format: format)

        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        let dateStr = dateFmt.string(from: generatedAt)

        // 预先按 paperHash 缓存加载后的 PDFDocument 与切片，避免同一份 PDF 重复解析
        var loadedPaperCache: [String: (doc: PDFDocument, slices: [PDFPageSlice])] = [:]
        if let library {
            for item in items where loadedPaperCache[item.paperHash] == nil {
                if let pdfData = library.loadPaperData(paperHash: item.paperHash),
                   let doc = PDFDocument(data: pdfData),
                   let loaded = PDFStripRenderer.loadPaper(
                    pdfData: pdfData,
                    title: item.paperTitle,
                    paperHash: item.paperHash,
                    seamless: SeamlessMergeSettings.isEnabled()
                   ) {
                    loadedPaperCache[item.paperHash] = (doc, loaded.slices)
                }
            }
        }

        let inkDark = UIColor(hex: "#09090B")
        let inkMuted = UIColor(hex: "#71717A")
        let borderLight = UIColor(hex: "#E4E4E7")
        let badgeBg = UIColor(hex: "#F4F4F5")
        let dotColor = UIColor(hex: "#D4D4D8")

        return renderer.pdfData { ctx in
            let marginX: CGFloat = 36.0
            let contentW = a4PageSize.width - (marginX * 2)
            let scratchHeight: CGFloat = 205.0

            // MARK: 一、正文题目页（2 题/页 或 超高题干自动换页，留足空白点阵草稿区）
            let workItems = items
            var pageNum = 0

            func startBodyPage() {
                pageNum += 1
                ctx.beginPage()
                drawPageHeader(
                    title: "\(title) · \(dateStr)",
                    subtitle: "共 \(workItems.count) 道重点复盘错题（参考答案与错因提示置于末页防剧透）",
                    pageLabel: "第 \(pageNum) 页",
                    marginX: marginX,
                    contentW: contentW,
                    inkDark: inkDark,
                    inkMuted: inkMuted,
                    borderLight: borderLight
                )
            }

            if workItems.isEmpty {
                startBodyPage()
                let emptyRect = CGRect(x: marginX, y: 110, width: contentW, height: 140)
                badgeBg.setFill()
                UIBezierPath(roundedRect: emptyRect, cornerRadius: 8).fill()
                drawParagraph(
                    "当前暂无待复习错题条目。完成测验自动判分并加入 1/3/7 天二刷计划后，即可一键生成完整带原题裁图与点阵草稿区的错题复习本。",
                    in: emptyRect.insetBy(dx: 16, dy: 20),
                    font: UIFont.systemFont(ofSize: 12.5),
                    color: inkMuted
                )
            } else {
                startBodyPage()
                var cursorY: CGFloat = 86.0
                var printedMaterials = Set<String>()

                for (idx, item) in workItems.enumerated() {
                    let cached = loadedPaperCache[item.paperHash]

                    // 资料分析错题：先完整嵌入上方材料文本与表格（同篇材料仅渲染一次，绝不再只切下方选项）
                    let passageImg: UIImage? = {
                        guard let pRect = item.passageRect, let pair = cached else { return nil }
                        return PDFStripRenderer.renderRegion(
                            document: pair.doc,
                            slices: pair.slices,
                            canvasRect: pRect.cgRect,
                            scale: 2.0,
                            theme: .light
                        )
                    }()
                    let matText = (item.materialText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let matFP: String? = {
                        if let pRect = item.passageRect {
                            return "rect:\(item.paperHash):\(Int(pRect.x)):\(Int(pRect.y)):\(Int(pRect.width)):\(Int(pRect.height))"
                        }
                        if !matText.isEmpty {
                            return "text:\(matText.prefix(100))"
                        }
                        return nil
                    }()

                    if let fp = matFP, !printedMaterials.contains(fp), (passageImg != nil || !matText.isEmpty) {
                        printedMaterials.insert(fp)
                        let matBodyH: CGFloat = {
                            if let pImg = passageImg, pImg.size.width > 0 {
                                let r = pImg.size.height / pImg.size.width
                                return min(230.0, max(120.0, (contentW - 16.0) * r))
                            }
                            return 110.0
                        }()
                        let matBlockH = 22.0 + matBodyH + 10.0
                        if cursorY + matBlockH > a4PageSize.height - 24.0 {
                            startBodyPage()
                            cursorY = 86.0
                        }
                        let mBadge = CGRect(x: marginX, y: cursorY, width: contentW, height: 20.0)
                        badgeBg.setFill()
                        UIBezierPath(roundedRect: mBadge, cornerRadius: 5).fill()
                        drawParagraph(
                            "【\(item.moduleTag)完整材料】\(item.paperTitle)",
                            in: mBadge.insetBy(dx: 8, dy: 3),
                            font: UIFont.systemFont(ofSize: 10.0, weight: .bold),
                            color: inkDark
                        )
                        cursorY += 22.0

                        let mBox = CGRect(x: marginX, y: cursorY, width: contentW, height: matBodyH)
                        UIColor.white.setFill()
                        UIBezierPath(roundedRect: mBox, cornerRadius: 6).fill()
                        borderLight.setStroke()
                        let mBorder = UIBezierPath(roundedRect: mBox, cornerRadius: 6)
                        mBorder.lineWidth = 0.8
                        mBorder.stroke()
                        if let pImg = passageImg {
                            let inset = mBox.insetBy(dx: 6, dy: 4)
                            let aspect = min(inset.width / max(1, pImg.size.width), inset.height / max(1, pImg.size.height))
                            let dw = pImg.size.width * aspect
                            let dh = pImg.size.height * aspect
                            pImg.draw(in: CGRect(x: inset.minX + (inset.width - dw) / 2.0, y: inset.minY + (inset.height - dh) / 2.0, width: dw, height: dh))
                        } else {
                            drawParagraph(matText, in: mBox.insetBy(dx: 10, dy: 8), font: UIFont.systemFont(ofSize: 10.5), color: inkDark)
                        }
                        cursorY += matBodyH + 10.0
                    }

                    let croppedImg: UIImage? = cached.flatMap { pair in
                        PDFStripRenderer.renderRegion(
                            document: pair.doc,
                            slices: pair.slices,
                            canvasRect: item.canvasRect.cgRect,
                            scale: 2.0,
                            theme: .light
                        )
                    }

                    let stemHeight: CGFloat
                    if let img = croppedImg, img.size.width > 0 {
                        let ratio = img.size.height / img.size.width
                        stemHeight = min(132.0, max(82.0, (contentW - 16.0) * ratio))
                    } else {
                        stemHeight = 82.0
                    }
                    let blockHeight = 25.0 + stemHeight + 6.0 + scratchHeight + 10.0

                    if cursorY + blockHeight > a4PageSize.height - 20.0 {
                        startBodyPage()
                        cursorY = 86.0
                    }

                    // 题头徽标
                    let headerStr = "[\(idx + 1)] \(item.questionLabel)  |  \(item.moduleTag)  |  \(item.stageBadgeText)  |  来源：\(item.paperTitle)"
                    let badgeRect = CGRect(x: marginX, y: cursorY, width: contentW, height: 22.0)
                    badgeBg.setFill()
                    UIBezierPath(roundedRect: badgeRect, cornerRadius: 5).fill()
                    drawParagraph(
                        headerStr,
                        in: badgeRect.insetBy(dx: 8, dy: 3),
                        font: UIFont.systemFont(ofSize: 10.5, weight: .semibold),
                        color: inkDark
                    )
                    cursorY += 25.0

                    // 原题截图区（无 PDF 数据时渲染结构化题干占位卡，确保离线可导出）
                    let stemRect = CGRect(x: marginX, y: cursorY, width: contentW, height: stemHeight)
                    UIColor.white.setFill()
                    UIBezierPath(roundedRect: stemRect, cornerRadius: 6).fill()
                    borderLight.setStroke()
                    let stemBorder = UIBezierPath(roundedRect: stemRect, cornerRadius: 6)
                    stemBorder.lineWidth = 0.8
                    stemBorder.stroke()

                    if let img = croppedImg {
                        let inset = stemRect.insetBy(dx: 6, dy: 4)
                        let aspect = min(inset.width / max(1, img.size.width), inset.height / max(1, img.size.height))
                        let drawW = img.size.width * aspect
                        let drawH = img.size.height * aspect
                        let drawRect = CGRect(
                            x: inset.minX + (inset.width - drawW) / 2.0,
                            y: inset.minY + (inset.height - drawH) / 2.0,
                            width: drawW,
                            height: drawH
                        )
                        img.draw(in: drawRect)
                    } else {
                        drawParagraph(
                            "【\(item.questionLabel) · \(item.moduleTag)】来自《\(item.paperTitle)》。原卷 PDF 暂未附带本地切片，请按下列空白演算区结合纸质试卷或原题二刷。",
                            in: stemRect.insetBy(dx: 12, dy: 12),
                            font: UIFont.systemFont(ofSize: 11.5),
                            color: inkDark
                        )
                    }
                    cursorY += stemHeight + 6.0

                    // 空白点阵演算草稿区（~205pt 高）
                    let scratchRect = CGRect(x: marginX, y: cursorY, width: contentW, height: scratchHeight)
                    UIColor.white.setFill()
                    UIBezierPath(roundedRect: scratchRect, cornerRadius: 6).fill()
                    borderLight.setStroke()
                    let scratchBorder = UIBezierPath(roundedRect: scratchRect, cornerRadius: 6)
                    scratchBorder.lineWidth = 0.8
                    scratchBorder.stroke()

                    drawDotGrid(in: scratchRect.insetBy(dx: 10, dy: 18), dotColor: dotColor, spacing: 18.0)
                    drawParagraph(
                        "空白重做演算区（二次独立作答，不附原草稿）",
                        in: CGRect(x: scratchRect.minX + 10, y: scratchRect.minY + 4, width: contentW - 20, height: 14),
                        font: UIFont.systemFont(ofSize: 9.5),
                        color: inkMuted
                    )

                    cursorY += scratchHeight + 10.0
                }
            }

            // MARK: 二、末页独立参考答案与历史错因提示（防剧透）
            func startAnswerPage(subPage: Int) {
                ctx.beginPage()
                drawPageHeader(
                    title: "参考答案与历史错因提示（防剧透附页）",
                    subtitle: "\(title) · \(dateStr) · 仅在完成空白二刷后对照核验",
                    pageLabel: subPage == 1 ? "答案附页" : "答案附页 (\(subPage))",
                    marginX: marginX,
                    contentW: contentW,
                    inkDark: inkDark,
                    inkMuted: inkMuted,
                    borderLight: borderLight
                )
            }

            var ansSubPage = 1
            startAnswerPage(subPage: ansSubPage)
            var ansY: CGFloat = 94.0

            if workItems.isEmpty {
                drawParagraph(
                    "暂无参考答案记录。",
                    in: CGRect(x: marginX, y: ansY, width: contentW, height: 24),
                    font: UIFont.systemFont(ofSize: 12),
                    color: inkMuted
                )
            } else {
                for (idx, item) in workItems.enumerated() {
                    let reason = item.errorReason.trimmingCharacters(in: .whitespacesAndNewlines)
                    let lineText = "第 \(idx + 1) 题（\(item.questionLabel) · \(item.moduleTag)）  |  正确答案：\(item.correctOption)  |  上次错选：\(item.wrongOption ?? "未作答")\n错因与避坑：\(reason.isEmpty ? "注意先看设问口径与选项量级再动笔。" : reason)"
                    let rowH: CGFloat = 58.0
                    if ansY + rowH > a4PageSize.height - 36.0 {
                        ansSubPage += 1
                        startAnswerPage(subPage: ansSubPage)
                        ansY = 94.0
                    }
                    let rowRect = CGRect(x: marginX, y: ansY, width: contentW, height: rowH - 6.0)
                    badgeBg.setFill()
                    UIBezierPath(roundedRect: rowRect, cornerRadius: 5).fill()
                    drawParagraph(
                        lineText,
                        in: rowRect.insetBy(dx: 10, dy: 7),
                        font: UIFont.systemFont(ofSize: 10.5),
                        color: inkDark
                    )
                    ansY += rowH
                }
            }
        }
    }

    private static func drawPageHeader(
        title: String,
        subtitle: String,
        pageLabel: String,
        marginX: CGFloat,
        contentW: CGFloat,
        inkDark: UIColor,
        inkMuted: UIColor,
        borderLight: UIColor
    ) {
        drawParagraph(
            title,
            in: CGRect(x: marginX, y: 28, width: contentW - 80, height: 24),
            font: UIFont.boldSystemFont(ofSize: 15),
            color: inkDark
        )
        let rightPara = NSMutableParagraphStyle()
        rightPara.alignment = .right
        NSString(string: pageLabel).draw(
            in: CGRect(x: marginX + contentW - 90, y: 31, width: 90, height: 20),
            withAttributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: inkMuted,
                .paragraphStyle: rightPara
            ]
        )
        drawParagraph(
            subtitle,
            in: CGRect(x: marginX, y: 52, width: contentW, height: 18),
            font: UIFont.systemFont(ofSize: 10.5),
            color: inkMuted
        )
        let sep = UIBezierPath()
        sep.move(to: CGPoint(x: marginX, y: 76))
        sep.addLine(to: CGPoint(x: marginX + contentW, y: 76))
        borderLight.setStroke()
        sep.lineWidth = 1.0
        sep.stroke()
    }

    private static func drawParagraph(_ text: String, in rect: CGRect, font: UIFont, color: UIColor) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = 2.5
        NSString(string: text).draw(
            in: rect,
            withAttributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: para
            ]
        )
    }

    private static func drawDotGrid(in rect: CGRect, dotColor: UIColor, spacing: CGFloat) {
        dotColor.setFill()
        var y = rect.minY + spacing * 0.5
        while y < rect.maxY {
            var x = rect.minX + spacing * 0.5
            while x < rect.maxX {
                let dotRect = CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)
                UIBezierPath(ovalIn: dotRect).fill()
                x += spacing
            }
            y += spacing
        }
    }
}
