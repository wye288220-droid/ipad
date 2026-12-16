import SwiftUI
import UIKit
import PencilKit
import PDFKit

extension InfiniteExamCanvasView.Coordinator {
    func syncPinOverlayFrame(_ scrollView: UIScrollView) {
        guard let pinOverlayView, !pinOverlayView.isHidden else { return }
        let targetFrame = CGRect(origin: scrollView.contentOffset, size: scrollView.bounds.size)
        if pinOverlayView.frame != targetFrame {
            pinOverlayView.frame = targetFrame
        }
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
        let anchorFocusY = min(rect.midY, rect.minY + 120.0)
        let targetY = max(0, Double(anchorFocusY) * Double(zoom) - effH * 0.28)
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
