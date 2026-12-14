import SwiftUI
import UIKit
import PencilKit

/// shadcn/ui New York / Zinc 视觉体系与三档界面比例预设
public enum UIScalePreset: String, CaseIterable, Codable, Identifiable {
    case xs
    case sm
    case md

    public var id: String { rawValue }

    public var factor: CGFloat {
        switch self {
        case .xs: return 0.72
        case .sm: return 0.86
        case .md: return 1.00
        }
    }

    public var label: String {
        switch self {
        case .xs: return "极小"
        case .sm: return "紧凑"
        case .md: return "标准"
        }
    }

    private static let storageKey = "exam_pad_ui_scale_v1"

    public static func loadSaved() -> UIScalePreset {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let preset = UIScalePreset(rawValue: raw) else {
            return .sm
        }
        return preset
    }

    public func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
    }
}

/// 护眼三主题：白天（默认）、米黄（暖纸）、黑夜（PDF 柔和黑白互换）
public enum AppAppearanceTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case light
    case cream
    case dark

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .light: return "白天"
        case .cream: return "米黄"
        case .dark: return "黑夜"
        }
    }

    private static let storageKey = "exam_pad_appearance_theme_v1"

    public static func loadSaved(defaults: UserDefaults = .standard) -> AppAppearanceTheme {
        guard let raw = defaults.string(forKey: storageKey),
              let theme = AppAppearanceTheme(rawValue: raw) else {
            return .light
        }
        return theme
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// 跨场次持久化设置：是否启用「仅 Apple Pencil 写（手指单指直拖画布）」
public enum PencilOnlySettings {
    public static let storageKey = "exam_pad_pencil_only_v1"

    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: storageKey) == nil {
            return true
        }
        return defaults.bool(forKey: storageKey)
    }

    public static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: storageKey)
    }
}

