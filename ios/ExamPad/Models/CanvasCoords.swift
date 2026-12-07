import Foundation
import CoreGraphics

public enum CanvasConstants {
    public static let minZoom: Double = 0.35
    public static let maxZoom: Double = 5.0
    public static let defaultPaperWidth: Double = 794.0
    public static let defaultMarginLeft: Double = 600.0
    public static let defaultGapY: Double = 18.0
    public static let defaultStartY: Double = 40.0
    public static let boldPaletteHex: [String] = ["#1d4ed8", "#dc2626", "#111827"]
}

public enum PenSlot: String, CaseIterable, Codable, Sendable {
    case fine
    case bold
    case highlighter

    public var label: String {
        switch self {
        case .fine: return "细笔"
        case .bold: return "粗笔"
        case .highlighter: return "荧光"
        }
    }

    public var baseWidth: Double {
        switch self {
        case .fine: return 1.8
        case .bold: return 3.4
        case .highlighter: return 14.0
        }
    }

    public func defaultStyle(boldColorHex: String = "#1d4ed8") -> StrokeStyleMeta {
        switch self {
        case .fine:
            return StrokeStyleMeta(slot: "fine", color: "#111827", width: 1.8, composite: "source-over")
        case .bold:
            return StrokeStyleMeta(slot: "bold", color: boldColorHex, width: 3.4, composite: "source-over")
        case .highlighter:
            return StrokeStyleMeta(slot: "highlighter", color: "rgba(250, 204, 21, 0.36)", width: 14.0, composite: "multiply")
        }
    }
}

public enum WorkspaceTool: String, CaseIterable, Sendable {
    case hand
    case fine
    case bold
    case highlighter
    case eraser
    case pinFloat
    case aiAnnotate
}

public struct CanvasViewport: Codable, Equatable, Sendable {
    public var zoom: Double
    public var ox: Double
    public var oy: Double

    public init(zoom: Double = 1.0, ox: Double = 0.0, oy: Double = 0.0) {
        self.zoom = zoom
        self.ox = ox
        self.oy = oy
    }
}

public struct CanvasPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct PaperBounds: Equatable, Sendable {
    public let minX: Double
    public let minY: Double
    public let maxX: Double
    public let maxY: Double

    public var width: Double { max(1.0, maxX - minX) }
    public var height: Double { max(1.0, maxY - minY) }
}

public struct PDFPageInput: Equatable, Sendable {
    public let pageIndex: Int
    public let width: Double
    public let height: Double
    public let trimTop: Double
    public let trimBottom: Double
    public let role: String
    public let passageId: String?
    public let questionIds: [String]

    public init(
        pageIndex: Int,
        width: Double,
        height: Double,
        trimTop: Double = 0,
        trimBottom: Double = 0,
        role: String = "question",
        passageId: String? = nil,
        questionIds: [String] = []
    ) {
        self.pageIndex = pageIndex
        self.width = width
        self.height = height
        self.trimTop = trimTop
        self.trimBottom = trimBottom
        self.role = role
        self.passageId = passageId
        self.questionIds = questionIds
    }
}

public struct PDFPageSlice: Equatable, Sendable {
    public let block: LayoutBlock
    public let trimTop: Double
    public let trimBottom: Double
    public let origWidth: Double
    public let origHeight: Double

    public var canvasCGRect: CGRect {
        guard block.canvasRect.count >= 4 else { return .zero }
        return CGRect(
            x: block.canvasRect[0],
            y: block.canvasRect[1],
            width: block.canvasRect[2],
            height: block.canvasRect[3]
        )
    }
}

public struct LongScrollLayoutResult: Equatable, Sendable {
    public let slices: [PDFPageSlice]
    public let layoutMap: [LayoutBlock]
    public let totalHeight: Double
    public let contentRect: [Double]
}

public enum CanvasCoords {
    public static func clampZoom(_ zoom: Double) -> Double {
        guard zoom.isFinite else { return 1.0 }
        return min(CanvasConstants.maxZoom, max(CanvasConstants.minZoom, zoom))
    }

    public static func screenToCanvas(sx: Double, sy: Double, viewport: CanvasViewport) -> CanvasPoint {
        let z = viewport.zoom != 0 ? viewport.zoom : 1.0
        return CanvasPoint(
            x: (sx - viewport.ox) / z,
            y: (sy - viewport.oy) / z
        )
    }

    public static func canvasToScreen(cx: Double, cy: Double, viewport: CanvasViewport) -> CanvasPoint {
        let z = viewport.zoom != 0 ? viewport.zoom : 1.0
        return CanvasPoint(
            x: cx * z + viewport.ox,
            y: cy * z + viewport.oy
        )
    }

