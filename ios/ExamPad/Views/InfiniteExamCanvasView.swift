import SwiftUI
import UIKit
import PencilKit
import PDFKit

/// UIScrollView + 按需 Retina PDF 长卷切片 + PencilKit 120Hz 手写 + 浮窗框选叠加
public struct InfiniteExamCanvasView: UIViewRepresentable {
    @ObservedObject public var store: SessionStore
    public let activeTool: WorkspaceTool
    public let boldColorHex: String
    public let pencilOnly: Bool
    public let appearanceTheme: AppAppearanceTheme
    @Binding public var viewport: CanvasViewport
    public let fitTrigger: Int
    public let zoomAdjustTrigger: Int
    public let requestedZoom: Double
    public let onSelectFloatRect: (CGRect) -> Void
    public let onStatusMessage: (String) -> Void

    public init(
        store: SessionStore,
        activeTool: WorkspaceTool,
        boldColorHex: String,
        pencilOnly: Bool,
        appearanceTheme: AppAppearanceTheme = .light,
        viewport: Binding<CanvasViewport>,
        fitTrigger: Int,
        zoomAdjustTrigger: Int,
        requestedZoom: Double,
        onSelectFloatRect: @escaping (CGRect) -> Void,
        onStatusMessage: @escaping (String) -> Void
    ) {
        self.store = store
        self.activeTool = activeTool
        self.boldColorHex = boldColorHex
        self.pencilOnly = pencilOnly
        self.appearanceTheme = appearanceTheme
        self._viewport = viewport
        self.fitTrigger = fitTrigger
        self.zoomAdjustTrigger = zoomAdjustTrigger
        self.requestedZoom = requestedZoom
        self.onSelectFloatRect = onSelectFloatRect
        self.onStatusMessage = onStatusMessage
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = CGFloat(CanvasConstants.minZoom)
        scrollView.maximumZoomScale = CGFloat(CanvasConstants.maxZoom)
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.showsVerticalScrollIndicator = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = UIColor(patternImage: Self.makeGridTileImage(theme: appearanceTheme))

        let initialHeight = max(3200.0, store.loadedPDF?.totalCanvasHeight ?? 3200.0)
        let containerSize = CGSize(width: 2400.0, height: CGFloat(initialHeight))

        let container = UIView(frame: CGRect(origin: .zero, size: containerSize))
        container.backgroundColor = .clear

        let pdfHost = UIView(frame: container.bounds)
        pdfHost.backgroundColor = .clear
        pdfHost.isUserInteractionEnabled = false
        container.addSubview(pdfHost)

        let pkCanvas = PKCanvasView(frame: container.bounds)
        pkCanvas.backgroundColor = .clear
        pkCanvas.isOpaque = false
        pkCanvas.isScrollEnabled = false
        pkCanvas.delegate = context.coordinator
        container.addSubview(pkCanvas)

        scrollView.addSubview(container)
        scrollView.contentSize = containerSize

        let pinOverlay = PinSelectionOverlayView(frame: scrollView.bounds)
        pinOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pinOverlay.isHidden = true
        pinOverlay.onCommitRect = { [weak coordinator = context.coordinator] screenRect in
            coordinator?.handlePinSelection(screenRect: screenRect, in: scrollView)
        }
        scrollView.addSubview(pinOverlay)

        context.coordinator.scrollView = scrollView
        context.coordinator.containerView = container
        context.coordinator.pdfHostView = pdfHost
        context.coordinator.pkCanvasView = pkCanvas
        context.coordinator.pinOverlayView = pinOverlay

        context.coordinator.currentTheme = appearanceTheme
        context.coordinator.rebuildPaperCardsIfNeeded(store: store)
        context.coordinator.applyToolConfiguration(
            tool: activeTool,
            boldColorHex: boldColorHex,
            pencilOnly: pencilOnly,
            locked: store.locked,
            theme: appearanceTheme
        )
        context.coordinator.syncStrokesFromStore(store)

        DispatchQueue.main.async {
            context.coordinator.fitPaper(animated: false, store: store)
        }
        return scrollView
    }

    public func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.parent = self
        let coord = context.coordinator

        coord.applyThemeIfNeeded(appearanceTheme, store: store)
        coord.rebuildPaperCardsIfNeeded(store: store)
        coord.applyToolConfiguration(
            tool: activeTool,
            boldColorHex: boldColorHex,
            pencilOnly: pencilOnly,
            locked: store.locked,
            theme: appearanceTheme
        )
        coord.syncStrokesFromStore(store)
        coord.updateVisiblePDFTiles(store: store)

