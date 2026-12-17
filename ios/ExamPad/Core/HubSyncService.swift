import Foundation
import Combine

/// 同步到 ExamPad Hub 的场次摘要（严格脱敏，无设备敏感路径）
public struct SyncSessionItem: Codable, Equatable, Sendable {
    public let sessionId: String
    public let paperHash: String?
    public let paperTitle: String?
    public let mode: String
    public let status: String
    public let startTs: Int64?
    public let endTs: Int64?
    public let durationSec: Int
    public let eventCount: Int
}

/// 同步到 ExamPad Hub 的单题讨论摘要
public struct SyncThreadItem: Codable, Equatable, Sendable {
    public let id: String
    public let paperHash: String
    public let paperTitle: String
    public let questionLabel: String
    public let updatedAt: Int64
    public let messageCount: Int
    public let lastMessagePreview: String
}

/// 同步到 ExamPad Hub 的书本分章进度（对应 UI 绿圆圈完成计数）
public struct BookChapterProgressItem: Codable, Equatable, Sendable {
    public let paperHash: String
    public let paperTitle: String
    public let chapterId: String
    public let chapterTitle: String
    public let completedCount: Int
}

/// 跨助手（MCP / OpenAPI）消费的结构化、脱敏学习快照（严禁包含任何 API Key 或网关口令）
public struct StudySyncSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let updatedAt: Int64
    public let streakDays: Int
    public let checkedInToday: Bool
    public let totalSessions: Int
    public let totalStudyMinutes: Int
    public let todayCompletedSessions: Int
    public let todayGoalSessions: Int
    public let latestPaperHash: String?
    public let latestPaperTitle: String?
    public let latestQuestionId: String?
    public let dailyHeatmap28d: [HeatmapDayCell]
    public let moduleBreakdown: [ModuleBreakdownItem]
    public let trendSeries: [String: [TrendPoint]]
    public let recentSessions: [SyncSessionItem]
    public let mistakes: [MistakeLedgerEntry]
    public let learnerMemoryMarkdown: String
    public let recentThreads: [SyncThreadItem]
    public let launchUrls: [String: String]
    public let dueReviewCount: Int?
    public let latestAccuracyPercent: Double?
    public let typeMastery: [TypeMasteryRecord]?
    public let voiceDiscussions: [VoiceDiscussionEntry]?
    public let liveDocsSummary: [String: String]?
    public let bookChapterProgress: [BookChapterProgressItem]?
}

public enum HubSyncSettings {
    private static let autoSyncKey = "exam_pad_hub_auto_sync_v1"

    public static func isAutoSyncEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: autoSyncKey) == nil {
            return true
        }
        return defaults.bool(forKey: autoSyncKey)
    }

    public static func setAutoSyncEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: autoSyncKey)
    }
}

public enum HubSyncError: LocalizedError, Equatable {
    case emptyGatewayURL
    case invalidGatewayURL(String)
    case httpError(statusCode: Int, message: String)
    case transportError(String)

    public var errorDescription: String? {
        switch self {
        case .emptyGatewayURL:
            return "未配置 ExamPad Hub / CLI 网关地址"
        case .invalidGatewayURL(let raw):
            return "无效的网关地址：\(raw)"
        case .httpError(let code, let msg):
            return "同步失败 (HTTP \(code))：\(msg)"
        case .transportError(let detail):
            return "网络异常：\(detail)"
        }
    }
}

/// ExamPad -> ExamPad Hub 数据中心异步同步服务（复用了 gatewayURL 与 Keychain Bearer Token）
@MainActor
public final class HubSyncService: ObservableObject {
    public static let shared = HubSyncService()

    private static let lastSyncTsKey = "exam_pad_hub_last_sync_ts_v1"
    private static let lastSyncStatusKey = "exam_pad_hub_last_status_v1"

    @Published public private(set) var isSyncing: Bool = false
    @Published public private(set) var lastSyncTs: Int64?
    @Published public private(set) var lastSyncStatus: String

    private let transport: HTTPTransport
    private let keyStore: APIKeyStore
    private let defaults: UserDefaults

    public init(
        transport: HTTPTransport = URLSessionHTTPTransport(),
        keyStore: APIKeyStore = KeychainHelper(),
        defaults: UserDefaults = .standard
    ) {
        self.transport = transport
        self.keyStore = keyStore
        self.defaults = defaults
        let ts = defaults.object(forKey: Self.lastSyncTsKey) as? Int64
        self.lastSyncTs = ts
        self.lastSyncStatus = defaults.string(forKey: Self.lastSyncStatusKey) ?? "尚未同步（配置网关后自动同步）"
    }

