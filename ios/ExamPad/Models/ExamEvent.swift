import Foundation

public enum ExamMode: String, Codable, CaseIterable, Sendable {
    case strictExam = "strict_exam"
    case softExam = "soft_exam"
    case practice = "practice"

    public var label: String {
        switch self {
        case .strictExam: return "严格模考"
        case .softExam: return "软模考"
        case .practice: return "自由刷题"
        }
    }
}

public enum EndReason: String, Codable, Sendable {
    case manual
    case timeout
    case recovered
}

public enum StrokeLayer: String, Codable, Sendable {
    case onQuestion = "on_question"
    case scratch
    case unknown
}

public enum AnswerOption: String, Codable, CaseIterable, Sendable {
    case A, B, C, D, SKIP
}

public enum ExamEventType: String, Codable, Sendable {
    case sessionStart = "session_start"
    case sessionEnd = "session_end"
    case questionSwitch = "question_switch"
    case strokeAdd = "stroke_add"
    case erase
    case undo
    case viewportChange = "viewport_change"
    case answerSelect = "answer_select"
    case audioClip = "audio_clip"
}

/// 单点笔迹采样（严格遵循 events.schema.json 的 additionalProperties: false）
public struct StrokeSample: Codable, Equatable, Sendable {
    public let ts: Int64
    public let x: Double
    public let y: Double
    public let f: Double?
    public let alt: Double?
    public let azi: Double?

    public init(ts: Int64, x: Double, y: Double, f: Double? = nil, alt: Double? = nil, azi: Double? = nil) {
        self.ts = max(0, ts)
        self.x = Self.roundCoord(x)
        self.y = Self.roundCoord(y)
        if let fVal = f, fVal.isFinite, fVal >= 0 {
            self.f = Self.roundMetric(fVal)
        } else {
            self.f = nil
        }
        if let altVal = alt, altVal.isFinite {
            self.alt = Self.roundMetric(altVal)
        } else {
            self.alt = nil
        }
        if let aziVal = azi, aziVal.isFinite {
            self.azi = Self.roundMetric(aziVal)
        } else {
            self.azi = nil
        }
    }

    private static func roundCoord(_ v: Double) -> Double {
        guard v.isFinite else { return 0 }
        return (v * 1000.0).rounded() / 1000.0
    }

    private static func roundMetric(_ v: Double) -> Double {
        (v * 10000.0).rounded() / 10000.0
    }

    private enum CodingKeys: String, CodingKey {
        case ts, x, y, f, alt, azi
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ts, forKey: .ts)
        try container.encode(x.isFinite ? x : 0, forKey: .x)
        try container.encode(y.isFinite ? y : 0, forKey: .y)
        if let fVal = f, fVal.isFinite, fVal >= 0 {
            try container.encode(fVal, forKey: .f)
        }
        if let altVal = alt, altVal.isFinite {
            try container.encode(altVal, forKey: .alt)
        }
        if let aziVal = azi, aziVal.isFinite {
            try container.encode(aziVal, forKey: .azi)
        }
    }
}

public enum ExamEventPayload: Equatable, Sendable {
    case sessionStart(mode: ExamMode, timeLimitMs: Int64?)
    case sessionEnd(reason: EndReason)
    case questionSwitch(fromQuestionId: String?, toQuestionId: String, isRollback: Bool)
    case strokeAdd(strokeId: String, startTs: Int64, endTs: Int64, layer: StrokeLayer, samples: [StrokeSample])
    case erase(eraseId: String, rect: [Double], erasedStrokeIds: [String])
    case undo(targetEventId: String, restoredStrokeIds: [String])
    case viewportChange(zoom: Double, ox: Double, oy: Double)
    case answerSelect(questionId: String, fromOption: AnswerOption?, toOption: AnswerOption?, withinTimeLimit: Bool)
    case audioClip(clipId: String, relPath: String, startTs: Int64, durMs: Int64)
}

/// 严格对齐 schemas/events.schema.json (unevaluatedProperties: false) 的单行事件模型
public struct ExamEvent: Codable, Equatable, Identifiable, Sendable {
    public let schemaVersion: Int
    public let eventId: String
    public let ts: Int64
    public let type: ExamEventType
    public let activeQuestionId: String?
    public let payload: ExamEventPayload