/// 三档笔锋手感：无笔锋（等宽中性笔）/ 轻笔锋（简洁走珠笔）/ 钢笔锋（压感钢笔）
public enum PenNibStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case monoline
    case pen
    case fountainPen

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .monoline: return "无笔锋"
        case .pen: return "轻笔锋"
        case .fountainPen: return "钢笔锋"
        }
    }

    public var shortSubtitle: String {
        switch self {
        case .monoline: return "等宽中性笔 · 写数字最利落"
        case .pen: return "简洁轻笔锋 · 顺滑不夸张"
        case .fountainPen: return "压感钢笔锋 · 提按有粗细"
        }
    }

    public var pkInkType: PKInkingTool.InkType {
        switch self {
        case .monoline: return .monoline
        case .pen: return .pen
        case .fountainPen: return .fountainPen
        }
    }

    public static let storageKey = "exam_pad_pen_nib_style_v1"

    public static func loadSaved(defaults: UserDefaults = .standard) -> PenNibStyle {
        guard let raw = defaults.string(forKey: storageKey),
              let style = PenNibStyle(rawValue: raw) else {
            return .pen
        }
        return style
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// 主题可观察状态容器，确保 App 顶层状态栏配色与所有工作区组件同步刷新
@MainActor
public final class ThemeSettings: ObservableObject {
    @Published public var theme: AppAppearanceTheme {
        didSet {
            theme.save()
        }
    }

    public init(theme: AppAppearanceTheme = AppAppearanceTheme.loadSaved()) {
        self.theme = theme
    }

    public var palette: ThemePalette {
        AppTheme.palette(for: theme)
    }
}

/// 护眼三套精确色板（shadcn/ui New York / Zinc 体系扩展）
public struct ThemePalette: Sendable {
    public let theme: AppAppearanceTheme
    public let canvasBgHex: String
    public let gridDotHex: String
    public let surfaceHex: String
    public let mutedHex: String
    public let borderHex: String
    public let textPrimaryHex: String
    public let textSecondaryHex: String
    public let activeBgHex: String
    public let activeFgHex: String
    public let paperCardBgHex: String
    public let finePenHex: String
    public let boldPaletteHex: [String]
    public let highlighterAlpha: Double

    public var canvasBg: Color { Color(hex: canvasBgHex) }
    public var canvasBgUI: UIColor { UIColor(hex: canvasBgHex) }
    public var gridDotUI: UIColor { UIColor(hex: gridDotHex) }
    public var surface: Color { Color(hex: surfaceHex) }
    public var surfaceUI: UIColor { UIColor(hex: surfaceHex) }
    public var muted: Color { Color(hex: mutedHex) }
    public var border: Color { Color(hex: borderHex) }
    public var borderUI: UIColor { UIColor(hex: borderHex) }
    public var textPrimary: Color { Color(hex: textPrimaryHex) }
    public var textPrimaryUI: UIColor { UIColor(hex: textPrimaryHex) }
    public var textSecondary: Color { Color(hex: textSecondaryHex) }
    public var activeBg: Color { Color(hex: activeBgHex) }
    public var activeBgUI: UIColor { UIColor(hex: activeBgHex) }
    public var activeFg: Color { Color(hex: activeFgHex) }
    public var paperCardBg: Color { Color(hex: paperCardBgHex) }
    public var paperCardBgUI: UIColor { UIColor(hex: paperCardBgHex) }
    public var finePenColor: Color { Color(hex: finePenHex) }
    public var finePenUI: UIColor { UIColor(hex: finePenHex) }

    public func boldColorUI(canonicalHex: String) -> UIColor {
        if let idx = CanvasConstants.boldPaletteHex.firstIndex(where: { $0.caseInsensitiveCompare(canonicalHex) == .orderedSame }),
           idx < boldPaletteHex.count {
            return UIColor(hex: boldPaletteHex[idx])
        }
        return UIColor(hex: canonicalHex)
    }

    public func displayUIColor(for style: StrokeStyleMeta) -> UIColor {
        switch style.slot {
        case "highlighter":
            return UIColor(hex: "#FACC15").withAlphaComponent(highlighterAlpha)
        case "bold":
            return boldColorUI(canonicalHex: style.color)
        default:
            return finePenUI
        }
    }
}

public enum AppTheme {
    // 默认白天色板兼容常量
    public static let canvasBg = Color(hex: "#FAFAFA")
    public static let canvasBgUI = UIColor(hex: "#FAFAFA")
    public static let gridDotUI = UIColor(hex: "#E4E4E7")
    public static let border = Color(hex: "#E4E4E7")
    public static let borderUI = UIColor(hex: "#E4E4E7")
    public static let surface = Color(hex: "#FFFFFF")
    public static let surfaceUI = UIColor(hex: "#FFFFFF")
    public static let muted = Color(hex: "#F4F4F5")
    public static let textPrimary = Color(hex: "#09090B")
    public static let textSecondary = Color(hex: "#71717A")
    public static let zinc900 = Color(hex: "#18181B")
    public static let zinc900UI = UIColor(hex: "#18181B")
    public static let zinc900Foreground = Color(hex: "#FAFAFA")
    public static let destructive = Color(hex: "#EF4444")
    public static let success = Color(hex: "#047857")
    public static let overtimeBg = Color(hex: "#FEF3C7")
    public static let overtimeBorder = Color(hex: "#F59E0B")
    public static let overtimeText = Color(hex: "#B45309")
    public static let lockedBg = Color(hex: "#FEE2E2")
    public static let lockedBorder = Color(hex: "#FCA5A5")

    public static func palette(for theme: AppAppearanceTheme) -> ThemePalette {
        switch theme {
        case .light:
            return ThemePalette(
                theme: .light,
                canvasBgHex: "#FAFAFA",
                gridDotHex: "#E4E4E7",
                surfaceHex: "#FFFFFF",
                mutedHex: "#F4F4F5",
                borderHex: "#E4E4E7",
                textPrimaryHex: "#09090B",
                textSecondaryHex: "#71717A",
                activeBgHex: "#18181B",
                activeFgHex: "#FAFAFA",
                paperCardBgHex: "#FFFFFF",
                finePenHex: "#111827",
                boldPaletteHex: ["#1d4ed8", "#dc2626", "#111827"],
                highlighterAlpha: 0.36
            )
        case .cream:
            return ThemePalette(
                theme: .cream,
                canvasBgHex: "#EFE6D5",
                gridDotHex: "#DDD0B8",
                surfaceHex: "#F7F1E3",
                mutedHex: "#ECE3CE",
                borderHex: "#DFD3BA",
                textPrimaryHex: "#2C261E",
                textSecondaryHex: "#6E6353",
                activeBgHex: "#2C261E",
                activeFgHex: "#FAF5EA",
                paperCardBgHex: "#FBF6E9",
                finePenHex: "#231F1A",
                boldPaletteHex: ["#1d4ed8", "#dc2626", "#231F1A"],
                highlighterAlpha: 0.36
            )
        case .dark:
            return ThemePalette(
                theme: .dark,
                canvasBgHex: "#09090B",
                gridDotHex: "#27272A",
                surfaceHex: "#18181B",
                mutedHex: "#27272A",
                borderHex: "#3F3F46",
                textPrimaryHex: "#FAFAFA",
                textSecondaryHex: "#A1A1AA",
                activeBgHex: "#FAFAFA",
                activeFgHex: "#09090B",
                paperCardBgHex: "#171719",
                finePenHex: "#E4E4E7",
                boldPaletteHex: ["#60A5FA", "#F87171", "#F4F4F5"],
                highlighterAlpha: 0.32
            )
        }
    }

    public static let outerRadius: CGFloat = 10
    public static let innerRadius: CGFloat = 6

    public static func topBarHeight(scale: CGFloat) -> CGFloat {
        40.0 * scale
    }

    public static func bottomBarHeight(scale: CGFloat) -> CGFloat {
        max(54.0, 58.0 * scale)
    }

    public static func topIconSize(scale: CGFloat) -> CGFloat {
        18.0 * scale
    }

    public static func dockIconSize(scale: CGFloat) -> CGFloat {
        21.0 * scale
    }
}

public extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (a, r, g, b) = (255, int >> 16, (int >> 8) & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: Double(a) / 255.0
        )
    }
}

