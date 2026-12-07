import Foundation
import PDFKit
import UIKit
import CoreImage

public struct LoadedPDFPaper {
    public let document: PDFDocument
    public let paperHash: String
    public let paperTitle: String
    public let slices: [PDFPageSlice]
    public let layoutMap: [LayoutBlock]
    public let totalCanvasHeight: Double
    public let pdfData: Data
}

public enum PDFStripRenderer {
    // sRGB 工作空间可保证矩阵亮度偏移直接映射到目标 sRGB 色值（深炭 #171719 / 柔白 #E0E0E4）
    private static let sharedCIContext: CIContext = {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)
        return CIContext(options: [
            .workingColorSpace: srgb as Any,
            .outputColorSpace: srgb as Any,
            .useSoftwareRenderer: false
        ])
    }()

    public static func loadPaper(
        pdfData: Data,
        title: String,
        paperHash: String? = nil
    ) -> LoadedPDFPaper? {
        guard let document = PDFDocument(data: pdfData), document.pageCount > 0 else {
            return nil
        }

        let resolvedHash = paperHash ?? PaperLibrary.sha256Hex(pdfData)
        var pageInputs: [PDFPageInput] = []
        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let box = page.bounds(for: .mediaBox)
            let w = max(100.0, Double(box.width))
            let h = max(100.0, Double(box.height))
            // 保留完整页面内容并留出安全缝隙，避免误裁页眉页脚题干
            let trimTop: Double = idx > 0 ? min(24.0, h * 0.025) : 0.0
            let trimBottom: Double = idx + 1 < document.pageCount ? min(24.0, h * 0.025) : 0.0
            pageInputs.append(PDFPageInput(
                pageIndex: idx + 1,
                width: w,
                height: h,
                trimTop: trimTop,
                trimBottom: trimBottom,
                role: "question",
                passageId: nil,
                questionIds: []
            ))
        }

        let layout = CanvasCoords.computeLongScrollLayout(pages: pageInputs)
        return LoadedPDFPaper(
            document: document,
            paperHash: resolvedHash,
            paperTitle: title,
            slices: layout.slices,
            layoutMap: layout.layoutMap,
            totalCanvasHeight: layout.totalHeight,
            pdfData: pdfData
        )
    }

    /// 将单个 PDF 页面切片按 Retina 高清倍率、裁边信息与护眼主题渲染为 UIImage
    public static func renderSlice(
        document: PDFDocument,
        slice: PDFPageSlice,
        scale: CGFloat = 2.0,
        theme: AppAppearanceTheme = .light
    ) -> UIImage? {
        let pageIdx = max(0, slice.block.pageIndex - 1)
        guard let page = document.page(at: pageIdx) else { return nil }
        let targetRect = slice.canvasCGRect
        guard targetRect.width > 1, targetRect.height > 1 else { return nil }

        let safeScale = min(3.0, max(1.0, scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = safeScale
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: targetRect.size, format: format)
        let baseImage = renderer.image { ctx in
            let cg = ctx.cgContext
            if theme == .cream {
                UIColor(hex: "#FBF6E9").setFill()
            } else {
                UIColor.white.setFill()
            }
            cg.fill(CGRect(origin: .zero, size: targetRect.size))

            let mediaBox = page.bounds(for: .mediaBox)
            let origW = max(1.0, mediaBox.width)
            let scaleFactor = targetRect.width / origW

            cg.saveGState()
            if theme == .cream {
                cg.setBlendMode(.multiply)
            }
            // UIKit Y 轴向下 -> 翻转到 PDF 左下原点坐标系
            cg.translateBy(x: 0, y: targetRect.height)
            cg.scaleBy(x: scaleFactor, y: -scaleFactor)
            // trimBottom 位于 PDF 底部坐标系（Y 从下往上增长），故向上偏移 -trimBottom
            cg.translateBy(x: -mediaBox.minX, y: -mediaBox.minY - CGFloat(slice.trimBottom))
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }

        if theme == .dark {
            return applyDarkInversion(to: baseImage) ?? baseImage
        }
        return baseImage
    }

    /// 渲染画布坐标系中任意矩形区域（供分屏第二视口与高清浮窗直出使用）
    public static func renderRegion(
        document: PDFDocument,
        slices: [PDFPageSlice],
        canvasRect: CGRect,
        scale: CGFloat = 2.5,
        theme: AppAppearanceTheme = .light
    ) -> UIImage? {
        guard canvasRect.width > 2, canvasRect.height > 2 else { return nil }
        let safeScale = min(3.0, max(1.0, scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = safeScale
        format.opaque = true

        let outputSize = canvasRect.size
        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)
        let baseImage = renderer.image { ctx in
            let cg = ctx.cgContext
            if theme == .cream {
                AppTheme.palette(for: .cream).canvasBgUI.setFill()
            } else {
                AppTheme.palette(for: .light).canvasBgUI.setFill()
            }
            cg.fill(CGRect(origin: .zero, size: outputSize))

            for slice in slices {
                let sRect = slice.canvasCGRect
                guard sRect.intersects(canvasRect) else { continue }
                let pageIdx = max(0, slice.block.pageIndex - 1)
                guard let page = document.page(at: pageIdx) else { continue }

                let localPaperRect = CGRect(
                    x: sRect.minX - canvasRect.minX,
                    y: sRect.minY - canvasRect.minY,
                    width: sRect.width,
                    height: sRect.height
                )

                cg.saveGState()
                cg.clip(to: localPaperRect)
                if theme == .cream {
                    UIColor(hex: "#FBF6E9").setFill()
                } else {
                    UIColor.white.setFill()
                }
                cg.fill(localPaperRect)

                if theme == .cream {
                    cg.setBlendMode(.multiply)
                }
                let mediaBox = page.bounds(for: .mediaBox)
                let scaleFactor = sRect.width / max(1.0, mediaBox.width)
                cg.translateBy(x: localPaperRect.minX, y: localPaperRect.maxY)
                cg.scaleBy(x: scaleFactor, y: -scaleFactor)
                cg.translateBy(x: -mediaBox.minX, y: -mediaBox.minY - CGFloat(slice.trimBottom))
                page.draw(with: .mediaBox, to: cg)
                cg.restoreGState()
            }
        }

        if theme == .dark {
            return applyDarkInversion(to: baseImage) ?? baseImage
        }
        return baseImage
    }

    /// 黑夜护眼智能黑白互换：CIColorInvert + CIHueAdjust(.pi) 保色相 + 柔和亮度映射至深炭纸底 #171719 & 柔白字 #E0E0E4
    public static func applyDarkInversion(to image: UIImage) -> UIImage? {
        guard let cgSource = image.cgImage else { return nil }
        let input = CIImage(cgImage: cgSource)

        guard let invert = CIFilter(name: "CIColorInvert") else { return nil }
        invert.setValue(input, forKey: kCIInputImageKey)
        guard let inverted = invert.outputImage else { return nil }

        guard let hueAdjust = CIFilter(name: "CIHueAdjust") else { return nil }
        hueAdjust.setValue(inverted, forKey: kCIInputImageKey)
        hueAdjust.setValue(Double.pi, forKey: kCIInputAngleKey)
        guard let hueRestored = hueAdjust.outputImage else { return nil }

        guard let matrix = CIFilter(name: "CIColorMatrix") else { return nil }
        matrix.setValue(hueRestored, forKey: kCIInputImageKey)
        matrix.setValue(CIVector(x: 0.79, y: 0, z: 0, w: 0), forKey: "inputRVector")
        matrix.setValue(CIVector(x: 0, y: 0.79, z: 0, w: 0), forKey: "inputGVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0.79, w: 0), forKey: "inputBVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        matrix.setValue(CIVector(x: 0.09, y: 0.09, z: 0.09, w: 0), forKey: "inputBiasVector")
        guard let finalCI = matrix.outputImage else { return nil }

        guard let outCG = sharedCIContext.createCGImage(finalCI, from: input.extent) else { return nil }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: image.imageOrientation)
    }
}

/// 内置模拟行测 PDF 生成器：确保无外部 PDF 时开箱即可试写、分屏、浮窗与导出
public enum MockExamPDFGenerator {
    public static func generateMockPaperData() -> Data {
        let pageSize = CGSize(width: 794, height: 1123)
        let format = UIGraphicsPDFRendererFormat()
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize), format: format)

        return renderer.pdfData { ctx in
            let titleFont = UIFont.boldSystemFont(ofSize: 20)
            let headingFont = UIFont.boldSystemFont(ofSize: 16)
            let bodyFont = UIFont.systemFont(ofSize: 13.5)
            let monoFont = UIFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
            let mutedColor = UIColor(hex: "#71717A")
            let darkColor = UIColor(hex: "#09090B")
            let lineColor = UIColor(hex: "#E4E4E7")

            // 第 1 页：资料分析材料 + 第 1-2 题
            ctx.beginPage()
            drawHeader(
                title: "2026 模拟行测·资料分析与数量关系（样卷）",
                subtitle: "ExamPad 原生长卷 · 直接用 Apple Pencil 在题面圈画或两侧留白演算",
                pageLabel: "第 1 / 3 页",
                titleFont: titleFont,
                subFont: UIFont.systemFont(ofSize: 12),
                darkColor: darkColor,
                mutedColor: mutedColor,
                lineColor: lineColor
            )

            let matParagraph = """
            【资料分析材料】2025 年全年全国规模以上工业企业实现营业收入 137.8 万亿元，同比增长 5.4%；实现利润总额 7.62 万亿元，同比增长 4.1%。其中，高技术制造业营业收入同比增长 9.8%，占规模以上工业营业收入比重达 16.4%（上年同期为 15.7%）。装备制造业利润增长 7.2%，电气机械、汽车、电子通信行业分别贡献工业利润增量的 1.6、1.2 和 2.1 个百分点。
            """
            drawText(matParagraph, rect: CGRect(x: 56, y: 120, width: 682, height: 145), font: bodyFont, color: darkColor)

            // 统计表框
            drawTable(
                origin: CGPoint(x: 56, y: 270),
                colWidths: [200, 150, 160, 172],
                rows: [
                    ["行业类别", "2025 营收(万亿元)", "同比增长", "利润率"],
                    ["电子及通信设备制造业", "16.84", "+11.2%", "6.12%"],
                    ["汽车制造业", "10.95", "+8.4%", "4.85%"],
                    ["电气机械及器材制造", "11.42", "+6.9%", "5.30%"],
                    ["通用设备制造业", "5.18", "+3.2%", "4.10%"]
                ],
                font: monoFont,
                darkColor: darkColor,
                lineColor: lineColor
            )

            drawQuestion(
                num: "1",
                text: "2024 年全国规模以上工业企业高技术制造业营业收入占总营收的比重与 2025 年相比：",
                options: ["A. 上升 0.7 个百分点", "B. 下降 0.7 个百分点", "C. 上升 1.4 个百分点", "D. 下降 1.4 个百分点"],
                y: 495,
                headingFont: headingFont,
                bodyFont: bodyFont,
                darkColor: darkColor
            )

            drawQuestion(
                num: "2",
                text: "若 2025 年电子及通信设备制造业继续保持当前同比增速，则 2026 年该行业营收最接近多少万亿元？",
                options: ["A. 17.9", "B. 18.7", "C. 19.4", "D. 20.1"],
                y: 690,
                headingFont: headingFont,
                bodyFont: bodyFont,
                darkColor: darkColor
            )

            // 第 2 页：第 3-5 题
            ctx.beginPage()
            drawHeader(
                title: "资料分析（续）与数量关系",
                subtitle: "提示：可点击右上角「分屏」或「浮窗」钉住第 1 页统计表，对照本题演算",
                pageLabel: "第 2 / 3 页",
                titleFont: headingFont,
                subFont: UIFont.systemFont(ofSize: 12),
                darkColor: darkColor,
                mutedColor: mutedColor,
                lineColor: lineColor
            )

            drawQuestion(
                num: "3",
                text: "2025 年电子、汽车与电气机械三大行业对全国规模以上工业利润增量的贡献之和约为：",
                options: ["A. 3.8 个百分点", "B. 4.3 个百分点", "C. 4.9 个百分点", "D. 5.5 个百分点"],
                y: 130,
                headingFont: headingFont,
                bodyFont: bodyFont,
                darkColor: darkColor
            )

            drawQuestion(
                num: "4",
                text: "2025 年上述四个列示行业中，实现利润总额最高的行业大约是最低行业的多少倍？",
                options: ["A. 2.1 倍", "B. 3.4 倍", "C. 4.9 倍", "D. 6.2 倍"],
                y: 350,
                headingFont: headingFont,
                bodyFont: bodyFont,
                darkColor: darkColor
            )

            drawQuestion(
                num: "5",
                text: "某项工程由甲队单独做需 18 天，乙队单独做需 24 天。现两队合作若干天后甲队调走，乙队继续做 6 天完成，则甲队共工作了多少天？",
                options: ["A. 6", "B. 7", "C. 8", "D. 9"],
                y: 575,
                headingFont: headingFont,
                bodyFont: bodyFont,
                darkColor: darkColor
            )

            // 第 3 页：自由演算与草稿区
            ctx.beginPage()
            drawHeader(
                title: "综合演算草稿与复盘区",
                subtitle: "无限画布四周均为草稿演算空间（标记 scratch 层，与题面 on_question 层自动区分）",
                pageLabel: "第 3 / 3 页",
                titleFont: headingFont,
                subFont: UIFont.systemFont(ofSize: 12),
                darkColor: darkColor,
                mutedColor: mutedColor,
                lineColor: lineColor
            )

            let boxRect = CGRect(x: 56, y: 130, width: 682, height: 880)
            lineColor.setStroke()
            let borderPath = UIBezierPath(roundedRect: boxRect, cornerRadius: 8)
            borderPath.lineWidth = 1
            borderPath.stroke()
            drawText("演算网格区（可用细笔 1.8pt 竖式速算，荧光笔 14pt 标记错因）", rect: CGRect(x: 72, y: 146, width: 600, height: 28), font: UIFont.systemFont(ofSize: 12), color: mutedColor)
        }
    }

    private static func drawHeader(
        title: String,
        subtitle: String,
        pageLabel: String,
        titleFont: UIFont,
        subFont: UIFont,
        darkColor: UIColor,
        mutedColor: UIColor,
        lineColor: UIColor
    ) {
        drawText(title, rect: CGRect(x: 56, y: 42, width: 580, height: 30), font: titleFont, color: darkColor)
        drawText(pageLabel, rect: CGRect(x: 640, y: 46, width: 98, height: 24), font: subFont, color: mutedColor)
        drawText(subtitle, rect: CGRect(x: 56, y: 74, width: 682, height: 22), font: subFont, color: mutedColor)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 56, y: 104))
        path.addLine(to: CGPoint(x: 738, y: 104))
        lineColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private static func drawText(_ text: String, rect: CGRect, font: UIFont, color: UIColor) {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 5
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: para
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }

    private static func drawTable(
        origin: CGPoint,
        colWidths: [CGFloat],
        rows: [[String]],
        font: UIFont,
        darkColor: UIColor,
        lineColor: UIColor
    ) {
        let rowH: CGFloat = 34
        let totalW = colWidths.reduce(0, +)
        for (rIdx, row) in rows.enumerated() {
            let y = origin.y + CGFloat(rIdx) * rowH
            if rIdx == 0 {
                UIColor(hex: "#F4F4F5").setFill()
                UIBezierPath(rect: CGRect(x: origin.x, y: y, width: totalW, height: rowH)).fill()
            }
            var x = origin.x
            for (cIdx, cell) in row.enumerated() {
                let w = colWidths[cIdx]
                let cellRect = CGRect(x: x, y: y, width: w, height: rowH)
                lineColor.setStroke()
                let border = UIBezierPath(rect: cellRect)
                border.lineWidth = 1
                border.stroke()
                drawText(cell, rect: cellRect.insetBy(dx: 8, dy: 7), font: font, color: darkColor)
                x += w
            }
        }
    }

    private static func drawQuestion(
        num: String,
        text: String,
        options: [String],
        y: CGFloat,
        headingFont: UIFont,
        bodyFont: UIFont,
        darkColor: UIColor
    ) {
        drawText("第 \(num) 题", rect: CGRect(x: 56, y: y, width: 100, height: 26), font: headingFont, color: darkColor)
        drawText(text, rect: CGRect(x: 56, y: y + 30, width: 682, height: 56), font: bodyFont, color: darkColor)
        for (idx, opt) in options.enumerated() {
            drawText(opt, rect: CGRect(x: 72, y: y + 92 + CGFloat(idx) * 24, width: 650, height: 22), font: bodyFont, color: darkColor)
        }
    }
}
