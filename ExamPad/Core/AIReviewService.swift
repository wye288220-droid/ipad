import Foundation
import Security
import UIKit

/// 端侧 AI 复盘工作模式（完全独立于电脑）
public enum AIReviewMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case subscriptionShare
    case apiDirect

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .subscriptionShare: return "订阅额度（官方 App）"
        case .apiDirect: return "API 直连"
        }
    }

    public var badgeLabel: String {
        switch self {
        case .subscriptionShare: return "订阅导入"
        case .apiDirect: return "API 直连"
        }
    }
}

/// API 直连支持的两大原生协议族
public enum AIAPIProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAICompatible
    case geminiNative

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .openAICompatible: return "OpenAI 兼容"
        case .geminiNative: return "Gemini 原生"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAICompatible: return "https://api.openai.com/v1"
        case .geminiNative: return "https://generativelanguage.googleapis.com/v1beta"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openAICompatible: return "gpt-4o"
        case .geminiNative: return "gemini-2.5-flash"
        }
    }
}

/// 非敏感配置（仅存 UserDefaults，严禁包含 API Key）
public struct AIReviewConfig: Codable, Equatable, Sendable {
    public var preferredMode: AIReviewMode
    public var apiProvider: AIAPIProvider
    public var baseURL: String
    public var model: String
    public var pauseThresholdSec: Int

    public static let storageKey = "exam_pad_ai_review_config_v1"
    public static let allowedPauseThresholds: [Int] = [15, 30, 45, 60]

