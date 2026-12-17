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
    public static let jpegQuality: CGFloat = 0.80

    private struct PauseMarker {
        let point: CGPoint
        let durationSec: Int
        let questionId: String?
    }

    public static func renderOverlayPages(
        paper: LoadedPDFPaper?,
        summary: ExamAnalyticsSummary,
        maxPages: Int = maxPagesPerPack,
        sceneSteps: [QuestionSceneStep] = []
    ) -> [RenderedOverlayPage] {
        guard let paper, !paper.slices.isEmpty else {
            return []
        }

        let targetSlices = selectTargetSlices(paper: paper, summary: summary, maxPages: max(1, min(maxPagesPerPack, maxPages)))
        return renderSlices(targetSlices, paper: paper, summary: summary, questionAnchors: paper.questionAnchors, sceneSteps: sceneSteps, includeTopHeaderBar: false)
    }

    /// 以浅白原 PDF 为底板渲染所有含有效笔迹、擦除或停顿的页面（不限 4 页），并叠加强对比度 ①②③ 场景序号角标、停顿秒数气泡与擦除热区
    public static func renderAllAnnotatedPages(
        paper: LoadedPDFPaper?,
        summary: ExamAnalyticsSummary,
        questionAnchors: [PDFQuestionAnchor] = [],
        sceneSteps: [QuestionSceneStep] = []
    ) -> [RenderedOverlayPage] {
        guard let paper, !paper.slices.isEmpty else {
            return []
        }
        let resolvedAnchors = questionAnchors.isEmpty ? paper.questionAnchors : questionAnchors
        let pauseMarkers = buildPauseMarkers(summary: summary)

        let activeSlices = paper.slices.filter { slice in
            let sRect = slice.canvasCGRect
            let yMin = sRect.minY - 80
            let yMax = sRect.maxY + 80
            let hasStroke = summary.strokesInScope.contains { strokeBelongsToVerticalBand($0.samples, minY: yMin, maxY: yMax) }
            let hasHotspot = summary.eraseHotspots.contains { $0.cgRect.maxY >= yMin && $0.cgRect.minY <= yMax }
            let hasPause = pauseMarkers.contains { $0.point.y >= yMin && $0.point.y <= yMax }
            return hasStroke || hasHotspot || hasPause
        }

        let targetSlices = activeSlices.isEmpty ? Array(paper.slices.prefix(1)) : activeSlices
        return renderSlices(targetSlices, paper: paper, summary: summary, questionAnchors: resolvedAnchors, sceneSteps: sceneSteps, includeTopHeaderBar: true)
    }

    /// 将多页标注图合成为自包含多页 `annotated_review.pdf`
    public static func renderAnnotatedReviewPDF(pages: [RenderedOverlayPage]) -> Data? {
        guard !pages.isEmpty else { return nil }
        let firstSize = pages[0].image.size
        let defaultBounds = CGRect(origin: .zero, size: CGSize(width: max(100, firstSize.width), height: max(100, firstSize.height)))
        let renderer = UIGraphicsPDFRenderer(bounds: defaultBounds)
        return renderer.pdfData { ctx in
            for page in pages {
                let sz = CGSize(width: max(100, page.image.size.width), height: max(100, page.image.size.height))
                let bounds = CGRect(origin: .zero, size: sz)
                ctx.beginPage(withBounds: bounds, pageInfo: [:])
                page.image.draw(in: bounds)
            }
        }
    }

    private static func renderSlices(
        _ targetSlices: [PDFPageSlice],
        paper: LoadedPDFPaper,
        summary: ExamAnalyticsSummary,
        questionAnchors: [PDFQuestionAnchor],
        sceneSteps: [QuestionSceneStep],
        includeTopHeaderBar: Bool
    ) -> [RenderedOverlayPage] {
        let activeStrokes = summary.strokesInScope.filter { !$0.isErased && !$0.isUndone }
        let minTs = activeStrokes.map(\.startTs).min() ?? 0
        let maxTs = activeStrokes.map(\.startTs).max() ?? minTs
        let allPauses = buildPauseMarkers(summary: summary)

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
            let pagePauses = allPauses.filter { $0.point.y >= bandYMin && $0.point.y <= bandYMax }
            let pageAnchors = questionAnchors.filter { $0.pageIndex == slice.block.pageIndex }
            let visiblePoints: [CGPoint] = pageStrokes.flatMap(\.samples).map { CGPoint(x: $0.x, y: $0.y) }
                + pageHotspots.map { CGPoint(x: $0.cgRect.midX, y: $0.cgRect.midY) }
                + pagePauses.map(\.point)
            let pageSteps = sceneSteps.filter { st in
                let onThisPage = st.pageIndex.map { $0 == slice.block.pageIndex }
                    ?? (st.anchorPoint.y >= bandYMin && st.anchorPoint.y <= bandYMax)
                guard onThisPage else { return false }
                return visiblePoints.contains { hypot($0.x - st.anchorPoint.x, $0.y - st.anchorPoint.y) <= 150.0 }
            }

            if let rendered = renderSingleSlice(
                document: paper.document,
                slices: paper.slices,
                slice: slice,
                strokes: pageStrokes,
                hotspots: pageHotspots,
                pauses: pagePauses,
                anchors: pageAnchors,
                sceneSteps: pageSteps,
                minActiveTs: minTs,
                maxActiveTs: maxTs,
                includeTopHeaderBar: includeTopHeaderBar
            ) {
                results.append(rendered)
            }
        }
        return results
    }

    private static func buildPauseMarkers(summary: ExamAnalyticsSummary) -> [PauseMarker] {
        let strokeByEventId = Dictionary(uniqueKeysWithValues: summary.strokesInScope.map { ($0.eventId, $0) })
        let orderedActive = summary.strokesInScope.filter { !$0.isErased && !$0.isUndone }.sorted { $0.startTs < $1.startTs }
        return summary.longPauses.compactMap { pause in
            let sec = max(1, Int((Double(pause.durationMs) / 1000.0).rounded()))
            if let currStroke = strokeByEventId[pause.eventId] {
                if let idx = orderedActive.firstIndex(where: { $0.eventId == pause.eventId }), idx > 0,
                   let lastPt = orderedActive[idx - 1].samples.last {
                    return PauseMarker(point: CGPoint(x: lastPt.x, y: lastPt.y), durationSec: sec, questionId: pause.questionId)
                }
                if let firstPt = currStroke.samples.first {
                    return PauseMarker(point: CGPoint(x: firstPt.x, y: firstPt.y), durationSec: sec, questionId: pause.questionId)
                }
            }
            return nil
        }
    }

    /// 渲染画布上局部框选区域（含原题与周边草稿的时间着色笔迹及擦除热区），供原位 AI 复盘与多轮对话使用
    public static func renderRegionOverlay(
        paper: LoadedPDFPaper?,
        canvasRect: CGRect,
        summary: ExamAnalyticsSummary,
        questionLabel: String = "框选题目",
        sceneSteps: [QuestionSceneStep] = []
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

        let pauseMarkers = buildPauseMarkers(summary: summary).filter { targetRect.contains($0.point) }
        let regionSteps = sceneSteps.filter { targetRect.contains($0.anchorPoint) }

        guard let (img, jpeg) = renderCanvasWindow(
            document: paper.document,
            slices: paper.slices,
            renderCanvasRect: targetRect,
            strokes: regionStrokes,
            hotspots: regionHotspots,
            pauses: pauseMarkers,
            anchors: [],
            sceneSteps: regionSteps,
            minActiveTs: minTs,
            maxActiveTs: maxTs,
            legendTitle: questionLabel,
            topInfoBanner: nil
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

    public static func renderBeforeAfterReworkStrip(
        paper: LoadedPDFPaper?,
        summary: ExamAnalyticsSummary,
        anchor: PDFQuestionAnchor
    ) -> Data? {
        guard let paper, !paper.slices.isEmpty else { return nil }
        let targetRect = anchor.canvasRect.insetBy(dx: -32, dy: -24)
        let regionStrokes = summary.strokesInScope.filter { item in
            item.samples.contains { targetRect.contains(CGPoint(x: $0.x, y: $0.y)) }
        }
        let erasedPool = regionStrokes.filter { $0.isErased && !$0.isUndone }
        guard !erasedPool.isEmpty else { return nil }

        // 左侧「涂改前（原始被擦草稿 + 早期笔迹）」vs 右侧「最终保留画面」
        let preEraseActive = regionStrokes.filter { !$0.isUndone }.map { item in
            AnalyticsStrokeItem(
                strokeId: item.strokeId,
                eventId: item.eventId,
                questionId: item.questionId,
                startTs: item.startTs,
                endTs: item.endTs,
                layer: item.layer,
                samples: item.samples,
                style: item.style,
                isErased: false,
                isUndone: item.isUndone
            )
        }
        let minTs = regionStrokes.map(\.startTs).min() ?? 0
        let maxTs = regionStrokes.map(\.startTs).max() ?? minTs

        guard let leftPair = renderCanvasWindow(
            document: paper.document,
            slices: paper.slices,
            renderCanvasRect: targetRect,
            strokes: preEraseActive,
            hotspots: [],
            pauses: [],
            anchors: [anchor],
            sceneSteps: [],
            minActiveTs: minTs,
            maxActiveTs: maxTs,
            legendTitle: "第 \(anchor.questionNumber) 题 · 涂改前",
            topInfoBanner: "【涂改前原始手写稿】含被擦除笔迹 \(erasedPool.count) 笔"
        ),
        let rightPair = renderCanvasWindow(
            document: paper.document,
            slices: paper.slices,
            renderCanvasRect: targetRect,
            strokes: regionStrokes.filter { !$0.isErased && !$0.isUndone },
            hotspots: summary.eraseHotspots.filter { $0.cgRect.intersects(targetRect) },
            pauses: buildPauseMarkers(summary: summary).filter { targetRect.contains($0.point) },
            anchors: [anchor],
            sceneSteps: [],
            minActiveTs: minTs,
            maxActiveTs: maxTs,
            legendTitle: "第 \(anchor.questionNumber) 题 · 最终态",
            topInfoBanner: "【最终保留完成态】红色虚线框标注擦除返工位置"
        ) else {
            return nil
        }

        let leftImg = leftPair.image
        let rightImg = rightPair.image
        let gap: CGFloat = 12
        let totalW = leftImg.size.width + rightImg.size.width + gap
        let totalH = max(leftImg.size.height, rightImg.size.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: totalW, height: totalH), format: format)
        let merged = renderer.image { ctx in
            UIColor(hex: "#F4F4F5").setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
            leftImg.draw(at: .zero)
            rightImg.draw(at: CGPoint(x: leftImg.size.width + gap, y: 0))
        }
        return merged.jpegData(compressionQuality: jpegQuality)
    }

    private static func renderSingleSlice(
        document: PDFDocument,
        slices: [PDFPageSlice],
        slice: PDFPageSlice,
        strokes: [AnalyticsStrokeItem],
        hotspots: [EraseHotspot],
        pauses: [PauseMarker],
        anchors: [PDFQuestionAnchor],
        sceneSteps: [QuestionSceneStep],
        minActiveTs: Int64,
        maxActiveTs: Int64,
        includeTopHeaderBar: Bool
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
                    let expandRight = min(sRect.maxX + 320.0, s.x + 28.0)
                    renderCanvasRect.size.width = max(renderCanvasRect.width, expandRight - renderCanvasRect.minX)
                }
            }
        }

        let activeN = strokes.filter { !$0.isErased && !$0.isUndone }.count
        let erasedN = strokes.filter { $0.isErased && !$0.isUndone }.count
        let pageActive = strokes.filter { !$0.isErased && !$0.isUndone }
        let pageMinTs = pageActive.map(\.startTs).min() ?? minActiveTs
        let pageMaxTs = pageActive.map(\.startTs).max() ?? pageMinTs
        let topBanner: String? = includeTopHeaderBar
            ? "第 \(slice.block.pageIndex) 页 · ①②③ 对应剧本动作 · 写 \(activeN) 笔 · 涂改 \(erasedN) 笔 · 长停顿 \(pauses.count) 次"
            : nil

        guard let (img, jpegData) = renderCanvasWindow(
            document: document,
            slices: slices,
            renderCanvasRect: renderCanvasRect,
            strokes: strokes,
            hotspots: hotspots,
            pauses: pauses,
            anchors: anchors,
            sceneSteps: sceneSteps,
            minActiveTs: pageMinTs,
            maxActiveTs: pageMaxTs,
            legendTitle: "第 \(slice.block.pageIndex) 页",
            topInfoBanner: topBanner
        ) else {
            return nil
        }
        return RenderedOverlayPage(
            id: "overlay_p\(slice.block.pageIndex)",
            pageIndex: slice.block.pageIndex,
            image: img,
            jpegData: jpegData,
            activeStrokeCount: activeN,
            erasedStrokeCount: erasedN,
            hotspotCount: hotspots.count
        )
    }

    private static func renderCanvasWindow(
        document: PDFDocument,
        slices: [PDFPageSlice],
        renderCanvasRect: CGRect,
        strokes: [AnalyticsStrokeItem],
        hotspots: [EraseHotspot],
        pauses: [PauseMarker],
        anchors: [PDFQuestionAnchor],
        sceneSteps: [QuestionSceneStep] = [],
        minActiveTs: Int64,
        maxActiveTs: Int64,
        legendTitle: String,
        topInfoBanner: String?
    ) -> (image: UIImage, jpegData: Data)? {
        let topHeaderReserve: CGFloat = topInfoBanner != nil ? 42.0 : 0.0
        let longEdge = max(renderCanvasRect.width, renderCanvasRect.height + topHeaderReserve)
        let renderScale = min(2.0, maxLongEdgePx / max(1.0, longEdge))
        let pixelW = max(1, (renderCanvasRect.width * renderScale).rounded())
        let pixelH = max(1, ((renderCanvasRect.height + topHeaderReserve) * renderScale).rounded())
        let outputSize = CGSize(width: pixelW, height: pixelH)

        let format = UIGraphicsImageRendererFormat()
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
            cg.translateBy(x: -renderCanvasRect.minX, y: -renderCanvasRect.minY + topHeaderReserve)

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
                UIColor.white.withAlphaComponent(0.14).setFill()
                cg.fill(sRect)

                if renderCanvasRect.width > sRect.width + 2 {
                    UIColor(hex: "#E4E4E7").setStroke()
                    cg.setLineWidth(1.0)
                    cg.stroke(sRect)
                }
            }

            // 2.5 若存在题号锚点，在左侧微标出题号分界线与 Q 标签，辅助多模态对齐
            if !anchors.isEmpty {
                for anchor in anchors {
                    let y = anchor.canvasRect.minY
                    UIColor(hex: "#93C5FD").withAlphaComponent(0.55).setStroke()
                    cg.saveGState()
                    cg.setLineWidth(1.0)
                    cg.setLineDash(phase: 0, lengths: [4.0, 4.0])
                    cg.move(to: CGPoint(x: renderCanvasRect.minX + 4, y: y))
                    cg.addLine(to: CGPoint(x: renderCanvasRect.maxX - 4, y: y))
                    cg.strokePath()
                    cg.restoreGState()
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

            // 5. 反复擦除热区红虚线框与 涂改 N 笔 徽标
            var placedBadgeRects: [CGRect] = []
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

                let origin = CGPoint(x: r.minX, y: max(renderCanvasRect.minY + 4, r.minY - 18))
                drawBadge(
                    text: "涂改 \(hs.count) 笔",
                    at: origin,
                    fillColor: UIColor(hex: "#DC2626"),
                    in: cg
                )
                placedBadgeRects.append(CGRect(x: origin.x, y: origin.y, width: 68, height: 18))
            }

            // 5.5 长停顿秒数高对比度橙红气泡（避让末笔落点右侧/上方并防重叠）
            for pause in pauses {
                let px = min(renderCanvasRect.maxX - 76, max(renderCanvasRect.minX + 6, pause.point.x + 12))
                var py = max(renderCanvasRect.minY + 4, min(renderCanvasRect.maxY - 22, pause.point.y - 22))
                var box = CGRect(x: px, y: py, width: 64, height: 18)
                for shift in [0.0, -22.0, 22.0, 44.0] {
                    let candY = max(renderCanvasRect.minY + 4, min(renderCanvasRect.maxY - 22, py + shift))
                    let candBox = CGRect(x: px, y: candY, width: 64, height: 18)
                    if !placedBadgeRects.contains(where: { $0.intersects(candBox.insetBy(dx: -2, dy: -2)) }) {
                        py = candY
                        box = candBox
                        break
                    }
                }
                placedBadgeRects.append(box)
                drawBadge(
                    text: "停 \(pause.durationSec)s",
                    at: CGPoint(x: px, y: py),
                    fillColor: UIColor(hex: "#EA580C"),
                    in: cg
                )
            }

            // 5.8 ①②③ 场景剧本步骤圆形高对比度角标（向空白处微偏防压字 + 碰撞错位 >= 24pt）
            let visibleSteps = sceneSteps.filter { renderCanvasRect.insetBy(dx: -24, dy: -24).contains($0.anchorPoint) }
            for (localIdx, step) in visibleSteps.enumerated() {
                let displayNum = (visibleSteps.count == sceneSteps.count) ? step.stepIndex : (localIdx + 1)
                let diameter: CGFloat = 22
                let baseX = min(renderCanvasRect.maxX - diameter - 6, max(renderCanvasRect.minX + 6, step.anchorPoint.x - 24))
                let baseY = max(renderCanvasRect.minY + 6, min(renderCanvasRect.maxY - diameter - 6, step.anchorPoint.y - 24))
                var chosenOrigin = CGPoint(x: baseX, y: baseY)
                let candidateOffsets: [(CGFloat, CGFloat)] = [
                    (0, 0), (-26, 0), (0, -26), (0, 26), (26, 0),
                    (-26, -26), (26, 26), (0, 52), (0, -52)
                ]
                for (dx, dy) in candidateOffsets {
                    let cx = min(renderCanvasRect.maxX - diameter - 6, max(renderCanvasRect.minX + 6, baseX + dx))
                    let cy = max(renderCanvasRect.minY + 6, min(renderCanvasRect.maxY - diameter - 6, baseY + dy))
                    let candRect = CGRect(x: cx, y: cy, width: diameter, height: diameter)
                    if !placedBadgeRects.contains(where: { $0.intersects(candRect.insetBy(dx: -3, dy: -3)) }) {
                        chosenOrigin = CGPoint(x: cx, y: cy)
                        break
                    }
                }
                placedBadgeRects.append(CGRect(x: chosenOrigin.x, y: chosenOrigin.y, width: diameter, height: diameter))
                drawStepCircleBadge(
                    index: displayNum,
                    phase: step.phase,
                    at: chosenOrigin,
                    in: cg
                )
            }

            cg.restoreGState()

            if let topInfoBanner {
                drawTopInfoBar(text: topInfoBanner, outputSize: outputSize, heightPx: topHeaderReserve * renderScale, in: cg)
            }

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

    private static func drawStepCircleBadge(index: Int, phase: StoryboardPhase, at origin: CGPoint, in cg: CGContext) {
        let diameter: CGFloat = 22
        let rect = CGRect(x: origin.x, y: origin.y, width: diameter, height: diameter)
        let bg: UIColor
        switch phase {
        case .reading: bg = UIColor(hex: "#1D4ED8")
        case .modeling: bg = UIColor(hex: "#7C3AED")
        case .calculation: bg = UIColor(hex: "#0F766E")
        case .rework: bg = UIColor(hex: "#DC2626")
        case .answer: bg = UIColor(hex: "#15803D")
        }
        cg.saveGState()
        bg.setFill()
        let circle = UIBezierPath(ovalIn: rect)
        circle.fill()
        UIColor.white.setStroke()
        circle.lineWidth = 1.8
        circle.stroke()

        let text = "\(index)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.boldSystemFont(ofSize: 12),
            .foregroundColor: UIColor.white
        ]
        let sz = text.size(withAttributes: attrs)
        text.draw(
            at: CGPoint(x: rect.midX - sz.width / 2.0, y: rect.midY - sz.height / 2.0),
            withAttributes: attrs
        )
        cg.restoreGState()
    }

    private static func drawBadge(text: String, at origin: CGPoint, fillColor: UIColor = UIColor(hex: "#DC2626"), in cg: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.boldSystemFont(ofSize: 10.5),
            .foregroundColor: UIColor.white
        ]
        let ns = text as NSString
        let size = ns.size(withAttributes: attrs)
        let box = CGRect(x: origin.x, y: origin.y, width: size.width + 10, height: size.height + 4)
        fillColor.setFill()
        UIBezierPath(roundedRect: box, cornerRadius: 5).fill()
        ns.draw(in: box.insetBy(dx: 5, dy: 2), withAttributes: attrs)
    }

    private static func drawTopInfoBar(text: String, outputSize: CGSize, heightPx: CGFloat, in cg: CGContext) {
        let barRect = CGRect(x: 0, y: 0, width: outputSize.width, height: max(32, heightPx))
        UIColor(hex: "#18181B").setFill()
        cg.fill(barRect)

        let fontSize = max(14.5, min(20.0, barRect.height * 0.48))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor.white
        ]
        let ns = text as NSString
        let sz = ns.size(withAttributes: attrs)
        ns.draw(
            at: CGPoint(x: 14, y: (barRect.height - sz.height) / 2.0),
            withAttributes: attrs
        )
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