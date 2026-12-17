import SwiftUI
import UIKit
import PencilKit
import PDFKit

public struct CanvasAnnotationPinItem: Equatable, Identifiable {
    public let id: String
    public let label: String
    public let badgeDetail: String
    public let canvasRect: CGRect
    public let isSelected: Bool

    public init(id: String, label: String, badgeDetail: String, canvasRect: CGRect, isSelected: Bool) {
        self.id = id
        self.label = label
        self.badgeDetail = badgeDetail
        self.canvasRect = canvasRect
        self.isSelected = isSelected
    }
}

public struct CanvasPauseCapsuleItem: Equatable, Identifiable {
    public let id: String
    public let text: String
    public let canvasPoint: CGPoint

    public init(id: String, text: String, canvasPoint: CGPoint) {
        self.id = id
        self.text = text
        self.canvasPoint = canvasPoint
    }
}

/// UIScrollView + 按需 Retina PDF 长卷切片 + PencilKit 120Hz 手写 + 浮窗/AI 原位框选与批注叠加
public struct InfiniteExamCanvasView: UIViewRepresentable {
    @ObservedObject public var store: SessionStore
    public let activeTool: WorkspaceTool
    public let boldColorHex: String
    public let pencilOnly: Bool
    public let appearanceTheme: AppAppearanceTheme
    public let nibStyle: PenNibStyle
    @Binding public var viewport: CanvasViewport
    public let fitTrigger: Int
    public let zoomAdjustTrigger: Int
    public let requestedZoom: Double
    public let annotationPins: [CanvasAnnotationPinItem]
    public let pauseCapsules: [CanvasPauseCapsuleItem]
    public let showAIReviewOverlay: Bool
    public let focusCanvasRect: CGRect?
    public let focusTrigger: Int
    public let targetStageWidth: CGFloat
    public let onSelectFloatRect: (CGRect) -> Void
    public let onSelectAIAnnotateRect: (CGRect) -> Void
    public let onTapAnnotationPin: (String) -> Void
    public let onStatusMessage: (String) -> Void
    public let onTogglePencilEraser: (() -> Void)?

    public nonisolated static func zoomTier(for zoomScale: Double) -> Int {
        if zoomScale < 1.35 { return 1 }
        if zoomScale <= 2.2 { return 2 }
        return 3
    }

    public nonisolated static func pageCacheKey(pageIndex: Int, zoomScale: Double) -> String {
        "\(pageIndex)_\(zoomTier(for: zoomScale))"
    }

    public nonisolated static func renderScale(forZoomTier tier: Int, screenScale: Double) -> CGFloat {
        switch tier {
        case 1: return CGFloat(min(2.2, max(1.5, screenScale)))
        case 2: return CGFloat(min(3.5, max(2.2, screenScale * 1.5)))
        default: return CGFloat(min(4.5, max(3.0, screenScale * 2.0)))
        }
    }

    public nonisolated static func toggledToolForPencilDoubleTap(
        currentTool: WorkspaceTool,
        lastDrawingTool: WorkspaceTool
    ) -> (nextTool: WorkspaceTool, rememberedDrawingTool: WorkspaceTool) {
        let validDrawingTools: Set<WorkspaceTool> = [.fine, .bold, .highlighter]
        let fallbackDrawing = validDrawingTools.contains(lastDrawingTool) ? lastDrawingTool : .fine
        if currentTool == .eraser {
            return (fallbackDrawing, fallbackDrawing)
        }
        if validDrawingTools.contains(currentTool) {
            return (.eraser, currentTool)
        }
        return (currentTool, fallbackDrawing)
    }

