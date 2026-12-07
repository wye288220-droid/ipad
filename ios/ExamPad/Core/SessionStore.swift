import Foundation
import Combine

public struct ActiveStrokeRecord: Equatable, Sendable {
    public let eventId: String
    public let strokeId: String
    public let startTs: Int64
    public let endTs: Int64
    public let layer: StrokeLayer
    public let samples: [StrokeSample]
}

public struct ReplayedSessionState: Sendable {
    public var strokesById: [String: ActiveStrokeRecord] = [:]
    public var activeStrokeOrder: [String] = []
    public var activeStrokeSet: Set<String> = []
    public var eraseById: [String: (eventId: String, erasedStrokeIds: [String])] = [:]
    public var undoneTargetIds: Set<String> = []
    public var undoStack: [ExamEvent] = []
    public var answers: [String: AnswerOption] = [:]
    public var activeQuestionId: String? = nil
    public var started: Bool = false
    public var ended: Bool = false
    public var endReason: EndReason? = nil
    public var mode: ExamMode = .strictExam
    public var timeLimitMs: Int64? = nil

    public var activeStrokes: [ActiveStrokeRecord] {
        activeStrokeOrder.compactMap { sid in
            activeStrokeSet.contains(sid) ? strokesById[sid] : nil
        }
    }
}

public enum SessionMutationResult: Equatable, Sendable {
    case ok(ExamEvent)
    case rejected(String)

    public var event: ExamEvent? {
        if case .ok(let ev) = self { return ev }
        return nil
    }

    public var isOK: Bool {
        if case .ok = self { return true }
        return false
    }
}

public struct FlushResult: Equatable, Sendable {
    public let flushed: Int
    public let totalSaved: Int
    public let throttled: Bool
}

/// 严格对齐 events.schema.json 的原生 SessionStore（单调时钟、三模式、静默落笔开考、软删除/撤销重放、30s 落盘恢复）
@MainActor
public final class SessionStore: ObservableObject {
    public typealias ClockFn = () -> Int64

    private let nowWallMsFn: ClockFn
    private let nowMonoMsFn: ClockFn
    public let persistence: SessionPersistence

    @Published public private(set) var sessionId: String
    @Published public var mode: ExamMode
    @Published public var timeLimitMs: Int64?
    @Published public private(set) var paperHash: String?
    @Published public private(set) var paperTitle: String?
    @Published public private(set) var layoutMap: [LayoutBlock]
    @Published public private(set) var questionIds: [String]
    @Published public private(set) var strokeStyles: [String: StrokeStyleMeta]

    @Published public private(set) var startTs: Int64?
    @Published public private(set) var endTs: Int64?
    @Published public private(set) var events: [ExamEvent] = []
    @Published public private(set) var activeQuestionId: String
    @Published public private(set) var locked: Bool = false
    @Published public private(set) var ended: Bool = false
    @Published public private(set) var state: ReplayedSessionState = ReplayedSessionState()

    // 当前活跃试卷的 PDFKit 长卷切片与二进制（UI 视图使用）
    @Published public var loadedPDF: LoadedPDFPaper?

    private var monoStartMs: Int64?
    private var lastTs: Int64 = 0
    private var eventSeq: Int = 0
    private var strokeSeq: Int = 0
    private var eraseSeq: Int = 0
    private var flushedCount: Int = 0
    private var lastFlushAtTs: Int64?

