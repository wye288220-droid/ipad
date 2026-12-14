import Foundation
import Security
import UIKit

/// 端侧 AI 复盘三通道（CLI 订阅网关直连 / API 直连 / 分享官方 App）
public enum AIReviewMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case cliGateway
    case apiDirect
    case subscriptionShare

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .cliGateway: return "CLI 订阅网关直连"
        case .apiDirect: return "API 直连"
        case .subscriptionShare: return "分享官方 App"
        }
    }

    public var shortLabel: String {
        switch self {
        case .cliGateway: return "CLI 网关"
        case .apiDirect: return "API 直连"
        case .subscriptionShare: return "官方 App"
        }
    }

    public var badgeLabel: String { shortLabel }
}

/// CLI 网关后端选项
public enum CLIBackendPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case gemini
    case claude
    case auto

    public var id: String { rawValue }

    public var label: String { rawValue }
}

/// API 直连支持的三大原生/官方协议族（DeepSeek 官方 / OpenAI 通用兼容 / Gemini 原生）
public enum AIAPIProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case deepseek
    case openAICompatible
    case geminiNative

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .openAICompatible: return "OpenAI 兼容"
        case .geminiNative: return "Gemini 原生"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com/v1"
        case .openAICompatible: return "https://api.openai.com/v1"
        case .geminiNative: return "https://generativelanguage.googleapis.com/v1beta"
        }
    }

    public var defaultModel: String {
        switch self {
        case .deepseek: return "deepseek-chat"
        case .openAICompatible: return "gpt-4o"
        case .geminiNative: return "gemini-2.5-flash"
        }
    }

    public var suggestedModels: [String] {
        switch self {
        case .deepseek: return ["deepseek-chat", "deepseek-reasoner"]
        case .openAICompatible: return ["gpt-4o", "gpt-4.1", "o4-mini"]
        case .geminiNative: return ["gemini-2.5-flash", "gemini-2.5-pro"]
        }
    }

    public var apiKeyPlaceholder: String {
        switch self {
        case .deepseek: return "sk-deepseek-..."
        case .openAICompatible: return "sk-..."
        case .geminiNative: return "AIza..."
        }
    }

    public static let openAICompatibleQuickPresets: [(name: String, baseURL: String)] = [
        ("OpenAI", "https://api.openai.com/v1"),
        ("OpenRouter", "https://openrouter.ai/api/v1"),
        ("硅基流动", "https://api.siliconflow.cn/v1"),
        ("通义千问", "https://dashscope.aliyuncs.com/compatible-mode/v1")
    ]
}

/// 非敏感配置（仅存 UserDefaults，严禁包含任何 API Key 或网关口令）
public struct AIReviewConfig: Codable, Equatable, Sendable {
    public var preferredMode: AIReviewMode
    public var apiProvider: AIAPIProvider
    public var baseURL: String
    public var model: String
    public var gatewayURL: String
    public var cliBackend: CLIBackendPreset
    public var pauseThresholdSec: Int
    public var providerBaseURLs: [String: String]
    public var providerModels: [String: String]
    public var recentCustomModels: [String: [String]]

    public static let storageKey = "exam_pad_ai_review_config_v1"
    public static let defaultGatewayURL = "http://192.168.0.2:8788"
    public static let allowedPauseThresholds: [Int] = [15, 30, 45, 60]
    public static let maxCustomModelsPerProvider = 6

    enum CodingKeys: String, CodingKey {
        case preferredMode
        case apiProvider
        case baseURL
        case model
        case gatewayURL
        case cliBackend
        case pauseThresholdSec
        case providerBaseURLs
        case providerModels
        case recentCustomModels
    }

