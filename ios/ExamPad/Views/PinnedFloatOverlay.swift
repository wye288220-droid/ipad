import SwiftUI
import UIKit

public struct PinnedFloatCard: Identifiable, Equatable {
    public let id: UUID
    public let canvasRect: CGRect
    public var origin: CGPoint
    public var size: CGSize

    public init(id: UUID = UUID(), canvasRect: CGRect, origin: CGPoint, size: CGSize) {
        self.id = id
        self.canvasRect = canvasRect
        self.origin = origin
        self.size = size
    }
}

/// 高清可拖可缩放参考浮窗（整卡拖动限边界 + 右下角拖拽缩放并触发高分重绘 + 主题自适应 + 关闭按钮）
public struct PinnedFloatOverlay: View {
    @Binding public var card: PinnedFloatCard
    public let paper: LoadedPDFPaper?
    public let stageSize: CGSize
    public let appearanceTheme: AppAppearanceTheme
    public let onClose: () -> Void

    @State private var renderedImage: UIImage?
    @State private var dragStartOrigin: CGPoint?
    @State private var resizeStartSize: CGSize?

    public init(
        card: Binding<PinnedFloatCard>,
        paper: LoadedPDFPaper?,
        stageSize: CGSize,
        appearanceTheme: AppAppearanceTheme = .light,
        onClose: @escaping () -> Void
    ) {
        self._card = card
        self.paper = paper
        self.stageSize = stageSize
        self.appearanceTheme = appearanceTheme
        self.onClose = onClose
    }

    public var body: some View {
        let palette = AppTheme.palette(for: appearanceTheme)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("参考浮窗 · 可拖缩放")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(palette.textSecondary)
                Spacer()
                Button(action: onClose) {
                    Text("关闭")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.surface)
                        .cornerRadius(4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(palette.muted)
            .overlay(Rectangle().frame(height: 1).foregroundColor(palette.border), alignment: .bottom)

            ZStack(alignment: .bottomTrailing) {
                if let img = renderedImage {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(palette.paperCardBg)
                } else {
                    palette.paperCardBg
                        .overlay(
                            Text("正在渲染高清切片...")
                                .font(.system(size: 11))
                                .foregroundColor(palette.textSecondary)
                        )
                }

                // 右下角缩放手柄
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(palette.activeFg)
                    .padding(5)
                    .background(palette.activeBg.opacity(0.9))
                    .clipShape(Circle())
                    .padding(6)
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { val in
                                if resizeStartSize == nil {
                                    resizeStartSize = card.size
                                }
                                let base = resizeStartSize ?? card.size
                                let maxW = max(200, stageSize.width - card.origin.x - 12)
                                let maxH = max(140, stageSize.height - card.origin.y - 12)
                                card.size = CGSize(
                                    width: min(maxW, max(180, base.width + val.translation.width)),
                                    height: min(maxH, max(120, base.height + val.translation.height))
                                )
                            }
                            .onEnded { _ in
                                resizeStartSize = nil
                                renderHighRes()
                            }
                    )
            }
        }
        .frame(width: card.size.width, height: card.size.height)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.outerRadius)
                .stroke(palette.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(appearanceTheme == .dark ? 0.35 : 0.12), radius: 12, x: 0, y: 4)
        .position(
            x: clampedOrigin.x + card.size.width / 2,
            y: clampedOrigin.y + card.size.height / 2
        )
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { val in
                    if dragStartOrigin == nil {
                        dragStartOrigin = card.origin
                    }
                    let base = dragStartOrigin ?? card.origin
                    card.origin = clampOrigin(CGPoint(
                        x: base.x + val.translation.width,
                        y: base.y + val.translation.height
                    ))
                }
                .onEnded { _ in
                    dragStartOrigin = nil
                }
        )
        .onAppear {
            renderHighRes()
        }
        .onChange(of: paper?.paperHash) { _, _ in
            renderHighRes()
        }
        .onChange(of: appearanceTheme) { _, _ in
            renderHighRes()
        }
    }

    private var clampedOrigin: CGPoint {
        clampOrigin(card.origin)
    }

    private func clampOrigin(_ raw: CGPoint) -> CGPoint {
        let maxX = max(8, stageSize.width - card.size.width - 8)
        let maxY = max(8, stageSize.height - card.size.height - 8)
        return CGPoint(
            x: min(maxX, max(8, raw.x)),
            y: min(maxY, max(8, raw.y))
        )
    }

    private func renderHighRes() {
        guard let paper else { return }
        let ratio = max(1.0, card.size.width / max(1.0, card.canvasRect.width))
        let targetScale = min(3.0, max(2.0, UIScreen.main.scale * ratio))
        renderedImage = PDFStripRenderer.renderRegion(
            document: paper.document,
            slices: paper.slices,
            canvasRect: card.canvasRect,
            scale: targetScale,
            theme: appearanceTheme
        )
    }
}
