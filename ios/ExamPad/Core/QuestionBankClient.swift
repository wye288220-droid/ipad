import Foundation
import UIKit

/// ExamPad Hub `/api/v1/question-bank/stats` 响应中高频题型统计
public struct QuestionBankTypeStat: Codable, Equatable, Sendable {
    public let questionType: String
    public let count: Int

    enum CodingKeys: String, CodingKey {
        case questionType = "question_type"
        case count
    }
}

/// ExamPad Hub `/api/v1/question-bank/stats` 响应
public struct QuestionBankStatsResponse: Codable, Equatable, Sendable {
    public let available: Bool
    public let rootDirConfigured: Bool
    public let totalPapers: Int
    public let totalQuestions: Int
    public let modules: [String: Int]
    public let questionTypes: [QuestionBankTypeStat]
    public let setupHint: String?

    enum CodingKeys: String, CodingKey {
        case available
        case rootDirConfigured = "root_dir_configured"
        case totalPapers = "total_papers"
        case totalQuestions = "total_questions"
        case modules
        case questionTypes = "question_types"
        case setupHint = "setup_hint"
    }

    public init(
        available: Bool,
        rootDirConfigured: Bool,
        totalPapers: Int,
        totalQuestions: Int,
        modules: [String: Int],
        questionTypes: [QuestionBankTypeStat],
        setupHint: String? = nil
    ) {
        self.available = available
        self.rootDirConfigured = rootDirConfigured
        self.totalPapers = totalPapers
        self.totalQuestions = totalQuestions
        self.modules = modules
        self.questionTypes = questionTypes
        self.setupHint = setupHint
    }
}

/// 来自 ExamPad Hub 本地 ERRRC/xingcezhenti 或离线演示同题型真题条目
public struct BankQuestionItem: Codable, Equatable, Identifiable, Sendable {
    public let qid: String
    public let paperTitle: String
    public let year: Int
    public let region: String
    public let module: String
    public let questionType: String
    public let materialText: String
    public let materialImages: [String]
    public let stem: String
    public let stemImages: [String]
    public let options: [String: String]
    public let answer: String
    public let explanation: String

    public var id: String { qid }

    enum CodingKeys: String, CodingKey {
        case qid
        case paperTitle = "paper_title"
        case year
        case region
        case module
        case questionType = "question_type"
        case materialText = "material_text"
        case materialImages = "material_images"
        case stem
        case stemImages = "stem_images"
        case options
        case answer
        case explanation
    }

    public init(
        qid: String,
        paperTitle: String,
        year: Int,
        region: String,
        module: String,
        questionType: String,
        materialText: String = "",
        materialImages: [String] = [],
        stem: String,
        stemImages: [String] = [],
        options: [String: String],
        answer: String,
        explanation: String = ""
    ) {
        self.qid = qid
        self.paperTitle = paperTitle
        self.year = year
        self.region = region
        self.module = module
        self.questionType = questionType
        self.materialText = materialText
        self.materialImages = materialImages
        self.stem = stem
        self.stemImages = stemImages
        self.options = options
        self.answer = answer
        self.explanation = explanation
    }

    public var answerOption: AnswerOption? {
        let clean = answer.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let first = clean.first else { return nil }
        return AnswerOption(rawValue: String(first))
    }

    public static func decodeDataURLImage(_ raw: String) -> UIImage? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let b64Part: String
        if let commaIdx = trimmed.firstIndex(of: ","), trimmed.lowercased().hasPrefix("data:image") {
            b64Part = String(trimmed[trimmed.index(after: commaIdx)...])
        } else {
            b64Part = trimmed
        }
        guard let data = Data(base64Encoded: b64Part, options: .ignoreUnknownCharacters) else {
            return nil
        }
        return UIImage(data: data)
    }
}

/// ExamPad Hub `/api/v1/question-bank/similar` 响应
public struct SimilarQuestionsResponse: Codable, Equatable, Sendable {
    public let available: Bool
    public let matchedCount: Int
    public let questions: [BankQuestionItem]
    public let setupHint: String?
    public var usedDemoFallback: Bool

    enum CodingKeys: String, CodingKey {
        case available
        case matchedCount = "matched_count"
        case questions
        case setupHint = "setup_hint"
    }

    public init(
        available: Bool,
        matchedCount: Int,
        questions: [BankQuestionItem],
        setupHint: String? = nil,
        usedDemoFallback: Bool = false
    ) {
        self.available = available
        self.matchedCount = matchedCount
        self.questions = questions
        self.setupHint = setupHint
        self.usedDemoFallback = usedDemoFallback
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.available = try c.decode(Bool.self, forKey: .available)
        self.matchedCount = try c.decodeIfPresent(Int.self, forKey: .matchedCount) ?? 0
        self.questions = try c.decodeIfPresent([BankQuestionItem].self, forKey: .questions) ?? []
        self.setupHint = try c.decodeIfPresent(String.self, forKey: .setupHint)
        self.usedDemoFallback = false
    }
}