    public init(
        store: SessionStore,
        activeTool: WorkspaceTool,
        boldColorHex: String,
        pencilOnly: Bool,
        appearanceTheme: AppAppearanceTheme = .light,
        nibStyle: PenNibStyle = PenNibStyle.loadSaved(),
        viewport: Binding<CanvasViewport>,
        fitTrigger: Int,
        zoomAdjustTrigger: Int,
        requestedZoom: Double,
        annotationPins: [CanvasAnnotationPinItem] = [],
        pauseCapsules: [CanvasPauseCapsuleItem] = [],
        showAIReviewOverlay: Bool = false,
        focusCanvasRect: CGRect? = nil,
        focusTrigger: Int = 0,
        targetStageWidth: CGFloat = 0,
        onSelectFloatRect: @escaping (CGRect) -> Void,
        onSelectAIAnnotateRect: @escaping (CGRect) -> Void = { _ in },
        onTapAnnotationPin: @escaping (String) -> Void = { _ in },
        onStatusMessage: @escaping (String) -> Void,
        onTogglePencilEraser: (() -> Void)? = nil
    ) {
        self.store = store
        self.activeTool = activeTool
        self.boldColorHex = boldColorHex
        self.pencilOnly = pencilOnly
        self.appearanceTheme = appearanceTheme
        self.nibStyle = nibStyle
        self._viewport = viewport
        self.fitTrigger = fitTrigger
        self.zoomAdjustTrigger = zoomAdjustTrigger
        self.requestedZoom = requestedZoom
        self.annotationPins = annotationPins
        self.pauseCapsules = pauseCapsules
        self.showAIReviewOverlay = showAIReviewOverlay
        self.focusCanvasRect = focusCanvasRect
        self.focusTrigger = focusTrigger
        self.targetStageWidth = targetStageWidth
        self.onSelectFloatRect = onSelectFloatRect
        self.onSelectAIAnnotateRect = onSelectAIAnnotateRect
        self.onTapAnnotationPin = onTapAnnotationPin
        self.onStatusMessage = onStatusMessage
        self.onTogglePencilEraser = onTogglePencilEraser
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
        Self.configurePKCanvasAppearance(pkCanvas)
        pkCanvas.delegate = context.coordinator
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = context.coordinator
        pkCanvas.addInteraction(pencilInteraction)
        container.addSubview(pkCanvas)

        let aiOverlay = PassThroughOverlayView(frame: container.bounds)
        aiOverlay.backgroundColor = .clear
        container.addSubview(aiOverlay)

        scrollView.addSubview(container)
        scrollView.contentSize = containerSize

        let pinOverlay = PinSelectionOverlayView(frame: scrollView.bounds)
        pinOverlay.autoresizingMask = []
        pinOverlay.isHidden = true
        pinOverlay.onCommitRect = { [weak coordinator = context.coordinator] screenRect in
            coordinator?.handlePinSelection(screenRect: screenRect, in: scrollView)
        }
        scrollView.addSubview(pinOverlay)

        context.coordinator.scrollView = scrollView
        context.coordinator.containerView = container
        context.coordinator.pdfHostView = pdfHost
        context.coordinator.pkCanvasView = pkCanvas
        context.coordinator.aiOverlayContainer = aiOverlay
        context.coordinator.pinOverlayView = pinOverlay

        context.coordinator.currentTheme = appearanceTheme
        context.coordinator.rebuildPaperCardsIfNeeded(store: store)
        context.coordinator.applyToolConfiguration(
            tool: activeTool,
            boldColorHex: boldColorHex,
            pencilOnly: pencilOnly,
            locked: store.locked,
            theme: appearanceTheme,
            nibStyle: nibStyle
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
            theme: appearanceTheme,
            nibStyle: nibStyle
        )
        coord.syncStrokesFromStore(store, forceRebuild: coord.needsStrokeRebuild(for: store))
        coord.updateVisiblePDFTiles(store: store, force: false)
        coord.syncPinOverlayFrame(scrollView)
        coord.updateAIOverlayIfNeeded(
            store: store,
            pins: annotationPins,
            pauses: pauseCapsules,
            showOverlay: showAIReviewOverlay,
            theme: appearanceTheme
        )

        if coord.lastFitTrigger != fitTrigger {
            coord.lastFitTrigger = fitTrigger
            coord.fitPaper(animated: true, store: store)
        }
        if coord.lastZoomAdjustTrigger != zoomAdjustTrigger {
            coord.lastZoomAdjustTrigger = zoomAdjustTrigger
            coord.applyRequestedZoom(requestedZoom)
        }
        if coord.lastFocusTrigger != focusTrigger {
            coord.lastFocusTrigger = focusTrigger
            coord.lastTargetStageWidth = targetStageWidth
            if let rect = focusCanvasRect {
                DispatchQueue.main.async {
                    coord.scrollToCanvasRect(rect, animated: true, store: store)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) {
                    coord.scrollToCanvasRect(rect, animated: false, store: store)
                }
            }
        } else if targetStageWidth > 50, abs(targetStageWidth - coord.lastTargetStageWidth) > 24 {
            coord.lastTargetStageWidth = targetStageWidth
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                coord.fitPaper(animated: true, store: store, overrideWidth: targetStageWidth)
            }
        }
    }

    /// 强制禁用 PencilKit 在暗色外观下的隐式二次反色，保证所选墨色 100% 所见即所得
    public static func configurePKCanvasAppearance(_ canvas: PKCanvasView) {
        canvas.overrideUserInterfaceStyle = .light
    }

    /// 构造可切换三档笔锋 / 荧光笔工具实例（默认 .fountainPen 兼容既有单测）
    public static func makeInkingTool(
        slot: PenSlot,
        boldColorHex: String = CanvasConstants.boldPaletteHex[0],
        palette: ThemePalette,
        nibStyle: PenNibStyle = .fountainPen
    ) -> PKInkingTool {
        switch slot {
        case .fine:
            return PKInkingTool(nibStyle.pkInkType, color: palette.finePenUI, width: 2.2)
        case .bold:
            return PKInkingTool(nibStyle.pkInkType, color: palette.boldColorUI(canonicalHex: boldColorHex), width: 4.2)
        case .highlighter:
            return PKInkingTool(.marker, color: UIColor(hex: "#FACC15").withAlphaComponent(palette.highlighterAlpha), width: 14.0)
        }
    }

    /// 构造按笔锋档位映射起收笔与压感的 PKStroke
    public static func buildPKStroke(
        from rec: ActiveStrokeRecord,
        style: StrokeStyleMeta,
        palette: ThemePalette,
        nibStyle: PenNibStyle = .fountainPen
    ) -> PKStroke? {
        Coordinator.buildPKStroke(from: rec, style: style, palette: palette, nibStyle: nibStyle)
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
    public final class Coordinator: NSObject, UIScrollViewDelegate, PKCanvasViewDelegate, UIPencilInteractionDelegate {
        var parent: InfiniteExamCanvasView
        weak var scrollView: UIScrollView?
        weak var containerView: UIView?
        weak var pdfHostView: UIView?
        weak var pkCanvasView: PKCanvasView?
        weak var aiOverlayContainer: PassThroughOverlayView?
        weak var pinOverlayView: PinSelectionOverlayView?

        var lastFitTrigger: Int = 0
        var lastZoomAdjustTrigger: Int = 0
        var lastFocusTrigger: Int = 0
        var lastTargetStageWidth: CGFloat = 0
        var currentTheme: AppAppearanceTheme = .light

        private struct ToolConfigSignature: Equatable {
            let tool: WorkspaceTool
            let boldColorHex: String
            let pencilOnly: Bool
            let locked: Bool
            let theme: AppAppearanceTheme
            let nibStyle: PenNibStyle
        }

        private struct VisibleTileSignature: Equatable {
            let paperHash: String?
            let sliceCount: Int
            let theme: AppAppearanceTheme
            let zoomTier: Int
            let offXQ: Int
            let offYQ: Int
            let widthQ: Int
            let heightQ: Int
        }

        private var loadedPaperHash: String?
        private var loadedSeamless: Bool?
        private var loadedSliceCount: Int = 0
        private var loadedSessionId: String?
        private var seamlessBackdropView: UIView?
        private var pageViews: [Int: UIImageView] = [:]
        private let pageCache = NSCache<NSString, UIImage>()
        private var lastRenderedTier: Int = 1
        var lastOverlaySignature: String = ""
        private var lastToolConfigSignature: ToolConfigSignature?
        private var lastVisibleTileSignature: VisibleTileSignature?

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
            self.pageCache.countLimit = 18
        }

        func applyThemeIfNeeded(_ theme: AppAppearanceTheme, store: SessionStore) {
            guard theme != currentTheme else { return }
            currentTheme = theme
            let palette = AppTheme.palette(for: theme)
            scrollView?.backgroundColor = UIColor(patternImage: InfiniteExamCanvasView.makeGridTileImage(theme: theme))
            pinOverlayView?.updateAccentColor(parent.activeTool == .aiAnnotate ? UIColor(hex: "#2563EB") : palette.activeBgUI)
            pageCache.removeAllObjects()
            seamlessBackdropView?.backgroundColor = palette.paperCardBgUI
            seamlessBackdropView?.layer.borderColor = palette.borderUI.cgColor
            seamlessBackdropView?.layer.shadowOpacity = theme == .dark ? 0.28 : 0.04
            let isSeamless = store.loadedPDF?.isSeamless ?? false
            for iv in pageViews.values {
                iv.backgroundColor = isSeamless ? .clear : palette.paperCardBgUI
                if !isSeamless {
                    iv.layer.borderColor = palette.borderUI.cgColor
                    iv.layer.shadowOpacity = theme == .dark ? 0.28 : 0.04
                }
                iv.image = nil
            }
            lastOverlaySignature = ""
            updateVisiblePDFTiles(store: store, force: true)
            syncStrokesFromStore(store, forceRebuild: true)
        }

        func rebuildPaperCardsIfNeeded(store: SessionStore) {
            let currentHash = store.loadedPDF?.paperHash
            let currentSeamless = store.loadedPDF?.isSeamless
            let currentCount = store.loadedPDF?.slices.count ?? 0
            guard currentHash != loadedPaperHash || currentSeamless != loadedSeamless || currentCount != loadedSliceCount else {
                return
            }
            loadedPaperHash = currentHash
            loadedSeamless = currentSeamless
            loadedSliceCount = currentCount
            pageCache.removeAllObjects()

            guard let scrollView, let containerView, let pdfHostView, let pkCanvasView else { return }
            seamlessBackdropView?.removeFromSuperview()
            seamlessBackdropView = nil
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
                aiOverlayContainer?.frame = containerView.bounds
                scrollView.contentSize = newSize
                scrollView.zoomScale = prevZoom
            }

            let palette = AppTheme.palette(for: currentTheme)
            if let slices = store.loadedPDF?.slices, !slices.isEmpty {
                let isSeamless = store.loadedPDF?.isSeamless ?? true
                if isSeamless {
                    var unionRect = CGRect.null
                    for slice in slices {
                        unionRect = unionRect.union(slice.canvasCGRect)
                    }
                    let backdrop = UIView(frame: unionRect)
                    backdrop.backgroundColor = palette.paperCardBgUI
                    backdrop.layer.borderColor = palette.borderUI.cgColor
                    backdrop.layer.borderWidth = 1.0
                    backdrop.layer.shadowColor = UIColor.black.cgColor
                    backdrop.layer.shadowOpacity = currentTheme == .dark ? 0.28 : 0.04
                    backdrop.layer.shadowRadius = 6
                    backdrop.layer.shadowOffset = CGSize(width: 0, height: 2)
                    pdfHostView.insertSubview(backdrop, at: 0)
                    seamlessBackdropView = backdrop
                }

                for slice in slices {
                    let iv = UIImageView(frame: slice.canvasCGRect)
                    iv.backgroundColor = isSeamless ? .clear : palette.paperCardBgUI
                    iv.contentMode = .scaleToFill
                    if isSeamless {
                        iv.layer.borderWidth = 0
                        iv.layer.shadowOpacity = 0
                    } else {
                        iv.layer.borderColor = palette.borderUI.cgColor
                        iv.layer.borderWidth = 1.0
                        iv.layer.shadowColor = UIColor.black.cgColor
                        iv.layer.shadowOpacity = currentTheme == .dark ? 0.28 : 0.04
                        iv.layer.shadowRadius = 6
                        iv.layer.shadowOffset = CGSize(width: 0, height: 2)
                    }
                    pdfHostView.addSubview(iv)
                    pageViews[slice.block.pageIndex] = iv
                }
            }

            lastOverlaySignature = ""
            updateVisiblePDFTiles(store: store, force: true)
            DispatchQueue.main.async { [weak self] in
                self?.fitPaper(animated: false, store: store)
            }
        }

        func updateVisiblePDFTiles(store: SessionStore, force: Bool = false) {
            guard let scrollView, let paper = store.loadedPDF else { return }
            let zoom = max(0.35, Double(scrollView.zoomScale))
            let tier = InfiniteExamCanvasView.zoomTier(for: zoom)
            let tileSig = VisibleTileSignature(
                paperHash: paper.paperHash,
                sliceCount: paper.slices.count,
                theme: currentTheme,
                zoomTier: tier,
                offXQ: Int((scrollView.contentOffset.x / 16.0).rounded()),
                offYQ: Int((scrollView.contentOffset.y / 16.0).rounded()),
                widthQ: Int(scrollView.bounds.width.rounded()),
                heightQ: Int(scrollView.bounds.height.rounded())
            )
            if !force, tileSig == lastVisibleTileSignature {
                return
            }
            lastVisibleTileSignature = tileSig
            lastRenderedTier = tier

            let visCanvas = CGRect(
                x: scrollView.contentOffset.x / CGFloat(zoom),
                y: scrollView.contentOffset.y / CGFloat(zoom),
                width: max(400, scrollView.bounds.width) / CGFloat(zoom),
                height: max(400, scrollView.bounds.height) / CGFloat(zoom)
            ).insetBy(dx: -300, dy: -700)

            let renderScale = InfiniteExamCanvasView.renderScale(forZoomTier: tier, screenScale: Double(UIScreen.main.scale))
            for slice in paper.slices {
                let pageIndex = slice.block.pageIndex
                guard let iv = pageViews[pageIndex] else { continue }
                if slice.canvasCGRect.intersects(visCanvas) {
                    let cacheKey = InfiniteExamCanvasView.pageCacheKey(pageIndex: pageIndex, zoomScale: zoom) as NSString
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
            theme: AppAppearanceTheme,
            nibStyle: PenNibStyle
        ) {
            let sig = ToolConfigSignature(
                tool: tool,
                boldColorHex: boldColorHex,
                pencilOnly: pencilOnly,
                locked: locked,
                theme: theme,
                nibStyle: nibStyle
            )
            guard sig != lastToolConfigSignature else { return }
            guard let scrollView, let pkCanvasView, let pinOverlayView else { return }
            lastToolConfigSignature = sig

            let palette = AppTheme.palette(for: theme)

            let isPin = (tool == .pinFloat || tool == .aiAnnotate)
            pinOverlayView.isHidden = !isPin
            pinOverlayView.isUserInteractionEnabled = isPin
            if isPin {
                syncPinOverlayFrame(scrollView)
                scrollView.bringSubviewToFront(pinOverlayView)
            }
            pinOverlayView.updateAccentColor(tool == .aiAnnotate ? UIColor(hex: "#2563EB") : palette.activeBgUI)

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
                pkCanvasView.tool = InfiniteExamCanvasView.makeInkingTool(slot: .fine, boldColorHex: boldColorHex, palette: palette, nibStyle: nibStyle)
            case .bold:
                pkCanvasView.tool = InfiniteExamCanvasView.makeInkingTool(slot: .bold, boldColorHex: boldColorHex, palette: palette, nibStyle: nibStyle)
            case .highlighter:
                pkCanvasView.tool = InfiniteExamCanvasView.makeInkingTool(slot: .highlighter, boldColorHex: boldColorHex, palette: palette, nibStyle: nibStyle)
            case .eraser:
                pkCanvasView.tool = PKEraserTool(.vector)
            case .hand, .pinFloat, .aiAnnotate:
                break
            }
        }

        func needsStrokeRebuild(for store: SessionStore) -> Bool {
            if loadedSessionId != store.sessionId {
                return true
            }
            if let pkCanvasView, pkCanvasView.drawing.strokes.count != store.state.activeStrokes.count {
                return true
            }
            return false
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
                if let pkStroke = Self.buildPKStroke(from: rec, style: style, palette: palette, nibStyle: parent.nibStyle) {
                    rebuilt.append(pkStroke)
                    nextTracked.append(Self.makeTracked(strokeId: rec.strokeId, stroke: pkStroke))
                }
            }
            trackedStrokes = nextTracked
            pkCanvasView.drawing = PKDrawing(strokes: rebuilt)
        }

        // MARK: - UIScrollViewDelegate
        public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            syncViewportState(scrollView, emitEvent: false)
            updateVisiblePDFTiles(store: parent.store)
            syncPinOverlayFrame(scrollView)
        }

        public func scrollViewDidZoom(_ scrollView: UIScrollView) {
            syncViewportState(scrollView, emitEvent: false)
            updateVisiblePDFTiles(store: parent.store)
            syncPinOverlayFrame(scrollView)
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
            let nextTier = InfiniteExamCanvasView.zoomTier(for: Double(scrollView.zoomScale))
            if nextTier != lastRenderedTier {
                updateVisiblePDFTiles(store: parent.store, force: true)
            }
        }

        // MARK: - UIPencilInteractionDelegate
        public nonisolated func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            Task { @MainActor [weak self] in
                self?.parent.onTogglePencilEraser?()
            }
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

        func syncViewportState(_ scrollView: UIScrollView, emitEvent: Bool) {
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
    }
}
