import SwiftUI
import UIKit
import PDFKit

/// 独立只读第二 PDFKit 高清分屏视口（横屏左置、竖屏顶置，支持自由拖放与 -/+/复位/关闭）
public struct ReferenceSplitPane: View {
    public let loadedPDF: LoadedPDFPaper?
    public let onClose: () -> Void

    @State private var zoomScale: CGFloat = 1.0
    @State private var resetTrigger: Int = 0

    public init(loadedPDF: LoadedPDFPaper?, onClose: @escaping () -> Void) {
        self.loadedPDF = loadedPDF
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("实时高清参考 · 只读")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(AppTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
                HStack(spacing: 4) {
                    toolbarButton("-") {
                        zoomScale = max(0.5, (zoomScale - 0.2).rounded(toPlaces: 2))
                    }
                    toolbarButton("+") {
                        zoomScale = min(4.0, (zoomScale + 0.2).rounded(toPlaces: 2))
                    }
                    toolbarButton("复位") {
                        zoomScale = 1.0
                        resetTrigger += 1
                    }
                    toolbarButton("关闭", action: onClose)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(AppTheme.muted)
            .overlay(Rectangle().frame(height: 1).foregroundColor(AppTheme.border), alignment: .bottom)

            if let loadedPDF {
                ReadOnlyPDFScrollView(
                    paper: loadedPDF,
                    requestedZoom: $zoomScale,
                    resetTrigger: resetTrigger
                )
            } else {
                VStack(spacing: 8) {
                    Text("暂未导入试卷")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(AppTheme.textSecondary)
                    Text("导入 PDF 或加载模拟卷后，即可在此对比资料分析材料")
                        .font(.system(size: 11.5))
                        .foregroundColor(AppTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.canvasBg)
            }
        }
        .background(AppTheme.canvasBg)
    }

    private func toolbarButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(AppTheme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(AppTheme.surface)
                .cornerRadius(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(AppTheme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct ReadOnlyPDFScrollView: UIViewRepresentable {
    let paper: LoadedPDFPaper
    @Binding var requestedZoom: CGFloat
    let resetTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = UIScrollView()
        sv.delegate = context.coordinator
        sv.minimumZoomScale = 0.5
        sv.maximumZoomScale = 4.0
        sv.backgroundColor = AppTheme.canvasBgUI
        sv.contentInsetAdjustmentBehavior = .never

        let container = UIView()
        container.backgroundColor = .clear
        sv.addSubview(container)
        context.coordinator.scrollView = sv
        context.coordinator.containerView = container

        context.coordinator.rebuild(paper: paper, scrollView: sv)
        return sv
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.paperHash != paper.paperHash {
            context.coordinator.rebuild(paper: paper, scrollView: scrollView)
        }
        if abs(scrollView.zoomScale - requestedZoom) > 0.04, !scrollView.isZooming {
            scrollView.setZoomScale(requestedZoom, animated: true)
        }
        if context.coordinator.lastResetTrigger != resetTrigger {
            context.coordinator.lastResetTrigger = resetTrigger
            scrollView.setZoomScale(1.0, animated: true)
            scrollView.setContentOffset(.zero, animated: true)
        }
        context.coordinator.refreshVisible(paper: paper, scrollView: scrollView)
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ReadOnlyPDFScrollView
        weak var scrollView: UIScrollView?
        weak var containerView: UIView?
        var paperHash: String?
        var lastResetTrigger: Int = 0
        private var imageViews: [Int: UIImageView] = [:]
        private var localFrames: [Int: CGRect] = [:]
        private let cache = NSCache<NSNumber, UIImage>()

        init(parent: ReadOnlyPDFScrollView) {
            self.parent = parent
            super.init()
            cache.countLimit = 8
        }

        func rebuild(paper: LoadedPDFPaper, scrollView: UIScrollView) {
            paperHash = paper.paperHash
            cache.removeAllObjects()
            guard let containerView else { return }
            imageViews.values.forEach { $0.removeFromSuperview() }
            imageViews.removeAll()
            localFrames.removeAll()

            let pad: CGFloat = 12
            let width: CGFloat = CGFloat(CanvasConstants.defaultPaperWidth)
            var curY: CGFloat = pad
            for slice in paper.slices {
                let h = slice.canvasCGRect.height
                let rect = CGRect(x: pad, y: curY, width: width, height: h)
                let iv = UIImageView(frame: rect)
                iv.backgroundColor = .white
                iv.layer.borderColor = AppTheme.borderUI.cgColor
                iv.layer.borderWidth = 1
                containerView.addSubview(iv)
                imageViews[slice.block.pageIndex] = iv
                localFrames[slice.block.pageIndex] = rect
                curY += h + 14
            }

            let totalSize = CGSize(width: width + pad * 2, height: max(400, curY + pad))
            scrollView.zoomScale = 1.0
            containerView.frame = CGRect(origin: .zero, size: totalSize)
            scrollView.contentSize = totalSize
            refreshVisible(paper: paper, scrollView: scrollView)
        }

        func refreshVisible(paper: LoadedPDFPaper, scrollView: UIScrollView) {
            let z = max(0.5, scrollView.zoomScale)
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
                    } else if let img = PDFStripRenderer.renderSlice(document: paper.document, slice: slice, scale: scale) {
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