    public init(
        preferredMode: AIReviewMode = .cliGateway,
        apiProvider: AIAPIProvider = .openAICompatible,
        baseURL: String? = nil,
        model: String? = nil,
        gatewayURL: String? = nil,
        cliBackend: CLIBackendPreset = .codex,
        pauseThresholdSec: Int = 30,
        providerBaseURLs: [String: String] = [:],
        providerModels: [String: String] = [:],
        recentCustomModels: [String: [String]] = [:]
    ) {
        self.preferredMode = preferredMode
        self.apiProvider = apiProvider
        let resolvedBase = (baseURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? baseURL!.trimmingCharacters(in: .whitespacesAndNewlines)
            : (providerBaseURLs[apiProvider.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? providerBaseURLs[apiProvider.rawValue]!.trimmingCharacters(in: .whitespacesAndNewlines)
                : apiProvider.defaultBaseURL)
        let resolvedModel = (model?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? model!.trimmingCharacters(in: .whitespacesAndNewlines)
            : (providerModels[apiProvider.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? providerModels[apiProvider.rawValue]!.trimmingCharacters(in: .whitespacesAndNewlines)
                : apiProvider.defaultModel)
        self.baseURL = resolvedBase
        self.model = resolvedModel
        self.gatewayURL = (gatewayURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? gatewayURL!.trimmingCharacters(in: .whitespacesAndNewlines)
            : Self.defaultGatewayURL
        self.cliBackend = cliBackend
        self.pauseThresholdSec = Self.allowedPauseThresholds.contains(pauseThresholdSec) ? pauseThresholdSec : 30

        var baseMap = providerBaseURLs
        if !resolvedBase.isEmpty {
            baseMap[apiProvider.rawValue] = resolvedBase
        }
        var modelMap = providerModels
        if !resolvedModel.isEmpty {
            modelMap[apiProvider.rawValue] = resolvedModel
        }
        self.providerBaseURLs = baseMap
        self.providerModels = modelMap
        self.recentCustomModels = recentCustomModels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let mode = try c.decodeIfPresent(AIReviewMode.self, forKey: .preferredMode) ?? .cliGateway
        let provider = try c.decodeIfPresent(AIAPIProvider.self, forKey: .apiProvider) ?? .openAICompatible
        let baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
        let model = try c.decodeIfPresent(String.self, forKey: .model)
        let gatewayURL = try c.decodeIfPresent(String.self, forKey: .gatewayURL)
        let backend = try c.decodeIfPresent(CLIBackendPreset.self, forKey: .cliBackend) ?? .codex
        let threshold = try c.decodeIfPresent(Int.self, forKey: .pauseThresholdSec) ?? 30
        let baseMap = try c.decodeIfPresent([String: String].self, forKey: .providerBaseURLs) ?? [:]
        let modelMap = try c.decodeIfPresent([String: String].self, forKey: .providerModels) ?? [:]
        let customMap = try c.decodeIfPresent([String: [String]].self, forKey: .recentCustomModels) ?? [:]
        self.init(
            preferredMode: mode,
            apiProvider: provider,
            baseURL: baseURL,
            model: model,
            gatewayURL: gatewayURL,
            cliBackend: backend,
            pauseThresholdSec: threshold,
            providerBaseURLs: baseMap,
            providerModels: modelMap,
            recentCustomModels: customMap
        )
    }

    public mutating func syncActiveProviderMaps() {
        let cleanBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanBase.isEmpty {
            providerBaseURLs[apiProvider.rawValue] = cleanBase
        }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanModel.isEmpty {
            providerModels[apiProvider.rawValue] = cleanModel
            rememberCustomModel(cleanModel, for: apiProvider)
        }
    }

    public mutating func rememberCustomModel(_ modelName: String, for provider: AIAPIProvider) {
        let clean = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !provider.suggestedModels.contains(clean) else { return }
        var list = recentCustomModels[provider.rawValue] ?? []
        list.removeAll { $0 == clean }
        list.insert(clean, at: 0)
        if list.count > Self.maxCustomModelsPerProvider {
            list = Array(list.prefix(Self.maxCustomModelsPerProvider))
        }
        recentCustomModels[provider.rawValue] = list
    }

    public mutating func switchProvider(to nextProvider: AIAPIProvider) {
        syncActiveProviderMaps()
        apiProvider = nextProvider
        let savedBase = providerBaseURLs[nextProvider.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        baseURL = savedBase.isEmpty ? nextProvider.defaultBaseURL : savedBase
        let savedModel = providerModels[nextProvider.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        model = savedModel.isEmpty ? nextProvider.defaultModel : savedModel
    }

    public func customModels(for provider: AIAPIProvider) -> [String] {
        recentCustomModels[provider.rawValue] ?? []
    }

    public static func loadSaved(defaults: UserDefaults = .standard) -> AIReviewConfig {
        guard let data = defaults.data(forKey: storageKey),
              let cfg = try? JSONDecoder().decode(AIReviewConfig.self, from: data) else {
            return AIReviewConfig()
        }
        return cfg
    }

    public func save(to defaults: UserDefaults = .standard) {
        var snapshot = self
        snapshot.syncActiveProviderMaps()
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

public protocol APIKeyStore: Sendable {
    func saveKey(_ key: String, for provider: AIAPIProvider) throws
    func loadKey(for provider: AIAPIProvider) -> String?
    func deleteKey(for provider: AIAPIProvider) throws
    func hasKey(for provider: AIAPIProvider) -> Bool

    func saveGatewayToken(_ token: String) throws
    func loadGatewayToken() -> String?
    func deleteGatewayToken() throws
    func hasGatewayToken() -> Bool
}

public enum KeychainError: LocalizedError {
    case unhandledStatus(OSStatus)
    case invalidData

    public var errorDescription: String? {
        switch self {
        case .unhandledStatus(let status):
            return "系统钥匙串操作失败 (OSStatus: \(status))"
        case .invalidData:
            return "密钥编码格式无效"
        }
    }
}

/// iPad 系统 Keychain 安全存取（service = com.exampad.ipad.aikey，按 account 区分 provider.* 与 provider.cliGateway）
public struct KeychainHelper: APIKeyStore, Sendable {
    public static let defaultService = "com.exampad.ipad.aikey"
    public static let cliGatewayAccount = "provider.cliGateway"
    public let service: String

    public init(service: String = KeychainHelper.defaultService) {
        self.service = service
    }

    public func accountName(for provider: AIAPIProvider) -> String {
        switch provider {
        case .deepseek:
            return "ai_api_key_deepseek"
        case .openAICompatible, .geminiNative:
            return "provider.\(provider.rawValue)"
        }
    }

    public func saveKey(_ key: String, for provider: AIAPIProvider) throws {
        try saveSecret(key, account: accountName(for: provider))
    }

    public func loadKey(for provider: AIAPIProvider) -> String? {
        loadSecret(account: accountName(for: provider))
    }

    public func deleteKey(for provider: AIAPIProvider) throws {
        try deleteSecret(account: accountName(for: provider))
    }

    public func hasKey(for provider: AIAPIProvider) -> Bool {
        guard let k = loadKey(for: provider) else { return false }
        return !k.isEmpty
    }

    public func saveGatewayToken(_ token: String) throws {
        try saveSecret(token, account: Self.cliGatewayAccount)
    }

    public func loadGatewayToken() -> String? {
        loadSecret(account: Self.cliGatewayAccount)
    }

    public func deleteGatewayToken() throws {
        try deleteSecret(account: Self.cliGatewayAccount)
    }

    public func hasGatewayToken() -> Bool {
        guard let t = loadGatewayToken() else { return false }
        return !t.isEmpty
    }

    private func saveSecret(_ rawValue: String, account: String) throws {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try deleteSecret(account: account)
            return
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw KeychainError.invalidData
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let status: OSStatus
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            let updateAttrs: [String: Any] = [
                kSecValueData as String: data
            ]
            status = SecItemUpdate(query as CFDictionary, updateAttrs as CFDictionary)
        } else {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }

        guard status == errSecSuccess else {
            throw KeychainError.unhandledStatus(status)
        }
    }

    private func loadSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func deleteSecret(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unhandledStatus(status)
        }
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPTransport: HTTPTransport, Sendable {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIReviewError.invalidResponse("非 HTTP 响应")
        }
        return (data, http)
    }
}

public enum AIReviewError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidEndpointURL(String)
    case invalidResponse(String)
    case httpError(statusCode: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "未配置 API Key，请先在「接口设置」中保存密钥"
        case .invalidEndpointURL(let url):
            return "接口地址无效：\(url)"
        case .invalidResponse(let detail):
            return "模型返回解析失败：\(detail)"
        case .httpError(let code, let message):
            return "请求失败 (HTTP \(code))：\(message)"
        }
    }
}

public struct SubscriptionSharePack: Equatable, Sendable {
    public let images: [UIImage]
    public let prompt: String
    public let pageIndices: [Int]
}

/// 端侧三通道 AI 复盘客户端（CLI 订阅网关直连 / API 直连 / 订阅分享 + 多轮原位对话）
public final class AIReviewService: Sendable {
    private let transport: HTTPTransport
    private let keyStore: APIKeyStore

    public init(
        transport: HTTPTransport = URLSessionHTTPTransport(),
        keyStore: APIKeyStore = KeychainHelper()
    ) {
        self.transport = transport
        self.keyStore = keyStore
    }

    public static func redactSecrets(in text: String, secrets: [String]) -> String {
        var out = text
        for secret in secrets {
            let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 4 {
                out = out.replacingOccurrences(of: trimmed, with: "***")
            }
        }
        // 对误填进 baseURL/gatewayURL 查询参数中的 key / api_key / apikey / token 做正则兜底脱敏
        if let regex = try? NSRegularExpression(
            pattern: #"([?&](?:key|api_key|apikey|token|access_token)=)[^&\s#\"']+"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "$1***")
        }
        return out
    }

    public func prepareSubscriptionSharePack(
        summary: ExamAnalyticsSummary,
        pages: [RenderedOverlayPage],
        memoryContext: String? = nil,
        copyPromptToPasteboard: Bool = true
    ) -> SubscriptionSharePack {
        let finalPrompt: String
        if let ctx = memoryContext?.trimmingCharacters(in: .whitespacesAndNewlines), !ctx.isEmpty {
            finalPrompt = "\(ctx)\n\n---\n\n\(summary.prompt)"
        } else {
            finalPrompt = summary.prompt
        }
        if copyPromptToPasteboard {
            UIPasteboard.general.string = finalPrompt
        }
        return SubscriptionSharePack(
            images: pages.map(\.image),
            prompt: finalPrompt,
            pageIndices: pages.map(\.pageIndex)
        )
    }

    // MARK: - API 直连构建
    public func buildURLRequest(
        config: AIReviewConfig,
        apiKey: String,
        prompt: String,
        jpegImages: [Data],
        timeoutSec: TimeInterval = 120
    ) throws -> URLRequest {
        let messages: [[String: Any]] = [
            ["role": "user", "content": prompt]
        ]
        return try buildMultiturnAPIRequest(
            config: config,
            apiKey: apiKey,
            messages: messages,
            firstUserJpegImages: jpegImages,
            timeoutSec: timeoutSec
        )
    }

    public static func isReasoningModel(_ model: String) -> Bool {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if m.contains("reasoner") { return true }
        let leaf = m.split(separator: "/").last.map(String.init) ?? m
        return leaf == "o1" || leaf.hasPrefix("o1-")
            || leaf == "o3" || leaf.hasPrefix("o3-")
            || leaf == "o4" || leaf.hasPrefix("o4-")
    }

    public func buildMultiturnAPIRequest(
        config: AIReviewConfig,
        apiKey: String,
        messages: [[String: Any]],
        firstUserJpegImages: [Data],
        timeoutSec: TimeInterval = 120
    ) throws -> URLRequest {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw AIReviewError.missingAPIKey
        }

        let cleanBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanBase.isEmpty else {
            throw AIReviewError.invalidEndpointURL(config.baseURL)
        }

        let cleanModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.apiProvider.defaultModel
            : config.model.trimmingCharacters(in: .whitespacesAndNewlines)

        let endpointString: String
        let bodyDict: [String: Any]

        switch config.apiProvider {
        case .deepseek, .openAICompatible:
            endpointString = cleanBase.hasSuffix("/chat/completions") ? cleanBase : "\(cleanBase)/chat/completions"
            let apiMessages = Self.formatOpenAIMessages(messages: messages, jpegImages: firstUserJpegImages)
            var dict: [String: Any] = [
                "model": cleanModel,
                "messages": apiMessages
            ]
            if !Self.isReasoningModel(cleanModel) {
                dict["temperature"] = 0.2
            }
            bodyDict = dict

        case .geminiNative:
            // Gemini 原生：密钥严格放在 x-goog-api-key 请求头，绝不拼入 URL
            let encodedModel = cleanModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanModel
            endpointString = cleanBase.hasSuffix(":generateContent")
                ? cleanBase
                : "\(cleanBase)/models/\(encodedModel):generateContent"

            var systemTexts: [String] = []
            var contents: [[String: Any]] = []
            var attachedImages = false

            for msg in messages {
                let role = (msg["role"] as? String) ?? "user"
                let text = (msg["content"] as? String) ?? ""
                if role == "system" {
                    if !text.isEmpty { systemTexts.append(text) }
                    continue
                }
                let geminiRole = (role == "assistant") ? "model" : "user"
                var parts: [[String: Any]] = [["text": text]]
                if geminiRole == "user" && !attachedImages && !firstUserJpegImages.isEmpty {
                    attachedImages = true
                    for imgData in firstUserJpegImages {
                        parts.append([
                            "inline_data": [
                                "mime_type": "image/jpeg",
                                "data": imgData.base64EncodedString()
                            ]
                        ])
                    }
                }
                contents.append(["role": geminiRole, "parts": parts])
            }

            if contents.isEmpty {
                contents.append(["role": "user", "parts": [["text": "请开始复盘"]]])
            }

            var dict: [String: Any] = [
                "contents": contents,
                "generationConfig": ["temperature": 0.2]
            ]
            if !systemTexts.isEmpty {
                dict["systemInstruction"] = [
                    "parts": [["text": systemTexts.joined(separator: "\n\n")]]
                ]
            }
            bodyDict = dict
        }

        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw AIReviewError.invalidEndpointURL(endpointString)
        }

        var request = URLRequest(url: url, timeoutInterval: timeoutSec)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        switch config.apiProvider {
        case .deepseek, .openAICompatible:
            request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        case .geminiNative:
            request.setValue(cleanKey, forHTTPHeaderField: "x-goog-api-key")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyDict, options: [])
        return request
    }

    public func buildListModelsRequest(
        config: AIReviewConfig,
        apiKey: String,
        timeoutSec: TimeInterval = 20
    ) throws -> URLRequest {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw AIReviewError.missingAPIKey
        }
        let cleanBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanBase.isEmpty else {
            throw AIReviewError.invalidEndpointURL(config.baseURL)
        }

        let endpointString: String
        switch config.apiProvider {
        case .deepseek, .openAICompatible:
            let rootBase: String
            if cleanBase.hasSuffix("/chat/completions") {
                rootBase = String(cleanBase.dropLast("/chat/completions".count))
            } else {
                rootBase = cleanBase
            }
            endpointString = rootBase.hasSuffix("/models") ? rootBase : "\(rootBase)/models"

        case .geminiNative:
            let rootBase: String
            if cleanBase.hasSuffix(":generateContent"), let modelsRange = cleanBase.range(of: "/models/") {
                rootBase = String(cleanBase[..<modelsRange.lowerBound])
            } else {
                rootBase = cleanBase
            }
            endpointString = rootBase.hasSuffix("/models") ? rootBase : "\(rootBase)/models"
        }

        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw AIReviewError.invalidEndpointURL(endpointString)
        }

        var request = URLRequest(url: url, timeoutInterval: timeoutSec)
        request.httpMethod = "GET"
        switch config.apiProvider {
        case .deepseek, .openAICompatible:
            request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        case .geminiNative:
            request.setValue(cleanKey, forHTTPHeaderField: "x-goog-api-key")
        }
        return request
    }

    public static func parseAvailableModels(provider: AIAPIProvider, data: Data) throws -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIReviewError.invalidResponse("模型列表响应不是有效 JSON")
        }
        var seen = Set<String>()
        var results: [String] = []