    public init(
        sessionId: String? = nil,
        mode: ExamMode = .strictExam,
        timeLimitMs: Int64? = 120 * 60 * 1000,
        paperHash: String? = nil,
        paperTitle: String? = nil,
        layoutMap: [LayoutBlock] = [],
        questionIds: [String]? = nil,
        strokeStyles: [String: StrokeStyleMeta] = [:],
        persistence: SessionPersistence = InMemorySessionPersistence(),
        nowWallMsFn: @escaping ClockFn = { Int64((Date().timeIntervalSince1970 * 1000.0).rounded()) },
        nowMonoMsFn: @escaping ClockFn = { Int64((ProcessInfo.processInfo.systemUptime * 1000.0).rounded()) }
    ) {
        self.nowWallMsFn = nowWallMsFn
        self.nowMonoMsFn = nowMonoMsFn
        self.persistence = persistence
        self.mode = mode
        self.timeLimitMs = mode == .practice ? nil : max(1000, timeLimitMs ?? 120 * 60 * 1000)
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.layoutMap = layoutMap
        let initialQ = (questionIds?.isEmpty == false) ? questionIds! : ["q001"]
        self.questionIds = initialQ
        self.strokeStyles = strokeStyles
        self.activeQuestionId = initialQ[0]
        self.sessionId = sessionId ?? Self.generateSessionId(nowWallMs: nowWallMsFn())
    }

