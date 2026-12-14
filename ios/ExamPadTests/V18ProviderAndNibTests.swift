import XCTest
import PencilKit
import UIKit
@testable import ExamPad

private final class V18MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    var handler: ((URLRequest) throws -> (Data, HTTPURLResponse))?
    private(set) var capturedRequests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        capturedRequests.append(request)
        if let handler {
            return try handler(request)
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("{}".utf8), resp)
    }
}

private final class V18MockKeyStore: APIKeyStore, @unchecked Sendable {
    var apiKeys: [AIAPIProvider: String] = [:]
    var gatewayToken: String?

    func saveKey(_ key: String, for provider: AIAPIProvider) throws { apiKeys[provider] = key }
    func loadKey(for provider: AIAPIProvider) -> String? { apiKeys[provider] }
    func deleteKey(for provider: AIAPIProvider) throws { apiKeys.removeValue(forKey: provider) }
    func hasKey(for provider: AIAPIProvider) -> Bool { !(apiKeys[provider]?.isEmpty ?? true) }

    func saveGatewayToken(_ token: String) throws { gatewayToken = token }
    func loadGatewayToken() -> String? { gatewayToken }
    func deleteGatewayToken() throws { gatewayToken = nil }
    func hasGatewayToken() -> Bool { !(gatewayToken?.isEmpty ?? true) }
}

final class V18ProviderAndNibTests: XCTestCase {

    func testDeepSeekProviderDefaultsKeychainSlotAndReasoningModelOmitsTemperature() throws {
        XCTAssertEqual(AIAPIProvider.deepseek.label, "DeepSeek")
        XCTAssertEqual(AIAPIProvider.deepseek.defaultBaseURL, "https://api.deepseek.com/v1")
        XCTAssertEqual(AIAPIProvider.deepseek.defaultModel, "deepseek-chat")
        XCTAssertEqual(AIAPIProvider.deepseek.suggestedModels, ["deepseek-chat", "deepseek-reasoner"])

        let helper = KeychainHelper()
        XCTAssertEqual(helper.accountName(for: .deepseek), "ai_api_key_deepseek")
        XCTAssertNotEqual(helper.accountName(for: .deepseek), helper.accountName(for: .openAICompatible))

        let service = AIReviewService(transport: V18MockHTTPTransport(), keyStore: V18MockKeyStore())

        // deepseek-chat 应保留 temperature
        let chatCfg = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .deepseek,
            baseURL: "https://api.deepseek.com/v1",
            model: "deepseek-chat"
        )
        let chatReq = try service.buildURLRequest(
            config: chatCfg,
            apiKey: "sk-ds-test-111",
            prompt: "你好",
            jpegImages: []
        )
        XCTAssertEqual(chatReq.url?.absoluteString, "https://api.deepseek.com/v1/chat/completions")
        XCTAssertEqual(chatReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-ds-test-111")
        let chatBody = try JSONSerialization.jsonObject(with: try XCTUnwrap(chatReq.httpBody)) as! [String: Any]
        XCTAssertEqual(chatBody["model"] as? String, "deepseek-chat")
        XCTAssertNotNil(chatBody["temperature"])

        // deepseek-reasoner / o3-mini / o4-mini 应跳过 temperature
        for reasoningModel in ["deepseek-reasoner", "o3-mini", "o4-mini", "o1"] {
            let reasonCfg = AIReviewConfig(
                preferredMode: .apiDirect,
                apiProvider: .deepseek,
                baseURL: "https://api.deepseek.com/v1",
                model: reasoningModel
            )
            let req = try service.buildURLRequest(
                config: reasonCfg,
                apiKey: "sk-ds-test-111",
                prompt: "请推理",
                jpegImages: []
            )
            let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as! [String: Any]
            XCTAssertNil(body["temperature"], "\(reasoningModel) 不应发送 temperature")
        }
    }

    func testMultimodal400FallsBackToTextOnlyRetryAndSupportsReasoningContentFallback() async throws {
        let transport = V18MockHTTPTransport()
        let keyStore = V18MockKeyStore()
        let service = AIReviewService(transport: transport, keyStore: keyStore)
        let cfg = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .deepseek,
            baseURL: "https://api.deepseek.com/v1",
            model: "deepseek-reasoner"
        )

