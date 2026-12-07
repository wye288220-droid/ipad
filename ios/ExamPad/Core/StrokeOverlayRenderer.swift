import Foundation
import CoreGraphics
import PDFKit
import UIKit

public struct RenderedOverlayPage: Identifiable, Sendable {
    public let id: String
    public let pageIndex: Int
    public let image: UIImage
    public let jpegData: Data
    public let activeStrokeCount: Int
    public let erasedStrokeCount: Int
    public let hotspotCount: Int
}

/// 端侧时间着色矢量叠加图渲染器（纯 CoreGraphics + PDFKit，始终浅白纸底保识字，蓝→紫→红渐变）
public enum StrokeOverlayRenderer {
    public static let maxPagesPerPack = 4
    public static let maxLongEdgePx: CGFloat = 1500.0
    public static let jpegQuality: CGFloat = 0.82

    public static func renderOverlayPages(
        paper: LoadedPDFPaper?,
        summary: ExamAnalyticsSummary,
        maxPages: Int = maxPagesPerPack
    ) -> [RenderedOverlayPage] {
        guard let paper, !paper.slices.isEmpty else {
            return []
        }

        let targetSlices = selectTargetSlices(paper: paper, summary: summary, maxPages: max(1, min(maxPagesPerPack, maxPages)))
        let activeStrokes = summary.strokesInScope.filter { !$0.isErased && !$0.isUndone }
        let minTs = activeStrokes.map(\.startTs).min() ?? 0
        let maxTs = activeStrokes.map(\.startTs).max() ?? minTs

        var results: [RenderedOverlayPage] = []
        for slice in targetSlices {
            let sRect = slice.canvasCGRect
            let bandYMin = sRect.minY - 80
            let bandYMax = sRect.maxY + 80

            let pageStrokes = summary.strokesInScope.filter { item in
                strokeBelongsToVerticalBand(item.samples, minY: bandYMin, maxY: bandYMax)
            }
            let pageHotspots = summary.eraseHotspots.filter { hs in
                let r = hs.cgRect
                return r.maxY >= bandYMin && r.minY <= bandYMax
            }

            if let rendered = renderSingleSlice(
                document: paper.document,
                slices: paper.slices,
                slice: slice,
                strokes: pageStrokes,
                hotspots: pageHotspots,
                minActiveTs: minTs,
                maxActiveTs: maxTs
            ) {
                results.append(rendered)
            }
        }
        return results
    }

    /// 渲染画布上局部框选区域（含原题与周边草稿的时间着色笔迹及擦除热区），供原位 AI 复盘与多轮对话使用
    public static func renderRegionOverlay(
        paper: LoadedPDFPaper?,
        canvasRect: CGRect,
        summary: ExamAnalyticsSummary,
        questionLabel: String = "框选题目"
    ) -> RenderedOverlayPage? {
        guard let paper, !paper.slices.isEmpty, canvasRect.width > 10, canvasRect.height > 10 else {
            return nil
        }
        let targetRect = canvasRect.insetBy(dx: -36, dy: -28)
        let regionStrokes = summary.strokesInScope.filter { item in
            item.samples.contains { s in
                targetRect.contains(CGPoint(x: s.x, y: s.y))
            }
        }
        let regionHotspots = summary.eraseHotspots.filter { hs in
            hs.cgRect.intersects(targetRect)
        }
        let activeStrokes = summary.strokesInScope.filter { !$0.isErased && !$0.isUndone }
        let minTs = activeStrokes.map(\.startTs).min() ?? 0
        let maxTs = activeStrokes.map(\.startTs).max() ?? minTs

        guard let (img, jpeg) = renderCanvasWindow(
            document: paper.document,
            slices: paper.slices,
            renderCanvasRect: targetRect,
            strokes: regionStrokes,
            hotspots: regionHotspots,
            minActiveTs: minTs,
            maxActiveTs: maxTs,
            legendTitle: questionLabel
        ) else {
            return nil
        }
        let matchedPage = paper.slices.first(where: { $0.canvasCGRect.intersects(targetRect) })?.block.pageIndex ?? 1
        return RenderedOverlayPage(
            id: "overlay_region_\(matchedPage)_\(Int(targetRect.minY))",
            pageIndex: matchedPage,
            image: img,
            jpegData: jpeg,
            activeStrokeCount: regionStrokes.filter { !$0.isErased && !$0.isUndone }.count,
            erasedStrokeCount: regionStrokes.filter { $0.isErased && !$0.isUndone }.count,
            hotspotCount: regionHotspots.count
        )
    }