    public static func buildSyncURL(from gatewayURL: String) throws -> URL {
        let trimmed = gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw HubSyncError.emptyGatewayURL
        }
        let cleaned = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        let endpoint = "\(cleaned)/api/v1/sync"
        guard let url = URL(string: endpoint),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw HubSyncError.invalidGatewayURL(trimmed)
        }
        return url
    }

    public static func buildMCPAddress(from gatewayURL: String) -> String {
        let trimmed = gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "http://<电脑局域网或Tailscale 100.x IP>:8788/mcp"
        }
        let cleaned = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        return "\(cleaned)/mcp"
    }

    public nonisolated static func buildSnapshot(
        papers: [PaperRecord],
        snapshots: [SessionSnapshot],
        ledger: [MistakeLedgerEntry],
        threads: [QuestionChatThread],
        learnerMemoryMarkdown: String,
        latestQuestionId: String? = nil,
        dueReviewCount: Int? = nil,
        latestAccuracyPercent: Double? = nil,
        typeMastery: [TypeMasteryRecord]? = nil,
        voiceDiscussions: [VoiceDiscussionEntry]? = nil,
        liveDocsSummary: [String: String]? = nil,
        now: Date = Date()
    ) -> StudySyncSnapshot {
        let metrics = StudyDashboardMetrics.compute(
            snapshots: snapshots,
            ledger: ledger,
            now: now
        )
        let cal = StudyDashboardMetrics.defaultCalendar
        let dayFmt = StudyDashboardMetrics.makeDateFormatter(format: "yyyy-MM-dd", calendar: cal)
        let todayKey = dayFmt.string(from: cal.startOfDay(for: now))
        let todayDone = snapshots.filter { snap in
            let anchor = snap.session.endTs ?? snap.updatedAt
            let d = Date(timeIntervalSince1970: TimeInterval(anchor) / 1000.0)
            return dayFmt.string(from: cal.startOfDay(for: d)) == todayKey && snap.session.endTs != nil
        }.count

        let sortedSnaps = snapshots.sorted { $0.updatedAt > $1.updatedAt }
        let latestSnap = sortedSnaps.first
        let latestPaper = papers.sorted { $0.addedAt > $1.addedAt }.first

        let resolvedPaperHash = latestSnap?.session.paperHash ?? latestPaper?.paperHash
        let resolvedPaperTitle = latestSnap?.session.paperTitle ?? latestPaper?.paperTitle
        let resolvedQuestion = latestQuestionId
            ?? latestSnap?.events.reversed().compactMap(\.activeQuestionId).first
            ?? latestSnap?.questionIds.first

        var trendStringDict: [String: [TrendPoint]] = [:]
        for (kind, pts) in metrics.trendSeries {
            trendStringDict[kind.rawValue] = pts
        }

        let syncSessions: [SyncSessionItem] = sortedSnaps.prefix(20).map { snap in
            SyncSessionItem(
                sessionId: snap.session.sessionId,
                paperHash: snap.session.paperHash,
                paperTitle: snap.session.paperTitle,
                mode: snap.session.mode.rawValue,
                status: snap.session.endTs != nil ? "已完成" : "进行中",
                startTs: snap.session.startTs,
                endTs: snap.session.endTs,
                durationSec: StudyDashboardMetrics.estimateSessionDurationSec(snap),
                eventCount: snap.events.count
            )
        }

        let syncThreads: [SyncThreadItem] = threads.sorted { $0.updatedAt > $1.updatedAt }.prefix(20).map { t in
            let previewRaw = t.messages.last?.content ?? ""
            let preview = String(previewRaw.replacingOccurrences(of: "\n", with: " ").prefix(120))
            return SyncThreadItem(
                id: t.id,
                paperHash: t.paperHash,
                paperTitle: t.paperTitle,
                questionLabel: t.questionLabel,
                updatedAt: t.updatedAt,
                messageCount: t.messages.count,
                lastMessagePreview: preview
            )
        }

        let openLatestURL = DeepLinkRouter.buildURL(
            for: .openPaper(paperHash: resolvedPaperHash, questionId: resolvedQuestion, openChat: true)
        ).absoluteString

        var chapterProgress: [BookChapterProgressItem] = []
        for p in papers where !p.chapters.isEmpty {
            for ch in p.chapters.sorted(by: { $0.orderIndex < $1.orderIndex }) {
                let doneCount = snapshots.filter { snap in
                    snap.session.paperHash == p.paperHash
                        && snap.session.chapterId == ch.id
                        && snap.session.endTs != nil
                }.count
                chapterProgress.append(BookChapterProgressItem(
                    paperHash: p.paperHash,
                    paperTitle: p.paperTitle,
                    chapterId: ch.id,
                    chapterTitle: ch.title,
                    completedCount: doneCount
                ))
            }
        }

        return StudySyncSnapshot(
            schemaVersion: 1,
            updatedAt: Int64((now.timeIntervalSince1970 * 1000.0).rounded()),
            streakDays: metrics.streakDays,
            checkedInToday: metrics.checkedInToday,
            totalSessions: metrics.totalSessions,
            totalStudyMinutes: max(0, Int((Double(metrics.totalStudyDurationSec) / 60.0).rounded())),
            todayCompletedSessions: todayDone,
            todayGoalSessions: 1,
            latestPaperHash: resolvedPaperHash,
            latestPaperTitle: resolvedPaperTitle,
            latestQuestionId: resolvedQuestion,
            dailyHeatmap28d: metrics.heatmapDays,
            moduleBreakdown: metrics.moduleBreakdowns,
            trendSeries: trendStringDict,
            recentSessions: syncSessions,
            mistakes: Array(ledger.prefix(60)),
            learnerMemoryMarkdown: learnerMemoryMarkdown,
            recentThreads: syncThreads,
            launchUrls: [
                "continue": DeepLinkRouter.buildURL(for: .continueLast).absoluteString,
                "today": DeepLinkRouter.buildURL(for: .todayTask).absoluteString,
                "latestQuestion": openLatestURL,
                "dashboard": DeepLinkRouter.buildURL(for: .dashboard).absoluteString
            ],
            dueReviewCount: dueReviewCount,
            latestAccuracyPercent: latestAccuracyPercent,
            typeMastery: typeMastery,
            voiceDiscussions: voiceDiscussions,
            liveDocsSummary: liveDocsSummary,
            bookChapterProgress: chapterProgress.isEmpty ? nil : chapterProgress
        )
    }

    public func buildSyncRequest(
        snapshot: StudySyncSnapshot,
        gatewayURL: String,
        bearerToken: String,
        timeoutSec: TimeInterval = 3.5
    ) throws -> URLRequest {
        let url = try Self.buildSyncURL(from: gatewayURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(snapshot)

        var req = URLRequest(url: url, timeoutInterval: timeoutSec)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let cleanToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = payload
        return req
    }

    @discardableResult
    public func syncNow(
        library: PaperLibrary,
        memoryStore: LearningMemoryStore,
        config: AIReviewConfig = AIReviewConfig.loadSaved(),
        bearerToken: String? = nil,
        latestQuestionId: String? = nil,
        dueReviewCount: Int? = nil,
        latestAccuracyPercent: Double? = nil,
        typeMasteryStore: TypeMasteryStore? = nil,
        now: Date = Date()
    ) async -> Result<String, Error> {
        let token = bearerToken ?? keyStore.loadGatewayToken() ?? ""
        let resolvedTypeStore = typeMasteryStore ?? TypeMasteryStore.shared
        let liveSummary = LiveDocsStore.shared.buildSyncSummaryDictionary()
        let snapshot = Self.buildSnapshot(
            papers: library.papers,
            snapshots: library.loadAllSessionSnapshots(),
            ledger: memoryStore.ledger,
            threads: memoryStore.threads,
            learnerMemoryMarkdown: memoryStore.learnerMemoryMarkdown,
            latestQuestionId: latestQuestionId,
            dueReviewCount: dueReviewCount,
            latestAccuracyPercent: latestAccuracyPercent,
            typeMastery: resolvedTypeStore.records,
            voiceDiscussions: Array(resolvedTypeStore.voiceDiscussions.prefix(60)),
            liveDocsSummary: liveSummary,
            now: now
        )

        isSyncing = true
        defer { isSyncing = false }

        do {
            let req = try buildSyncRequest(snapshot: snapshot, gatewayURL: config.gatewayURL, bearerToken: token)
            let (data, http) = try await transport.send(req)
            guard (200...299).contains(http.statusCode) else {
                let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let masked = AIReviewService.redactSecrets(in: raw.isEmpty ? "HTTP \(http.statusCode)" : String(raw.prefix(240)), secrets: [token])
                let err = HubSyncError.httpError(statusCode: http.statusCode, message: masked)
                recordStatus("同步失败：\(masked)")
                return .failure(err)
            }
            let ts = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
            lastSyncTs = ts
            defaults.set(ts, forKey: Self.lastSyncTsKey)
            let okText = "已同步 \(snapshot.totalSessions) 场 · \(snapshot.mistakes.count) 条记忆"
            recordStatus(okText)
            return .success(okText)
        } catch let syncErr as HubSyncError {
            recordStatus(syncErr.localizedDescription)
            return .failure(syncErr)
        } catch {
            let formatted = AIReviewService.formatGatewayTransportError(error, gatewayURL: config.gatewayURL, secrets: [token])
            let wrapped = HubSyncError.transportError(formatted)
            recordStatus("同步异常：\(formatted)")
            return .failure(wrapped)
        }
    }

    public func triggerAutoSyncIfEnabled(
        library: PaperLibrary,
        memoryStore: LearningMemoryStore,
        latestQuestionId: String? = nil,
        dueReviewCount: Int? = nil,
        latestAccuracyPercent: Double? = nil,
        typeMasteryStore: TypeMasteryStore? = nil
    ) {
        guard HubSyncSettings.isAutoSyncEnabled(defaults: defaults) else { return }
        if ProcessInfo.processInfo.arguments.contains("-UITestV17SeedDemo") { return }
        let cfg = AIReviewConfig.loadSaved()
        guard !cfg.gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let resolvedTypeStore = typeMasteryStore ?? TypeMasteryStore.shared
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.syncNow(
                library: library,
                memoryStore: memoryStore,
                config: cfg,
                latestQuestionId: latestQuestionId,
                dueReviewCount: dueReviewCount,
                latestAccuracyPercent: latestAccuracyPercent,
                typeMasteryStore: resolvedTypeStore
            )
        }
    }

    private func recordStatus(_ status: String) {
        lastSyncStatus = status
        defaults.set(status, forKey: Self.lastSyncStatusKey)
    }
}