    public var id: String { eventId }

    public init(
        schemaVersion: Int = 1,
        eventId: String,
        ts: Int64,
        activeQuestionId: String?,
        payload: ExamEventPayload
    ) {
        self.schemaVersion = schemaVersion
        self.eventId = eventId
        self.ts = max(0, ts)
        self.activeQuestionId = activeQuestionId
        self.payload = payload
        switch payload {
        case .sessionStart: self.type = .sessionStart
        case .sessionEnd: self.type = .sessionEnd
        case .questionSwitch: self.type = .questionSwitch
        case .strokeAdd: self.type = .strokeAdd
        case .erase: self.type = .erase
        case .undo: self.type = .undo
        case .viewportChange: self.type = .viewportChange
        case .answerSelect: self.type = .answerSelect
        case .audioClip: self.type = .audioClip
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, eventId, ts, type, activeQuestionId
        case mode, timeLimitMs
        case reason
        case fromQuestionId, toQuestionId, isRollback
        case strokeId, startTs, endTs, layer, samples
        case eraseId, rect, erasedStrokeIds
        case targetEventId, restoredStrokeIds
        case zoom, ox, oy
        case questionId, fromOption, toOption, withinTimeLimit
        case clipId, relPath, durMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        let eventId = try c.decode(String.self, forKey: .eventId)
        let ts = try c.decode(Int64.self, forKey: .ts)
        let type = try c.decode(ExamEventType.self, forKey: .type)
        let activeQuestionId = try c.decodeIfPresent(String.self, forKey: .activeQuestionId)

        let payload: ExamEventPayload
        switch type {
        case .sessionStart:
            let mode = try c.decode(ExamMode.self, forKey: .mode)
            let timeLimitMs = try c.decodeIfPresent(Int64.self, forKey: .timeLimitMs)
            payload = .sessionStart(mode: mode, timeLimitMs: timeLimitMs)
        case .sessionEnd:
            let reason = try c.decode(EndReason.self, forKey: .reason)
            payload = .sessionEnd(reason: reason)
        case .questionSwitch:
            let fromId = try c.decodeIfPresent(String.self, forKey: .fromQuestionId)
            let toId = try c.decode(String.self, forKey: .toQuestionId)
            let isRollback = try c.decode(Bool.self, forKey: .isRollback)
            payload = .questionSwitch(fromQuestionId: fromId, toQuestionId: toId, isRollback: isRollback)
        case .strokeAdd:
            let strokeId = try c.decode(String.self, forKey: .strokeId)
            let startTs = try c.decode(Int64.self, forKey: .startTs)
            let endTs = try c.decode(Int64.self, forKey: .endTs)
            let layer = try c.decode(StrokeLayer.self, forKey: .layer)
            let samples = try c.decode([StrokeSample].self, forKey: .samples)
            payload = .strokeAdd(strokeId: strokeId, startTs: startTs, endTs: endTs, layer: layer, samples: samples)
        case .erase:
            let eraseId = try c.decode(String.self, forKey: .eraseId)
            let rect = try c.decode([Double].self, forKey: .rect)
            let erasedStrokeIds = try c.decode([String].self, forKey: .erasedStrokeIds)
            payload = .erase(eraseId: eraseId, rect: rect, erasedStrokeIds: erasedStrokeIds)
        case .undo:
            let targetEventId = try c.decode(String.self, forKey: .targetEventId)
            let restoredStrokeIds = try c.decode([String].self, forKey: .restoredStrokeIds)
            payload = .undo(targetEventId: targetEventId, restoredStrokeIds: restoredStrokeIds)
        case .viewportChange:
            let zoom = try c.decode(Double.self, forKey: .zoom)
            let ox = try c.decode(Double.self, forKey: .ox)
            let oy = try c.decode(Double.self, forKey: .oy)
            payload = .viewportChange(zoom: zoom, ox: ox, oy: oy)
        case .answerSelect:
            let questionId = try c.decode(String.self, forKey: .questionId)
            let fromOption = try c.decodeIfPresent(AnswerOption.self, forKey: .fromOption)
            let toOption = try c.decodeIfPresent(AnswerOption.self, forKey: .toOption)
            let withinTimeLimit = try c.decode(Bool.self, forKey: .withinTimeLimit)
            payload = .answerSelect(questionId: questionId, fromOption: fromOption, toOption: toOption, withinTimeLimit: withinTimeLimit)
        case .audioClip:
            let clipId = try c.decode(String.self, forKey: .clipId)
            let relPath = try c.decode(String.self, forKey: .relPath)
            let startTs = try c.decode(Int64.self, forKey: .startTs)
            let durMs = try c.decode(Int64.self, forKey: .durMs)
            payload = .audioClip(clipId: clipId, relPath: relPath, startTs: startTs, durMs: durMs)
        }

        self.init(
            schemaVersion: schemaVersion,
            eventId: eventId,
            ts: ts,
            activeQuestionId: activeQuestionId,
            payload: payload
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(eventId, forKey: .eventId)
        try c.encode(ts, forKey: .ts)
        try c.encode(type, forKey: .type)
        if let qid = activeQuestionId {
            try c.encode(qid, forKey: .activeQuestionId)
        } else {
            try c.encodeNil(forKey: .activeQuestionId)
        }

        switch payload {
        case .sessionStart(let mode, let timeLimitMs):
            try c.encode(mode, forKey: .mode)
            if let limit = timeLimitMs {
                try c.encode(limit, forKey: .timeLimitMs)
            } else {
                try c.encodeNil(forKey: .timeLimitMs)
            }
        case .sessionEnd(let reason):
            try c.encode(reason, forKey: .reason)
        case .questionSwitch(let fromId, let toId, let isRollback):
            if let fromId {
                try c.encode(fromId, forKey: .fromQuestionId)
            } else {
                try c.encodeNil(forKey: .fromQuestionId)
            }
            try c.encode(toId, forKey: .toQuestionId)
            try c.encode(isRollback, forKey: .isRollback)
        case .strokeAdd(let strokeId, let startTs, let endTs, let layer, let samples):
            try c.encode(strokeId, forKey: .strokeId)
            try c.encode(startTs, forKey: .startTs)
            try c.encode(endTs, forKey: .endTs)
            try c.encode(layer, forKey: .layer)
            try c.encode(samples, forKey: .samples)
        case .erase(let eraseId, let rect, let erasedStrokeIds):
            try c.encode(eraseId, forKey: .eraseId)
            try c.encode(rect, forKey: .rect)
            try c.encode(erasedStrokeIds, forKey: .erasedStrokeIds)
        case .undo(let targetEventId, let restoredStrokeIds):
            try c.encode(targetEventId, forKey: .targetEventId)
            try c.encode(restoredStrokeIds, forKey: .restoredStrokeIds)
        case .viewportChange(let zoom, let ox, let oy):
            try c.encode(zoom, forKey: .zoom)
            try c.encode(ox, forKey: .ox)
            try c.encode(oy, forKey: .oy)
        case .answerSelect(let questionId, let fromOption, let toOption, let withinTimeLimit):
            try c.encode(questionId, forKey: .questionId)
            if let fromOption {
                try c.encode(fromOption, forKey: .fromOption)
            } else {
                try c.encodeNil(forKey: .fromOption)
            }
            if let toOption {
                try c.encode(toOption, forKey: .toOption)
            } else {
                try c.encodeNil(forKey: .toOption)
            }
            try c.encode(withinTimeLimit, forKey: .withinTimeLimit)
        case .audioClip(let clipId, let relPath, let startTs, let durMs):
            try c.encode(clipId, forKey: .clipId)
            try c.encode(relPath, forKey: .relPath)
            try c.encode(startTs, forKey: .startTs)
            try c.encode(durMs, forKey: .durMs)
        }
    }
}

public struct StrokeStyleMeta: Codable, Equatable, Sendable {
    public let slot: String
    public let color: String
    public let width: Double
    public let composite: String

    public init(slot: String, color: String, width: Double, composite: String) {
        self.slot = slot
        self.color = color
        self.width = width
        self.composite = composite
    }
}

public struct LayoutBlock: Codable, Equatable, Sendable {
    public let blockId: String
    public let source: String
    public let pageIndex: Int
    public let canvasRect: [Double]
    public let role: String
    public let passageId: String?
    public let questionIds: [String]

    public init(
        blockId: String,
        source: String,
        pageIndex: Int,
        canvasRect: [Double],
        role: String,
        passageId: String? = nil,
        questionIds: [String] = []
    ) {
        self.blockId = blockId
        self.source = source
        self.pageIndex = pageIndex
        self.canvasRect = canvasRect
        self.role = role
        self.passageId = passageId
        self.questionIds = questionIds
    }

    private enum CodingKeys: String, CodingKey {
        case blockId, source, pageIndex, canvasRect, role, passageId, questionIds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(blockId, forKey: .blockId)
        try c.encode(source, forKey: .source)
        try c.encode(pageIndex, forKey: .pageIndex)
        try c.encode(canvasRect, forKey: .canvasRect)
        try c.encode(role, forKey: .role)
        if let pid = passageId {
            try c.encode(pid, forKey: .passageId)
        } else {
            try c.encodeNil(forKey: .passageId)
        }
        try c.encode(questionIds, forKey: .questionIds)
    }
}

/// session.json 元数据（包含 answerInputMode 与 strokeStyles，与 events.jsonl 隔离）
public struct SessionMeta: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let sessionId: String
    public let mode: ExamMode
    public let answerInputMode: String
    public let startTs: Int64?
    public let endTs: Int64?
    public let timeLimitMs: Int64?
    public let paperHash: String?
    public let paperTitle: String?
    public let layoutMap: [LayoutBlock]
    public let strokeStyles: [String: StrokeStyleMeta]
    public let syncState: String
    public let accumulatedActiveMs: Int64?
    public let isPaused: Bool?
    public let chapterId: String?
    public let chapterTitle: String?

    public init(
        schemaVersion: Int = 1,
        sessionId: String,
        mode: ExamMode,
        answerInputMode: String = "handwriting_ai",
        startTs: Int64?,
        endTs: Int64?,
        timeLimitMs: Int64?,
        paperHash: String?,
        paperTitle: String?,
        layoutMap: [LayoutBlock],
        strokeStyles: [String: StrokeStyleMeta],
        syncState: String = "local_only",
        accumulatedActiveMs: Int64? = nil,
        isPaused: Bool? = nil,
        chapterId: String? = nil,
        chapterTitle: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.sessionId = sessionId
        self.mode = mode
        self.answerInputMode = answerInputMode
        self.startTs = startTs
        self.endTs = endTs
        self.timeLimitMs = timeLimitMs
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.layoutMap = layoutMap
        self.strokeStyles = strokeStyles
        self.syncState = syncState
        self.accumulatedActiveMs = accumulatedActiveMs
        self.isPaused = isPaused
        self.chapterId = chapterId
        self.chapterTitle = chapterTitle
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, sessionId, mode, answerInputMode
        case startTs, endTs, timeLimitMs
        case paperHash, paperTitle, layoutMap, strokeStyles, syncState
        case accumulatedActiveMs, isPaused
        case chapterId, chapterTitle
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(mode, forKey: .mode)
        try c.encode(answerInputMode, forKey: .answerInputMode)
        if let startTs { try c.encode(startTs, forKey: .startTs) } else { try c.encodeNil(forKey: .startTs) }
        if let endTs { try c.encode(endTs, forKey: .endTs) } else { try c.encodeNil(forKey: .endTs) }
        if let timeLimitMs { try c.encode(timeLimitMs, forKey: .timeLimitMs) } else { try c.encodeNil(forKey: .timeLimitMs) }
        if let paperHash { try c.encode(paperHash, forKey: .paperHash) } else { try c.encodeNil(forKey: .paperHash) }
        if let paperTitle { try c.encode(paperTitle, forKey: .paperTitle) } else { try c.encodeNil(forKey: .paperTitle) }
        try c.encode(layoutMap, forKey: .layoutMap)
        try c.encode(strokeStyles, forKey: .strokeStyles)
        try c.encode(syncState, forKey: .syncState)
        if let accumulatedActiveMs { try c.encode(accumulatedActiveMs, forKey: .accumulatedActiveMs) }
        if let isPaused { try c.encode(isPaused, forKey: .isPaused) }
        if let chapterId { try c.encode(chapterId, forKey: .chapterId) }
        if let chapterTitle { try c.encode(chapterTitle, forKey: .chapterTitle) }
    }
}