        if coord.lastFitTrigger != fitTrigger {
            coord.lastFitTrigger = fitTrigger
            coord.fitPaper(animated: true, store: store)
        }
        if coord.lastZoomAdjustTrigger != zoomAdjustTrigger {
            coord.lastZoomAdjustTrigger = zoomAdjustTrigger
            coord.applyRequestedZoom(requestedZoom)
        }
    }

    private static func makeGridTileImage(theme: AppAppearanceTheme) -> UIImage {
        let palette = AppTheme.palette(for: theme)
        let step: CGFloat = 24
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 2.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: step, height: step), format: format)
        return renderer.image { ctx in
            palette.canvasBgUI.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: step, height: step))
            palette.gridDotUI.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 2, height: 2))
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UIScrollViewDelegate, PKCanvasViewDelegate {
        var parent: InfiniteExamCanvasView
        weak var scrollView: UIScrollView?
        weak var containerView: UIView?
        weak var pdfHostView: UIView?
        weak var pkCanvasView: PKCanvasView?
        weak var pinOverlayView: PinSelectionOverlayView?

        var lastFitTrigger: Int = 0
        var lastZoomAdjustTrigger: Int = 0
        var currentTheme: AppAppearanceTheme = .light

        private var loadedPaperHash: String?
        private var loadedSessionId: String?
        private var pageViews: [Int: UIImageView] = [:]
        private let pageCache = NSCache<NSNumber, UIImage>()

        private struct TrackedStroke {
            let strokeId: String
            let creationDate: Date
            let count: Int
            let firstX: CGFloat
            let firstY: CGFloat
        }

        private var trackedStrokes: [TrackedStroke] = []
        private var isSyncingFromStore = false
        private var lastViewportLogMs: Int64 = 0

        init(parent: InfiniteExamCanvasView) {
            self.parent = parent
            super.init()
            self.pageCache.countLimit = 8
        }

        func applyThemeIfNeeded(_ theme: AppAppearanceTheme, store: SessionStore) {
            guard theme != currentTheme else { return }
            currentTheme = theme
            let palette = AppTheme.palette(for: theme)
            scrollView?.backgroundColor = UIColor(patternImage: InfiniteExamCanvasView.makeGridTileImage(theme: theme))
            pinOverlayView?.updateAccentColor(palette.activeBgUI)
            pageCache.removeAllObjects()
            for iv in pageViews.values {
                iv.backgroundColor = palette.paperCardBgUI
                iv.layer.borderColor = palette.borderUI.cgColor
                iv.image = nil
            }
            updateVisiblePDFTiles(store: store)
            syncStrokesFromStore(store, forceRebuild: true)
        }

        func rebuildPaperCardsIfNeeded(store: SessionStore) {
            let currentHash = store.loadedPDF?.paperHash
            guard currentHash != loadedPaperHash else { return }
            loadedPaperHash = currentHash
            pageCache.removeAllObjects()

            guard let scrollView, let containerView, let pdfHostView, let pkCanvasView else { return }
            for view in pageViews.values {
                view.removeFromSuperview()
            }
            pageViews.removeAll()

            let totalH = max(3200.0, store.loadedPDF?.totalCanvasHeight ?? 3200.0)
            let newSize = CGSize(width: 2400.0, height: CGFloat(totalH))
            if containerView.bounds.size != newSize {
                let prevZoom = scrollView.zoomScale
                scrollView.zoomScale = 1.0
                containerView.frame = CGRect(origin: .zero, size: newSize)
                pdfHostView.frame = containerView.bounds
                pkCanvasView.frame = containerView.bounds
                scrollView.contentSize = newSize
                scrollView.zoomScale = prevZoom
            }

            let palette = AppTheme.palette(for: currentTheme)
            if let slices = store.loadedPDF?.slices {
                for slice in slices {
                    let iv = UIImageView(frame: slice.canvasCGRect)
                    iv.backgroundColor = palette.paperCardBgUI
                    iv.contentMode = .scaleToFill
                    iv.layer.borderColor = palette.borderUI.cgColor
                    iv.layer.borderWidth = 1.0
                    iv.layer.shadowColor = UIColor.black.cgColor
                    iv.layer.shadowOpacity = currentTheme == .dark ? 0.28 : 0.04
                    iv.layer.shadowRadius = 6
                    iv.layer.shadowOffset = CGSize(width: 0, height: 2)
                    pdfHostView.addSubview(iv)
                    pageViews[slice.block.pageIndex] = iv
                }
            }

            updateVisiblePDFTiles(store: store)
            DispatchQueue.main.async { [weak self] in
                self?.fitPaper(animated: false, store: store)
            }
        }

        func updateVisiblePDFTiles(store: SessionStore) {
            guard let scrollView, let paper = store.loadedPDF else { return }
            let zoom = max(0.35, scrollView.zoomScale)
            let visCanvas = CGRect(
                x: scrollView.contentOffset.x / zoom,
                y: scrollView.contentOffset.y / zoom,
                width: max(400, scrollView.bounds.width) / zoom,
                height: max(400, scrollView.bounds.height) / zoom
            ).insetBy(dx: -300, dy: -700)

            let renderScale = min(3.0, max(1.5, UIScreen.main.scale * min(zoom, 1.5)))
            for slice in paper.slices {
                let pageIndex = slice.block.pageIndex
                guard let iv = pageViews[pageIndex] else { continue }
                if slice.canvasCGRect.intersects(visCanvas) {
                    let cacheKey = NSNumber(value: pageIndex)
                    if let cached = pageCache.object(forKey: cacheKey) {
                        if iv.image !== cached { iv.image = cached }
                    } else if let img = PDFStripRenderer.renderSlice(document: paper.document, slice: slice, scale: renderScale, theme: currentTheme) {
                        pageCache.setObject(img, forKey: cacheKey)
                        iv.image = img
                    }
                } else {
                    iv.image = nil
                }
            }
        }

        func applyToolConfiguration(
            tool: WorkspaceTool,
            boldColorHex: String,
            pencilOnly: Bool,
            locked: Bool,
            theme: AppAppearanceTheme
        ) {
            guard let scrollView, let pkCanvasView, let pinOverlayView else { return }
            let palette = AppTheme.palette(for: theme)

            let isPin = (tool == .pinFloat)
            pinOverlayView.isHidden = !isPin
            pinOverlayView.isUserInteractionEnabled = isPin

            if locked || tool == .hand || isPin {
                pkCanvasView.isUserInteractionEnabled = false
                scrollView.panGestureRecognizer.minimumNumberOfTouches = isPin ? 2 : 1
                scrollView.panGestureRecognizer.isEnabled = true
                return
            }

            pkCanvasView.isUserInteractionEnabled = true
            pkCanvasView.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
            scrollView.panGestureRecognizer.minimumNumberOfTouches = pencilOnly ? 1 : 2
            scrollView.panGestureRecognizer.isEnabled = true

            switch tool {
            case .fine:
                pkCanvasView.tool = PKInkingTool(.pen, color: palette.finePenUI, width: 1.8)
            case .bold:
                pkCanvasView.tool = PKInkingTool(.pen, color: palette.boldColorUI(canonicalHex: boldColorHex), width: 3.4)
            case .highlighter:
                pkCanvasView.tool = PKInkingTool(.marker, color: UIColor(hex: "#FACC15").withAlphaComponent(palette.highlighterAlpha), width: 14.0)
            case .eraser:
                pkCanvasView.tool = PKEraserTool(.vector)
            case .hand, .pinFloat:
                break
            }
        }

        func syncStrokesFromStore(_ store: SessionStore, forceRebuild: Bool = false) {
            guard let pkCanvasView else { return }
            let storeActive = store.state.activeStrokes
            let storeIds = storeActive.map(\.strokeId)
            let trackedIds = trackedStrokes.map(\.strokeId)

            if !forceRebuild && store.sessionId == loadedSessionId && storeIds == trackedIds {
                return
            }
            loadedSessionId = store.sessionId

            isSyncingFromStore = true
            defer { isSyncingFromStore = false }

            let palette = AppTheme.palette(for: currentTheme)
            var rebuilt: [PKStroke] = []
            var nextTracked: [TrackedStroke] = []
            for rec in storeActive {
                let style = store.strokeStyles[rec.strokeId] ?? PenSlot.fine.defaultStyle()
                if let pkStroke = Self.buildPKStroke(from: rec, style: style, palette: palette) {
                    rebuilt.append(pkStroke)
                    nextTracked.append(Self.makeTracked(strokeId: rec.strokeId, stroke: pkStroke))
                }
            }
            trackedStrokes = nextTracked
            pkCanvasView.drawing = PKDrawing(strokes: rebuilt)
        }

        func fitPaper(animated: Bool, store: SessionStore) {
            guard let scrollView, scrollView.bounds.width > 50 else { return }
            let bounds = CanvasCoords.getPaperBounds(layoutMap: store.layoutMap)
            let fitScale = CanvasCoords.clampZoom((Double(scrollView.bounds.width) - 44.0) / bounds.width)
            let clampedScale = min(1.35, max(CanvasConstants.minZoom, fitScale))
            scrollView.setZoomScale(CGFloat(clampedScale), animated: animated)

            let offsetX = bounds.minX * clampedScale - max(22.0, (Double(scrollView.bounds.width) - bounds.width * clampedScale) / 2.0)
            let maxOffX = max(0.0, Double(scrollView.contentSize.width) - Double(scrollView.bounds.width))
            let targetOffset = CGPoint(
                x: max(0.0, min(maxOffX, offsetX)),
                y: max(0.0, bounds.minY * clampedScale - 16.0)
            )
            scrollView.setContentOffset(targetOffset, animated: animated)
            syncViewportState(scrollView, emitEvent: false)
        }

        func applyRequestedZoom(_ targetZoom: Double) {
            guard let scrollView else { return }
            let clamped = CGFloat(CanvasCoords.clampZoom(targetZoom))
            let prevZoom = max(0.1, scrollView.zoomScale)
            let centerX = (scrollView.contentOffset.x + scrollView.bounds.width / 2.0) / prevZoom
            let centerY = (scrollView.contentOffset.y + scrollView.bounds.height / 2.0) / prevZoom

            scrollView.setZoomScale(clamped, animated: true)
            let nextOffX = max(0, centerX * clamped - scrollView.bounds.width / 2.0)
            let nextOffY = max(0, centerY * clamped - scrollView.bounds.height / 2.0)
            scrollView.setContentOffset(CGPoint(x: nextOffX, y: nextOffY), animated: true)
            syncViewportState(scrollView, emitEvent: true)
        }

        func handlePinSelection(screenRect: CGRect, in scrollView: UIScrollView) {
            let zoom = max(0.1, scrollView.zoomScale)
            let canvasRect = CGRect(
                x: (screenRect.minX + scrollView.contentOffset.x) / zoom,
                y: (screenRect.minY + scrollView.contentOffset.y) / zoom,
                width: screenRect.width / zoom,
                height: screenRect.height / zoom
            )
            guard canvasRect.width >= 24, canvasRect.height >= 24 else {
                parent.onStatusMessage("框选区域太小，请重新拖拽框选参考内容")
                return
            }
            parent.onSelectFloatRect(canvasRect)
        }

        // MARK: - UIScrollViewDelegate
        public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            syncViewportState(scrollView, emitEvent: false)
            updateVisiblePDFTiles(store: parent.store)
        }

        public func scrollViewDidZoom(_ scrollView: UIScrollView) {
            syncViewportState(scrollView, emitEvent: false)
            updateVisiblePDFTiles(store: parent.store)
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                enforceSoftBounds(scrollView)
                syncViewportState(scrollView, emitEvent: true)
            }
        }

        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            enforceSoftBounds(scrollView)
            syncViewportState(scrollView, emitEvent: true)
        }

        public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            enforceSoftBounds(scrollView)
            syncViewportState(scrollView, emitEvent: true)
        }

        private func enforceSoftBounds(_ scrollView: UIScrollView) {
            let raw = CanvasViewport(
                zoom: Double(scrollView.zoomScale),
                ox: Double(-scrollView.contentOffset.x),
                oy: Double(-scrollView.contentOffset.y)
            )
            let clamped = CanvasCoords.clampViewportToPaper(
                viewport: raw,
                layoutMap: parent.store.layoutMap,
                screenWidth: Double(max(200, scrollView.bounds.width)),
                screenHeight: Double(max(200, scrollView.bounds.height))
            )
            let targetOffset = CGPoint(x: max(0, -clamped.ox), y: max(0, -clamped.oy))
            if abs(targetOffset.x - scrollView.contentOffset.x) > 2 || abs(targetOffset.y - scrollView.contentOffset.y) > 2 {
                scrollView.setContentOffset(targetOffset, animated: true)
            }
        }

        private func syncViewportState(_ scrollView: UIScrollView, emitEvent: Bool) {
            let vp = CanvasViewport(
                zoom: Double(scrollView.zoomScale),
                ox: Double(-scrollView.contentOffset.x),
                oy: Double(-scrollView.contentOffset.y)
            )
            DispatchQueue.main.async { [weak self] in
                self?.parent.viewport = vp
            }
            if emitEvent, parent.store.startTs != nil, !parent.store.ended {
                let now = parent.store.currentTs()
                if now - lastViewportLogMs >= 450 {
                    lastViewportLogMs = now
                    parent.store.recordViewport(vp)
                }
            }
        }

        // MARK: - PKCanvasViewDelegate
        public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isSyncingFromStore else { return }

            let currentStrokes = canvasView.drawing.strokes
            var nextTracked: [TrackedStroke] = []
            var matchedOldIndices = Set<Int>()
            var newlyAdded: [PKStroke] = []

            for pkStroke in currentStrokes {
                if let matchIdx = trackedStrokes.indices.first(where: { idx in
                    !matchedOldIndices.contains(idx) && Self.matches(trackedStrokes[idx], pkStroke)
                }) {
                    matchedOldIndices.insert(matchIdx)
                    nextTracked.append(trackedStrokes[matchIdx])
                } else {
                    newlyAdded.append(pkStroke)
                }
            }

            let removed = trackedStrokes.indices
                .filter { !matchedOldIndices.contains($0) }
                .map { trackedStrokes[$0].strokeId }

            let store = parent.store
            if !removed.isEmpty {
                var unionRect = CGRect.null
                for sid in removed {
                    if let rec = store.state.strokesById[sid] {
                        for s in rec.samples {
                            unionRect = unionRect.union(CGRect(x: s.x, y: s.y, width: 1, height: 1))
                        }
                    }
                }
                let r: [Double] = unionRect.isNull
                    ? [0, 0, 10, 10]
                    : [Double(unionRect.minX), Double(unionRect.minY), Double(unionRect.maxX), Double(unionRect.maxY)]
                let res = store.eraseStrokeIds(removed, rect: r)
                if !res.isOK {
                    syncStrokesFromStore(store)
                    return
                }
            }

            if !newlyAdded.isEmpty {
                let wasStarted = store.startTs != nil
                let style = currentStyleForTool()
                for pkStroke in newlyAdded {
                    let samples = Self.extractSamples(from: pkStroke, anchorNowMs: store.currentTs())
                    let res = store.addStroke(samples: samples, style: style)
                    switch res {
                    case .ok(let ev):
                        if case .strokeAdd(let sid, _, _, _, _) = ev.payload {
                            nextTracked.append(Self.makeTracked(strokeId: sid, stroke: pkStroke))
                        }
                    case .rejected(let reason):
                        if reason == "locked" {
                            parent.onStatusMessage("严格模考已锁定，无法继续落笔")
                        }
                        syncStrokesFromStore(store)
                        return
                    }
                }
                if !wasStarted && store.startTs != nil {
                    parent.onStatusMessage("已自动开考并完整记录首笔")
                }
            }

            trackedStrokes = nextTracked
            _ = store.flush(force: false)
        }

        private func currentStyleForTool() -> StrokeStyleMeta {
            switch parent.activeTool {
            case .bold:
                return PenSlot.bold.defaultStyle(boldColorHex: parent.boldColorHex)
            case .highlighter:
                return PenSlot.highlighter.defaultStyle()
            default:
                return PenSlot.fine.defaultStyle()
            }
        }

        private static func matches(_ tracked: TrackedStroke, _ stroke: PKStroke) -> Bool {
            guard tracked.count == stroke.path.count,
                  abs(tracked.creationDate.timeIntervalSince(stroke.path.creationDate)) < 0.001 else {
                return false
            }
            guard let first = stroke.path.first?.location else { return tracked.count == 0 }
            return abs(tracked.firstX - first.x) < 0.5 && abs(tracked.firstY - first.y) < 0.5
        }

        private static func makeTracked(strokeId: String, stroke: PKStroke) -> TrackedStroke {
            let first = stroke.path.first?.location ?? .zero
            return TrackedStroke(
                strokeId: strokeId,
                creationDate: stroke.path.creationDate,
                count: stroke.path.count,
                firstX: first.x,
                firstY: first.y
            )
        }

        private static func extractSamples(from stroke: PKStroke, anchorNowMs: Int64) -> [StrokeSample] {
            let path = stroke.path
            let baseMs = Int64((path.creationDate.timeIntervalSince1970 * 1000.0).rounded())
            let count = path.count
            guard count > 0 else {
                return [StrokeSample(ts: anchorNowMs, x: 0, y: 0)]
            }

            var out: [StrokeSample] = []
            out.reserveCapacity(count)
            for i in 0..<count {
                let pt = path[i]
                let sampleTs = max(anchorNowMs - 60_000, baseMs + Int64((pt.timeOffset * 1000.0).rounded()))
                out.append(StrokeSample(
                    ts: max(0, sampleTs),
                    x: Double(pt.location.x),
                    y: Double(pt.location.y),
                    f: pt.force.isFinite && pt.force >= 0 ? Double(pt.force) : nil,
                    alt: pt.altitude.isFinite ? Double(pt.altitude) : nil,
                    azi: pt.azimuth.isFinite ? Double(pt.azimuth) : nil
                ))
            }
            return out
        }

        private static func buildPKStroke(from rec: ActiveStrokeRecord, style: StrokeStyleMeta, palette: ThemePalette) -> PKStroke? {
            guard !rec.samples.isEmpty else { return nil }
            let inkType: PKInk.InkType = (style.slot == "highlighter") ? .marker : .pen
            let color = palette.displayUIColor(for: style)
            let ink = PKInk(inkType, color: color)
            let startSec = TimeInterval(rec.startTs) / 1000.0
            let creationDate = Date(timeIntervalSince1970: startSec)
            let strokeWidth = CGFloat(max(1.0, style.width))

            var points: [PKStrokePoint] = []
            points.reserveCapacity(rec.samples.count)
            for s in rec.samples {
                let offset = max(0, TimeInterval(s.ts - rec.startTs) / 1000.0)
                points.append(PKStrokePoint(
                    location: CGPoint(x: s.x, y: s.y),
                    timeOffset: offset,
                    size: CGSize(width: strokeWidth, height: strokeWidth),
                    opacity: style.slot == "highlighter" ? CGFloat(palette.highlighterAlpha) : 1.0,
                    force: CGFloat(s.f ?? 1.0),
                    azimuth: CGFloat(s.azi ?? 0.0),
                    altitude: CGFloat(s.alt ?? .pi / 2.0)
                ))
            }
            let path = PKStrokePath(controlPoints: points, creationDate: creationDate)
            return PKStroke(ink: ink, path: path)
        }
    }
}

