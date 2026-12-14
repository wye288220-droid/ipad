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
        onStatusMessage: @escaping (String) -> Void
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
        container.addSubview(pkCanvas)

        let aiOverlay = PassThroughOverlayView(frame: container.bounds)
        aiOverlay.backgroundColor = .clear
        container.addSubview(aiOverlay)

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
        coord.syncStrokesFromStore(store)
        coord.updateVisiblePDFTiles(store: store, force: false)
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
    public final class Coordinator: NSObject, UIScrollViewDelegate, PKCanvasViewDelegate {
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
            let zoomQ: Int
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
        private let pageCache = NSCache<NSNumber, UIImage>()
        private var lastOverlaySignature: String = ""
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
            self.pageCache.countLimit = 8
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
            let tileSig = VisibleTileSignature(
                paperHash: paper.paperHash,
                sliceCount: paper.slices.count,
                theme: currentTheme,
                zoomQ: Int((scrollView.zoomScale * 100.0).rounded()),
                offXQ: Int((scrollView.contentOffset.x / 16.0).rounded()),
                offYQ: Int((scrollView.contentOffset.y / 16.0).rounded()),
                widthQ: Int(scrollView.bounds.width.rounded()),
                heightQ: Int(scrollView.bounds.height.rounded())
            )
            if !force, tileSig == lastVisibleTileSignature {
                return
            }
            lastVisibleTileSignature = tileSig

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

        func fitPaper(animated: Bool, store: SessionStore, overrideWidth: CGFloat? = nil) {
            guard let scrollView else { return }
            let effW = Double(overrideWidth ?? (parent.targetStageWidth > 50 ? parent.targetStageWidth : scrollView.bounds.width))
            guard effW > 50 else { return }
            lastTargetStageWidth = CGFloat(effW)
            let bounds = CanvasCoords.getPaperBounds(layoutMap: store.layoutMap)
            let fitScale = CanvasCoords.clampZoom((effW - 44.0) / bounds.width)
            let clampedScale = min(1.35, max(CanvasConstants.minZoom, fitScale))
            scrollView.setZoomScale(CGFloat(clampedScale), animated: animated)

            let offsetX = bounds.minX * clampedScale - max(22.0, (effW - bounds.width * clampedScale) / 2.0)
            let maxOffX = max(0.0, Double(scrollView.contentSize.width) - effW)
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
                parent.onStatusMessage("框选区域太小，请重新拖拽框选目标区域")
                return
            }
            if parent.activeTool == .aiAnnotate {
                parent.onSelectAIAnnotateRect(canvasRect)
            } else {
                parent.onSelectFloatRect(canvasRect)
            }
        }

        func scrollToCanvasRect(_ rect: CGRect, animated: Bool, store: SessionStore) {
            guard let scrollView else { return }
            let effW = parent.targetStageWidth > 50 ? Double(parent.targetStageWidth) : Double(scrollView.bounds.width)
            let effH = Double(max(200, scrollView.bounds.height))
            guard effW > 40 else { return }
            let bounds = CanvasCoords.getPaperBounds(layoutMap: store.layoutMap)
            var zoom = max(0.35, scrollView.zoomScale)
            let fitZoom = CGFloat(CanvasCoords.clampZoom((effW - 32.0) / bounds.width))
            if bounds.width * Double(zoom) > effW - 16.0 {
                zoom = fitZoom
            }
            let contentW = max(Double(containerView?.bounds.width ?? 2400.0) * Double(zoom), Double(scrollView.contentSize.width))
            let contentH = max(Double(containerView?.bounds.height ?? 3200.0) * Double(zoom), Double(scrollView.contentSize.height))
            let targetX = max(0, bounds.minX * Double(zoom) - max(16.0, (effW - bounds.width * Double(zoom)) / 2.0))
            let targetY = max(0, Double(rect.midY) * Double(zoom) - effH * 0.44)
            let maxX = max(0, contentW - effW)
            let maxY = max(0, contentH - effH)
            let finalOffset = CGPoint(x: min(maxX, targetX), y: min(maxY, targetY))

            let apply = {
                if abs(scrollView.zoomScale - zoom) > 0.002 {
                    scrollView.zoomScale = zoom
                }
                scrollView.contentOffset = finalOffset
            }
            if animated {
                UIView.animate(withDuration: 0.28, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: apply) { _ in
                    self.updateVisiblePDFTiles(store: store, force: true)
                    self.syncViewportState(scrollView, emitEvent: false)
                }
            } else {
                apply()
                updateVisiblePDFTiles(store: store, force: true)
                syncViewportState(scrollView, emitEvent: false)
            }
        }

        func updateAIOverlayIfNeeded(
            store: SessionStore,
            pins: [CanvasAnnotationPinItem],
            pauses: [CanvasPauseCapsuleItem],
            showOverlay: Bool,
            theme: AppAppearanceTheme
        ) {
            guard let container = aiOverlayContainer else { return }
            let sig = "\(pins.map { "\($0.id):\($0.badgeDetail):\($0.isSelected)" }.joined(separator: "|"))#\(pauses.count)#\(showOverlay)#\(store.events.count)#\(theme.rawValue)"
            guard sig != lastOverlaySignature else { return }
            lastOverlaySignature = sig

            container.subviews.forEach { $0.removeFromSuperview() }
            container.layer.sublayers?.forEach { $0.removeFromSuperlayer() }

            let paperBounds = CanvasCoords.getPaperBounds(layoutMap: store.layoutMap)
            let palette = AppTheme.palette(for: theme)

            if showOverlay {
                let summary = ExamAnalyticsEngine.analyze(
                    sessionId: store.sessionId,
                    paperTitle: store.paperTitle,
                    mode: store.mode,
                    events: store.events,
                    layoutMap: store.layoutMap,
                    strokeStyles: store.strokeStyles,
                    questionIds: store.questionIds
                )
                let active = summary.strokesInScope.filter { !$0.isErased && !$0.isUndone }.sorted { $0.startTs < $1.startTs }
                let minTs = active.first?.startTs ?? 0
                let maxTs = active.last?.startTs ?? minTs
                let span = max(1, maxTs - minTs)
                for st in active where st.samples.count >= 2 {
                    let t = maxTs > minTs ? Double(st.startTs - minTs) / Double(span) : 0.0
                    let layer = CAShapeLayer()
                    let path = UIBezierPath()
                    path.move(to: CGPoint(x: st.samples[0].x, y: st.samples[0].y))
                    for i in 1..<st.samples.count {
                        path.addLine(to: CGPoint(x: st.samples[i].x, y: st.samples[i].y))
                    }
                    layer.path = path.cgPath
                    layer.strokeColor = StrokeOverlayRenderer.timeGradientColor(t: t).withAlphaComponent(0.75).cgColor
                    layer.fillColor = UIColor.clear.cgColor
                    layer.lineWidth = 3.0
                    layer.lineCap = .round
                    container.layer.addSublayer(layer)
                }

                for hs in summary.eraseHotspots {
                    let r = hs.cgRect.insetBy(dx: -4, dy: -4)
                    let box = CAShapeLayer()
                    box.path = UIBezierPath(roundedRect: r, cornerRadius: 4).cgPath
                    box.strokeColor = UIColor(hex: "#DC2626").withAlphaComponent(0.85).cgColor
                    box.fillColor = UIColor(hex: "#DC2626").withAlphaComponent(0.08).cgColor
                    box.lineWidth = 1.6
                    box.lineDashPattern = [5, 3]
                    container.layer.addSublayer(box)
                }

                for pause in pauses {
                    let pill = UILabel()
                    pill.text = pause.text
                    pill.font = UIFont.systemFont(ofSize: 10.5, weight: .semibold)
                    pill.textColor = UIColor(hex: "#B45309")
                    pill.backgroundColor = UIColor(hex: "#FEF3C7").withAlphaComponent(0.95)
                    pill.layer.cornerRadius = 10
                    pill.layer.masksToBounds = true
                    pill.layer.borderColor = UIColor(hex: "#F59E0B").cgColor
                    pill.layer.borderWidth = 1.0
                    pill.textAlignment = .center
                    pill.frame = CGRect(x: min(paperBounds.maxX - 96, pause.canvasPoint.x + 8), y: max(42, pause.canvasPoint.y - 12), width: 88, height: 20)
                    container.addSubview(pill)
                }
            }

            // 原位题目批注胶囊标：钉在纸面右侧边沿，不遮挡题干文字，点击即展开/切换右侧对话抽屉
            for pin in pins {
                if pin.isSelected || showOverlay {
                    let frameLayer = CAShapeLayer()
                    frameLayer.path = UIBezierPath(roundedRect: pin.canvasRect, cornerRadius: 6).cgPath
                    frameLayer.strokeColor = (pin.isSelected ? UIColor(hex: "#2563EB") : palette.borderUI).withAlphaComponent(0.65).cgColor
                    frameLayer.fillColor = (pin.isSelected ? UIColor(hex: "#2563EB").withAlphaComponent(0.05) : UIColor.clear).cgColor
                    frameLayer.lineWidth = pin.isSelected ? 1.8 : 1.0
                    frameLayer.lineDashPattern = [6, 4]
                    container.layer.addSublayer(frameLayer)
                }

                let btn = UIButton(type: .system)
                let title = pin.badgeDetail.isEmpty ? pin.label : "\(pin.label) · \(pin.badgeDetail)"
                btn.setTitle(title, for: .normal)
                btn.accessibilityLabel = pin.label
                btn.accessibilityIdentifier = "ai_pin_\(pin.id)"
                btn.titleLabel?.font = UIFont.systemFont(ofSize: 11, weight: .semibold)
                btn.titleLabel?.lineBreakMode = .byTruncatingTail
                btn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
                btn.setTitleColor(pin.isSelected ? UIColor.white : palette.textPrimaryUI, for: .normal)
                btn.backgroundColor = pin.isSelected ? UIColor(hex: "#2563EB") : palette.surfaceUI.withAlphaComponent(0.95)
                btn.layer.cornerRadius = 13
                btn.layer.borderWidth = 1.2
                btn.layer.borderColor = (pin.isSelected ? UIColor(hex: "#2563EB") : UIColor(hex: "#2563EB").withAlphaComponent(0.55)).cgColor
                btn.layer.shadowColor = UIColor.black.cgColor
                btn.layer.shadowOpacity = 0.12
                btn.layer.shadowRadius = 4
                btn.layer.shadowOffset = CGSize(width: 0, height: 1.5)

                btn.sizeToFit()
                let btnW = min(168, max(96, btn.bounds.width + 2))
                let pinX = max(paperBounds.minX + 12, paperBounds.maxX - btnW - 8)
                let pinY = max(44, pin.canvasRect.minY + 2)
                btn.frame = CGRect(x: pinX, y: pinY, width: btnW, height: 26)
                let pinId = pin.id
                btn.addAction(UIAction { [weak self] _ in
                    self?.parent.onTapAnnotationPin(pinId)
                }, for: .touchUpInside)
                container.addSubview(btn)
            }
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

        public static func buildPKStroke(
            from rec: ActiveStrokeRecord,
            style: StrokeStyleMeta,
            palette: ThemePalette,
            nibStyle: PenNibStyle = .fountainPen
        ) -> PKStroke? {
            guard !rec.samples.isEmpty else { return nil }
            let isHighlighter = (style.slot == "highlighter")
            let inkType: PKInk.InkType = isHighlighter ? .marker : nibStyle.pkInkType
            let color = palette.displayUIColor(for: style)
            let ink = PKInk(inkType, color: color)
            let startSec = TimeInterval(rec.startTs) / 1000.0
            let creationDate = Date(timeIntervalSince1970: startSec)
            let baseWidth = CGFloat(max(1.0, style.width))

            var points: [PKStrokePoint] = []
            let count = rec.samples.count
            points.reserveCapacity(count)
            for (idx, s) in rec.samples.enumerated() {
                let offset = max(0, TimeInterval(s.ts - rec.startTs) / 1000.0)
                let pointWidth: CGFloat
                if isHighlighter || count <= 1 || nibStyle == .monoline {
                    pointWidth = baseWidth
                } else if nibStyle == .pen {
                    let startScale: CGFloat = idx == 0 ? 0.85 : 1.0
                    let endScale: CGFloat = (idx == count - 1) ? 0.85 : 1.0
                    let taper = min(startScale, endScale)
                    let forceScale: CGFloat = {
                        if let rawF = s.f, rawF.isFinite, rawF > 0 {
                            return min(1.05, max(0.92, 0.94 + CGFloat(rawF) * 0.08))
                        }
                        return 1.0
                    }()
                    pointWidth = max(0.8, min(baseWidth * 1.08, baseWidth * taper * forceScale))
                } else {
                    let startScale = idx < 3 ? (0.58 + CGFloat(idx) * 0.14) : 1.0
                    let distFromEnd = count - 1 - idx
                    let endScale = distFromEnd < 3 ? (0.50 + CGFloat(distFromEnd) * 0.17) : 1.0
                    let taper = min(startScale, endScale)
                    let forceScale: CGFloat
                    if let rawF = s.f, rawF.isFinite, rawF > 0 {
                        forceScale = min(1.36, max(0.68, 0.78 + CGFloat(rawF) * 0.42))
                    } else {
                        forceScale = 1.0
                    }
                    pointWidth = max(0.8, min(baseWidth * 1.42, baseWidth * taper * forceScale))
                }
                points.append(PKStrokePoint(
                    location: CGPoint(x: s.x, y: s.y),
                    timeOffset: offset,
                    size: CGSize(width: pointWidth, height: pointWidth),
                    opacity: isHighlighter ? CGFloat(palette.highlighterAlpha) : 1.0,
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

/// 仅让可交互批注按钮响应点击，空白与只读标记全部透传给底层 PKCanvasView / UIScrollView
public final class PassThroughOverlayView: UIView {
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for subview in subviews.reversed() where !subview.isHidden && subview.isUserInteractionEnabled {
            let converted = convert(point, to: subview)
            if let hit = subview.hitTest(converted, with: event), hit is UIControl {
                return hit
            }
        }
        return nil
    }
}