public extension UIColor {
    convenience init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (a, r, g, b) = (255, int >> 16, (int >> 8) & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            red: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: CGFloat(a) / 255.0
        )
    }
}

public enum HugeIconKind: String, CaseIterable, Sendable {
    case importDoc
    case library
    case fitPaper
    case splitPane
    case pinFloat
    case more
    case hand
    case finePen
    case boldPen
    case highlighter
    case eraser
    case undo
}

/// 12 枚 Hugeicons 极简线性矢量图标（24×24 坐标归一化，strokeWidth 1.5，圆角端点）
public struct HugeIconShape: Shape {
    public let kind: HugeIconKind

    public init(kind: HugeIconKind) {
        self.kind = kind
    }

    public func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24.0
        let sy = rect.height / 24.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var p = Path()
        switch kind {
        case .importDoc:
            p.move(to: pt(4, 12))
            p.addLine(to: pt(4, 14.544))
            p.addCurve(to: pt(4.886, 20.511), control1: pt(4, 17.789), control2: pt(4, 19.412))
            p.addCurve(to: pt(5.489, 21.114), control1: pt(5.065, 20.733), control2: pt(5.267, 20.935))
            p.addCurve(to: pt(11.456, 22), control1: pt(6.59, 22), control2: pt(8.211, 22))
            p.addCurve(to: pt(12.837, 21.886), control1: pt(12.161, 22), control2: pt(12.514, 22))
            p.addQuadCurve(to: pt(13.034, 21.804), control: pt(12.937, 21.85))
            p.addCurve(to: pt(14.092, 20.908), control1: pt(13.344, 21.656), control2: pt(13.593, 21.407))
            p.addLine(to: pt(18.828, 16.172))
            p.addCurve(to: pt(19.848, 14.937), control1: pt(19.407, 15.594), control2: pt(19.695, 15.305))
            p.addCurve(to: pt(20, 13.343), control1: pt(20, 14.569), control2: pt(20, 14.161))
            p.addLine(to: pt(20, 10))
            p.addCurve(to: pt(18.828, 3.172), control1: pt(20, 6.229), control2: pt(20, 4.343))
            p.addCurve(to: pt(12, 2), control1: pt(17.656, 2.001), control2: pt(15.771, 2))
            p.move(to: pt(13, 21.5))
            p.addLine(to: pt(13, 21))
            p.addCurve(to: pt(13.879, 15.879), control1: pt(13, 18.172), control2: pt(13, 16.757))
            p.addCurve(to: pt(19, 15), control1: pt(14.757, 15), control2: pt(16.172, 15))
            p.addLine(to: pt(19.5, 15))
            p.move(to: pt(10, 5))
            p.addCurve(to: pt(7, 2), control1: pt(9.41, 4.393), control2: pt(7.84, 2))
            p.addCurve(to: pt(4, 5), control1: pt(6.16, 2), control2: pt(4.59, 4.393))
            p.move(to: pt(7, 3))
            p.addLine(to: pt(7, 10))
        case .library:
            p.move(to: pt(8, 4.981))
            p.addLine(to: pt(6, 4.981))
            p.addCurve(to: pt(2.586, 5.567), control1: pt(4.114, 4.981), control2: pt(3.172, 4.981))
            p.addCurve(to: pt(2, 8.982), control1: pt(2, 6.153), control2: pt(2, 7.096))
            p.addLine(to: pt(2, 15.881))
            p.addCurve(to: pt(2.382, 18.656), control1: pt(2, 17.381), control2: pt(2, 18.131))
            p.addCurve(to: pt(2.825, 19.099), control1: pt(2.505, 18.826), control2: pt(2.655, 18.976))
            p.addCurve(to: pt(5.599, 19.481), control1: pt(3.351, 19.481), control2: pt(4.1, 19.481))
            p.addLine(to: pt(8.951, 19.481))
            p.addCurve(to: pt(12, 21.981), control1: pt(10.433, 19.481), control2: pt(11.709, 20.528))
            p.addLine(to: pt(12, 6.981))
            p.addCurve(to: pt(11.401, 6.227), control1: pt(11.707, 6.591), control2: pt(11.56, 6.395))
            p.addCurve(to: pt(8.963, 5.007), control1: pt(10.756, 5.547), control2: pt(9.893, 5.116))
            p.addCurve(to: pt(8, 4.981), control1: pt(8.733, 4.981), control2: pt(8.488, 4.981))
            p.move(to: pt(12, 6.981))
            p.addLine(to: pt(12, 21.981))
            p.addCurve(to: pt(15.05, 19.481), control1: pt(12.291, 20.527), control2: pt(13.567, 19.481))
            p.addLine(to: pt(18.4, 19.481))
            p.addCurve(to: pt(21.174, 19.099), control1: pt(19.899, 19.481), control2: pt(20.648, 19.481))
            p.addQuadCurve(to: pt(21.618, 18.656), control: pt(21.431, 18.913))
            p.addCurve(to: pt(22, 15.88), control1: pt(22, 18.13), control2: pt(22, 17.38))
            p.addLine(to: pt(22, 7.48))
            p.addCurve(to: pt(21.962, 6.59), control1: pt(22, 7.015), control2: pt(22, 6.783))
            p.addCurve(to: pt(20.39, 5.018), control1: pt(21.804, 5.796), control2: pt(21.184, 5.176))
            p.addCurve(to: pt(19.5, 4.98), control1: pt(20.197, 4.98), control2: pt(19.965, 4.98))
            p.move(to: pt(12, 7.48))
            p.addCurve(to: pt(17.017, 2.207), control1: pt(12, 7.48), control2: pt(12.77, 3.243))
            p.addCurve(to: pt(18.617, 2.21), control1: pt(17.829, 2.009), control2: pt(18.235, 1.91))
            p.addCurve(to: pt(19, 3.98), control1: pt(18.999, 2.51), control2: pt(19, 3))
            p.addLine(to: pt(19, 14.48))
            p.addCurve(to: pt(18.787, 16.056), control1: pt(19, 15.35), control2: pt(19, 15.784))
            p.addCurve(to: pt(17.017, 16.707), control1: pt(18.573, 16.327), control2: pt(18.054, 16.454))
            p.addCurve(to: pt(12, 21.981), control1: pt(12.77, 17.743), control2: pt(12, 21.981))
        case .fitPaper:
            p.move(to: pt(15.5, 21))
            p.addCurve(to: pt(18.161, 20.828), control1: pt(16.896, 21), control2: pt(17.593, 21))
            p.addCurve(to: pt(20.828, 18.161), control1: pt(19.44, 20.44), control2: pt(20.44, 19.44))
            p.addCurve(to: pt(21, 15.5), control1: pt(21, 17.593), control2: pt(21, 16.896))
            p.move(to: pt(21, 8.5))
            p.addCurve(to: pt(20.828, 5.839), control1: pt(21, 7.104), control2: pt(21, 6.407))
            p.addCurve(to: pt(18.161, 3.172), control1: pt(20.44, 4.56), control2: pt(19.44, 3.56))
            p.addCurve(to: pt(15.5, 3), control1: pt(17.593, 3), control2: pt(16.896, 3))
            p.move(to: pt(8.5, 21))
            p.addCurve(to: pt(5.839, 20.828), control1: pt(7.104, 21), control2: pt(6.407, 21))
            p.addCurve(to: pt(3.172, 18.161), control1: pt(4.56, 20.44), control2: pt(3.56, 19.44))
            p.addCurve(to: pt(3, 15.5), control1: pt(3, 17.593), control2: pt(3, 16.896))
            p.move(to: pt(3, 8.5))
            p.addCurve(to: pt(3.172, 5.839), control1: pt(3, 7.104), control2: pt(3, 6.407))
            p.addCurve(to: pt(5.84, 3.172), control1: pt(3.56, 4.56), control2: pt(4.561, 3.559))
            p.addCurve(to: pt(8.5, 3), control1: pt(6.407, 3), control2: pt(7.104, 3))
        case .splitPane:
            p.move(to: pt(20.109, 20.109))
            p.addCurve(to: pt(12, 21.5), control1: pt(18.717, 21.5), control2: pt(16.479, 21.5))
            p.addCurve(to: pt(3.891, 20.109), control1: pt(7.522, 21.5), control2: pt(5.282, 21.5))
            p.addCurve(to: pt(2.5, 12), control1: pt(2.5, 18.718), control2: pt(2.5, 16.479))
            p.addCurve(to: pt(3.891, 3.891), control1: pt(2.5, 7.522), control2: pt(2.5, 5.282))
            p.addCurve(to: pt(12, 2.5), control1: pt(5.282, 2.5), control2: pt(7.521, 2.5))
            p.addCurve(to: pt(20.109, 3.891), control1: pt(16.478, 2.5), control2: pt(18.718, 2.5))
            p.addCurve(to: pt(21.5, 12), control1: pt(21.5, 5.282), control2: pt(21.5, 7.521))
            p.addCurve(to: pt(20.109, 20.109), control1: pt(21.5, 16.478), control2: pt(21.5, 18.718))
            p.move(to: pt(9, 21.5))
            p.addLine(to: pt(9, 2.5))
        case .pinFloat:
            p.move(to: pt(11.5, 20))
            p.addLine(to: pt(10, 20))
            p.addCurve(to: pt(3.172, 18.828), control1: pt(6.229, 20), control2: pt(4.343, 20))
            p.addCurve(to: pt(2, 12), control1: pt(2.001, 17.656), control2: pt(2, 15.771))
            p.addCurve(to: pt(3.172, 5.172), control1: pt(2, 8.229), control2: pt(2, 6.343))
            p.addCurve(to: pt(10, 4), control1: pt(4.344, 4.001), control2: pt(6.229, 4))
            p.addLine(to: pt(14, 4))
            p.addCurve(to: pt(20.828, 5.172), control1: pt(17.771, 4), control2: pt(19.657, 4))
            p.addCurve(to: pt(22, 11.5), control1: pt(21.947, 6.29), control2: pt(21.998, 8.06))
            p.move(to: pt(20.5, 14))
            p.addLine(to: pt(15.5, 14))
            p.addCurve(to: pt(14, 15.5), control1: pt(14.672, 14), control2: pt(14, 14.672))
            p.addLine(to: pt(14, 18.5))
            p.addCurve(to: pt(15.5, 20), control1: pt(14, 19.328), control2: pt(14.672, 20))
            p.addLine(to: pt(20.5, 20))
            p.addCurve(to: pt(22, 18.5), control1: pt(21.328, 20), control2: pt(22, 19.328))
            p.addLine(to: pt(22, 15.5))
            p.addCurve(to: pt(20.5, 14), control1: pt(22, 14.672), control2: pt(21.328, 14))
            p.closeSubpath()
            p.move(to: pt(11, 9.5))
            p.addLine(to: pt(11, 12))
            p.addCurve(to: pt(10, 13), control1: pt(11.047, 12.574), control2: pt(10.603, 13.024))
            p.addLine(to: pt(7.5, 13))
            p.move(to: pt(6, 8))
            p.addLine(to: pt(10, 12))
        case .more:
            p.move(to: pt(6.004, 12.5))
            p.addLine(to: pt(6.004, 12))
            p.move(to: pt(18.004, 12.5))
            p.addLine(to: pt(18.004, 12))
            p.move(to: pt(12.004, 12.5))
            p.addLine(to: pt(12.004, 12))
            p.move(to: pt(7.004, 12.5))
            p.addCurve(to: pt(6.004, 11.5), control1: pt(7.004, 11.948), control2: pt(6.556, 11.5))
            p.addCurve(to: pt(5.004, 12.5), control1: pt(5.452, 11.5), control2: pt(5.004, 11.948))
            p.addCurve(to: pt(6.004, 13.5), control1: pt(5.004, 13.052), control2: pt(5.452, 13.5))
            p.addCurve(to: pt(7.004, 12.5), control1: pt(6.556, 13.5), control2: pt(7.004, 13.052))
            p.move(to: pt(19.004, 12.5))
            p.addCurve(to: pt(18.004, 11.5), control1: pt(19.004, 11.948), control2: pt(18.556, 11.5))
            p.addCurve(to: pt(17.004, 12.5), control1: pt(17.452, 11.5), control2: pt(17.004, 11.948))
            p.addCurve(to: pt(18.004, 13.5), control1: pt(17.004, 13.052), control2: pt(17.452, 13.5))
            p.addCurve(to: pt(19.004, 12.5), control1: pt(18.556, 13.5), control2: pt(19.004, 13.052))
            p.move(to: pt(13.004, 12.5))
            p.addCurve(to: pt(12.004, 11.5), control1: pt(13.004, 11.948), control2: pt(12.556, 11.5))
            p.addCurve(to: pt(11.004, 12.5), control1: pt(11.452, 11.5), control2: pt(11.004, 11.948))
            p.addCurve(to: pt(12.004, 13.5), control1: pt(11.004, 13.052), control2: pt(11.452, 13.5))
            p.addCurve(to: pt(13.004, 12.5), control1: pt(12.556, 13.5), control2: pt(13.004, 13.052))
        case .hand:
            p.move(to: pt(4.875, 13.158))
            p.addLine(to: pt(7.011, 14.989))
            p.addLine(to: pt(7.011, 5.227))
            p.addCurve(to: pt(7.874, 3.675), control1: pt(6.996, 4.591), control2: pt(7.326, 3.997))
            p.addCurve(to: pt(9.651, 3.675), control1: pt(8.423, 3.353), control2: pt(9.102, 3.353))
            p.addCurve(to: pt(10.514, 5.227), control1: pt(10.199, 3.997), control2: pt(10.529, 4.591))
            p.addLine(to: pt(10.514, 10.484))
            p.addLine(to: pt(13.504, 10.962))
            p.addCurve(to: pt(17.08, 11.804), control1: pt(15.435, 11.252), control2: pt(16.4, 11.396))
            p.addCurve(to: pt(19.017, 14.963), control1: pt(18.203, 12.477), control2: pt(19.017, 13.487))
            p.addCurve(to: pt(18.146, 18.533), control1: pt(19.017, 15.991), control2: pt(18.763, 16.68))
            p.addCurve(to: pt(17.239, 20.761), control1: pt(17.754, 19.708), control2: pt(17.558, 20.296))
            p.addCurve(to: pt(15.045, 22.343), control1: pt(16.714, 21.527), control2: pt(15.938, 22.086))
            p.addCurve(to: pt(12.645, 22.499), control1: pt(14.502, 22.499), control2: pt(13.883, 22.499))
            p.addLine(to: pt(11.595, 22.499))
            p.addCurve(to: pt(8.392, 22.197), control1: pt(9.948, 22.499), control2: pt(9.125, 22.499))
            p.addCurve(to: pt(8.007, 22.013), control1: pt(8.26, 22.143), control2: pt(8.132, 22.081))
            p.addCurve(to: pt(5.752, 19.717), control1: pt(7.31, 21.635), control2: pt(6.791, 20.996))
            p.addLine(to: pt(2.391, 15.578))
            p.addCurve(to: pt(2.534, 13.24), control1: pt(1.829, 14.878), control2: pt(1.891, 13.866))
            p.addCurve(to: pt(4.875, 13.158), control1: pt(3.177, 12.614), control2: pt(4.19, 12.578))
            p.move(to: pt(16.92, 2.368))
            p.addLine(to: pt(17.724, 1.611))
            p.addCurve(to: pt(17.997, 1.502), control1: pt(17.798, 1.541), control2: pt(17.895, 1.502))
            p.move(to: pt(19.107, 2.368))
            p.addLine(to: pt(18.269, 1.606))
            p.addCurve(to: pt(17.997, 1.502), control1: pt(18.195, 1.538), control2: pt(18.098, 1.501))
            p.move(to: pt(19.107, 8.612))
            p.addLine(to: pt(18.301, 9.369))
            p.addCurve(to: pt(17.997, 9.476), control1: pt(18.219, 9.446), control2: pt(18.109, 9.485))
            p.move(to: pt(16.919, 8.611))
            p.addLine(to: pt(17.757, 9.373))
            p.addCurve(to: pt(17.997, 9.477), control1: pt(17.823, 9.434), control2: pt(17.908, 9.47))
            p.move(to: pt(17.997, 1.502))
            p.addLine(to: pt(17.997, 9.477))
            p.move(to: pt(21.134, 4.395))
            p.addLine(to: pt(21.891, 5.201))
            p.addCurve(to: pt(22, 5.474), control1: pt(21.961, 5.275), control2: pt(22, 5.372))
            p.move(to: pt(21.134, 6.584))
            p.addLine(to: pt(21.895, 5.746))
            p.addCurve(to: pt(22, 5.474), control1: pt(21.963, 5.672), control2: pt(22, 5.575))
            p.move(to: pt(14.895, 6.584))
            p.addLine(to: pt(14.138, 5.778))
            p.addCurve(to: pt(14.03, 5.474), control1: pt(14.061, 5.696), control2: pt(14.022, 5.586))
            p.move(to: pt(14.895, 4.395))
            p.addLine(to: pt(14.134, 5.234))
            p.addCurve(to: pt(14.03, 5.474), control1: pt(14.073, 5.3), control2: pt(14.037, 5.385))
            p.move(to: pt(22, 5.474))
            p.addLine(to: pt(14.03, 5.474))
        case .finePen:
            p.move(to: pt(3.5, 18.985))
            p.addLine(to: pt(3.5, 20.5))
            p.addLine(to: pt(5.014, 20.5))
            p.addCurve(to: pt(7.405, 20.272), control1: pt(6.241, 20.5), control2: pt(6.854, 20.5))
            p.addCurve(to: pt(9.257, 18.742), control1: pt(7.956, 20.043), control2: pt(8.39, 19.61))
            p.addLine(to: pt(19.121, 8.879))
            p.addCurve(to: pt(20.494, 7.013), control1: pt(20.004, 7.996), control2: pt(20.445, 7.555))
            p.addQuadCurve(to: pt(20.494, 6.744), control: pt(20.506, 6.878))
            p.addCurve(to: pt(19.121, 4.879), control1: pt(20.444, 6.203), control2: pt(20.004, 5.761))
            p.addCurve(to: pt(17.256, 3.506), control1: pt(18.238, 3.996), control2: pt(17.797, 3.555))
            p.addCurve(to: pt(16.986, 3.506), control1: pt(17.166, 3.498), control2: pt(17.076, 3.498))
            p.addCurve(to: pt(15.121, 4.879), control1: pt(16.445, 3.555), control2: pt(16.004, 3.996))
            p.addLine(to: pt(5.257, 14.743))
            p.addCurve(to: pt(3.728, 16.595), control1: pt(4.39, 15.61), control2: pt(3.957, 16.043))
            p.addCurve(to: pt(3.5, 18.985), control1: pt(3.5, 17.145), control2: pt(3.5, 17.759))
            p.move(to: pt(13.5, 6.5))
            p.addLine(to: pt(17.5, 10.5))
        case .boldPen:
            p.move(to: pt(16.425, 4.605))
            p.addLine(to: pt(17.415, 3.615))
            p.addCurve(to: pt(20.385, 3.615), control1: pt(18.235, 2.795), control2: pt(19.565, 2.795))
            p.addCurve(to: pt(20.385, 6.585), control1: pt(21.205, 4.435), control2: pt(21.205, 5.765))
            p.addLine(to: pt(19.395, 7.575))
            p.move(to: pt(16.425, 4.605))
            p.addLine(to: pt(9.765, 11.265))
            p.addCurve(to: pt(8.724, 13.105), control1: pt(9.258, 11.773), control2: pt(8.898, 12.409))
            p.addLine(to: pt(8, 16))
            p.addLine(to: pt(10.896, 15.276))
            p.addCurve(to: pt(12.736, 14.234), control1: pt(11.592, 15.102), control2: pt(12.228, 14.742))
            p.addLine(to: pt(19.395, 7.575))
            p.move(to: pt(16.425, 4.605))
            p.addLine(to: pt(19.395, 7.575))
            p.move(to: pt(19, 13.5))
            p.addCurve(to: pt(18.092, 19.538), control1: pt(19, 16.788), control2: pt(19, 18.431))
            p.addCurve(to: pt(17.538, 20.092), control1: pt(17.926, 19.74), control2: pt(17.74, 19.926))
            p.addCurve(to: pt(11.5, 21), control1: pt(16.43, 21), control2: pt(14.788, 21))
            p.addLine(to: pt(11, 21))
            p.addCurve(to: pt(4.172, 19.828), control1: pt(7.229, 21), control2: pt(5.343, 21))
            p.addCurve(to: pt(3, 13), control1: pt(3.001, 18.656), control2: pt(3, 16.771))
            p.addLine(to: pt(3, 12.5))
            p.addCurve(to: pt(3.908, 6.462), control1: pt(3, 9.213), control2: pt(3, 7.569))
            p.addQuadCurve(to: pt(4.462, 5.908), control: pt(4.158, 6.158))
            p.addCurve(to: pt(10.5, 5), control1: pt(5.57, 5), control2: pt(7.212, 5))
        case .highlighter:
            p.move(to: pt(6.678, 16.207))
            p.addLine(to: pt(8.793, 18.322))
            p.move(to: pt(6.678, 16.207))
            p.addLine(to: pt(2.5, 20.5))
            p.addLine(to: pt(6.5, 20.5))
            p.addLine(to: pt(8.793, 18.322))
            p.move(to: pt(6.678, 16.207))
            p.addCurve(to: pt(6.635, 14.752), control1: pt(6.288, 15.817), control2: pt(6.295, 15.187))
            p.addCurve(to: pt(7.799, 12.138), control1: pt(7.427, 13.738), control2: pt(7.715, 12.822))
            p.addCurve(to: pt(8.609, 10.038), control1: pt(7.892, 11.386), control2: pt(8.074, 10.573))
            p.addLine(to: pt(9.501, 9.148))
            p.move(to: pt(8.793, 18.322))
            p.addCurve(to: pt(10.248, 18.365), control1: pt(9.183, 18.712), control2: pt(9.813, 18.705))
            p.addCurve(to: pt(12.862, 17.201), control1: pt(11.262, 17.573), control2: pt(12.178, 17.285))
            p.addCurve(to: pt(14.962, 16.391), control1: pt(13.614, 17.108), control2: pt(14.427, 16.926))
            p.addLine(to: pt(15.852, 15.499))
            p.move(to: pt(15.852, 15.499))
            p.addLine(to: pt(9.502, 9.149))
            p.move(to: pt(15.852, 15.499))
            p.addCurve(to: pt(17.266, 15.499), control1: pt(16.242, 15.889), control2: pt(16.876, 15.889))
            p.addLine(to: pt(21.5, 11.265))
            p.move(to: pt(9.501, 9.148))
            p.addCurve(to: pt(9.501, 7.734), control1: pt(9.111, 8.758), control2: pt(9.111, 8.124))
            p.addLine(to: pt(13.735, 3.5))
        case .eraser:
            p.move(to: pt(17, 9))
            p.addLine(to: pt(11, 15))
            p.move(to: pt(17, 15))
            p.addLine(to: pt(11, 9))
            p.move(to: pt(10.571, 4))
            p.addLine(to: pt(15.044, 4))
            p.addCurve(to: pt(20.981, 5.025), control1: pt(18.323, 4), control2: pt(19.962, 4))
            p.addCurve(to: pt(22, 11), control1: pt(22, 6.05), control2: pt(22, 7.7))
            p.addLine(to: pt(22, 13))
            p.addCurve(to: pt(20.981, 18.975), control1: pt(22, 16.3), control2: pt(22, 17.95))
            p.addCurve(to: pt(15.043, 20), control1: pt(19.962, 20), control2: pt(18.323, 20))
            p.addLine(to: pt(10.571, 20))
            p.addCurve(to: pt(7.277, 19.63), control1: pt(8.865, 20), control2: pt(8.011, 20))
            p.addCurve(to: pt(5.007, 17.2), control1: pt(6.542, 19.261), control2: pt(6.03, 18.574))
            p.addLine(to: pt(4.261, 16.2))
            p.addCurve(to: pt(2, 12), control1: pt(2.754, 14.178), control2: pt(2, 13.167))
            p.addCurve(to: pt(4.26, 7.8), control1: pt(2, 10.833), control2: pt(2.754, 9.822))
            p.addLine(to: pt(5.006, 6.8))
            p.addCurve(to: pt(7.276, 4.37), control1: pt(6.03, 5.426), control2: pt(6.542, 4.739))
            p.addCurve(to: pt(10.572, 4), control1: pt(8.012, 4), control2: pt(8.866, 4))
        case .undo:
            p.move(to: pt(12, 21))
            p.addCurve(to: pt(20.862, 13.562), control1: pt(16.367, 20.999), control2: pt(20.104, 17.863))
            p.addCurve(to: pt(15.076, 3.543), control1: pt(21.62, 9.261), control2: pt(19.18, 5.036))
            p.addCurve(to: pt(4.204, 7.5), control1: pt(10.972, 2.049), control2: pt(6.388, 3.718))
            p.move(to: pt(3, 3))
            p.addLine(to: pt(3, 4.278))
            p.addCurve(to: pt(3.707, 8.165), control1: pt(3, 6.47), control2: pt(3, 7.566))
            p.addCurve(to: pt(7.657, 8.224), control1: pt(4.415, 8.765), control2: pt(5.496, 8.585))
            p.addLine(to: pt(9, 8))
        }
        return p
    }
}

public struct HugeIconView: View {
    public let kind: HugeIconKind
    public let size: CGFloat
    public var strokeWidth: CGFloat = 1.5

    public init(_ kind: HugeIconKind, size: CGFloat, strokeWidth: CGFloat = 1.5) {
        self.kind = kind
        self.size = size
        self.strokeWidth = strokeWidth
    }

    public var body: some View {
        HugeIconShape(kind: kind)
            .stroke(
                style: StrokeStyle(
                    lineWidth: strokeWidth * (size / 21.0).clamped(to: 0.85...1.2),
                    lineCap: .round,
                    lineJoin: .round
                )
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}