        switch provider {
        case .deepseek, .openAICompatible:
            guard let items = root["data"] as? [[String: Any]] else {
                throw AIReviewError.invalidResponse("模型列表响应中缺少 data 数组")
            }
            for item in items {
                if let rawId = item["id"] as? String {
                    let cleanId = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanId.isEmpty && seen.insert(cleanId).inserted {
                        results.append(cleanId)
                    }
                }
            }

        case .geminiNative:
            guard let items = root["models"] as? [[String: Any]] else {
                throw AIReviewError.invalidResponse("Gemini 模型列表响应中缺少 models 数组")
            }
            var preferred: [String] = []
            var fallback: [String] = []
            var prefSeen = Set<String>()
            for item in items {
                guard let rawName = item["name"] as? String else { continue }
                let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanName = trimmed.hasPrefix("models/") ? String(trimmed.dropFirst("models/".count)) : trimmed
                guard !cleanName.isEmpty else { continue }
                if seen.insert(cleanName).inserted {
                    fallback.append(cleanName)
                }
                if let methods = item["supportedGenerationMethods"] as? [String] {
                    if methods.contains("generateContent"), prefSeen.insert(cleanName).inserted {
                        preferred.append(cleanName)
                    }
                } else if prefSeen.insert(cleanName).inserted {
                    preferred.append(cleanName)
                }
            }
            results = preferred.isEmpty ? fallback : preferred
        }