    public static func zoomAtPoint(
        viewport: CanvasViewport,
        targetZoom: Double,
        anchorSx: Double,
        anchorSy: Double
    ) -> CanvasViewport {
        let nextZoom = clampZoom(targetZoom)
        let anchorCanvas = screenToCanvas(sx: anchorSx, sy: anchorSy, viewport: viewport)
        return CanvasViewport(
            zoom: nextZoom,
            ox: anchorSx - anchorCanvas.x * nextZoom,
            oy: anchorSy - anchorCanvas.y * nextZoom
        )
    }

    public static func panBy(viewport: CanvasViewport, dx: Double, dy: Double) -> CanvasViewport {
        CanvasViewport(zoom: viewport.zoom, ox: viewport.ox + dx, oy: viewport.oy + dy)
    }

    public static func getPaperBounds(layoutMap: [LayoutBlock]) -> PaperBounds {
        guard !layoutMap.isEmpty else {
            return PaperBounds(minX: 600, minY: 40, maxX: 1394, maxY: 1163)
        }
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        for block in layoutMap where block.canvasRect.count >= 4 {
            let bx = block.canvasRect[0]
            let by = block.canvasRect[1]
            let bw = block.canvasRect[2]
            let bh = block.canvasRect[3]
            minX = min(minX, bx)
            minY = min(minY, by)
            maxX = max(maxX, bx + bw)
            maxY = max(maxY, by + bh)
        }
        if !minX.isFinite {
            return PaperBounds(minX: 600, minY: 40, maxX: 1394, maxY: 1163)
        }
        return PaperBounds(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    /// 柔性视口边界限制：保留左右充足草稿演算区，同时避免试卷被拖飞失踪
    public static func clampViewportToPaper(
        viewport: CanvasViewport,
        layoutMap: [LayoutBlock],
        screenWidth: Double,
        screenHeight: Double
    ) -> CanvasViewport {
        let zoom = clampZoom(viewport.zoom)
        let sw = max(200.0, screenWidth.isFinite ? screenWidth : 1024.0)
        let sh = max(200.0, screenHeight.isFinite ? screenHeight : 768.0)
        let bounds = getPaperBounds(layoutMap: layoutMap)

        let padX = max(sw * 0.85, bounds.width * zoom * 1.2)
        let padY = sh * 0.75

        let minOx = sw - bounds.maxX * zoom - padX
        let maxOx = padX - bounds.minX * zoom
        let minOy = sh - bounds.maxY * zoom - padY
        let maxOy = padY - bounds.minY * zoom

        let rawOx = viewport.ox.isFinite ? viewport.ox : 0.0
        let rawOy = viewport.oy.isFinite ? viewport.oy : 0.0

        return CanvasViewport(
            zoom: zoom,
            ox: min(maxOx, max(minOx, rawOx)),
            oy: min(maxOy, max(minOy, rawOy))
        )
    }

    /// 判断试卷是否明显偏离屏幕中心（用于触发「归位」视觉提醒）
    public static func isPaperOffCenter(
        viewport: CanvasViewport,
        layoutMap: [LayoutBlock],
        screenWidth: Double,
        screenHeight: Double
    ) -> Bool {
        guard !layoutMap.isEmpty else { return false }
        let zoom = viewport.zoom
        let sw = max(200.0, screenWidth.isFinite ? screenWidth : 1024.0)
        let sh = max(200.0, screenHeight.isFinite ? screenHeight : 768.0)
        let bounds = getPaperBounds(layoutMap: layoutMap)

        let paperLeft = bounds.minX * zoom + viewport.ox
        let paperRight = bounds.maxX * zoom + viewport.ox
        let paperTop = bounds.minY * zoom + viewport.oy
        let paperBottom = bounds.maxY * zoom + viewport.oy
        let paperCenterSx = (paperLeft + paperRight) / 2.0

        if paperRight < sw * 0.25 || paperLeft > sw * 0.75 { return true }
        if paperBottom < sh * 0.22 || paperTop > sh * 0.72 { return true }
        if abs(paperCenterSx - sw / 2.0) > max(sw * 0.45, bounds.width * zoom * 0.55) {
            return true
        }
        return false
    }

    public static func normalizeRect(_ rect: [Double]) -> (Double, Double, Double, Double) {
        guard rect.count >= 4 else { return (0, 0, 0, 0) }
        return (
            min(rect[0], rect[2]),
            min(rect[1], rect[3]),
            max(rect[0], rect[2]),
            max(rect[1], rect[3])
        )
    }

    public static func pointInRect(x: Double, y: Double, rect: [Double]) -> Bool {
        let (rx1, ry1, rx2, ry2) = normalizeRect(rect)
        return x >= rx1 && x <= rx2 && y >= ry1 && y <= ry2
    }

    /// Liang-Barsky 线段与轴对齐矩形相交判定
    public static func segmentIntersectsRect(
        p1: StrokeSample,
        p2: StrokeSample,
        rect: [Double]
    ) -> Bool {
        let (rx1, ry1, rx2, ry2) = normalizeRect(rect)
        if pointInRect(x: p1.x, y: p1.y, rect: rect) || pointInRect(x: p2.x, y: p2.y, rect: rect) {
            return true
        }
        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        var t0 = 0.0
        var t1 = 1.0
        let checks: [(Double, Double)] = [
            (-dx, p1.x - rx1),
            (dx, rx2 - p1.x),
            (-dy, p1.y - ry1),
            (dy, ry2 - p1.y)
        ]
        for (p, q) in checks {
            if abs(p) < 1e-9 {
                if q < 0 { return false }
            } else {
                let r = q / p
                if p < 0 {
                    if r > t1 { return false }
                    if r > t0 { t0 = r }
                } else {
                    if r < t0 { return false }
                    if r < t1 { t1 = r }
                }
            }
        }
        return t0 <= t1
    }

    public static func strokeIntersectsRect(samples: [StrokeSample], rect: [Double]) -> Bool {
        guard !samples.isEmpty else { return false }
        if samples.count == 1 {
            return pointInRect(x: samples[0].x, y: samples[0].y, rect: rect)
        }
        for i in 0..<(samples.count - 1) {
            if segmentIntersectsRect(p1: samples[i], p2: samples[i + 1], rect: rect) {
                return true
            }
        }
        return false
    }

    public static func findHitStrokes(activeStrokes: [(strokeId: String, samples: [StrokeSample])], rect: [Double]) -> [String] {
        var hits: [String] = []
        for item in activeStrokes {
            if strokeIntersectsRect(samples: item.samples, rect: rect) {
                hits.append(item.strokeId)
            }
        }
        return hits
    }

    public static func classifyStrokeLayer(samples: [StrokeSample], layoutMap: [LayoutBlock]) -> StrokeLayer {
        guard !samples.isEmpty, !layoutMap.isEmpty else { return .unknown }
        for s in samples {
            for block in layoutMap where block.canvasRect.count >= 4 {
                let bx = block.canvasRect[0]
                let by = block.canvasRect[1]
                let bw = block.canvasRect[2]
                let bh = block.canvasRect[3]
                if s.x >= bx && s.x <= bx + bw && s.y >= by && s.y <= by + bh {
                    return .onQuestion
                }
            }
        }
        return .scratch
    }

    public static func computeLongScrollLayout(
        pages: [PDFPageInput],
        targetWidth: Double = CanvasConstants.defaultPaperWidth,
        marginLeft: Double = CanvasConstants.defaultMarginLeft,
        gapY: Double = CanvasConstants.defaultGapY,
        startY: Double = CanvasConstants.defaultStartY
    ) -> LongScrollLayoutResult {
        var curY = startY
        var slices: [PDFPageSlice] = []
        var blocks: [LayoutBlock] = []

        for (idx, p) in pages.enumerated() {
            let origW = max(1.0, p.width)
            let origH = max(1.0, p.height)
            let trimTop = max(0.0, min(origH * 0.45, p.trimTop))
            let trimBottom = max(0.0, min(origH * 0.72, p.trimBottom))
            let contentH = max(max(40.0, origH * 0.20), origH - trimTop - trimBottom)
            let scale = targetWidth / origW
            let drawH = (contentH * scale * 100.0).rounded() / 100.0
            let yRounded = (curY * 100.0).rounded() / 100.0

            let block = LayoutBlock(
                blockId: String(format: "b_%03d", idx + 1),
                source: (trimTop > 0 || trimBottom > 0) ? "pdf_region" : "pdf_page",
                pageIndex: p.pageIndex,
                canvasRect: [marginLeft, yRounded, targetWidth, drawH],
                role: p.role,
                passageId: p.passageId,
                questionIds: p.questionIds
            )
            blocks.append(block)
            slices.append(PDFPageSlice(
                block: block,
                trimTop: trimTop,
                trimBottom: trimBottom,
                origWidth: origW,
                origHeight: origH
            ))
            curY += drawH + gapY
        }

        let contentHeight = max(0.0, curY - startY)
        return LongScrollLayoutResult(
            slices: slices,
            layoutMap: blocks,
            totalHeight: curY + 400.0,
            contentRect: [marginLeft, startY, targetWidth, contentHeight]
        )
    }
}
