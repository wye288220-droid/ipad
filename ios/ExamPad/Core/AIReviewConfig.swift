import Foundation
import Security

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

    public static let openAICompatibleQuickPresets: [(name: String, baseURL: String, defaultModel: String)] = [
        ("Kimi", "https://api.moonshot.cn/v1", "kimi-k3.1-pro"),
        ("OpenAI", "https://api.openai.com/v1", "gpt-4o"),
        ("OpenRouter", "https://openrouter.ai/api/v1", "openai/gpt-4o"),
        ("硅基流动", "https://api.siliconflow.cn/v1", "deepseek-ai/DeepSeek-V3"),
        ("通义千问", "https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus")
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
    public static let defaultGatewayURL = ""
    public static let gatewayURLPlaceholder = "http://<电脑局域网或 Tailscale 100.x IP>:8788"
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

    @discardableResult
    public mutating func activateAPIDirectIfKeyAvailable(
        hasKey: Bool,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard hasKey else { return false }
        preferredMode = .apiDirect
        save(to: defaults)
        return true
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

/// iPad 系统 Keychain 安全存取（service = com.exampad.ipad.aikey，按 account 区分 provider.* 与 provider.cliGateway；无签名模拟器/受限环境返回 -34018 时自动降级至沙盒私有存储）
public struct KeychainHelper: APIKeyStore, Sendable {
    public static let defaultService = "com.exampad.ipad.aikey"
    public static let cliGatewayAccount = "provider.cliGateway"
    private static let fallbackQueue = DispatchQueue(label: "com.exampad.keychain.fallback")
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

    private func shouldFallbackToSandbox(status: OSStatus) -> Bool {
        status == errSecMissingEntitlement || status == errSecNotAvailable
    }

    private func fallbackStoreURL() -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("ExamPad", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(".exampad_keychain_fallback_v1.json", isDirectory: false)
    }

    private func loadFallbackMapLocked() -> [String: String] {
        guard let url = fallbackStoreURL(),
              let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveFallbackMapLocked(_ map: [String: String]) throws {
        guard let url = fallbackStoreURL() else { return }
        let data = try JSONEncoder().encode(map)
        try data.write(to: url, options: .atomic)
    }

    private func fallbackKey(for account: String) -> String {
        "\(service)::\(account)"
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

        if status == errSecSuccess {
            Self.fallbackQueue.sync {
                var map = loadFallbackMapLocked()
                if map.removeValue(forKey: fallbackKey(for: account)) != nil {
                    try? saveFallbackMapLocked(map)
                }
            }
            return
        }

        if shouldFallbackToSandbox(status: status) {
            try Self.fallbackQueue.sync {
                var map = loadFallbackMapLocked()
                map[fallbackKey(for: account)] = trimmed
                try saveFallbackMapLocked(map)
            }
            return
        }

        throw KeychainError.unhandledStatus(status)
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
        if status == errSecSuccess, let data = result as? Data, let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        return Self.fallbackQueue.sync {
            loadFallbackMapLocked()[fallbackKey(for: account)]
        }
    }

    private func deleteSecret(account: String) throws {
        Self.fallbackQueue.sync {
            var map = loadFallbackMapLocked()
            if map.removeValue(forKey: fallbackKey(for: account)) != nil {
                try? saveFallbackMapLocked(map)
            }
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound || shouldFallbackToSandbox(status: status) else {
            throw KeychainError.unhandledStatus(status)
        }
    }
}

public enum HTTPStreamResult: Sendable {
    case data(Data, HTTPURLResponse)
    case lines(AsyncThrowingStream<String, Error>, HTTPURLResponse)
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public protocol StreamingHTTPTransport: HTTPTransport {
    func sendStream(_ request: URLRequest) async throws -> HTTPStreamResult
}

public struct URLSessionHTTPTransport: StreamingHTTPTransport, @unchecked Sendable {
    public let session: URLSession

    public init(
        requestTimeoutSec: TimeInterval = 240,
        resourceTimeoutSec: TimeInterval = 600
    ) {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = requestTimeoutSec
        cfg.timeoutIntervalForResource = resourceTimeoutSec
        cfg.waitsForConnectivity = true
        self.session = URLSession(configuration: cfg)
    }

    public init(session: URLSession) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIReviewError.invalidResponse("非 HTTP 响应")
        }
        return (data, http)
    }

    public func sendStream(_ request: URLRequest) async throws -> HTTPStreamResult {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIReviewError.invalidResponse("非 HTTP 响应")
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let isErrorStatus = !(200...299).contains(http.statusCode)
        if isErrorStatus || contentType.contains("application/json") {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 4 * 1024 * 1024 { break }
            }
            return .data(data, http)
        }

        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        return .lines(stream, http)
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
            let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                return "未配置网关或接口地址，请填写电脑局域网 IP（如 http://192.168.x.x:8788）或 Tailscale 100.x 地址"
            }
            return "接口地址无效：\(url)"
        case .invalidResponse(let detail):
            return "模型返回解析失败：\(detail)"
        case .httpError(let code, let message):
            let hint = Self.actionableHint(for: code)
            return "请求失败 (HTTP \(code))：\(message)\(hint)"
        }
    }

    public static func actionableHint(for statusCode: Int) -> String {
        switch statusCode {
        case 400:
            return "（请求参数不兼容，若涉及 temperature 或模型限制请切换在役模型后重试）"
        case 401:
            return "（密钥无效或未授权，请检查 API Key 是否完整及接口站区是否匹配）"
        case 402:
            return "（账户余额不足，DeepSeek / Kimi 等开放平台 API 需在对应开放平台充值，与网页或 App 会员分开计费）"
        case 404:
            return "（接口地址或模型名称不存在，建议先点「拉取模型」切换当前在役模型）"
        case 429:
            return "（请求过于频繁或额度受限，请稍后重试）"
        default:
            return ""
        }
    }
}