        guard !results.isEmpty else {
            throw AIReviewError.invalidResponse("未从接口返回中解析到可用模型")
        }
        return results.sorted()
    }

    // MARK: - CLI 订阅网关构建
    public func buildGatewayHealthRequest(
        config: AIReviewConfig,
        token: String,
        timeoutSec: TimeInterval = 10
    ) throws -> URLRequest {
        let cleanBase = config.gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanBase.isEmpty else {
            throw AIReviewError.invalidEndpointURL(config.gatewayURL)
        }
        let endpointString = cleanBase.hasSuffix("/health") ? cleanBase : "\(cleanBase)/health"
        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw AIReviewError.invalidEndpointURL(endpointString)
        }

        var request = URLRequest(url: url, timeoutInterval: timeoutSec)
        request.httpMethod = "GET"
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            request.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    public func buildGatewayChatRequest(
        config: AIReviewConfig,
        token: String,
        messages: [[String: Any]],
        firstUserJpegImages: [Data],
        timeoutSec: TimeInterval = 120
    ) throws -> URLRequest {
        let cleanBase = config.gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanBase.isEmpty else {
            throw AIReviewError.invalidEndpointURL(config.gatewayURL)
        }
        let endpointString: String
        if cleanBase.hasSuffix("/v1/chat/completions") {
            endpointString = cleanBase
        } else if cleanBase.hasSuffix("/v1") {
            endpointString = "\(cleanBase)/chat/completions"
        } else {
            endpointString = "\(cleanBase)/v1/chat/completions"
        }

        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw AIReviewError.invalidEndpointURL(endpointString)
        }

        let formattedMessages = Self.formatOpenAIMessages(messages: messages, jpegImages: firstUserJpegImages)
        let bodyDict: [String: Any] = [
            "model": config.cliBackend.rawValue,
            "cli_backend": config.cliBackend.rawValue,
            "messages": formattedMessages,
            "temperature": 0.2
        ]

        var request = URLRequest(url: url, timeoutInterval: timeoutSec)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            request.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyDict, options: [])
        return request
    }

    private static func formatOpenAIMessages(messages: [[String: Any]], jpegImages: [Data]) -> [[String: Any]] {
        var result: [[String: Any]] = []
        var attached = false
        for msg in messages {
            let role = (msg["role"] as? String) ?? "user"
            let text = (msg["content"] as? String) ?? ""
            if role == "user" && !attached && !jpegImages.isEmpty {
                attached = true
                var contentParts: [[String: Any]] = [["type": "text", "text": text]]
                for imgData in jpegImages {
                    contentParts.append([
                        "type": "image_url",
                        "image_url": ["url": "data:image/jpeg;base64,\(imgData.base64EncodedString())"]
                    ])
                }
                result.append(["role": role, "content": contentParts])
            } else {
                result.append(["role": role, "content": text])
            }
        }
        return result
    }

    public func parseResponseText(provider: AIAPIProvider, data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIReviewError.invalidResponse("响应不是有效 JSON")
        }

        switch provider {
        case .deepseek, .openAICompatible:
            if let choices = root["choices"] as? [[String: Any]],
               let first = choices.first,
               let message = first["message"] as? [String: Any] {
                if let text = message["content"] as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                } else if let parts = message["content"] as? [[String: Any]] {
                    let joined = parts.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty { return joined }
                }
                if let reasoning = message["reasoning_content"] as? String {
                    let trimmedReasoning = reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedReasoning.isEmpty { return trimmedReasoning }
                }
            }
            throw AIReviewError.invalidResponse("OpenAI 响应中缺少 choices[0].message.content")

        case .geminiNative:
            if let candidates = root["candidates"] as? [[String: Any]],
               let first = candidates.first,
               let content = first["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                let joined = parts.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty { return joined }
            }
            throw AIReviewError.invalidResponse("Gemini 响应中缺少 candidates[0].content.parts")
        }
    }

    // MARK: - 执行方法（连通测试 / 拉取模型列表 / 单次复盘 / 多轮原位对话）
    public func testConnection(config: AIReviewConfig, apiKey: String? = nil) async throws -> String {
        let resolvedKey = apiKey ?? keyStore.loadKey(for: config.apiProvider) ?? ""
        return try await performAPIRequest(
            config: config,
            apiKey: resolvedKey,
            messages: [["role": "user", "content": "连通性测试：请仅回复 OK"]],
            jpegImages: [],
            timeoutSec: 30
        )
    }

    public func fetchAvailableModels(config: AIReviewConfig, apiKey: String? = nil) async throws -> [String] {
        let resolvedKey = apiKey ?? keyStore.loadKey(for: config.apiProvider) ?? ""
        let data: Data
        let http: HTTPURLResponse
        do {
            let req = try buildListModelsRequest(config: config, apiKey: resolvedKey, timeoutSec: 20)
            (data, http) = try await transport.send(req)
        } catch let err as AIReviewError {
            throw sanitizeError(err, secret: resolvedKey)
        } catch {
            let masked = Self.redactSecrets(in: error.localizedDescription, secrets: [resolvedKey])
            throw AIReviewError.invalidResponse(masked)
        }

        guard (200...299).contains(http.statusCode) else {
            let rawText = Self.extractErrorDetail(from: data)
            let masked = Self.redactSecrets(in: rawText, secrets: [resolvedKey])
            throw AIReviewError.httpError(statusCode: http.statusCode, message: masked)
        }

        do {
            return try Self.parseAvailableModels(provider: config.apiProvider, data: data)
        } catch let err as AIReviewError {
            throw sanitizeError(err, secret: resolvedKey)
        }
    }

    public func testGatewayHealth(config: AIReviewConfig, token: String? = nil) async throws -> String {
        let resolvedToken = token ?? keyStore.loadGatewayToken() ?? ""
        let data: Data
        let http: HTTPURLResponse
        do {
            let req = try buildGatewayHealthRequest(config: config, token: resolvedToken, timeoutSec: 10)
            (data, http) = try await transport.send(req)
        } catch let err as AIReviewError {
            throw sanitizeError(err, secret: resolvedToken)
        } catch {
            let masked = Self.redactSecrets(in: error.localizedDescription, secrets: [resolvedToken])
            throw AIReviewError.invalidResponse(masked)
        }

        guard (200...299).contains(http.statusCode) else {
            let rawText = Self.extractErrorDetail(from: data)
            let masked = Self.redactSecrets(in: rawText, secrets: [resolvedToken])
            throw AIReviewError.httpError(statusCode: http.statusCode, message: masked)
        }

        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let backends = obj["available_backends"] as? [String] {
                return backends.isEmpty ? "网关在线（暂无可用 CLI）" : "网关在线 · 可用 CLI: \(backends.joined(separator: ", "))"
            }
            if let status = obj["status"] as? String {
                return "网关状态: \(status)"
            }
        }
        return "CLI 网关连接正常"
    }

    public func analyzeWithAPI(
        config: AIReviewConfig,
        apiKey: String? = nil,
        prompt: String,
        jpegImages: [Data]
    ) async throws -> String {
        let resolvedKey = apiKey ?? keyStore.loadKey(for: config.apiProvider) ?? ""
        return try await performAPIRequest(
            config: config,
            apiKey: resolvedKey,
            messages: [["role": "user", "content": prompt]],
            jpegImages: jpegImages,
            timeoutSec: 120
        )
    }

    public func analyzeWithGateway(
        config: AIReviewConfig,
        token: String? = nil,
        prompt: String,
        jpegImages: [Data]
    ) async throws -> String {
        let resolvedToken = token ?? keyStore.loadGatewayToken() ?? ""
        return try await performGatewayRequest(
            config: config,
            token: resolvedToken,
            messages: [["role": "user", "content": prompt]],
            jpegImages: jpegImages,
            timeoutSec: 120
        )
    }

    /// 原位对话抽屉多轮发送入口：同时支持 CLI 订阅网关与 API 直连，自动注入跨 AI 记忆档案与历史对话
    public func sendChatTurn(
        config: AIReviewConfig,
        thread: QuestionChatThread,
        userMessage: String,
        overlayImages: [Data],
        memoryContext: String,
        apiKey: String? = nil,
        gatewayToken: String? = nil
    ) async throws -> String {
        let cleanUserMsg = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUserMsg.isEmpty else {
            throw AIReviewError.invalidResponse("发送内容不能为空")
        }

        var messages: [[String: Any]] = []
        let trimmedCtx = memoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCtx.isEmpty {
            messages.append([
                "role": "system",
                "content": """
                你是 ExamPad 考公行测专属复盘导师。以下是独立保存在本地的跨 AI 长期学习记忆，请你直接承接分析（严禁重复索要已有背景）：

                \(trimmedCtx)
                """
            ])
        }

        for turn in thread.messages where turn.role != .system {
            messages.append([
                "role": turn.role == .assistant ? "assistant" : "user",
                "content": turn.content
            ])
        }
        messages.append([
            "role": "user",
            "content": cleanUserMsg
        ])

        switch config.preferredMode {
        case .cliGateway:
            let resolvedToken = gatewayToken ?? keyStore.loadGatewayToken() ?? ""
            return try await performGatewayRequest(
                config: config,
                token: resolvedToken,
                messages: messages,
                jpegImages: overlayImages,
                timeoutSec: 120
            )

        case .apiDirect:
            let resolvedKey = apiKey ?? keyStore.loadKey(for: config.apiProvider) ?? ""
            return try await performAPIRequest(
                config: config,
                apiKey: resolvedKey,
                messages: messages,
                jpegImages: overlayImages,
                timeoutSec: 120
            )

        case .subscriptionShare:
            throw AIReviewError.invalidResponse("当前为「分享官方 App」模式，请使用复制图包/粘贴回复或切换至 CLI 网关 / API 直连")
        }
    }

    private static func isMultimodalUnsupportedError(statusCode: Int, errorText: String) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let low = errorText.lowercased()
        let signals = [
            "image_url",
            "vision",
            "multimodal",
            "unknown variant",
            "does not support image",
            "content must be a string",
            "expected a string",
            "invalid_request_error"
        ]
        return signals.contains { low.contains($0) }
    }

    private func sendSingleAPIAttempt(
        config: AIReviewConfig,
        apiKey: String,
        messages: [[String: Any]],
        jpegImages: [Data],
        timeoutSec: TimeInterval
    ) async throws -> (statusCode: Int, data: Data) {
        do {
            let request = try buildMultiturnAPIRequest(
                config: config,
                apiKey: apiKey,
                messages: messages,
                firstUserJpegImages: jpegImages,
                timeoutSec: timeoutSec
            )
            let (data, http) = try await transport.send(request)
            return (http.statusCode, data)
        } catch let err as AIReviewError {
            throw sanitizeError(err, secret: apiKey)
        } catch {
            let masked = Self.redactSecrets(in: error.localizedDescription, secrets: [apiKey])
            throw AIReviewError.invalidResponse(masked)
        }
    }

    private func performAPIRequest(
        config: AIReviewConfig,
        apiKey: String,
        messages: [[String: Any]],
        jpegImages: [Data],
        timeoutSec: TimeInterval
    ) async throws -> String {
        let firstAttempt = try await sendSingleAPIAttempt(
            config: config,
            apiKey: apiKey,
            messages: messages,
            jpegImages: jpegImages,
            timeoutSec: timeoutSec
        )

        if (200...299).contains(firstAttempt.statusCode) {
            do {
                return try parseResponseText(provider: config.apiProvider, data: firstAttempt.data)
            } catch let err as AIReviewError {
                throw sanitizeError(err, secret: apiKey)
            }
        }

        let rawErrText = Self.extractErrorDetail(from: firstAttempt.data)
        if !jpegImages.isEmpty,
           (config.apiProvider == .deepseek || config.apiProvider == .openAICompatible),
           Self.isMultimodalUnsupportedError(statusCode: firstAttempt.statusCode, errorText: rawErrText) {
            let textOnlyAttempt = try await sendSingleAPIAttempt(
                config: config,
                apiKey: apiKey,
                messages: messages,
                jpegImages: [],
                timeoutSec: timeoutSec
            )
            if (200...299).contains(textOnlyAttempt.statusCode) {
                do {
                    let parsed = try parseResponseText(provider: config.apiProvider, data: textOnlyAttempt.data)
                    return "（提示：当前模型暂不支持直接看图，已自动按完整题面文本与作答轨迹完成分析）\n\n\(parsed)"
                } catch let err as AIReviewError {
                    throw sanitizeError(err, secret: apiKey)
                }
            }
            let retryRawErr = Self.extractErrorDetail(from: textOnlyAttempt.data)
            let masked = Self.redactSecrets(in: retryRawErr, secrets: [apiKey])
            throw AIReviewError.httpError(statusCode: textOnlyAttempt.statusCode, message: masked)
        }

        let masked = Self.redactSecrets(in: rawErrText, secrets: [apiKey])
        throw AIReviewError.httpError(statusCode: firstAttempt.statusCode, message: masked)
    }

    private func performGatewayRequest(
        config: AIReviewConfig,
        token: String,
        messages: [[String: Any]],
        jpegImages: [Data],
        timeoutSec: TimeInterval
    ) async throws -> String {
        let data: Data
        let http: HTTPURLResponse
        do {
            let request = try buildGatewayChatRequest(
                config: config,
                token: token,
                messages: messages,
                firstUserJpegImages: jpegImages,
                timeoutSec: timeoutSec
            )
            (data, http) = try await transport.send(request)
        } catch let err as AIReviewError {
            throw sanitizeError(err, secret: token)
        } catch {
            let masked = Self.redactSecrets(in: error.localizedDescription, secrets: [token])
            throw AIReviewError.invalidResponse(masked)
        }

        guard (200...299).contains(http.statusCode) else {
            let rawText = Self.extractErrorDetail(from: data)
            let masked = Self.redactSecrets(in: rawText, secrets: [token])
            throw AIReviewError.httpError(statusCode: http.statusCode, message: masked)
        }

        do {
            return try parseResponseText(provider: .openAICompatible, data: data)
        } catch let err as AIReviewError {
            throw sanitizeError(err, secret: token)
        }
    }

    private func sanitizeError(_ error: AIReviewError, secret: String) -> AIReviewError {
        switch error {
        case .missingAPIKey:
            return .missingAPIKey
        case .invalidEndpointURL(let url):
            return .invalidEndpointURL(Self.redactSecrets(in: url, secrets: [secret]))
        case .invalidResponse(let detail):
            return .invalidResponse(Self.redactSecrets(in: detail, secrets: [secret]))
        case .httpError(let code, let msg):
            return .httpError(statusCode: code, message: Self.redactSecrets(in: msg, secrets: [secret]))
        }
    }

    private static func extractErrorDetail(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                return msg
            }
            if let detail = json["detail"] as? String {
                return detail
            }
        }
        let plain = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if plain.isEmpty { return "服务器未返回错误详情" }
        return String(plain.prefix(320))
    }
}