    public nonisolated static func generateSessionId(nowWallMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(nowWallMs) / 1000.0)
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let rand = Int.random(in: 0..<1000)
        return String(format: "s_%@_%03d", fmt.string(from: date), rand)
    }

    public func configureMode(_ newMode: ExamMode, minutes: Int? = nil) {
        guard startTs == nil else { return }
        mode = newMode
        if newMode == .practice {
            timeLimitMs = nil
        } else {
            let mins = max(1, minutes ?? 120)
            timeLimitMs = Int64(mins) * 60 * 1000
        }
    }

    public func setPaper(
        paperHash: String?,
        paperTitle: String?,
        layoutMap: [LayoutBlock],
        questionIds: [String]? = nil,
        loadedPDF: LoadedPDFPaper? = nil
    ) {
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.layoutMap = layoutMap
        self.loadedPDF = loadedPDF
        if let qids = questionIds, !qids.isEmpty {
            self.questionIds = qids
            if events.isEmpty {
                self.activeQuestionId = qids[0]
            }
        }
    }

    /// 单调时钟换算当前绝对时间戳（切后台不停表且绝不倒退）
    public func currentTs() -> Int64 {
        guard let sTs = startTs, let mStart = monoStartMs else {
            return max(0, nowWallMsFn())
        }
        let elapsed = max(Int64(0), nowMonoMsFn() - mStart)
        let candidate = sTs + elapsed
        let resolved = max(lastTs, candidate)
        lastTs = resolved
        return resolved
    }

    public func elapsedMs() -> Int64 {
        guard startTs != nil, let mStart = monoStartMs else { return 0 }
        return max(0, nowMonoMsFn() - mStart)
    }

    public func remainingMs() -> Int64? {
        guard let limit = timeLimitMs else { return nil }
        return max(0, limit - elapsedMs())
    }

    public func isWithinTimeLimit() -> Bool {
        if mode == .practice || timeLimitMs == nil { return true }
        guard let limit = timeLimitMs else { return true }
        return elapsedMs() <= limit
    }

    @discardableResult
    public func start() -> ExamEvent {
        if startTs != nil, let first = events.first {
            return first
        }
        let wall = max(0, nowWallMsFn())
        startTs = wall
        monoStartMs = nowMonoMsFn()
        lastTs = wall
        lastFlushAtTs = wall
        return appendEvent(.sessionStart(mode: mode, timeLimitMs: timeLimitMs))
    }

    @discardableResult
    public func checkTimeLimit() -> Bool {
        guard startTs != nil, !ended else { return false }
        if mode == .strictExam, let limit = timeLimitMs, elapsedMs() >= limit {
            _ = end(reason: .timeout)
            return true
        }
        return false
    }

    @discardableResult
    public func end(reason: EndReason = .manual) -> ExamEvent? {
        guard startTs != nil else { return nil }
        if ended, let lastEnd = events.last(where: { $0.type == .sessionEnd }) {
            return lastEnd
        }
        let ev = appendEvent(.sessionEnd(reason: reason))
        endTs = ev.ts
        ended = true
        locked = true
        return ev
    }

    private func canMutateExam() -> String? {
        _ = checkTimeLimit()
        if startTs == nil { return "not_started" }
        if locked || ended { return "locked" }
        return nil
    }

    @discardableResult
    public func switchToQuestion(_ target: String, isRollback: Bool = false) -> SessionMutationResult {
        if let reason = canMutateExam() {
            return .rejected(reason)
        }
        let cleaned = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return .rejected("invalid_question_id") }

        // 自动支持 1..135 动态扩展题号
        if let num = Int(cleaned.replacingOccurrences(of: "q", with: "")), num >= 1, num <= 135 {
            ensureQuestionCount(atLeast: num)
        } else if !questionIds.contains(cleaned) {
            questionIds.append(cleaned)
        }

        let canonicalId: String
        if let num = Int(cleaned), num >= 1, num <= 135 {
            canonicalId = String(format: "q%03d", num)
            ensureQuestionCount(atLeast: num)
        } else {
            canonicalId = cleaned
        }

        let prev = activeQuestionId
        activeQuestionId = canonicalId
        let ev = appendEvent(.questionSwitch(fromQuestionId: prev, toQuestionId: canonicalId, isRollback: isRollback))
        return .ok(ev)
    }

    public func ensureQuestionCount(atLeast count: Int) {
        let clamped = min(135, max(1, count))
        if questionIds.count >= clamped { return }
        for i in (questionIds.count + 1)...clamped {
            questionIds.append(String(format: "q%03d", i))
        }
    }

    /// 添加笔迹（若未开考则静默自动开考，首笔零丢失 — V3-3）
    @discardableResult
    public func addStroke(
        samples: [StrokeSample],
        style: StrokeStyleMeta,
        layer: StrokeLayer? = nil
    ) -> SessionMutationResult {
        if startTs == nil {
            _ = start()
        }
        if let reason = canMutateExam() {
            return .rejected(reason)
        }
        guard !samples.isEmpty else {
            return .rejected("empty_samples")
        }

        strokeSeq += 1
        let strokeId = String(format: "st_%05d", strokeSeq)
        let evStartTs = samples.first?.ts ?? currentTs()
        let evEndTs = max(evStartTs, samples.last?.ts ?? evStartTs)
        let resolvedLayer = layer ?? CanvasCoords.classifyStrokeLayer(samples: samples, layoutMap: layoutMap)

        strokeStyles[strokeId] = style
        let ev = appendEvent(.strokeAdd(
            strokeId: strokeId,
            startTs: evStartTs,
            endTs: evEndTs,
            layer: resolvedLayer,
            samples: samples
        ))
        return .ok(ev)
    }

    @discardableResult
    public func eraseAtRect(_ rect: [Double]) -> SessionMutationResult {
        if let reason = canMutateExam() {
            return .rejected(reason)
        }
        let pairs = state.activeStrokes.map { ($0.strokeId, $0.samples) }
        let hitIds = CanvasCoords.findHitStrokes(activeStrokes: pairs, rect: rect)
        guard !hitIds.isEmpty else {
            return .rejected("no_hit")
        }
        return eraseStrokeIds(hitIds, rect: rect)
    }

    @discardableResult
    public func eraseStrokeIds(_ strokeIds: [String], rect: [Double]) -> SessionMutationResult {
        if let reason = canMutateExam() {
            return .rejected(reason)
        }
        let activeSet = state.activeStrokeSet
        let validIds = strokeIds.filter { activeSet.contains($0) }
        guard !validIds.isEmpty else {
            return .rejected("no_hit")
        }
        eraseSeq += 1
        let eraseId = String(format: "er_%05d", eraseSeq)
        let cleanRect: [Double]
        if rect.count >= 4 {
            cleanRect = Array(rect.prefix(4)).map { ($0 * 1000.0).rounded() / 1000.0 }
        } else {
            cleanRect = [0, 0, 0, 0]
        }
        let ev = appendEvent(.erase(eraseId: eraseId, rect: cleanRect, erasedStrokeIds: validIds))
        return .ok(ev)
    }

    @discardableResult
    public func undo() -> SessionMutationResult {
        if let reason = canMutateExam() {
            return .rejected(reason)
        }
        guard let target = state.undoStack.last(where: { !state.undoneTargetIds.contains($0.eventId) }) else {
            return .rejected("nothing_to_undo")
        }

        let restoredIds: [String]
        if case .erase(_, _, let erasedIds) = target.payload {
            restoredIds = erasedIds.filter { state.strokesById[$0] != nil }
        } else {
            restoredIds = []
        }

        let ev = appendEvent(.undo(targetEventId: target.eventId, restoredStrokeIds: restoredIds))
        return .ok(ev)
    }

    @discardableResult
    public func recordViewport(_ viewport: CanvasViewport) -> SessionMutationResult {
        guard startTs != nil, !ended else {
            return .rejected("inactive")
        }
        let z = ((max(0.01, viewport.zoom)) * 10000.0).rounded() / 10000.0
        let ox = (viewport.ox * 100.0).rounded() / 100.0
        let oy = (viewport.oy * 100.0).rounded() / 100.0
        let ev = appendEvent(.viewportChange(zoom: z, ox: ox, oy: oy))
        return .ok(ev)
    }

    @discardableResult
    public func selectAnswer(_ toOption: AnswerOption?, questionId: String? = nil) -> SessionMutationResult {
        if let reason = canMutateExam() {
            return .rejected(reason)
        }
        let qid = questionId ?? activeQuestionId
        let fromOption = state.answers[qid]
        let ev = appendEvent(.answerSelect(
            questionId: qid,
            fromOption: fromOption,
            toOption: toOption,
            withinTimeLimit: isWithinTimeLimit()
        ))
        return .ok(ev)
    }

    @discardableResult
    public func flush(force: Bool = false, intervalMs: Int64 = 30_000) -> FlushResult {
        guard startTs != nil else {
            return FlushResult(flushed: 0, totalSaved: flushedCount, throttled: false)
        }
        let pending = events.count - flushedCount
        if !force && pending <= 0 {
            return FlushResult(flushed: 0, totalSaved: flushedCount, throttled: false)
        }
        let nowTs = currentTs()
        if !force, let lastFlush = lastFlushAtTs, (nowTs - lastFlush) < intervalMs {
            return FlushResult(flushed: 0, totalSaved: flushedCount, throttled: true)
        }

        let snapshot = makeSnapshot(updatedAt: nowTs)
        try? persistence.saveSnapshot(snapshot)
        flushedCount = events.count
        lastFlushAtTs = nowTs
        return FlushResult(flushed: pending, totalSaved: flushedCount, throttled: false)
    }

    public func makeSnapshot(updatedAt: Int64? = nil) -> SessionSnapshot {
        let ts = updatedAt ?? currentTs()
        return SessionSnapshot(
            session: exportSessionMeta(),
            questionIds: questionIds,
            events: events,
            flushedAtTs: ts,
            updatedAt: ts
        )
    }

    public static func hasPendingRecovery(persistence: SessionPersistence) -> SessionSnapshot? {
        guard let snap = persistence.loadSnapshot(),
              !snap.events.isEmpty,
              snap.session.endTs == nil else {
            return nil
        }
        return snap
    }

    public static func recover(
        persistence: SessionPersistence,
        nowWallMsFn: @escaping ClockFn = { Int64((Date().timeIntervalSince1970 * 1000.0).rounded()) },
        nowMonoMsFn: @escaping ClockFn = { Int64((ProcessInfo.processInfo.systemUptime * 1000.0).rounded()) }
    ) -> SessionStore? {
        guard let snap = persistence.loadSnapshot() else { return nil }
        return fromSnapshot(
            snap,
            persistence: persistence,
            nowWallMsFn: nowWallMsFn,
            nowMonoMsFn: nowMonoMsFn
        )
    }

    public static func fromSnapshot(
        _ snap: SessionSnapshot,
        persistence: SessionPersistence = InMemorySessionPersistence(),
        nowWallMsFn: @escaping ClockFn = { Int64((Date().timeIntervalSince1970 * 1000.0).rounded()) },
        nowMonoMsFn: @escaping ClockFn = { Int64((ProcessInfo.processInfo.systemUptime * 1000.0).rounded()) }
    ) -> SessionStore {
        let meta = snap.session
        let store = SessionStore(
            sessionId: meta.sessionId,
            mode: meta.mode,
            timeLimitMs: meta.timeLimitMs,
            paperHash: meta.paperHash,
            paperTitle: meta.paperTitle,
            layoutMap: meta.layoutMap,
            questionIds: snap.questionIds.isEmpty ? ["q001"] : snap.questionIds,
            strokeStyles: meta.strokeStyles,
            persistence: persistence,
            nowWallMsFn: nowWallMsFn,
            nowMonoMsFn: nowMonoMsFn
        )
        store.applySnapshot(snap, loadedPDF: nil)
        return store
    }

    /// 用已有场次快照完整替换当前 store 状态（保留 ObservableObject 引用不破坏视图绑定）
    public func applySnapshot(_ snap: SessionSnapshot, loadedPDF: LoadedPDFPaper? = nil) {
        let meta = snap.session
        self.sessionId = meta.sessionId
        self.mode = meta.mode
        self.timeLimitMs = meta.timeLimitMs
        self.paperHash = meta.paperHash
        self.paperTitle = meta.paperTitle
        self.layoutMap = meta.layoutMap
        self.questionIds = snap.questionIds.isEmpty ? ["q001"] : snap.questionIds
        self.strokeStyles = meta.strokeStyles
        self.loadedPDF = loadedPDF
        self.startTs = meta.startTs
        self.endTs = meta.endTs

        if let sTs = meta.startTs {
            let wallElapsed = max(Int64(0), nowWallMsFn() - sTs)
            self.monoStartMs = nowMonoMsFn() - wallElapsed
        } else {
            self.monoStartMs = nil
        }

        self.events = snap.events
        self.state = Self.replayEvents(snap.events)
        self.activeQuestionId = self.state.activeQuestionId ?? self.questionIds[0]
        self.ended = self.state.ended
        self.locked = self.state.ended
        self.eventSeq = snap.events.count
        self.strokeSeq = self.state.strokesById.count
        self.eraseSeq = self.state.eraseById.count
        self.lastTs = snap.events.reduce(meta.startTs ?? 0) { max($0, $1.ts) }
        self.flushedCount = snap.events.count
        self.lastFlushAtTs = snap.flushedAtTs
    }

    /// 切换新试卷并开启全新空白场次
    public func startFreshPaperSession(
        mode: ExamMode,
        timeLimitMs: Int64?,
        loaded: LoadedPDFPaper,
        questionIds: [String]? = nil
    ) {
        let resolvedLimit: Int64? = (mode == .practice) ? nil : max(1000, timeLimitMs ?? 120 * 60 * 1000)
        let qids = (questionIds?.isEmpty == false) ? questionIds! : ["q001"]
        let newId = Self.generateSessionId(nowWallMs: nowWallMsFn())
        let blankMeta = SessionMeta(
            schemaVersion: 1,
            sessionId: newId,
            mode: mode,
            answerInputMode: "handwriting_ai",
            startTs: nil,
            endTs: nil,
            timeLimitMs: resolvedLimit,
            paperHash: loaded.paperHash,
            paperTitle: loaded.paperTitle,
            layoutMap: loaded.layoutMap,
            strokeStyles: [:],
            syncState: "local_only"
        )
        let snap = SessionSnapshot(
            session: blankMeta,
            questionIds: qids,
            events: [],
            flushedAtTs: 0,
            updatedAt: nowWallMsFn()
        )
        applySnapshot(snap, loadedPDF: loaded)
    }

    public nonisolated static func replayEvents(_ events: [ExamEvent]) -> ReplayedSessionState {
        var st = ReplayedSessionState()
        for ev in events {
            switch ev.payload {
            case .sessionStart(let mode, let timeLimitMs):
                st.started = true
                st.mode = mode
                st.timeLimitMs = timeLimitMs
                st.activeQuestionId = ev.activeQuestionId
            case .sessionEnd(let reason):
                st.ended = true
                st.endReason = reason
            case .questionSwitch(_, let toId, _):
                st.activeQuestionId = toId
            case .strokeAdd(let strokeId, let startTs, let endTs, let layer, let samples):
                let rec = ActiveStrokeRecord(
                    eventId: ev.eventId,
                    strokeId: strokeId,
                    startTs: startTs,
                    endTs: endTs,
                    layer: layer,
                    samples: samples
                )
                st.strokesById[strokeId] = rec
                if !st.activeStrokeSet.contains(strokeId) {
                    st.activeStrokeSet.insert(strokeId)
                    if !st.activeStrokeOrder.contains(strokeId) {
                        st.activeStrokeOrder.append(strokeId)
                    }
                }
                st.undoStack.append(ev)
            case .erase(let eraseId, _, let erasedIds):
                st.eraseById[eraseId] = (ev.eventId, erasedIds)
                for sid in erasedIds {
                    st.activeStrokeSet.remove(sid)
                }
                st.undoStack.append(ev)
            case .undo(let targetEventId, let restoredIds):
                st.undoneTargetIds.insert(targetEventId)
                if let target = st.undoStack.first(where: { $0.eventId == targetEventId }),
                   case .strokeAdd(let sid, _, _, _, _) = target.payload {
                    st.activeStrokeSet.remove(sid)
                } else {
                    for sid in restoredIds where st.strokesById[sid] != nil {
                        if !st.activeStrokeSet.contains(sid) {
                            st.activeStrokeSet.insert(sid)
                            if !st.activeStrokeOrder.contains(sid) {
                                st.activeStrokeOrder.append(sid)
                            }
                        }
                    }
                }
            case .answerSelect(let qid, _, let toOption, _):
                if let opt = toOption {
                    st.answers[qid] = opt
                } else {
                    st.answers.removeValue(forKey: qid)
                }
            case .viewportChange, .audioClip:
                break
            }
        }
        return st
    }

    public func exportSessionMeta() -> SessionMeta {
        SessionMeta(
            schemaVersion: 1,
            sessionId: sessionId,
            mode: mode,
            answerInputMode: "handwriting_ai",
            startTs: startTs,
            endTs: endTs,
            timeLimitMs: timeLimitMs,
            paperHash: paperHash,
            paperTitle: paperTitle,
            layoutMap: layoutMap,
            strokeStyles: strokeStyles,
            syncState: "local_only"
        )
    }

    public func exportSessionJsonData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try enc.encode(exportSessionMeta())
        data.append(0x0A)
        return data
    }

    public func exportEventsJsonlData() throws -> Data {
        guard !events.isEmpty else { return Data() }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        var out = Data()
        for ev in events {
            let line = try enc.encode(ev)
            out.append(line)
            out.append(0x0A)
        }
        return out
    }

    public func exportZipData() throws -> Data {
        let sessionData = try exportSessionJsonData()
        let eventsData = try exportEventsJsonlData()
        return ZipWriter.buildZip(entries: [
            ZipEntry(name: "session.json", data: sessionData),
            ZipEntry(name: "events.jsonl", data: eventsData)
        ])
    }

    private func nextEventId() -> String {
        eventSeq += 1
        return String(format: "e_%06d", eventSeq)
    }

    @discardableResult
    private func appendEvent(_ payload: ExamEventPayload) -> ExamEvent {
        let ev = ExamEvent(
            schemaVersion: 1,
            eventId: nextEventId(),
            ts: currentTs(),
            activeQuestionId: activeQuestionId,
            payload: payload
        )
        events.append(ev)
        state = Self.replayEvents(events)
        return ev
    }
}