    private static func selectTargetSlices(
        paper: LoadedPDFPaper,
        summary: ExamAnalyticsSummary,
        maxPages: Int
    ) -> [PDFPageSlice] {
        var scoreByPage: [Int: Int] = [:]
        for slice in paper.slices {
            let sRect = slice.canvasCGRect
            let yMin = sRect.minY - 80
            let yMax = sRect.maxY + 80
            let strokeHits = summary.strokesInScope.filter { strokeBelongsToVerticalBand($0.samples, minY: yMin, maxY: yMax) }.count
            let hotspotHits = summary.eraseHotspots.filter { $0.cgRect.maxY >= yMin && $0.cgRect.minY <= yMax }.count
            scoreByPage[slice.block.pageIndex] = strokeHits + hotspotHits * 5
        }

        let nonEmpty = paper.slices.filter { (scoreByPage[$0.block.pageIndex] ?? 0) > 0 }
        if !nonEmpty.isEmpty {
            return Array(nonEmpty.prefix(maxPages))
        }
        return paper.slices.first.map { [$0] } ?? []
    }

    private static func renderSingleSlice(
        document: PDFDocument,
        slices: [PDFPageSlice],
        slice: PDFPageSlice,
        strokes: [AnalyticsStrokeItem],
        hotspots: [EraseHotspot],
        minActiveTs: Int64,
        maxActiveTs: Int64
    ) -> RenderedOverlayPage? {
        let sRect = slice.canvasCGRect
        guard sRect.width > 10, sRect.height > 10 else { return nil }

        // 若旁白草稿区存在笔迹，适度横向扩框以便 AI 同时看到题目与边缘算式
        var renderCanvasRect = sRect
        for st in strokes {
            for s in st.samples {
                if s.x < renderCanvasRect.minX {
                    let expandLeft = max(sRect.minX - 240.0, s.x - 24.0)
                    let delta = renderCanvasRect.minX - expandLeft
                    if delta > 0 {
                        renderCanvasRect.origin.x -= delta
                        renderCanvasRect.size.width += delta
                    }
                }
                if s.x > renderCanvasRect.maxX {
                    let expandRight = min(sRect.maxX + 240.0, s.x + 24.0)
                    renderCanvasRect.size.width = max(renderCanvasRect.width, expandRight - renderCanvasRect.minX)
                }
            }
        }

        guard let (img, jpegData) = renderCanvasWindow(
            document: document,
            slices: slices,
            renderCanvasRect: renderCanvasRect,
            strokes: strokes,
            hotspots: hotspots,
            minActiveTs: minActiveTs,
            maxActiveTs: maxActiveTs,
            legendTitle: "第 \(slice.block.pageIndex) 页"
        ) else {
            return nil
        }
        return RenderedOverlayPage(
            id: "overlay_p\(slice.block.pageIndex)",
            pageIndex: slice.block.pageIndex,
            image: img,
            jpegData: jpegData,
            activeStrokeCount: strokes.filter { !$0.isErased && !$0.isUndone }.count,
            erasedStrokeCount: strokes.filter { $0.isErased && !$0.isUndone }.count,
            hotspotCount: hotspots.count
        )
    }