/// 框选浮窗临时矩形叠加层
public final class PinSelectionOverlayView: UIView {
    var onCommitRect: ((CGRect) -> Void)?
    private var startPoint: CGPoint?
    private var currentRect: CGRect?
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.04)
        shapeLayer.strokeColor = AppTheme.zinc900UI.cgColor
        shapeLayer.fillColor = AppTheme.zinc900UI.withAlphaComponent(0.08).cgColor
        shapeLayer.lineWidth = 2.0
        shapeLayer.lineDashPattern = [6, 4]
        layer.addSublayer(shapeLayer)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    func updateAccentColor(_ color: UIColor) {
        shapeLayer.strokeColor = color.cgColor
        shapeLayer.fillColor = color.withAlphaComponent(0.08).cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        let loc = gr.location(in: self)
        switch gr.state {
        case .began:
            startPoint = loc
            currentRect = CGRect(origin: loc, size: .zero)
            updateShape()
        case .changed:
            guard let s = startPoint else { return }
            currentRect = CGRect(
                x: min(s.x, loc.x),
                y: min(s.y, loc.y),
                width: abs(loc.x - s.x),
                height: abs(loc.y - s.y)
            )
            updateShape()
        case .ended, .cancelled:
            let committed = currentRect
            startPoint = nil
            currentRect = nil
            updateShape()
            if let rect = committed, gr.state == .ended {
                onCommitRect?(rect)
            }
        default:
            break
        }
    }

    private func updateShape() {
        if let rect = currentRect {
            shapeLayer.path = UIBezierPath(roundedRect: rect, cornerRadius: 4).cgPath
        } else {
            shapeLayer.path = nil
        }
    }
}
