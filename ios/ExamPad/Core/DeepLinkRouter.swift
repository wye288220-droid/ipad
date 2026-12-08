import Foundation
import Combine

/// ExamPad v1.5 深度链接目标路由
public enum ExamDeepLinkRoute: Equatable, Sendable {
    case continueLast
    case todayTask
    case openPaper(paperHash: String?, questionId: String?, openChat: Bool)
    case dashboard
    case models
}

/// 纯 Swift Deep Link 解析与构造器（支持完整离线单元测试）
public enum DeepLinkRouter {
    public static let scheme = "exampad"

    public static func parse(_ url: URL) -> ExamDeepLinkRoute? {
        guard url.scheme?.lowercased() == scheme else {
            return nil
        }

        let hostAction = (url.host ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pathAction = url.path
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .components(separatedBy: "/")
            .first?
            .lowercased() ?? ""
        let action = hostAction.isEmpty ? pathAction : hostAction

        switch action {
        case "continue":
            return .continueLast

        case "today":
            return .todayTask

        case "dashboard":
            return .dashboard

        case "models", "ai", "memory":
            return .models

        case "open":
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let items = comps?.queryItems ?? []
            func clean(_ key: String) -> String? {
                guard let val = items.first(where: { $0.name.lowercased() == key })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !val.isEmpty else {
                    return nil
                }
                return val
            }
            let paperHash = clean("paper") ?? clean("paperHash")
            let questionId = clean("question") ?? clean("questionId")
            let chatRaw = (clean("chat") ?? "0").lowercased()
            let openChat = (chatRaw == "1" || chatRaw == "true" || chatRaw == "yes")
            return .openPaper(paperHash: paperHash, questionId: questionId, openChat: openChat)

        default:
            return nil
        }
    }

    public static func buildURL(for route: ExamDeepLinkRoute) -> URL {
        switch route {
        case .continueLast:
            return URL(string: "\(scheme)://continue")!
        case .todayTask:
            return URL(string: "\(scheme)://today")!
        case .dashboard:
            return URL(string: "\(scheme)://dashboard")!
        case .models:
            return URL(string: "\(scheme)://models")!
        case .openPaper(let paperHash, let questionId, let openChat):
            var comps = URLComponents()
            comps.scheme = scheme
            comps.host = "open"
            var query: [URLQueryItem] = []
            if let paperHash, !paperHash.isEmpty {
                query.append(URLQueryItem(name: "paper", value: paperHash))
            }
            if let questionId, !questionId.isEmpty {
                query.append(URLQueryItem(name: "question", value: questionId))
            }
            if openChat {
                query.append(URLQueryItem(name: "chat", value: "1"))
            }
            if !query.isEmpty {
                comps.queryItems = query
            }
            return comps.url ?? URL(string: "\(scheme)://open")!
        }
    }
}

/// 跨 AppIntents / .onOpenURL / 界面快捷测试按钮共享的待执行深链状态队列
@MainActor
public final class DeepLinkState: ObservableObject {
    public static let shared = DeepLinkState()
    private static let pendingURLDefaultsKey = "exam_pad_pending_deeplink_v1"

    @Published public private(set) var pendingRoute: ExamDeepLinkRoute?
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.pendingURLDefaultsKey),
           let url = URL(string: raw),
           let parsed = DeepLinkRouter.parse(url) {
            self.pendingRoute = parsed
        }
    }

    public func dispatch(_ route: ExamDeepLinkRoute) {
        let urlString = DeepLinkRouter.buildURL(for: route).absoluteString
        defaults.set(urlString, forKey: Self.pendingURLDefaultsKey)
        pendingRoute = route
    }

    public func handleIncomingURL(_ url: URL) -> Bool {
        guard let route = DeepLinkRouter.parse(url) else { return false }
        dispatch(route)
        return true
    }

    public func consumePendingRoute() -> ExamDeepLinkRoute? {
        defaults.removeObject(forKey: Self.pendingURLDefaultsKey)
        if let current = pendingRoute {
            pendingRoute = nil
            return current
        }
        return nil
    }
}