    public init(
        preferredMode: AIReviewMode = .subscriptionShare,
        apiProvider: AIAPIProvider = .openAICompatible,
        baseURL: String? = nil,
        model: String? = nil,
        pauseThresholdSec: Int = 30
    ) {
        self.preferredMode = preferredMode
        self.apiProvider = apiProvider
        self.baseURL = (baseURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? baseURL!.trimmingCharacters(in: .whitespacesAndNewlines)
            : apiProvider.defaultBaseURL
        self.model = (model?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? model!.trimmingCharacters(in: .whitespacesAndNewlines)
            : apiProvider.defaultModel
        self.pauseThresholdSec = Self.allowedPauseThresholds.contains(pauseThresholdSec) ? pauseThresholdSec : 30
    }

    public static func loadSaved(defaults: UserDefaults = .standard) -> AIReviewConfig {
        guard let data = defaults.data(forKey: storageKey),
              let cfg = try? JSONDecoder().decode(AIReviewConfig.self, from: data) else {
            return AIReviewConfig()
        }
        return cfg
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

public protocol APIKeyStore: Sendable {
    func saveKey(_ key: String, for provider: AIAPIProvider) throws
    func loadKey(for provider: AIAPIProvider) -> String?
    func deleteKey(for provider: AIAPIProvider) throws
    func hasKey(for provider: AIAPIProvider) -> Bool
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

/// iPad 系统 Keychain 安全存取（service = com.exampad.ipad.aikey，按 provider 区分 account）
public struct KeychainHelper: APIKeyStore, Sendable {
    public static let defaultService = "com.exampad.ipad.aikey"
    public let service: String

    public init(service: String = KeychainHelper.defaultService) {
        self.service = service
    }

    private func accountName(for provider: AIAPIProvider) -> String {
        "provider.\(provider.rawValue)"
    }

    public func saveKey(_ key: String, for provider: AIAPIProvider) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try deleteKey(for: provider)
            return
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw KeychainError.invalidData
        }
        let account = accountName(for: provider)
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

    public func loadKey(for provider: AIAPIProvider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName(for: provider),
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

    public func deleteKey(for provider: AIAPIProvider) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName(for: provider)
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unhandledStatus(status)
        }
    }

    public func hasKey(for provider: AIAPIProvider) -> Bool {
        guard let k = loadKey(for: provider) else { return false }
        return !k.isEmpty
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

/// 端侧双模式 AI 复盘客户端（OpenAI 兼容 / Gemini 原生 REST + 订阅投喂图包）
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
        // 对误填进 baseURL 查询参数中的 key / api_key / apikey / token 做正则兜底脱敏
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
        copyPromptToPasteboard: Bool = true
    ) -> SubscriptionSharePack {
        if copyPromptToPasteboard {
            UIPasteboard.general.string = summary.prompt
        }
        return SubscriptionSharePack(
            images: pages.map(\.image),
            prompt: summary.prompt,
            pageIndices: pages.map(\.pageIndex)
        )
    }

    public func buildURLRequest(
        config: AIReviewConfig,
        apiKey: String,
        prompt: String,
        jpegImages: [Data],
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
        case .openAICompatible:
            if cleanBase.hasSuffix("/chat/completions") {
                endpointString = cleanBase
            } else {
                endpointString = "\(cleanBase)/chat/completions"
            }
            var contentParts: [[String: Any]] = [
                ["type": "text", "text": prompt]
            ]
            for imgData in jpegImages {
                let b64 = imgData.base64EncodedString()
                contentParts.append([
                    "type": "image_url",
                    "image_url": ["url": "data:image/jpeg;base64,\(b64)"]
                ])
            }
            bodyDict = [
                "model": cleanModel,
                "messages": [
                    ["role": "user", "content": contentParts]
                ],
                "temperature": 0.2
            ]

        case .geminiNative:
            // Gemini 原生：密钥严格放在 x-goog-api-key 请求头，绝不拼入 URL
            let encodedModel = cleanModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanModel
            if cleanBase.hasSuffix(":generateContent") {
                endpointString = cleanBase
            } else {
                endpointString = "\(cleanBase)/models/\(encodedModel):generateContent"
            }
            var parts: [[String: Any]] = [
                ["text": prompt]
            ]
            for imgData in jpegImages {
                parts.append([
                    "inline_data": [
                        "mime_type": "image/jpeg",
                        "data": imgData.base64EncodedString()
                    ]
                ])
            }
            bodyDict = [
                "contents": [
                    ["role": "user", "parts": parts]
                ],
                "generationConfig": [
                    "temperature": 0.2
                ]
            ]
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
        case .openAICompatible:
            request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        case .geminiNative:
            request.setValue(cleanKey, forHTTPHeaderField: "x-goog-api-key")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyDict, options: [])
        return request
    }

    public func parseResponseText(provider: AIAPIProvider, data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIReviewError.invalidResponse("响应不是有效 JSON")
        }

        switch provider {
        case .openAICompatible:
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

    public func testConnection(config: AIReviewConfig, apiKey: String? = nil) async throws -> String {
        let resolvedKey = apiKey ?? keyStore.loadKey(for: config.apiProvider) ?? ""
        return try await performRequest(
            config: config,
            apiKey: resolvedKey,
            prompt: "连通性测试：请仅回复 OK",
            jpegImages: [],
            timeoutSec: 30
        )
    }

    public func analyzeWithAPI(
        config: AIReviewConfig,
        apiKey: String? = nil,
        prompt: String,
        jpegImages: [Data]
    ) async throws -> String {
        let resolvedKey = apiKey ?? keyStore.loadKey(for: config.apiProvider) ?? ""
        return try await performRequest(
            config: config,
            apiKey: resolvedKey,
            prompt: prompt,
            jpegImages: jpegImages,
            timeoutSec: 120
        )
    }

    private func performRequest(
        config: AIReviewConfig,
        apiKey: String,
        prompt: String,
        jpegImages: [Data],
        timeoutSec: TimeInterval
    ) async throws -> String {
        let data: Data
        let http: HTTPURLResponse
        do {
            let request = try buildURLRequest(
                config: config,
                apiKey: apiKey,
                prompt: prompt,
                jpegImages: jpegImages,
                timeoutSec: timeoutSec
            )
            (data, http) = try await transport.send(request)
        } catch let err as AIReviewError {
            throw sanitizeError(err, apiKey: apiKey)
        } catch {
            let masked = Self.redactSecrets(in: error.localizedDescription, secrets: [apiKey])
            throw AIReviewError.invalidResponse(masked)
        }

        guard (200...299).contains(http.statusCode) else {
            let rawText = Self.extractErrorDetail(from: data)
            let masked = Self.redactSecrets(in: rawText, secrets: [apiKey])
            throw AIReviewError.httpError(statusCode: http.statusCode, message: masked)
        }

        do {
            return try parseResponseText(provider: config.apiProvider, data: data)
        } catch let err as AIReviewError {
            throw sanitizeError(err, apiKey: apiKey)
        }
    }

    private func sanitizeError(_ error: AIReviewError, apiKey: String) -> AIReviewError {
        switch error {
        case .missingAPIKey:
            return .missingAPIKey
        case .invalidEndpointURL(let url):
            return .invalidEndpointURL(Self.redactSecrets(in: url, secrets: [apiKey]))
        case .invalidResponse(let detail):
            return .invalidResponse(Self.redactSecrets(in: detail, secrets: [apiKey]))
        case .httpError(let code, let msg):
            return .httpError(statusCode: code, message: Self.redactSecrets(in: msg, secrets: [apiKey]))
        }
    }

    private static func extractErrorDetail(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errObj = json["error"] as? [String: Any],
           let msg = errObj["message"] as? String {
            return msg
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