    private static func renderCanvasWindow(
        document: PDFDocument,
        slices: [PDFPageSlice],
        renderCanvasRect: CGRect,
        strokes: [AnalyticsStrokeItem],
        hotspots: [EraseHotspot],
        minActiveTs: Int64,
        maxActiveTs: Int64,
        legendTitle: String
    ) -> (image: UIImage, jpegData: Data)? {
        let longEdge = max(renderCanvasRect.width, renderCanvasRect.height)
        let renderScale = min(2.0, maxLongEdgePx / max(1.0, longEdge))
        let pixelW = max(1, (renderCanvasRect.width * renderScale).rounded())
        let pixelH = max(1, (renderCanvasRect.height * renderScale).rounded())
        let outputSize = CGSize(width: pixelW, height: pixelH)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext

            // 1. 始终浅白底（不受黑夜模式反色影响，最大化多模态识字准确率）
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: outputSize))

            cg.saveGState()
            cg.scaleBy(x: renderScale, y: renderScale)
            cg.translateBy(x: -renderCanvasRect.minX, y: -renderCanvasRect.minY)

            // 2. 绘制相交 PDF 切片 + 轻量淡化蒙版
            for slice in slices where slice.canvasCGRect.intersects(renderCanvasRect) {
                let sRect = slice.canvasCGRect
                let pageIdx = max(0, slice.block.pageIndex - 1)
                guard let page = document.page(at: pageIdx) else { continue }

                cg.saveGState()
                cg.clip(to: sRect)
                UIColor.white.setFill()
                cg.fill(sRect)

                let mediaBox = page.bounds(for: .mediaBox)
                let scaleFactor = sRect.width / max(1.0, mediaBox.width)
                cg.translateBy(x: sRect.minX, y: sRect.maxY)
                cg.scaleBy(x: scaleFactor, y: -scaleFactor)
                cg.translateBy(x: -mediaBox.minX, y: -mediaBox.minY - CGFloat(slice.trimBottom))
                page.draw(with: .mediaBox, to: cg)
                cg.restoreGState()

                // 轻淡化纸面，突出时间着色手写墨迹
                UIColor.white.withAlphaComponent(0.18).setFill()
                cg.fill(sRect)

                if renderCanvasRect.width > sRect.width + 2 {
                    UIColor(hex: "#E4E4E7").setStroke()
                    cg.setLineWidth(1.0)
                    cg.stroke(sRect)
                }
            }

            // 3. 幽灵层：软删除擦除笔迹（浅灰细虚线）
            let erased = strokes.filter { $0.isErased && !$0.isUndone }
            if !erased.isEmpty {
                cg.saveGState()
                UIColor(hex: "#9CA3AF").withAlphaComponent(0.75).setStroke()
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.setLineDash(phase: 0, lengths: [5.0, 4.0])
                for item in erased {
                    drawStrokePath(item.samples, lineWidth: 1.6, in: cg)
                }
                cg.restoreGState()
            }

            // 4. 活跃笔迹：按时间进度蓝 (#2563EB) -> 紫 (#7C3AED) -> 红 (#DC2626)
            let active = strokes.filter { !$0.isErased && !$0.isUndone }.sorted { $0.startTs < $1.startTs }
            let span = max(1, maxActiveTs - minActiveTs)
            cg.saveGState()
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for item in active {
                let t: Double = maxActiveTs > minActiveTs
                    ? min(1.0, max(0.0, Double(item.startTs - minActiveTs) / Double(span)))
                    : 0.0
                let isHighlighter = item.style?.slot == "highlighter"
                let baseColor = timeGradientColor(t: t)
                let color = isHighlighter ? baseColor.withAlphaComponent(0.28) : baseColor.withAlphaComponent(0.92)
                color.setStroke()
                let width: CGFloat
                if isHighlighter {
                    width = 10.0
                } else if item.style?.slot == "bold" {
                    width = 3.2
                } else {
                    width = 2.0
                }
                drawStrokePath(item.samples, lineWidth: width, in: cg)
            }
            cg.restoreGState()

            // 5. 反复擦除热区红虚线框与 擦×N 徽标
            for hs in hotspots {
                let r = hs.cgRect.insetBy(dx: -4, dy: -4)
                cg.saveGState()
                UIColor(hex: "#DC2626").withAlphaComponent(0.08).setFill()
                cg.fill(r)
                UIColor(hex: "#DC2626").withAlphaComponent(0.88).setStroke()
                cg.setLineWidth(1.8)
                cg.setLineDash(phase: 0, lengths: [6.0, 4.0])
                cg.stroke(r)
                cg.restoreGState()

                drawBadge(text: "擦×\(hs.count)", at: CGPoint(x: r.minX, y: max(renderCanvasRect.minY + 4, r.minY - 18)), in: cg)
            }

            cg.restoreGState()

            // 6. 右下角时间着色图例条（像素坐标系）
            drawLegend(in: cg, outputSize: outputSize, title: legendTitle)
        }

        guard let jpegData = img.jpegData(compressionQuality: jpegQuality), !jpegData.isEmpty else {
            return nil
        }
        return (img, jpegData)
    }

    private static func strokeBelongsToVerticalBand(_ samples: [StrokeSample], minY: Double, maxY: Double) -> Bool {
        for s in samples {
            if s.y >= minY && s.y <= maxY {
                return true
            }
        }
        return false
    }

    private static func drawStrokePath(_ samples: [StrokeSample], lineWidth: CGFloat, in cg: CGContext) {
        guard !samples.isEmpty else { return }
        cg.setLineWidth(lineWidth)
        if samples.count == 1 {
            let p = samples[0]
            cg.fillEllipse(in: CGRect(x: p.x - lineWidth / 2, y: p.y - lineWidth / 2, width: lineWidth, height: lineWidth))
            return
        }
        cg.beginPath()
        cg.move(to: CGPoint(x: samples[0].x, y: samples[0].y))
        for i in 1..<samples.count {
            cg.addLine(to: CGPoint(x: samples[i].x, y: samples[i].y))
        }
        cg.strokePath()
    }

    /// t=0: #2563EB (37, 99, 235) -> t=0.5: #7C3AED (124, 58, 237) -> t=1.0: #DC2626 (220, 38, 38)
    public static func timeGradientColor(t: Double) -> UIColor {
        let clamped = min(1.0, max(0.0, t))
        let r, g, b: Double
        if clamped <= 0.5 {
            let u = clamped * 2.0
            r = 37.0 + (124.0 - 37.0) * u
            g = 99.0 + (58.0 - 99.0) * u
            b = 235.0 + (237.0 - 235.0) * u
        } else {
            let u = (clamped - 0.5) * 2.0
            r = 124.0 + (220.0 - 124.0) * u
            g = 58.0 + (38.0 - 58.0) * u
            b = 237.0 + (38.0 - 237.0) * u
        }
        return UIColor(red: CGFloat(r / 255.0), green: CGFloat(g / 255.0), blue: CGFloat(b / 255.0), alpha: 1.0)
    }

    private static func drawBadge(text: String, at origin: CGPoint, in cg: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.boldSystemFont(ofSize: 10.5),
            .foregroundColor: UIColor.white
        ]
        let ns = text as NSString
        let size = ns.size(withAttributes: attrs)
        let box = CGRect(x: origin.x, y: origin.y, width: size.width + 10, height: size.height + 4)
        UIColor(hex: "#DC2626").setFill()
        UIBezierPath(roundedRect: box, cornerRadius: 4).fill()
        ns.draw(in: box.insetBy(dx: 5, dy: 2), withAttributes: attrs)
    }

    private static func drawLegend(in cg: CGContext, outputSize: CGSize, title: String) {
        let label = "\(title) · 早(蓝)→晚(红) · 虚线框=反复擦除" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: UIColor(hex: "#18181B")
        ]
        let textSize = label.size(withAttributes: attrs)
        let barW: CGFloat = 54
        let pillW = barW + textSize.width + 26
        let pillH: CGFloat = 24
        let pillRect = CGRect(
            x: max(12, outputSize.width - pillW - 14),
            y: max(12, outputSize.height - pillH - 14),
            width: pillW,
            height: pillH
        )

        cg.saveGState()
        UIColor.white.withAlphaComponent(0.92).setFill()
        let bgPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 6)
        bgPath.fill()
        UIColor(hex: "#D4D4D8").setStroke()
        bgPath.lineWidth = 1.0
        bgPath.stroke()

        // 三段色条（蓝->紫->红）
        let stops: [UIColor] = [UIColor(hex: "#2563EB"), UIColor(hex: "#7C3AED"), UIColor(hex: "#DC2626")]
        let segW = barW / CGFloat(stops.count)
        let barY = pillRect.midY - 3
        for (idx, c) in stops.enumerated() {
            c.setFill()
            cg.fill(CGRect(x: pillRect.minX + 8 + CGFloat(idx) * segW, y: barY, width: segW, height: 6))
        }

        label.draw(
            at: CGPoint(x: pillRect.minX + 8 + barW + 8, y: pillRect.minY + (pillH - textSize.height) / 2.0),
            withAttributes: attrs
        )
        cg.restoreGState()
    }
}
