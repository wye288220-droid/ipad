import Foundation
import Combine
import CryptoKit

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
    @Published public private(set) var chapterId: String?
    @Published public private(set) var chapterTitle: String?
    @Published public private(set) var layoutMap: [LayoutBlock]
    @Published public private(set) var questionIds: [String]
    @Published public private(set) var strokeStyles: [String: StrokeStyleMeta]

    @Published public private(set) var startTs: Int64?
    @Published public private(set) var endTs: Int64?
    @Published public private(set) var events: [ExamEvent] = []
    @Published public private(set) var activeQuestionId: String
    @Published public private(set) var locked: Bool = false
    @Published public private(set) var ended: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var state: ReplayedSessionState = ReplayedSessionState()

    // 当前活跃试卷的 PDFKit 长卷切片与二进制（UI 视图使用）
    @Published public var loadedPDF: LoadedPDFPaper?

    private var monoStartMs: Int64?
    private var accumulatedActiveMs: Int64 = 0
    private var activeSegmentMonoStartMs: Int64?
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
        if let loadedPDF, !loadedPDF.layoutMap.isEmpty,
           layoutMap.allSatisfy({ $0.questionIds.isEmpty }) {
            self.layoutMap = loadedPDF.layoutMap
        } else {
            self.layoutMap = layoutMap
        }
        self.loadedPDF = loadedPDF
        if let qids = questionIds, !qids.isEmpty {
            self.questionIds = qids
            if events.isEmpty {
                self.activeQuestionId = qids[0]
            }
        } else if let loadedPDF, !loadedPDF.questionAnchors.isEmpty, events.isEmpty {
            let maxQ = loadedPDF.questionAnchors.map(\.questionNumber).max() ?? 1
            let anchorQids = (1...min(135, max(1, maxQ))).map { String(format: "q%03d", $0) }
            self.questionIds = anchorQids
            self.activeQuestionId = anchorQids[0]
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

    public func pauseTimer() {
        guard startTs != nil, !ended, !isPaused else { return }
        if let segStart = activeSegmentMonoStartMs {
            accumulatedActiveMs += max(0, nowMonoMsFn() - segStart)
        }
        activeSegmentMonoStartMs = nil
        isPaused = true
    }

    public func resumeTimer() {
        guard startTs != nil, !ended, isPaused else { return }
        activeSegmentMonoStartMs = nowMonoMsFn()
        isPaused = false
    }

    public func elapsedMs() -> Int64 {
        guard startTs != nil else { return 0 }
        if ended || isPaused {
            return max(0, accumulatedActiveMs)
        }
        if let segStart = activeSegmentMonoStartMs {
            return max(0, accumulatedActiveMs + max(0, nowMonoMsFn() - segStart))
        }
        guard let mStart = monoStartMs else { return max(0, accumulatedActiveMs) }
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
        let mono = nowMonoMsFn()
        startTs = wall
        monoStartMs = mono
        accumulatedActiveMs = 0
        activeSegmentMonoStartMs = mono
        isPaused = false
        lastTs = wall
        lastFlushAtTs = wall
        return appendEvent(.sessionStart(mode: mode, timeLimitMs: timeLimitMs))
    }

    @discardableResult
    public func checkTimeLimit() -> Bool {
        guard startTs != nil, !ended, !isPaused else { return false }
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
        if !isPaused, let segStart = activeSegmentMonoStartMs {
            accumulatedActiveMs += max(0, nowMonoMsFn() - segStart)
        }
        activeSegmentMonoStartMs = nil
        isPaused = false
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

    /// 添加笔迹（若未开考则静默自动开考，若处于暂停态则自动续计，并按 PDF 坐标空间锚定题号）
    @discardableResult
    public func addStroke(
        samples: [StrokeSample],
        style: StrokeStyleMeta,
        layer: StrokeLayer? = nil
    ) -> SessionMutationResult {
        if startTs == nil {
            _ = start()
        } else if isPaused && !ended {
            resumeTimer()
        }
        if let reason = canMutateExam() {
            return .rejected(reason)
        }
        guard !samples.isEmpty else {
            return .rejected("empty_samples")
        }

        if let anchors = loadedPDF?.questionAnchors, !anchors.isEmpty,
           let matchedAnchor = PDFQuestionLocator.resolveQuestionAnchor(forSamples: samples, anchors: anchors) {
            if matchedAnchor.questionNumber >= 1 && matchedAnchor.questionNumber <= 135 {
                ensureQuestionCount(atLeast: matchedAnchor.questionNumber)
            }
            activeQuestionId = matchedAnchor.questionId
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
        if let anchors = loadedPDF?.questionAnchors, !anchors.isEmpty {
            let (rx1, ry1, rx2, ry2) = CanvasCoords.normalizeRect(cleanRect)
            let cgRect = CGRect(x: rx1, y: ry1, width: max(1, rx2 - rx1), height: max(1, ry2 - ry1))
            if let matchedAnchor = PDFQuestionLocator.resolveQuestionAnchor(forRect: cgRect, anchors: anchors) {
                if matchedAnchor.questionNumber >= 1 && matchedAnchor.questionNumber <= 135 {
                    ensureQuestionCount(atLeast: matchedAnchor.questionNumber)
                }
                activeQuestionId = matchedAnchor.questionId
            }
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
        self.chapterId = meta.chapterId
        self.chapterTitle = meta.chapterTitle
        if let loadedPDF, !loadedPDF.layoutMap.isEmpty,
           meta.layoutMap.allSatisfy({ $0.questionIds.isEmpty }) {
            self.layoutMap = loadedPDF.layoutMap
        } else {
            self.layoutMap = meta.layoutMap
        }
        self.questionIds = snap.questionIds.isEmpty ? ["q001"] : snap.questionIds
        self.strokeStyles = meta.strokeStyles
        self.loadedPDF = loadedPDF
        self.startTs = meta.startTs
        self.endTs = meta.endTs

        self.events = snap.events
        self.state = Self.replayEvents(snap.events)
        self.activeQuestionId = self.state.activeQuestionId ?? self.questionIds[0]
        self.ended = self.state.ended
        self.locked = self.state.ended

        let monoNow = nowMonoMsFn()
        if let sTs = meta.startTs {
            let wallElapsed = max(Int64(0), nowWallMsFn() - sTs)
            self.monoStartMs = monoNow - wallElapsed

            if let savedActiveMs = meta.accumulatedActiveMs {
                if self.ended {
                    self.accumulatedActiveMs = max(0, savedActiveMs)
                    self.isPaused = false
                    self.activeSegmentMonoStartMs = nil
                } else if meta.isPaused == true {
                    self.accumulatedActiveMs = max(0, savedActiveMs)
                    self.isPaused = true
                    self.activeSegmentMonoStartMs = nil
                } else {
                    let sinceFlush = max(Int64(0), nowWallMsFn() - snap.updatedAt)
                    self.accumulatedActiveMs = max(0, savedActiveMs) + sinceFlush
                    self.isPaused = false
                    self.activeSegmentMonoStartMs = monoNow
                }
            } else if self.ended {
                let endAnchor = meta.endTs ?? snap.updatedAt
                self.accumulatedActiveMs = max(0, endAnchor - sTs)
                self.isPaused = false
                self.activeSegmentMonoStartMs = nil
            } else if meta.isPaused == true {
                self.accumulatedActiveMs = max(0, snap.updatedAt - sTs)
                self.isPaused = true
                self.activeSegmentMonoStartMs = nil
            } else {
                self.accumulatedActiveMs = 0
                self.isPaused = false
                self.activeSegmentMonoStartMs = self.monoStartMs
            }
        } else {
            self.monoStartMs = nil
            self.accumulatedActiveMs = 0
            self.isPaused = false
            self.activeSegmentMonoStartMs = nil
        }

        self.eventSeq = snap.events.count
        self.strokeSeq = self.state.strokesById.count
        self.eraseSeq = self.state.eraseById.count
        self.lastTs = snap.events.reduce(meta.startTs ?? 0) { max($0, $1.ts) }
        self.flushedCount = snap.events.count
        self.lastFlushAtTs = snap.flushedAtTs
    }

    /// 切换新试卷并开启全新空白场次（支持可选章节绑定）
    public func startFreshPaperSession(
        mode: ExamMode,
        timeLimitMs: Int64?,
        loaded: LoadedPDFPaper,
        questionIds: [String]? = nil,
        chapterId: String? = nil,
        chapterTitle: String? = nil
    ) {
        let resolvedLimit: Int64? = (mode == .practice) ? nil : max(1000, timeLimitMs ?? 120 * 60 * 1000)
        let qids: [String]
        if let questionIds, !questionIds.isEmpty {
            qids = questionIds
        } else if !loaded.questionAnchors.isEmpty {
            let maxQ = loaded.questionAnchors.map(\.questionNumber).max() ?? 1
            qids = (1...min(135, max(1, maxQ))).map { String(format: "q%03d", $0) }
        } else {
            qids = ["q001"]
        }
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
            syncState: "local_only",
            chapterId: chapterId,
            chapterTitle: chapterTitle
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
            syncState: "local_only",
            accumulatedActiveMs: startTs != nil ? elapsedMs() : nil,
            isPaused: startTs != nil ? isPaused : nil,
            chapterId: chapterId,
            chapterTitle: chapterTitle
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

    public struct SessionSmokeCheckResult: Equatable, Sendable {
        public let passed: Bool
        public let eventCount: Int
        public let issues: [String]
    }

    public struct ZipEntryManifestItem: Equatable, Sendable {
        public let name: String
        public let byteCount: Int
        public let sha256: String
    }

    public struct ReviewSharePackage: Sendable {
        public let readmeMarkdown: String
        public let annotatedPDFData: Data?
        public let smokeCheck: SessionSmokeCheckResult
    }

    public nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public nonisolated static func validateSessionSmoke(events: [ExamEvent]) -> SessionSmokeCheckResult {
        var issues: [String] = []
        guard !events.isEmpty else {
            return SessionSmokeCheckResult(passed: false, eventCount: 0, issues: ["events.jsonl 为空"])
        }
        var prevTs: Int64 = Int64.min
        for (idx, ev) in events.enumerated() {
            let expectedId = String(format: "e_%06d", idx + 1)
            if ev.eventId != expectedId {
                issues.append("第 \(idx + 1) 条 eventId 不连续：期望 \(expectedId)，实际 \(ev.eventId)")
            }
            if ev.ts < prevTs {
                issues.append("事件 \(ev.eventId) 时间戳倒退：\(ev.ts) < \(prevTs)")
            }
            prevTs = ev.ts
            if ev.type != .sessionStart {
                if (ev.activeQuestionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    issues.append("事件 \(ev.eventId) 缺少 activeQuestionId")
                }
            } else if let qid = ev.activeQuestionId, qid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("事件 \(ev.eventId) activeQuestionId 为空字符串")
            }
            switch ev.payload {
            case .strokeAdd(let strokeId, _, _, _, let samples):
                if strokeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || samples.isEmpty {
                    issues.append("事件 \(ev.eventId) 缺少 strokeId 或采样点")
                }
            case .erase(_, _, let erasedStrokeIds):
                if erasedStrokeIds.isEmpty {
                    issues.append("事件 \(ev.eventId) 擦除列表为空")
                }
            case .undo(let targetEventId, _):
                if targetEventId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    issues.append("事件 \(ev.eventId) 撤销缺少 targetEventId")
                }
            default:
                break
            }
            if issues.count >= 8 { break }
        }
        return SessionSmokeCheckResult(passed: issues.isEmpty, eventCount: events.count, issues: issues)
    }

    public nonisolated static func inspectZipEntries(_ entries: [ZipEntry]) -> (allNonEmpty: Bool, manifest: [ZipEntryManifestItem]) {
        var allNonEmpty = !entries.isEmpty
        var items: [ZipEntryManifestItem] = []
        for entry in entries {
            if entry.data.isEmpty {
                allNonEmpty = false
            }
            items.append(ZipEntryManifestItem(
                name: entry.name,
                byteCount: entry.data.count,
                sha256: sha256Hex(entry.data)
            ))
        }
        return (allNonEmpty, items)
    }

    public func buildReviewSharePackage(
        liveDocsContext: String? = nil,
        answerExcerptProvider: ((Int) -> String?)? = nil
    ) throws -> ReviewSharePackage {
        let built = try buildExportArchiveArtifacts(
            liveDocsContext: liveDocsContext,
            answerExcerptProvider: answerExcerptProvider
        )
        return ReviewSharePackage(
            readmeMarkdown: built.readme,
            annotatedPDFData: built.annotatedPDFData,
            smokeCheck: built.smokeCheck
        )
    }

    public func exportZipData(
        liveDocsContext: String? = nil,
        answerExcerptProvider: ((Int) -> String?)? = nil
    ) throws -> Data {
        let built = try buildExportArchiveArtifacts(
            liveDocsContext: liveDocsContext,
            answerExcerptProvider: answerExcerptProvider
        )
        return ZipWriter.buildZip(entries: built.entries)
    }

    private func buildExportArchiveArtifacts(
        liveDocsContext: String?,
        answerExcerptProvider: ((Int) -> String?)?
    ) throws -> (entries: [ZipEntry], readme: String, annotatedPDFData: Data?, smokeCheck: SessionSmokeCheckResult) {
        let sessionData = try exportSessionJsonData()
        let eventsData = try exportEventsJsonlData()
        let anchors = loadedPDF?.questionAnchors ?? []
        let summary = ExamAnalyticsEngine.analyze(
            sessionId: sessionId,
            paperTitle: paperTitle,
            mode: mode,
            events: events,
            layoutMap: layoutMap,
            strokeStyles: strokeStyles,
            questionIds: questionIds,
            questionAnchors: anchors
        )
        let storyboard = SceneStoryboardEngine.analyze(
            events: events,
            layoutMap: layoutMap,
            strokeStyles: strokeStyles,
            questionAnchors: anchors,
            questionIds: questionIds
        )

        var payloadEntries: [ZipEntry] = [
            ZipEntry(name: "session.json", data: sessionData),
            ZipEntry(name: "events.jsonl", data: eventsData)
        ]

        let hasPDF = loadedPDF != nil
        let annotatedPages: [RenderedOverlayPage] = hasPDF
            ? StrokeOverlayRenderer.renderAllAnnotatedPages(
                paper: loadedPDF,
                summary: summary,
                questionAnchors: anchors,
                sceneSteps: storyboard.allSteps
            )
            : []

        var reworkFiles: [String] = []
        if hasPDF {
            let reworkQIds = Set(
                storyboard.breakdowns
                    .filter { $0.eraseCount > 0 || $0.reworkEraseMs > 0 }
                    .map(\.questionId)
            )
            for anchor in anchors {
                let qHotspots = summary.eraseHotspots.filter { $0.questionId == anchor.questionId }
                let qErased = summary.strokesInScope.filter { $0.questionId == anchor.questionId && $0.isErased && !$0.isUndone }.count
                if qErased >= 2 || !qHotspots.isEmpty || (qErased >= 1 && reworkQIds.contains(anchor.questionId)) {
                    if let baData = StrokeOverlayRenderer.renderBeforeAfterReworkStrip(
                        paper: loadedPDF,
                        summary: summary,
                        anchor: anchor
                    ) {
                        let baName = String(format: "pages/q%02d_before_after.jpg", anchor.questionNumber)
                        payloadEntries.append(ZipEntry(name: baName, data: baData))
                        reworkFiles.append(baName)
                    }
                }
            }
        }

        var annotatedPDFData: Data? = nil
        if hasPDF {
            if let pdfData = StrokeOverlayRenderer.renderAnnotatedReviewPDF(pages: annotatedPages) {
                annotatedPDFData = pdfData
                payloadEntries.append(ZipEntry(name: "annotated_review.pdf", data: pdfData))
            }
            for page in annotatedPages {
                let filename = String(format: "pages/page_%02d_annotated.jpg", page.pageIndex)
                payloadEntries.append(ZipEntry(name: filename, data: page.jpegData))
            }
        }

        let smokeCheck = Self.validateSessionSmoke(events: events)
        let inspected = Self.inspectZipEntries(payloadEntries)

        let resolvedLiveDocs = liveDocsContext ?? LiveDocsStore.shared.buildInjectedContext(memoryContext: "")
        var readme = buildReadmeForAI(
            summary: summary,
            storyboard: storyboard,
            anchors: anchors,
            annotatedPages: annotatedPages,
            reworkFiles: reworkFiles,
            liveDocsContext: resolvedLiveDocs,
            answerExcerptProvider: answerExcerptProvider,
            hasPDF: hasPDF
        )
        readme += buildSmokeAndManifestSection(smoke: smokeCheck, allNonEmpty: inspected.allNonEmpty, manifest: inspected.manifest)

        var allEntries = payloadEntries
        allEntries.insert(ZipEntry(name: "README_FOR_AI.md", data: Data(readme.utf8)), at: 2)
        return (allEntries, readme, annotatedPDFData, smokeCheck)
    }

    private func buildSmokeAndManifestSection(
        smoke: SessionSmokeCheckResult,
        allNonEmpty: Bool,
        manifest: [ZipEntryManifestItem]
    ) -> String {
        var lines: [String] = []
        lines.append("")
        lines.append("## 端侧导前冒烟自检与 SHA-256 校验清单")
        lines.append("- 事件流轻量冒烟：\(smoke.passed ? "通过" : "发现异常")（共 \(smoke.eventCount) 条；仅作端侧快速冒烟，权威 Schema 校验仍以桌面端 `schemas/validate.py` 为准）")
        if !smoke.issues.isEmpty {
            lines.append("- 冒烟告警：\(smoke.issues.joined(separator: "；"))")
        }
        lines.append("- 条目非空核验：\(allNonEmpty ? "全部非空" : "存在 0 字节条目")")
        for item in manifest {
            lines.append("- `\(item.name)` · \(item.byteCount) bytes · `sha256:\(item.sha256)`")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func buildReadmeForAI(
        summary: ExamAnalyticsSummary,
        storyboard: StoryboardAnalysisResult,
        anchors: [PDFQuestionAnchor],
        annotatedPages: [RenderedOverlayPage],
        reworkFiles: [String],
        liveDocsContext: String,
        answerExcerptProvider: ((Int) -> String?)?,
        hasPDF: Bool
    ) -> String {
        let activeMs = elapsedMs() > 0 ? elapsedMs() : summary.totalDurationMs
        let activeSec = Int((Double(activeMs) / 1000.0).rounded())
        let activeMin = activeSec / 60
        let activeRemSec = activeSec % 60
        let activeDurText = activeMin > 0 ? "\(activeMin)分\(activeRemSec)秒" : "\(activeSec)秒"
        let sessionStartTs = events.first(where: { $0.type == .sessionStart })?.ts ?? events.first?.ts ?? 0

        func relTime(_ ts: Int64) -> String {
            let s = max(0, Double(ts - sessionStartTs) / 1000.0)
            return String(format: "%.1fs", s)
        }

        var lines: [String] = []
        lines.append("# ExamPad v2.0 AI 复盘导读（PDF 底板 + ①②③ 场景剧本 + 三段耗时 + 活文档协议）")
        lines.append("")
        if !liveDocsContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(liveDocsContext)
            lines.append("")
            lines.append("---")
            lines.append("")
        }
        lines.append("## 给 AI 导师的重要读取说明")
        if hasPDF {
            lines.append("- 本压缩包已包含可视化底板文件：`annotated_review.pdf`（多页合一复盘 PDF）与 `pages/page_01_annotated.jpg` 等逐页高清标注图（共 \(annotatedPages.count) 页）。")
            lines.append("- 底板标注图在原 PDF 上叠加了**①②③ 场景步骤圆形角标**（与下方时间轴场景剧本 100% 对齐）、时间着色手写笔迹（蓝=早 → 紫=中 → 红=晚）、浅灰虚线擦除草稿、红色虚线框（涂改热区）与橙红气泡（`停 Xs` 停顿秒数）。")
            if !reworkFiles.isEmpty {
                lines.append("- 反复涂改题已额外生成「涂改前 vs 最终」对比图：\(reworkFiles.map { "`\($0)`" }.joined(separator: "、"))。")
            }
        } else {
            lines.append("- 本次导出未关联原始 PDF 底板数据，请结合下方三段耗时、场景剧本与 `session.json` / `events.jsonl` 进行复盘。")
        }
        lines.append("")
        lines.append("## 整场作答概况与三段能力雷达")
        let chSuffix = chapterTitle.map { " · 章节：\($0)" } ?? ""
        lines.append("- 试卷/书名：\(summary.paperTitle)\(chSuffix)")
        lines.append("- 场次 ID：`\(sessionId)` · 做题模式：\(mode.label)")
        lines.append("- 实际活跃做题时长：\(activeDurText)（\(activeMs) ms）· 当前是否暂停：\(isPaused ? "是" : "否")")
        lines.append("- 全局行为统计：有效笔迹 \(summary.activeStrokeCount) 笔 · 软删除擦除 \(summary.erasedStrokeCount) 笔 · 撤销 \(summary.undoCount) 次 · 长停顿 \(summary.longPauses.count) 次 · 擦除热区 \(summary.eraseHotspots.count) 处")
        lines.append(storyboard.radarMarkdown)
        lines.append("")
        lines.append("## 时间轴做题场景剧本（①→②→③ 还原真实做题现场）")
        lines.append(storyboard.storyboardMarkdown)
        lines.append("")
        lines.append("## 逐页与逐题原题文本及答案核对")

        if anchors.isEmpty {
            if hasPDF {
                lines.append("- 暂未识别到具体题号锚点；请直接对照 `annotated_review.pdf` 与上方时间轴场景剧本查看作答轨迹。")
            } else {
                lines.append("- 本次导出未关联原始 PDF 底板，已保留 `session.json`、`events.jsonl` 与上方三段耗时/场景剧本。")
            }
        } else {
            let anchorsByPage = Dictionary(grouping: anchors, by: \.pageIndex)
            for pageIdx in anchorsByPage.keys.sorted() {
                let pageAnchors = (anchorsByPage[pageIdx] ?? []).sorted { $0.questionNumber < $1.questionNumber }
                lines.append("")
                lines.append("### 第 \(pageIdx) 页")
                if let passage = pageAnchors.compactMap(\.passageExcerpt).first {
                    lines.append("**本页关联材料摘录：**")
                    lines.append("> \(passage.replacingOccurrences(of: "\n", with: " "))")
                }

                for anchor in pageAnchors {
                    let qStrokes = summary.strokesInScope.filter { $0.questionId == anchor.questionId }
                    let qActive = qStrokes.filter { !$0.isErased && !$0.isUndone }
                    let qErased = qStrokes.filter { $0.isErased && !$0.isUndone }
                    let qScratch = qActive.filter { $0.layer == .scratch }.count
                    let qPauses = summary.longPauses.filter { $0.questionId == anchor.questionId }
                    let qHotspots = summary.eraseHotspots.filter { $0.questionId == anchor.questionId }

                    let durMs = summary.questionDurations[anchor.questionId] ?? {
                        guard let minS = qStrokes.map(\.startTs).min(),
                              let maxE = qStrokes.map(\.endTs).max() else { return Int64(0) }
                        return max(0, maxE - minS)
                    }()
                    let durSec = Int((Double(durMs) / 1000.0).rounded())
                    let spanText: String
                    if let minS = qStrokes.map(\.startTs).min(),
                       let maxE = qStrokes.map(\.endTs).max() {
                        spanText = "\(relTime(minS))–\(relTime(maxE))"
                    } else {
                        spanText = "未落笔"
                    }

                    lines.append("")
                    lines.append("#### 第 \(anchor.questionNumber) 题（`\(anchor.questionId)`）")
                    lines.append("- 题干摘录：\(anchor.excerptText.replacingOccurrences(of: "\n", with: " "))")
                    lines.append("- 作答反应：耗时 \(durSec)s（\(spanText)）· 有效笔迹 \(qActive.count) 笔（草稿区 \(qScratch) 笔）· 涂改擦除 \(qErased.count) 笔（热区 \(qHotspots.count) 处）")
                    if !qPauses.isEmpty {
                        let pauseList = qPauses.map { p in
                            let ps = Int((Double(p.durationMs) / 1000.0).rounded())
                            return "\(relTime(p.startTs))–\(relTime(p.endTs)) 停顿 \(ps)s"
                        }.joined(separator: "；")
                        lines.append("- 长停顿卡点：\(pauseList)")
                    }
                    if let ans = answerExcerptProvider?(anchor.questionNumber), !ans.isEmpty {
                        lines.append("- 配套答案解析参考：\(ans.replacingOccurrences(of: "\n", with: " "))")
                    }
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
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
