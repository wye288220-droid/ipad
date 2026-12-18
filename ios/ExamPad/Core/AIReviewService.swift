import Foundation
import UIKit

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

    public static func shouldOmitTemperature(for model: String) -> Bool {
        if isReasoningModel(model) { return true }
        let leaf = model.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(separator: "/")
            .last
            .map(String.init) ?? ""
        return leaf == "kimi-latest"
            || leaf.hasPrefix("kimi-k2")
            || leaf.hasPrefix("kimi-k3")
            || leaf.hasPrefix("kimi-thinking")
            || leaf == "gpt-5"
            || leaf.hasPrefix("gpt-5-")
    }

    public static func isMoonshotK3Series(_ model: String) -> Bool {
        let leaf = model.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(separator: "/")
            .last
            .map(String.init) ?? ""
        return leaf.hasPrefix("kimi-k3")
    }

    public func buildMultiturnAPIRequest(
        config: AIReviewConfig,
        apiKey: String,
        messages: [[String: Any]],
        firstUserJpegImages: [Data],
        timeoutSec: TimeInterval = 240,
        includeTemperature: Bool = true,
        includeStream: Bool = false,
        reasoningEffort: String? = nil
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
            if includeTemperature && !Self.shouldOmitTemperature(for: cleanModel) {
                dict["temperature"] = 0.2
            }
            if includeStream {
                dict["stream"] = true
            }
            if let effort = reasoningEffort, !effort.isEmpty {
                dict["reasoning_effort"] = effort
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
            timeoutSec: 60,
            isConnectionTest: true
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
            let formatted = Self.formatGatewayTransportError(error, gatewayURL: config.gatewayURL, secrets: [resolvedToken])
            throw AIReviewError.invalidResponse(formatted)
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
            timeoutSec: 240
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
            timeoutSec: 240
        )
    }

    /// 原位对话抽屉多轮发送入口：同时支持 CLI 订阅网关与 API 直连，自动注入外置活文档三件套、跨 AI 记忆档案与历史对话
    public func sendChatTurn(
        config: AIReviewConfig,
        thread: QuestionChatThread,
        userMessage: String,
        overlayImages: [Data],
        memoryContext: String,
        systemPromptOverride: String? = nil,
        apiKey: String? = nil,
        gatewayToken: String? = nil
    ) async throws -> String {
        let cleanUserMsg = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUserMsg.isEmpty else {
            throw AIReviewError.invalidResponse("发送内容不能为空")
        }

        var messages: [[String: Any]] = []
        let resolvedSystem: String
        if let custom = systemPromptOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            resolvedSystem = custom
        } else {
            resolvedSystem = ExamAnalyticsEngine.buildFormulaReviewSystemPrompt(memoryContext: memoryContext)
        }
        messages.append([
            "role": "system",
            "content": resolvedSystem
        ])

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
                timeoutSec: 240
            )

        case .apiDirect:
            let resolvedKey = apiKey ?? keyStore.loadKey(for: config.apiProvider) ?? ""
            return try await performAPIRequest(
                config: config,
                apiKey: resolvedKey,
                messages: messages,
                jpegImages: overlayImages,
                timeoutSec: 240
            )

        case .subscriptionShare:
            throw AIReviewError.invalidResponse("当前为「分享官方 App」模式，请使用复制图包/粘贴回复或切换至 CLI 网关 / API 直连")
        }
    }

    public static func formatGatewayTransportError(
        _ error: Error,
        gatewayURL: String,
        secrets: [String] = []
    ) -> String {
        let rawDesc = Self.redactSecrets(in: error.localizedDescription, secrets: secrets)
        let nsErr = error as NSError
        let low = rawDesc.lowercased()
        let isLocalNetworkOrConnIssue: Bool = {
            if nsErr.domain == NSURLErrorDomain {
                let codes: Set<Int> = [
                    NSURLErrorCannotConnectToHost,
                    NSURLErrorTimedOut,
                    NSURLErrorCannotFindHost,
                    NSURLErrorNotConnectedToInternet,
                    NSURLErrorNetworkConnectionLost
                ]
                if codes.contains(nsErr.code) { return true }
            }
            if nsErr.domain == NSPOSIXErrorDomain && (nsErr.code == 65 || nsErr.code == 61 || nsErr.code == 60 || nsErr.code == 51) {
                return true
            }
            return low.contains("local network")
                || low.contains("could not connect")
                || low.contains("offline")
                || low.contains("timed out")
                || low.contains("-1004")
                || low.contains("-1009")
        }()
        guard isLocalNetworkOrConnIssue else { return rawDesc }
        return "\(rawDesc)\n排障建议：① 请检查 iPad「设置 → 隐私与安全性 → 本地网络 → ExamPad」是否开启；② 确认电脑端 8788 网关已运行；③ 跨网/校园网建议改用 Tailscale 100.x 私人内网地址（当前：\(gatewayURL.isEmpty ? "未填写" : gatewayURL)）。"
    }

    public static func isMultimodalUnsupportedError(statusCode: Int, errorText: String) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let low = errorText.lowercased()
        let signals = [
            "invalid_type",
            "deserialize",
            "expected string",
            "expected a string",
            "image",
            "array",
            "unsupported media",
            "vision",
            "image_url",
            "multimodal",
            "unknown variant",
            "does not support image",
            "content must be a string",
            "invalid_request_error"
        ]
        return signals.contains { low.contains($0) }
    }

    public static func isTemperatureUnsupportedError(statusCode: Int, errorText: String) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let low = errorText.lowercased()
        guard low.contains("temperature") else { return false }
        let signals = [
            "only 1",
            "invalid",
            "support",
            "must be",
            "cannot",
            "not allowed",
            "fixed",
            "disallowed"
        ]
        return signals.contains { low.contains($0) }
    }

    public static func formatAPITransportError(_ error: Error, secrets: [String]) -> String {
        let masked = Self.redactSecrets(in: error.localizedDescription, secrets: secrets)
        let nsErr = error as NSError
        if (nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorTimedOut)
            || masked.lowercased().contains("timed out") {
            return "\(masked)（请求等待超时：若使用深度思考模型且含高分辨率图，建议保持前台亮屏或切换高速版如 kimi-k3.1-pro-highspeed）"
        }
        return masked
    }

    private struct SSEAccumulator {
        var contentBuffer = ""
        var reasoningBuffer = ""
        var rawLines: [String] = []
        var sawSSEDataPrefix = false
        var streamErrorMessage: String?

        mutating func consumeLine(_ line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return }
            if rawLines.count < 256 {
                rawLines.append(line)
            }
            guard trimmed.hasPrefix("data:") else { return }
            sawSSEDataPrefix = true
            let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            if payload.isEmpty || payload == "[DONE]" { return }
            guard let jsonData = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                return
            }
            if let errObj = obj["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                streamErrorMessage = msg
                return
            }
            guard let choices = obj["choices"] as? [[String: Any]],
                  let first = choices.first else {
                return
            }
            if let delta = first["delta"] as? [String: Any] {
                if let c = delta["content"] as? String {
                    contentBuffer += c
                } else if let parts = delta["content"] as? [[String: Any]] {
                    for p in parts {
                        if let t = p["text"] as? String { contentBuffer += t }
                    }
                }
                if let r = delta["reasoning_content"] as? String {
                    reasoningBuffer += r
                }
            } else if let msg = first["message"] as? [String: Any] {
                if let c = msg["content"] as? String {
                    contentBuffer += c
                }
                if let r = msg["reasoning_content"] as? String {
                    reasoningBuffer += r
                }
            }
        }

        func resolveText(provider: AIAPIProvider, fallbackParser: (AIAPIProvider, Data) throws -> String) throws -> String {
            let trimmedContent = contentBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedContent.isEmpty {
                return trimmedContent
            }
            let trimmedReasoning = reasoningBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedReasoning.isEmpty {
                return trimmedReasoning
            }
            if let streamErrorMessage, !streamErrorMessage.isEmpty {
                throw AIReviewError.invalidResponse(streamErrorMessage)
            }
            if !sawSSEDataPrefix {
                let rawJoined = rawLines.joined(separator: "\n")
                if let rawData = rawJoined.data(using: .utf8) {
                    return try fallbackParser(provider, rawData)
                }
            }
            throw AIReviewError.invalidResponse("OpenAI 流式响应中缺少有效输出内容")
        }
    }

    private func sendSingleAPIAttempt(
        config: AIReviewConfig,
        apiKey: String,
        messages: [[String: Any]],
        jpegImages: [Data],
        timeoutSec: TimeInterval,
        includeTemperature: Bool = true,
        includeStream: Bool = false,
        reasoningEffort: String? = nil
    ) async throws -> HTTPStreamResult {
        do {
            let request = try buildMultiturnAPIRequest(
                config: config,
                apiKey: apiKey,
                messages: messages,
                firstUserJpegImages: jpegImages,
                timeoutSec: timeoutSec,
                includeTemperature: includeTemperature,
                includeStream: includeStream,
                reasoningEffort: reasoningEffort
            )
            if includeStream, let streamingTransport = transport as? StreamingHTTPTransport {
                return try await streamingTransport.sendStream(request)
            } else {
                let (data, http) = try await transport.send(request)
                return .data(data, http)
            }
        } catch let err as AIReviewError {
            throw sanitizeError(err, secret: apiKey)
        } catch {
            throw AIReviewError.invalidResponse(Self.formatAPITransportError(error, secrets: [apiKey]))
        }
    }

    private func performAPIRequest(
        config: AIReviewConfig,
        apiKey: String,
        messages: [[String: Any]],
        jpegImages: [Data],
        timeoutSec: TimeInterval,
        isConnectionTest: Bool = false
    ) async throws -> String {
        let isOpenAICompat = (config.apiProvider == .deepseek || config.apiProvider == .openAICompatible)
        var includeTemperature = true
        var includeStream = isOpenAICompat && (transport is StreamingHTTPTransport)
        var reasoningEffort: String? = (isConnectionTest && Self.isMoonshotK3Series(config.model)) ? "low" : nil
        var activeImages = jpegImages
        var retriedWithoutTemperature = false
        var retriedWithoutStream = false
        var retriedWithoutEffort = false
        var usedTextFallback = false

        while true {
            let result = try await sendSingleAPIAttempt(
                config: config,
                apiKey: apiKey,
                messages: messages,
                jpegImages: activeImages,
                timeoutSec: timeoutSec,
                includeTemperature: includeTemperature,
                includeStream: includeStream,
                reasoningEffort: reasoningEffort
            )

            switch result {
            case .lines(let stream, _):
                var acc = SSEAccumulator()
                do {
                    for try await line in stream {
                        acc.consumeLine(line)
                    }
                } catch {
                    let partial = acc.contentBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !partial.isEmpty {
                        let prefix = usedTextFallback ? "（提示：当前模型暂不支持直接看图，已自动按完整题面文本与作答轨迹完成分析）\n\n" : ""
                        return "\(prefix)\(partial)\n\n（注：流式传输在中途断开，以上为已实时接收到的内容）"
                    }
                    throw AIReviewError.invalidResponse(Self.formatAPITransportError(error, secrets: [apiKey]))
                }
                do {
                    let parsed = try acc.resolveText(provider: config.apiProvider) { prov, rawData in
                        try parseResponseText(provider: prov, data: rawData)
                    }
                    if usedTextFallback {
                        return "（提示：当前模型暂不支持直接看图，已自动按完整题面文本与作答轨迹完成分析）\n\n\(parsed)"
                    }
                    return parsed
                } catch let err as AIReviewError {
                    throw sanitizeError(err, secret: apiKey)
                }

            case .data(let data, let http):
                if (200...299).contains(http.statusCode) {
                    do {
                        let parsed = try parseResponseText(provider: config.apiProvider, data: data)
                        if usedTextFallback {
                            return "（提示：当前模型暂不支持直接看图，已自动按完整题面文本与作答轨迹完成分析）\n\n\(parsed)"
                        }
                        return parsed
                    } catch let err as AIReviewError {
                        throw sanitizeError(err, secret: apiKey)
                    }
                }

                let rawErrText = Self.extractErrorDetail(from: data)
                let lowErr = rawErrText.lowercased()

                if isOpenAICompat,
                   includeTemperature,
                   !retriedWithoutTemperature,
                   Self.isTemperatureUnsupportedError(statusCode: http.statusCode, errorText: rawErrText) {
                    includeTemperature = false
                    retriedWithoutTemperature = true
                    continue
                }

                if isOpenAICompat,
                   reasoningEffort != nil,
                   !retriedWithoutEffort,
                   (http.statusCode == 400 || http.statusCode == 422),
                   lowErr.contains("reasoning_effort") {
                    reasoningEffort = nil
                    retriedWithoutEffort = true
                    continue
                }

                if isOpenAICompat,
                   includeStream,
                   !retriedWithoutStream,
                   (http.statusCode == 400 || http.statusCode == 422),
                   lowErr.contains("stream") {
                    includeStream = false
                    retriedWithoutStream = true
                    continue
                }

                if isOpenAICompat,
                   !activeImages.isEmpty,
                   !usedTextFallback,
                   Self.isMultimodalUnsupportedError(statusCode: http.statusCode, errorText: rawErrText) {
                    activeImages = []
                    usedTextFallback = true
                    continue
                }

                let masked = Self.redactSecrets(in: rawErrText, secrets: [apiKey])
                throw AIReviewError.httpError(statusCode: http.statusCode, message: masked)
            }
        }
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
            let formatted = Self.formatGatewayTransportError(error, gatewayURL: config.gatewayURL, secrets: [token])
            throw AIReviewError.invalidResponse(formatted)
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
