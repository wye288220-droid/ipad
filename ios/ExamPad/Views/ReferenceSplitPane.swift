import SwiftUI
import UIKit
import PDFKit

/// 独立只读第二 PDFKit 高清分屏视口（横屏左置、竖屏顶置，打开/换卷/复位自动适宽无横向截断）
public struct ReferenceSplitPane: View {
    public let loadedPDF: LoadedPDFPaper?
    public let appearanceTheme: AppAppearanceTheme
    public let onClose: () -> Void

    @State private var zoomScale: CGFloat = 1.0
    @State private var resetTrigger: Int = 0

    public init(
        loadedPDF: LoadedPDFPaper?,
        appearanceTheme: AppAppearanceTheme = .light,
        onClose: @escaping () -> Void
    ) {
        self.loadedPDF = loadedPDF
        self.appearanceTheme = appearanceTheme
        self.onClose = onClose
    }

    public var body: some View {
        let palette = AppTheme.palette(for: appearanceTheme)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("实时高清参考 · 只读")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                    .lineLimit(1)
                Spacer()
                HStack(spacing: 4) {
                    toolbarButton("-", palette: palette) {
                        zoomScale = max(0.35, (zoomScale - 0.15).rounded(toPlaces: 2))
                    }
                    toolbarButton("+", palette: palette) {
                        zoomScale = min(4.0, (zoomScale + 0.15).rounded(toPlaces: 2))
                    }
                    toolbarButton("复位", palette: palette) {
                        resetTrigger += 1
                    }
                    toolbarButton("关闭", palette: palette, action: onClose)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(palette.muted)
            .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .bottom)

            if let loadedPDF {
                ReadOnlyPDFScrollView(
                    paper: loadedPDF,
                    appearanceTheme: appearanceTheme,
                    requestedZoom: $zoomScale,
                    resetTrigger: resetTrigger
                )
            } else {
                VStack(spacing: 8) {
                    Text("暂未导入试卷")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.textSecondary)
                    Text("导入 PDF 或加载模拟卷后，即可在此对比资料分析材料")
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.canvasBg)
            }
        }
        .background(palette.canvasBg)
    }

    private func toolbarButton(_ title: String, palette: ThemePalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(palette.surface)
                .cornerRadius(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(palette.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct ReadOnlyPDFScrollView: UIViewRepresentable {
    let paper: LoadedPDFPaper
    let appearanceTheme: AppAppearanceTheme
    @Binding var requestedZoom: CGFloat
    let resetTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let palette = AppTheme.palette(for: appearanceTheme)
        let sv = UIScrollView()
        sv.delegate = context.coordinator
        sv.minimumZoomScale = 0.35
        sv.maximumZoomScale = 4.0
        sv.backgroundColor = palette.canvasBgUI
        sv.contentInsetAdjustmentBehavior = .never

        let container = UIView()
        container.backgroundColor = .clear
        sv.addSubview(container)
        context.coordinator.scrollView = sv
        context.coordinator.containerView = container
        context.coordinator.currentTheme = appearanceTheme

        context.coordinator.rebuild(paper: paper, scrollView: sv)
        return sv
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.parent = self
        let coord = context.coordinator

        if coord.currentTheme != appearanceTheme {
            coord.applyTheme(appearanceTheme, paper: paper, scrollView: scrollView)
        }
        if coord.paperHash != paper.paperHash || coord.paperSeamless != paper.isSeamless {
            coord.rebuild(paper: paper, scrollView: scrollView)
        }
        if scrollView.bounds.width > 40 && abs(scrollView.bounds.width - coord.lastFittedBoundsWidth) > 2.0 {
            DispatchQueue.main.async {
                coord.applyFitWidth(scrollView: scrollView, animated: false)
            }
        }
        if coord.lastResetTrigger != resetTrigger {
            coord.lastResetTrigger = resetTrigger
            coord.applyFitWidth(scrollView: scrollView, animated: true)
        } else if abs(scrollView.zoomScale - requestedZoom) > 0.04, !scrollView.isZooming, coord.lastFittedBoundsWidth > 0 {
            scrollView.setZoomScale(max(scrollView.minimumZoomScale, min(4.0, requestedZoom)), animated: true)
        }
        coord.refreshVisible(paper: paper, scrollView: scrollView)
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ReadOnlyPDFScrollView
        weak var scrollView: UIScrollView?
        weak var containerView: UIView?
        var paperHash: String?
        var paperSeamless: Bool = true
        var currentTheme: AppAppearanceTheme = .light
        var lastResetTrigger: Int = 0
        var lastFittedBoundsWidth: CGFloat = 0
        private var seamlessBackdropView: UIView?
        private var imageViews: [Int: UIImageView] = [:]
        private var localFrames: [Int: CGRect] = [:]
        private let cache = NSCache<NSNumber, UIImage>()

        init(parent: ReadOnlyPDFScrollView) {
            self.parent = parent
            super.init()
            cache.countLimit = 8
        }

        func applyTheme(_ theme: AppAppearanceTheme, paper: LoadedPDFPaper, scrollView: UIScrollView) {
            currentTheme = theme
            let palette = AppTheme.palette(for: theme)
            scrollView.backgroundColor = palette.canvasBgUI
            cache.removeAllObjects()
            seamlessBackdropView?.backgroundColor = palette.paperCardBgUI
            seamlessBackdropView?.layer.borderColor = palette.borderUI.cgColor
            for iv in imageViews.values {
                iv.backgroundColor = palette.paperCardBgUI
                if !paper.isSeamless {
                    iv.layer.borderColor = palette.borderUI.cgColor
                }
                iv.image = nil
            }
            refreshVisible(paper: paper, scrollView: scrollView)
        }

        func rebuild(paper: LoadedPDFPaper, scrollView: UIScrollView) {
            paperHash = paper.paperHash
            paperSeamless = paper.isSeamless
            lastFittedBoundsWidth = 0
            cache.removeAllObjects()
            guard let containerView else { return }
            seamlessBackdropView?.removeFromSuperview()
            seamlessBackdropView = nil
            imageViews.values.forEach { $0.removeFromSuperview() }
            imageViews.removeAll()
            localFrames.removeAll()

            let palette = AppTheme.palette(for: currentTheme)
            let pad: CGFloat = 12
            let width: CGFloat = CGFloat(CanvasConstants.defaultPaperWidth)
            let gap: CGFloat = paper.isSeamless ? 0.0 : 14.0
            var curY: CGFloat = pad
            for slice in paper.slices {
                let h = slice.canvasCGRect.height
                let rect = CGRect(x: pad, y: curY, width: width, height: h)
                let iv = UIImageView(frame: rect)
                iv.backgroundColor = palette.paperCardBgUI
                iv.layer.borderColor = palette.borderUI.cgColor
                iv.layer.borderWidth = paper.isSeamless ? 0.0 : 1.0
                containerView.addSubview(iv)
                imageViews[slice.block.pageIndex] = iv
                localFrames[slice.block.pageIndex] = rect
                curY += h + gap
            }

            if paper.isSeamless, !paper.slices.isEmpty {
                let totalPaperH = max(40.0, curY - pad)
                let sheet = UIView(frame: CGRect(x: pad, y: pad, width: width, height: totalPaperH))
                sheet.backgroundColor = palette.paperCardBgUI
                sheet.layer.borderColor = palette.borderUI.cgColor
                sheet.layer.borderWidth = 1.0
                containerView.insertSubview(sheet, at: 0)
                seamlessBackdropView = sheet
            }

            let totalSize = CGSize(width: width + pad * 2, height: max(400, curY + pad))
            scrollView.zoomScale = 1.0
            containerView.frame = CGRect(origin: .zero, size: totalSize)
            scrollView.contentSize = totalSize
            DispatchQueue.main.async { [weak self, weak scrollView] in
                guard let self, let scrollView else { return }
                self.applyFitWidth(scrollView: scrollView, animated: false)
            }
        }

        func applyFitWidth(scrollView: UIScrollView, animated: Bool) {
            let boundsW = scrollView.bounds.width
            guard boundsW > 40 else { return }
            lastFittedBoundsWidth = boundsW
            let fitWidthScale = max(0.35, min(1.2, (boundsW - 24.0) / CGFloat(CanvasConstants.defaultPaperWidth)))
            scrollView.minimumZoomScale = min(0.35, fitWidthScale)
            scrollView.setZoomScale(fitWidthScale, animated: animated)
            scrollView.setContentOffset(.zero, animated: animated)
            DispatchQueue.main.async { [weak self] in
                self?.parent.requestedZoom = fitWidthScale
            }
            refreshVisible(paper: parent.paper, scrollView: scrollView)
        }

        func refreshVisible(paper: LoadedPDFPaper, scrollView: UIScrollView) {
            let z = max(0.35, scrollView.zoomScale)
            let vis = CGRect(
                x: scrollView.contentOffset.x / z,
                y: scrollView.contentOffset.y / z,
                width: max(300, scrollView.bounds.width) / z,
                height: max(300, scrollView.bounds.height) / z
            ).insetBy(dx: -120, dy: -450)
            let scale = min(3.0, max(1.5, UIScreen.main.scale * min(z, 1.5)))

            for slice in paper.slices {
                let idx = slice.block.pageIndex
                guard let iv = imageViews[idx], let rect = localFrames[idx] else { continue }
                if rect.intersects(vis) {
                    let key = NSNumber(value: idx)
                    if let cached = cache.object(forKey: key) {
                        if iv.image !== cached { iv.image = cached }
                    } else if let img = PDFStripRenderer.renderSlice(document: paper.document, slice: slice, scale: scale, theme: currentTheme) {
                        cache.setObject(img, forKey: key)
                        iv.image = img
                    }
                } else {
                    iv.image = nil
                }
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            refreshVisible(paper: parent.paper, scrollView: scrollView)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let z = scrollView.zoomScale
            DispatchQueue.main.async { [weak self] in
                self?.parent.requestedZoom = z
            }
            refreshVisible(paper: parent.paper, scrollView: scrollView)
        }
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let p = pow(10.0, CGFloat(places))
        return (self * p).rounded() / p
    }
}