public enum QuestionBankClientError: LocalizedError, Equatable {
    case emptyGatewayURL
    case invalidGatewayURL(String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .emptyGatewayURL:
            return "未配置 ExamPad Hub 地址，请先在「模型与记忆」填写电脑局域网网关地址。"
        case .invalidGatewayURL(let raw):
            return "无效的 ExamPad Hub 地址：\(raw)"
        case .httpError(let code, let msg):
            return "真题库请求失败 (HTTP \(code))：\(msg)"
        case .invalidResponse(let detail):
            return "真题库响应解析失败：\(detail)"
        }
    }
}

/// 对接 ExamPad Hub 本地 `ERRRC/xingcezhenti` 接口的异步客户端（复用 gatewayURL 与 Keychain Bearer Token，支持离线 mock HTTPTransport）
public final class QuestionBankClient: Sendable {
    private let transport: HTTPTransport
    private let keyStore: APIKeyStore
    private let decoder = JSONDecoder()

    public init(
        transport: HTTPTransport = URLSessionHTTPTransport(),
        keyStore: APIKeyStore = KeychainHelper()
    ) {
        self.transport = transport
        self.keyStore = keyStore
    }

    public static func buildEndpointURL(gatewayURL: String, path: String) throws -> URL {
        let trimmed = gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw QuestionBankClientError.emptyGatewayURL
        }
        let cleaned = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: "\(cleaned)\(normalizedPath)"),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw QuestionBankClientError.invalidGatewayURL(trimmed)
        }
        return url
    }

    public func buildStatsRequest(
        gatewayURL: String,
        bearerToken: String,
        timeoutSec: TimeInterval = 8.0
    ) throws -> URLRequest {
        let url = try Self.buildEndpointURL(gatewayURL: gatewayURL, path: "/api/v1/question-bank/stats")
        var req = URLRequest(url: url, timeoutInterval: timeoutSec)
        req.httpMethod = "GET"
        let cleanToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    public func buildSimilarRequest(
        module: String?,
        questionType: String?,
        keywords: [String] = [],
        excludeQids: [String] = [],
        count: Int = 3,
        includeImages: Bool = true,
        gatewayURL: String,
        bearerToken: String,
        timeoutSec: TimeInterval = 15.0
    ) throws -> URLRequest {
        let url = try Self.buildEndpointURL(gatewayURL: gatewayURL, path: "/api/v1/question-bank/similar")
        var req = URLRequest(url: url, timeoutInterval: timeoutSec)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let cleanToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = [
            "module": module ?? "",
            "question_type": questionType ?? "",
            "keywords": keywords,
            "exclude_qids": excludeQids,
            "count": max(1, min(10, count)),
            "include_images": includeImages
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return req
    }

    public func fetchStats(
        config: AIReviewConfig = AIReviewConfig.loadSaved(),
        bearerTokenOverride: String? = nil
    ) async throws -> QuestionBankStatsResponse {
        let token = bearerTokenOverride ?? keyStore.loadGatewayToken() ?? ""
        let req = try buildStatsRequest(gatewayURL: config.gatewayURL, bearerToken: token)
        let (data, http) = try await transport.send(req)
        guard (200...299).contains(http.statusCode) else {
            let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let masked = AIReviewService.redactSecrets(in: raw.isEmpty ? "HTTP \(http.statusCode)" : String(raw.prefix(240)), secrets: [token])
            throw QuestionBankClientError.httpError(statusCode: http.statusCode, message: masked)
        }
        do {
            return try decoder.decode(QuestionBankStatsResponse.self, from: data)
        } catch {
            throw QuestionBankClientError.invalidResponse(error.localizedDescription)
        }
    }

    public func fetchSimilarQuestions(
        module: String?,
        questionType: String?,
        keywords: [String] = [],
        excludeQids: [String] = [],
        count: Int = 3,
        includeImages: Bool = true,
        config: AIReviewConfig = AIReviewConfig.loadSaved(),
        bearerTokenOverride: String? = nil,
        useDemoFallbackOnUnavailable: Bool = false
    ) async throws -> SimilarQuestionsResponse {
        let token = bearerTokenOverride ?? keyStore.loadGatewayToken() ?? ""
        do {
            let req = try buildSimilarRequest(
                module: module,
                questionType: questionType,
                keywords: keywords,
                excludeQids: excludeQids,
                count: count,
                includeImages: includeImages,
                gatewayURL: config.gatewayURL,
                bearerToken: token
            )
            let (data, http) = try await transport.send(req)
            guard (200...299).contains(http.statusCode) else {
                let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let masked = AIReviewService.redactSecrets(in: raw.isEmpty ? "HTTP \(http.statusCode)" : String(raw.prefix(240)), secrets: [token])
                throw QuestionBankClientError.httpError(statusCode: http.statusCode, message: masked)
            }
            var decoded = try decoder.decode(SimilarQuestionsResponse.self, from: data)
            if (!decoded.available || decoded.questions.isEmpty) && useDemoFallbackOnUnavailable {
                let demo = Self.builtInDemoQuestions(
                    module: module,
                    questionType: questionType,
                    excludeQids: excludeQids,
                    count: count
                )
                return SimilarQuestionsResponse(
                    available: true,
                    matchedCount: demo.count,
                    questions: demo,
                    setupHint: decoded.setupHint ?? "当前未挂载本地 D:\\xingcezhenti 真题库，已启用内置同题型合成训练样题供闭环练习。",
                    usedDemoFallback: true
                )
            }
            return decoded
        } catch {
            if useDemoFallbackOnUnavailable {
                let demo = Self.builtInDemoQuestions(
                    module: module,
                    questionType: questionType,
                    excludeQids: excludeQids,
                    count: count
                )
                return SimilarQuestionsResponse(
                    available: true,
                    matchedCount: demo.count,
                    questions: demo,
                    setupHint: "未连接本地 ExamPad Hub（或未挂载 xingcezhenti），已切入内置同题型演练题。在电脑执行 git clone https://github.com/ERRRC/xingcezhenti D:\\xingcezhenti 并启动 Hub 即可召回海量真题。",
                    usedDemoFallback: true
                )
            }
            throw error
        }
    }

    /// 内置 2 道合成同题型演示样题（绝不含 ERRRC/xingcezhenti 仓库原始内容），供离线/模拟器闭环试用
    public static func builtInDemoQuestions(
        module: String?,
        questionType: String?,
        excludeQids: [String] = [],
        count: Int = 2
    ) -> [BankQuestionItem] {
        let resolvedType = (questionType?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? questionType!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "两期比重差"

        let sharedMaterial = """
        2025 年全年某省数字经济核心产业实现营业收入 4.86 万亿元，同比增长 12.0%；全省规上工业总营业收入为 24.30 万亿元，同比增长 6.0%。其中，软件与信息技术服务业营收占数字经济核心产业比重达到 38.2%，较上年同期提高 1.4 个百分点；高端芯片制造营收 6,240 亿元，同比增长 18.5%（2023 年基期为 4,800 亿元）。
        """

        let demoPool: [BankQuestionItem] = [
            BankQuestionItem(
                qid: "demo_zl_01",
                paperTitle: "ExamPad 同题型合成演练卷（\(resolvedType)）",
                year: 2026,
                region: "合成演练",
                module: "资料分析",
                questionType: resolvedType,
                materialText: sharedMaterial,
                stem: "2025 年该省数字经济核心产业营收占全省规上工业总营收的比重与 2024 年相比约：",
                options: [
                    "A": "上升约 1.1 个百分点",
                    "B": "下降约 1.1 个百分点",
                    "C": "上升约 2.3 个百分点",
                    "D": "下降约 2.3 个百分点"
                ],
                answer: "A",
                explanation: "部分增速 a=12.0%，整体增速 b=6.0%，a > b 故比重上升；差值 (A/B)*(a-b)/(1+a) = 20% * 6% / 1.12 ≈ 1.07 个百分点，即上升约 1.1 个百分点。"
            ),
            BankQuestionItem(
                qid: "demo_zl_02",
                paperTitle: "ExamPad 同题型合成演练卷（\(resolvedType)）",
                year: 2026,
                region: "合成演练",
                module: "资料分析",
                questionType: resolvedType,
                materialText: sharedMaterial,
                stem: "2024 年该省高端芯片制造实现营业收入最接近多少亿元？（与 2025 年对比分析基期规模）",
                options: [
                    "A": "4,980 亿元",
                    "B": "5,266 亿元",
                    "C": "5,540 亿元",
                    "D": "5,810 亿元"
                ],
                answer: "B",
                explanation: "已知 2025 年为 6,240 亿元，同比增长 18.5%，2024 年基期值 = 6240 / (1 + 18.5%) ≈ 5265.8 亿元，选 B。"
            )
        ]

        let excluded = Set(excludeQids)
        let filtered = demoPool.filter { !excluded.contains($0.qid) }
        let finalList = filtered.isEmpty ? demoPool : filtered
        return Array(finalList.prefix(max(1, count)))
    }
}