public struct AIReportRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let createdAt: Int64
    public let sessionId: String
    public let paperTitle: String
    public let scopeLabel: String
    public let sourceMode: AIReviewMode
    public let modelLabel: String
    public let promptSnapshot: String
    public let markdownReport: String

    public init(
        id: String = "rep_\(UUID().uuidString.prefix(8))",
        createdAt: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
        sessionId: String,
        paperTitle: String,
        scopeLabel: String,
        sourceMode: AIReviewMode,
        modelLabel: String,
        promptSnapshot: String,
        markdownReport: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sessionId = sessionId
        self.paperTitle = paperTitle
        self.scopeLabel = scopeLabel
        self.sourceMode = sourceMode
        self.modelLabel = modelLabel
        self.promptSnapshot = promptSnapshot
        self.markdownReport = markdownReport
    }
}

/// 本地复盘报告档案库（Documents/ExamPadData/reports/）
@MainActor
public final class AIReportStore: ObservableObject {
    public let directoryURL: URL
    @Published public private(set) var reports: [AIReportRecord] = []

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()
    private let decoder = JSONDecoder()

    public init(directoryURL: URL? = nil) {
        if let custom = directoryURL {
            self.directoryURL = custom
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.directoryURL = docs
                .appendingPathComponent("ExamPadData", isDirectory: true)
                .appendingPathComponent("reports", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        reload()
    }

    public func reload() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            reports = []
            return
        }
        var items: [AIReportRecord] = []
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let rec = try? decoder.decode(AIReportRecord.self, from: data) {
                items.append(rec)
            }
        }
        reports = items.sorted { $0.createdAt > $1.createdAt }
    }

    public func saveReport(_ record: AIReportRecord) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let fileURL = directoryURL.appendingPathComponent("\(record.id).json")
        let data = try encoder.encode(record)
        try data.write(to: fileURL, options: .atomic)
        reload()
    }

    public func deleteReport(id: String) throws {
        let fileURL = directoryURL.appendingPathComponent("\(id).json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        reload()
    }
}