        var callIdx = 0
        transport.handler = { req in
            callIdx += 1
            let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as! [String: Any]
            let msgs = try XCTUnwrap(body["messages"] as? [[String: Any]])
            if callIdx == 1 {
                // 首次携带图片：数组 content
                XCTAssertTrue(msgs.first?["content"] is [[String: Any]])
                let errJson = #"{"error":{"message":"unknown variant `image_url`, expected `text`","type":"invalid_request_error"}}"#
                let resp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (Data(errJson.utf8), resp)
            } else {
                // 自动降级纯文本重试：字符串 content 且无 temperature
                XCTAssertTrue(msgs.first?["content"] is String)
                XCTAssertNil(body["temperature"])
                let okJson = #"{"choices":[{"message":{"content":"","reasoning_content":"先算基期比重再对比 a-b，选 A。"}}]}"#
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(okJson.utf8), resp)
            }
        }

        let fakeJpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let reply = try await service.analyzeWithAPI(
            config: cfg,
            apiKey: "sk-ds-secret",
            prompt: "第 1 题完整文本与笔迹轨迹",
            jpegImages: [fakeJpeg]
        )

        XCTAssertEqual(transport.capturedRequests.count, 2)
        XCTAssertTrue(reply.contains("当前模型暂不支持直接看图"))
        XCTAssertTrue(reply.contains("先算基期比重再对比 a-b，选 A。"))
    }

    func testFetchAvailableModelsOpenAIDeepSeekAndGeminiWithSecretRedaction() async throws {
        let transport = V18MockHTTPTransport()
        let keyStore = V18MockKeyStore()
        let service = AIReviewService(transport: transport, keyStore: keyStore)

        // 1. DeepSeek / OpenAI 兼容 /models（剥离 /chat/completions 后缀 + 去重排序）
        transport.handler = { req in
            XCTAssertEqual(req.httpMethod, "GET")
            XCTAssertEqual(req.url?.absoluteString, "https://api.deepseek.com/v1/models")
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-ds-list-999")
            let json = """
            {"object":"list","data":[{"id":"deepseek-reasoner"},{"id":"deepseek-chat"},{"id":"deepseek-chat"},{"id":"deepseek-v4"}]}
            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(json.utf8), resp)
        }
        let dsCfg = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .deepseek,
            baseURL: "https://api.deepseek.com/v1/chat/completions",
            model: "deepseek-chat"
        )
        let dsModels = try await service.fetchAvailableModels(config: dsCfg, apiKey: "sk-ds-list-999")
        XCTAssertEqual(dsModels, ["deepseek-chat", "deepseek-reasoner", "deepseek-v4"])

        // 2. Gemini 原生 /models（x-goog-api-key 请求头 + 剥离 models/ 前缀 + 过滤 generateContent）
        transport.handler = { req in
            XCTAssertEqual(req.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models")
            XCTAssertEqual(req.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-secret-888")
            XCTAssertFalse(req.url?.absoluteString.contains("AIza") ?? true)
            let json = """
            {
              "models": [
                {"name": "models/embedding-001", "supportedGenerationMethods": ["embedContent"]},
                {"name": "models/gemini-2.5-pro", "supportedGenerationMethods": ["generateContent"]},
                {"name": "models/gemini-3.0-flash", "supportedGenerationMethods": ["generateContent"]}
              ]
            }
            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(json.utf8), resp)
        }
        let gemCfg = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent",
            model: "gemini-2.5-flash"
        )
        let gemModels = try await service.fetchAvailableModels(config: gemCfg, apiKey: "AIza-secret-888")
        XCTAssertEqual(gemModels, ["gemini-2.5-pro", "gemini-3.0-flash"])

        // 3. 失败时必须脱敏 API Key
        transport.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data("invalid key sk-ds-leak-4567".utf8), resp)
        }
        do {
            _ = try await service.fetchAvailableModels(config: dsCfg, apiKey: "sk-ds-leak-4567")
            XCTFail("Expected HTTP 401 error")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("sk-ds-leak-4567"))
            XCTAssertTrue(error.localizedDescription.contains("***"))
        }
    }

    func testConfigPerProviderMemoryPersistenceAndLegacyBackwardCompatibility() throws {
        let suiteName = "exampad_v18_cfg_\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 旧版配置（无 providerBaseURLs / providerModels / recentCustomModels）无缝解码
        let legacyJson = """
        {"preferredMode":"apiDirect","apiProvider":"geminiNative","baseURL":"https://generativelanguage.googleapis.com/v1beta","model":"gemini-2.5-pro","gatewayURL":"http://192.168.0.2:8788","cliBackend":"codex","pauseThresholdSec":45}
        """
        defaults.set(Data(legacyJson.utf8), forKey: AIReviewConfig.storageKey)
        var cfg = AIReviewConfig.loadSaved(defaults: defaults)
        XCTAssertEqual(cfg.apiProvider, .geminiNative)
        XCTAssertEqual(cfg.model, "gemini-2.5-pro")

        // 切换到 DeepSeek 填写未来自定义新模型，再切回 Gemini 又切回 DeepSeek，模型与历史应保留
        cfg.switchProvider(to: .deepseek)
        XCTAssertEqual(cfg.baseURL, "https://api.deepseek.com/v1")
        cfg.model = "deepseek-v4"
        cfg.save(to: defaults)

        cfg.switchProvider(to: .openAICompatible)
        cfg.baseURL = "https://openrouter.ai/api/v1"
        cfg.model = "gpt-6"
        cfg.save(to: defaults)

        cfg.switchProvider(to: .deepseek)
        XCTAssertEqual(cfg.model, "deepseek-v4")
        XCTAssertTrue(cfg.customModels(for: .deepseek).contains("deepseek-v4"))

        cfg.switchProvider(to: .geminiNative)
        XCTAssertEqual(cfg.model, "gemini-2.5-pro")

        let reloaded = AIReviewConfig.loadSaved(defaults: defaults)
        XCTAssertEqual(reloaded.providerModels[AIAPIProvider.openAICompatible.rawValue], "gpt-6")
        XCTAssertEqual(reloaded.providerModels[AIAPIProvider.deepseek.rawValue], "deepseek-v4")
    }

    @MainActor
    func testPenNibStyleMappingPersistenceStrokeProfilesAndZeroJSONLPollution() throws {
        let suiteName = "exampad_v18_nib_\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 默认值应为 .pen（轻笔锋）
        XCTAssertEqual(PenNibStyle.loadSaved(defaults: defaults), .pen)

        PenNibStyle.monoline.save(to: defaults)
        XCTAssertEqual(PenNibStyle.loadSaved(defaults: defaults), .monoline)
        PenNibStyle.fountainPen.save(to: defaults)
        XCTAssertEqual(PenNibStyle.loadSaved(defaults: defaults), .fountainPen)

        let palette = AppTheme.palette(for: .light)
        XCTAssertEqual(InfiniteExamCanvasView.makeInkingTool(slot: .fine, palette: palette, nibStyle: .monoline).inkType, .monoline)
        XCTAssertEqual(InfiniteExamCanvasView.makeInkingTool(slot: .bold, palette: palette, nibStyle: .pen).inkType, .pen)
        XCTAssertEqual(InfiniteExamCanvasView.makeInkingTool(slot: .fine, palette: palette, nibStyle: .fountainPen).inkType, .fountainPen)
        XCTAssertEqual(InfiniteExamCanvasView.makeInkingTool(slot: .highlighter, palette: palette, nibStyle: .monoline).inkType, .marker)

        let store = SessionStore(mode: .practice, timeLimitMs: nil)
        let samples = [
            StrokeSample(ts: 1000, x: 700, y: 200, f: 0.25),
            StrokeSample(ts: 1020, x: 720, y: 204, f: 0.85),
            StrokeSample(ts: 1040, x: 745, y: 208, f: 1.20),
            StrokeSample(ts: 1060, x: 770, y: 210, f: 0.90),
            StrokeSample(ts: 1080, x: 795, y: 214, f: 0.20)
        ]
        let style = PenSlot.bold.defaultStyle(boldColorHex: "#1d4ed8")
        XCTAssertTrue(store.addStroke(samples: samples, style: style).isOK)
        let rec = try XCTUnwrap(store.state.activeStrokes.first)

        // 无笔锋：所有点线宽完全等宽（4.2）
        let monoStroke = try XCTUnwrap(InfiniteExamCanvasView.buildPKStroke(from: rec, style: style, palette: palette, nibStyle: .monoline))
        XCTAssertEqual(monoStroke.ink.inkType, .monoline)
        XCTAssertEqual(monoStroke.path[0].size.width, monoStroke.path[2].size.width, accuracy: 0.001)
        XCTAssertEqual(monoStroke.path[4].size.width, monoStroke.path[2].size.width, accuracy: 0.001)

        // 轻笔锋：微锥度，幅度明显小于钢笔锋
        let penStroke = try XCTUnwrap(InfiniteExamCanvasView.buildPKStroke(from: rec, style: style, palette: palette, nibStyle: .pen))
        XCTAssertEqual(penStroke.ink.inkType, .pen)
        XCTAssertLessThan(penStroke.path[0].size.width, penStroke.path[2].size.width)

        // 钢笔锋：显著提按差
        let fountainStroke = try XCTUnwrap(InfiniteExamCanvasView.buildPKStroke(from: rec, style: style, palette: palette, nibStyle: .fountainPen))
        XCTAssertEqual(fountainStroke.ink.inkType, .fountainPen)
        XCTAssertLessThan(fountainStroke.path[0].size.width, penStroke.path[0].size.width)

        // 契约零污染：events.jsonl 不包含笔锋字段
        let jsonl = String(data: try store.exportEventsJsonlData(), encoding: .utf8) ?? ""
        XCTAssertFalse(jsonl.contains("monoline"))
        XCTAssertFalse(jsonl.contains("nibStyle"))
    }
}
