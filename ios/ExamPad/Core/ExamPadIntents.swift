import Foundation
import AppIntents

/// Siri / 苹果快捷指令：直接打开 ExamPad 并继续上次未完成的试卷
public struct ContinueExamIntent: AppIntent {
    public static var title: LocalizedStringResource = "继续做题"
    public static var description = IntentDescription("打开 ExamPad 并直达最近未完成的试卷做题画布。")
    public static var openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        DeepLinkState.shared.dispatch(.continueLast)
        return .result()
    }
}

/// Siri / 苹果快捷指令：打开 ExamPad 并进入今日刷题任务
public struct StartTodayTaskIntent: AppIntent {
    public static var title: LocalizedStringResource = "完成今天的刷题任务"
    public static var description = IntentDescription("打开 ExamPad 并进入今日推荐或未完成的刷题任务页面。")
    public static var openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        DeepLinkState.shared.dispatch(.todayTask)
        return .result()
    }
}

/// 系统级快捷指令词条注册（Siri 与 快捷指令 App 自动可见）
public struct ExamPadShortcutsProvider: AppShortcutsProvider {
    public static var shortcutTileColor: ShortcutTileColor = .navy

    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ContinueExamIntent(),
            phrases: [
                "用 \(.applicationName) 继续做题",
                "打开 \(.applicationName) 继续刷题"
            ],
            shortTitle: "继续做题",
            systemImageName: "pencil.and.outline"
        )
        AppShortcut(
            intent: StartTodayTaskIntent(),
            phrases: [
                "用 \(.applicationName) 完成今天的任务",
                "用 \(.applicationName) 开始今日刷题"
            ],
            shortTitle: "今日刷题任务",
            systemImageName: "checkmark.circle"
        )
    }
}
