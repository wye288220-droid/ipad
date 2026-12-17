import Foundation
import Combine
import CryptoKit

public struct BookChapter: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var title: String
    public var startPage: Int
    public var endPage: Int
    public var orderIndex: Int

    public init(
        id: String,
        title: String,
        startPage: Int,
        endPage: Int,
        orderIndex: Int
    ) {
        self.id = id
        self.title = title
        self.startPage = max(1, startPage)
        self.endPage = max(max(1, startPage), endPage)
        self.orderIndex = orderIndex
    }
}

public struct PaperRecord: Codable, Equatable, Identifiable, Sendable {
    public let paperHash: String
    public let paperTitle: String
    public let pageCount: Int
    public let addedAt: Int64
    public let byteLength: Int
    public var answerPdfHash: String?
    public var answerPdfTitle: String?
    public var chapters: [BookChapter]

    public var id: String { paperHash }

    public init(
        paperHash: String,
        paperTitle: String,
        pageCount: Int,
        addedAt: Int64,
        byteLength: Int,
        answerPdfHash: String? = nil,
        answerPdfTitle: String? = nil,
        chapters: [BookChapter] = []
    ) {
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.pageCount = pageCount
        self.addedAt = addedAt
        self.byteLength = byteLength
        self.answerPdfHash = answerPdfHash
        self.answerPdfTitle = answerPdfTitle
        self.chapters = chapters
    }

    private enum CodingKeys: String, CodingKey {
        case paperHash, paperTitle, pageCount, addedAt, byteLength
        case answerPdfHash, answerPdfTitle, chapters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paperHash = try c.decode(String.self, forKey: .paperHash)
        paperTitle = try c.decode(String.self, forKey: .paperTitle)
        pageCount = try c.decode(Int.self, forKey: .pageCount)
        addedAt = try c.decode(Int64.self, forKey: .addedAt)
        byteLength = try c.decode(Int.self, forKey: .byteLength)
        answerPdfHash = try c.decodeIfPresent(String.self, forKey: .answerPdfHash)
        answerPdfTitle = try c.decodeIfPresent(String.self, forKey: .answerPdfTitle)
        chapters = try c.decodeIfPresent([BookChapter].self, forKey: .chapters) ?? []
    }
}

public struct SessionSummary: Codable, Equatable, Identifiable, Sendable {
    public let sessionId: String
    public let paperHash: String?
    public let paperTitle: String?
    public let mode: ExamMode
    public let startTs: Int64?
    public let endTs: Int64?
    public let status: String
    public let eventCount: Int
    public let updatedAt: Int64
    public let chapterId: String?
    public let chapterTitle: String?

    public var id: String { sessionId }

    public init(
        sessionId: String,
        paperHash: String?,
        paperTitle: String?,
        mode: ExamMode,
        startTs: Int64?,
        endTs: Int64?,
        status: String,
        eventCount: Int,
        updatedAt: Int64,
        chapterId: String? = nil,
        chapterTitle: String? = nil
    ) {
        self.sessionId = sessionId
        self.paperHash = paperHash
        self.paperTitle = paperTitle
        self.mode = mode
        self.startTs = startTs
        self.endTs = endTs
        self.status = status
        self.eventCount = eventCount
        self.updatedAt = updatedAt
        self.chapterId = chapterId
        self.chapterTitle = chapterTitle
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, paperHash, paperTitle, mode, startTs, endTs, status, eventCount, updatedAt
        case chapterId, chapterTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        paperHash = try c.decodeIfPresent(String.self, forKey: .paperHash)
        paperTitle = try c.decodeIfPresent(String.self, forKey: .paperTitle)
        mode = try c.decode(ExamMode.self, forKey: .mode)
        startTs = try c.decodeIfPresent(Int64.self, forKey: .startTs)
        endTs = try c.decodeIfPresent(Int64.self, forKey: .endTs)
        status = try c.decode(String.self, forKey: .status)
        eventCount = try c.decode(Int.self, forKey: .eventCount)
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
        chapterId = try c.decodeIfPresent(String.self, forKey: .chapterId)
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle)
    }
}

public struct SessionSnapshot: Codable, Equatable, Sendable {
    public let session: SessionMeta
    public let questionIds: [String]
    public let events: [ExamEvent]
    public let flushedAtTs: Int64
    public let updatedAt: Int64

    public init(
        session: SessionMeta,
        questionIds: [String],
        events: [ExamEvent],
        flushedAtTs: Int64,
        updatedAt: Int64
    ) {
        self.session = session
        self.questionIds = questionIds
        self.events = events
        self.flushedAtTs = flushedAtTs
        self.updatedAt = updatedAt
    }

    public func makeSummary() -> SessionSummary {
        let ended = session.endTs != nil
        return SessionSummary(
            sessionId: session.sessionId,
            paperHash: session.paperHash,
            paperTitle: session.paperTitle,
            mode: session.mode,
            startTs: session.startTs,
            endTs: session.endTs,
            status: ended ? "已完成" : "进行中",
            eventCount: events.count,
            updatedAt: updatedAt,
            chapterId: session.chapterId,
            chapterTitle: session.chapterTitle
        )
    }
}

public struct BackupRestoreSummary: Equatable, Sendable {
    public let papersImported: Int
    public let sessionsImported: Int
    public let skippedNewerSessions: Int
    public let liveDocsRestored: Int
    public let memoryFilesRestored: Int

    public init(
        papersImported: Int,
        sessionsImported: Int,
        skippedNewerSessions: Int = 0,
        liveDocsRestored: Int = 0,
        memoryFilesRestored: Int = 0
    ) {
        self.papersImported = papersImported
        self.sessionsImported = sessionsImported
        self.skippedNewerSessions = skippedNewerSessions
        self.liveDocsRestored = liveDocsRestored
        self.memoryFilesRestored = memoryFilesRestored
    }
}

public struct LibraryZipArchiveManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: Int64
    public let papers: [PaperRecord]
    public let sessionIds: [String]
}

public struct LibraryBackupPaperItem: Codable, Equatable, Sendable {
    public let meta: PaperRecord
    public let pdfBase64: String
}

public struct LibraryBackupPayload: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: Int64
    public let papers: [LibraryBackupPaperItem]
    public let sessions: [SessionSnapshot]
}

public protocol SessionPersistence: AnyObject {
    func saveSnapshot(_ snapshot: SessionSnapshot) throws
    func loadSnapshot() -> SessionSnapshot?
    func clearSnapshot() throws
}

public final class FileSessionPersistence: SessionPersistence {
    public let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL) {
        self.fileURL = fileURL
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
    }

    public func saveSnapshot(_ snapshot: SessionSnapshot) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }

    public func loadSnapshot() -> SessionSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? decoder.decode(SessionSnapshot.self, from: data)
    }

    public func clearSnapshot() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}

public final class InMemorySessionPersistence: SessionPersistence {
    private var snapshot: SessionSnapshot?

    public init() {}

    public func saveSnapshot(_ snapshot: SessionSnapshot) throws {
        self.snapshot = snapshot
    }

    public func loadSnapshot() -> SessionSnapshot? {
        snapshot
    }

    public func clearSnapshot() throws {
        snapshot = nil
    }
}

/// 纯本地 Documents/ExamPadData/ 试卷库与场次管理器（CryptoKit SHA-256 指纹去重 + JSON 备份恢复）
@MainActor
public final class PaperLibrary: ObservableObject {
    public let baseURL: URL
    public let papersDirURL: URL
    public let sessionsDirURL: URL
    public let recoveryFileURL: URL
    private let papersIndexURL: URL

    @Published public private(set) var papers: [PaperRecord] = []
    @Published public private(set) var sessions: [SessionSummary] = []

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()
    private let decoder = JSONDecoder()

    public init(baseURL: URL? = nil) {
        let root: URL
        if let custom = baseURL {
            root = custom
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            root = docs.appendingPathComponent("ExamPadData", isDirectory: true)
        }
        self.baseURL = root
        self.papersDirURL = root.appendingPathComponent("papers", isDirectory: true)
        self.sessionsDirURL = root.appendingPathComponent("sessions", isDirectory: true)
        self.recoveryFileURL = root.appendingPathComponent("recovery.json", isDirectory: false)
        self.papersIndexURL = papersDirURL.appendingPathComponent("index.json", isDirectory: false)

        try? ensureDirectories()
        reload()
    }

    private func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: papersDirURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: sessionsDirURL, withIntermediateDirectories: true)
    }

    public nonisolated static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func reload() {
        papers = readPapersIndex().sorted { $0.addedAt > $1.addedAt }
        sessions = readAllSessionSummaries().sorted {
            ($0.updatedAt) > ($1.updatedAt)
        }
    }

    @discardableResult
    public func importPaper(
        pdfData: Data,
        title: String,
        pageCount: Int,
        chapters: [BookChapter]? = nil
    ) throws -> (record: PaperRecord, deduplicated: Bool) {
        try ensureDirectories()
        let hash = Self.sha256Hex(pdfData)
        var current = readPapersIndex()

        if let idx = current.firstIndex(where: { $0.paperHash == hash }) {
            let pdfURL = papersDirURL.appendingPathComponent("\(hash).pdf")
            if !FileManager.default.fileExists(atPath: pdfURL.path) {
                try pdfData.write(to: pdfURL, options: .atomic)
            }
            if let explicitChapters = chapters, !explicitChapters.isEmpty, current[idx].chapters.isEmpty {
                current[idx].chapters = explicitChapters
                try writePapersIndex(current)
            }
            reload()
            return (current[idx], true)
        }

        let pdfURL = papersDirURL.appendingPathComponent("\(hash).pdf")
        try pdfData.write(to: pdfURL, options: .atomic)

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedChapters = chapters ?? BookChapterParser.parseChapters(fromData: pdfData)
        let record = PaperRecord(
            paperHash: hash,
            paperTitle: cleanTitle.isEmpty ? "未命名试卷.pdf" : cleanTitle,
            pageCount: max(1, pageCount),
            addedAt: Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
            byteLength: pdfData.count,
            answerPdfHash: nil,
            answerPdfTitle: nil,
            chapters: resolvedChapters
        )
        current.append(record)
        try writePapersIndex(current)
        reload()
        return (record, false)
    }

    @discardableResult
    public func bindAnswerPDF(toPaperHash paperHash: String, answerPdfData: Data, answerTitle: String) throws -> String {
        try ensureDirectories()
        let answerHash = Self.sha256Hex(answerPdfData)
        let answerURL = papersDirURL.appendingPathComponent("\(answerHash).pdf")
        try answerPdfData.write(to: answerURL, options: .atomic)

        var current = readPapersIndex()
        guard let idx = current.firstIndex(where: { $0.paperHash == paperHash }) else {
            return answerHash
        }
        let previousAnswerHash = current[idx].answerPdfHash
        let cleanTitle = answerTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        current[idx].answerPdfHash = answerHash
        current[idx].answerPdfTitle = cleanTitle.isEmpty ? "配套答案解析.pdf" : cleanTitle
        try writePapersIndex(current)
        if let prev = previousAnswerHash, prev != answerHash, !isPdfHashReferenced(prev, in: current) {
            let orphanURL = papersDirURL.appendingPathComponent("\(prev).pdf")
            if FileManager.default.fileExists(atPath: orphanURL.path) {
                try? FileManager.default.removeItem(at: orphanURL)
            }
        }
        reload()
        return answerHash
    }

    public func updateChapters(forPaperHash paperHash: String, chapters: [BookChapter]) throws {
        var current = readPapersIndex()
        guard let idx = current.firstIndex(where: { $0.paperHash == paperHash }) else { return }
        let normalized = chapters.enumerated().map { i, ch in
            BookChapter(id: ch.id, title: ch.title, startPage: ch.startPage, endPage: ch.endPage, orderIndex: i)
        }
        current[idx].chapters = normalized
        try writePapersIndex(current)
        reload()
    }

    public func loadAnswerPDFData(forPaperHash paperHash: String) -> Data? {
        guard let record = papers.first(where: { $0.paperHash == paperHash })
            ?? readPapersIndex().first(where: { $0.paperHash == paperHash }),
              let ansHash = record.answerPdfHash else {
            return nil
        }
        return loadPaperData(paperHash: ansHash)
    }

    public func completionCount(forPaperHash paperHash: String, chapterId: String? = nil) -> Int {
        sessions.filter { summary in
            guard summary.paperHash == paperHash, summary.endTs != nil else { return false }
            if let chapterId {
                return summary.chapterId == chapterId
            }
            return true
        }.count
    }

    public func latestSessionSummary(forPaperHash paperHash: String, chapterId: String? = nil) -> SessionSummary? {
        let filtered = sessions
            .filter { summary in
                guard summary.paperHash == paperHash else { return false }
                if let chapterId {
                    return summary.chapterId == chapterId
                }
                return true
            }
            .sorted { $0.updatedAt > $1.updatedAt }
        return filtered.first(where: { $0.endTs == nil }) ?? filtered.first(where: { $0.endTs != nil })
    }

    public func sortedChapters(for paper: PaperRecord, recentFirst: Bool) -> [BookChapter] {
        guard recentFirst else {
            return paper.chapters.sorted { $0.orderIndex < $1.orderIndex }
        }
        var latestByChapter: [String: Int64] = [:]
        for s in sessions where s.paperHash == paper.paperHash {
            if let cid = s.chapterId {
                let prev = latestByChapter[cid] ?? 0
                if s.updatedAt > prev {
                    latestByChapter[cid] = s.updatedAt
                }
            }
        }
        return paper.chapters.sorted { lhs, rhs in
            let lt = latestByChapter[lhs.id]
            let rt = latestByChapter[rhs.id]
            switch (lt, rt) {
            case (.some(let a), .some(let b)):
                if a != b { return a > b }
                return lhs.orderIndex < rhs.orderIndex
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return lhs.orderIndex < rhs.orderIndex
            }
        }
    }

    public func loadPaperData(paperHash: String) -> Data? {
        let pdfURL = papersDirURL.appendingPathComponent("\(paperHash).pdf")
        return try? Data(contentsOf: pdfURL)
    }

    public func associatedSessionCount(forPaperHash paperHash: String) -> Int {
        sessions.filter { $0.paperHash == paperHash }.count
    }

    public func deletePaper(paperHash: String, deleteAssociatedSessions: Bool = false) throws {
        var current = readPapersIndex()
        let deletedAnswerHashes = Set(current.filter { $0.paperHash == paperHash }.compactMap(\.answerPdfHash))
        current.removeAll { $0.paperHash == paperHash }
        try writePapersIndex(current)

        let fm = FileManager.default
        if !isPdfHashReferenced(paperHash, in: current) {
            let pdfURL = papersDirURL.appendingPathComponent("\(paperHash).pdf")
            if fm.fileExists(atPath: pdfURL.path) {
                try fm.removeItem(at: pdfURL)
            }
        }
        for ansHash in deletedAnswerHashes where !isPdfHashReferenced(ansHash, in: current) {
            let ansURL = papersDirURL.appendingPathComponent("\(ansHash).pdf")
            if fm.fileExists(atPath: ansURL.path) {
                try? fm.removeItem(at: ansURL)
            }
        }
        if deleteAssociatedSessions {
            for snap in readAllSnapshots() where snap.session.paperHash == paperHash {
                let sessURL = sessionsDirURL.appendingPathComponent("\(snap.session.sessionId).json")
                if fm.fileExists(atPath: sessURL.path) {
                    try? fm.removeItem(at: sessURL)
                }
            }
        }
        reload()
    }

    private func isPdfHashReferenced(_ hash: String, in list: [PaperRecord]) -> Bool {
        list.contains { $0.paperHash == hash || $0.answerPdfHash == hash }
    }

    public func saveSessionSnapshot(_ snapshot: SessionSnapshot) throws {
        try ensureDirectories()
        let url = sessionsDirURL.appendingPathComponent("\(snapshot.session.sessionId).json")
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
        reload()
    }

    public func loadSessionSnapshot(sessionId: String) -> SessionSnapshot? {
        let url = sessionsDirURL.appendingPathComponent("\(sessionId).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(SessionSnapshot.self, from: data)
    }

    public func loadAllSessionSnapshots() -> [SessionSnapshot] {
        readAllSnapshots()
    }

    public func deleteSession(sessionId: String) throws {
        let url = sessionsDirURL.appendingPathComponent("\(sessionId).json")
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        reload()
    }

    public var defaultLiveDocsDirURL: URL {
        baseURL.appendingPathComponent("live_docs", isDirectory: true)
    }

    public var defaultMemoryDirURL: URL {
        baseURL.appendingPathComponent("memory", isDirectory: true)
    }

    public func exportBackupArchive(
        to destinationURL: URL,
        liveDocsDirURL: URL? = nil,
        memoryDirURL: URL? = nil
    ) throws {
        try ensureDirectories()
        let fm = FileManager.default
        let allPapers = readPapersIndex()
        var entries: [StreamingZipSourceEntry] = []

        var addedHashes = Set<String>()
        for p in allPapers {
            for h in [p.paperHash, p.answerPdfHash].compactMap({ $0 }) {
                guard !addedHashes.contains(h) else { continue }
                let pdfURL = papersDirURL.appendingPathComponent("\(h).pdf")
                if fm.fileExists(atPath: pdfURL.path) {
                    entries.append(StreamingZipSourceEntry(name: "papers/\(h).pdf", fileURL: pdfURL))
                    addedHashes.insert(h)
                }
            }
        }

        var sessionIds: [String] = []
        if let sessionFiles = try? fm.contentsOfDirectory(at: sessionsDirURL, includingPropertiesForKeys: nil) {
            for file in sessionFiles where file.pathExtension == "json" {
                let sid = file.deletingPathExtension().lastPathComponent
                sessionIds.append(sid)
                entries.append(StreamingZipSourceEntry(name: "sessions/\(file.lastPathComponent)", fileURL: file))
            }
        }

        let resolvedLiveDocs = liveDocsDirURL ?? defaultLiveDocsDirURL
        if let docFiles = try? fm.contentsOfDirectory(at: resolvedLiveDocs, includingPropertiesForKeys: [.isDirectoryKey]) {
            for file in docFiles {
                let isDir = (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard !isDir, !file.lastPathComponent.hasPrefix(".") else { continue }
                entries.append(StreamingZipSourceEntry(name: "live_docs/\(file.lastPathComponent)", fileURL: file))
            }
        }

        let resolvedMemory = memoryDirURL ?? defaultMemoryDirURL
        if let memFiles = try? fm.contentsOfDirectory(at: resolvedMemory, includingPropertiesForKeys: [.isDirectoryKey]) {
            for file in memFiles {
                let isDir = (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard !isDir, !file.lastPathComponent.hasPrefix(".") else { continue }
                entries.append(StreamingZipSourceEntry(name: "memory/\(file.lastPathComponent)", fileURL: file))
            }
        }

        let manifest = LibraryZipArchiveManifest(
            schemaVersion: 2,
            exportedAt: Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
            papers: allPapers,
            sessionIds: sessionIds
        )
        let manifestData = try encoder.encode(manifest)
        entries.insert(StreamingZipSourceEntry(name: "manifest.json", data: manifestData), at: 0)
        try StreamingZipWriter.writeArchive(to: destinationURL, entries: entries)
    }

    @discardableResult
    public func importBackupArchive(
        from archiveURL: URL,
        liveDocsDirURL: URL? = nil,
        memoryDirURL: URL? = nil
    ) throws -> BackupRestoreSummary {
        try ensureDirectories()
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("exampad_restore_\(UUID().uuidString)", isDirectory: true)
        defer {
            if fm.fileExists(atPath: stagingDir.path) {
                try? fm.removeItem(at: stagingDir)
            }
        }

        _ = try StreamingZipReader.extractArchive(from: archiveURL, to: stagingDir)

        let manifestURL = stagingDir.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw ZipArchiveError.invalidArchive("备份归档中缺少 manifest.json")
        }
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try decoder.decode(LibraryZipArchiveManifest.self, from: manifestData)

        let stagedSessionsDir = stagingDir.appendingPathComponent("sessions", isDirectory: true)
        var decodedSnapshots: [SessionSnapshot] = []
        if let files = try? fm.contentsOfDirectory(at: stagedSessionsDir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                let data = try Data(contentsOf: file)
                let snap = try decoder.decode(SessionSnapshot.self, from: data)
                decodedSnapshots.append(snap)
            }
        }

        var validatedPapers: [(record: PaperRecord, safePaperHash: String, safeAnsHash: String?)] = []
        for incoming in manifest.papers {
            let safePaperHash = try validatedSafeIdentifier(incoming.paperHash)
            let safeAnsHash = try incoming.answerPdfHash.map { try validatedSafeIdentifier($0) }
            validatedPapers.append((incoming, safePaperHash, safeAnsHash))
        }
        var validatedSnapshots: [(snapshot: SessionSnapshot, safeSessionId: String)] = []
        for snap in decodedSnapshots {
            let safeSessionId = try validatedSafeIdentifier(snap.session.sessionId)
            validatedSnapshots.append((snap, safeSessionId))
        }

        var currentIndex = readPapersIndex()
        var papersImported = 0
        for item in validatedPapers {
            let incoming = item.record
            let stagedPDF = stagingDir.appendingPathComponent("papers/\(item.safePaperHash).pdf")
            let destPDF = papersDirURL.appendingPathComponent("\(item.safePaperHash).pdf")
            if fm.fileExists(atPath: stagedPDF.path), !fm.fileExists(atPath: destPDF.path) {
                try fm.copyItem(at: stagedPDF, to: destPDF)
            }
            if let safeAnsHash = item.safeAnsHash {
                let stagedAns = stagingDir.appendingPathComponent("papers/\(safeAnsHash).pdf")
                let destAns = papersDirURL.appendingPathComponent("\(safeAnsHash).pdf")
                if fm.fileExists(atPath: stagedAns.path), !fm.fileExists(atPath: destAns.path) {
                    try fm.copyItem(at: stagedAns, to: destAns)
                }
            }

            if let existingIdx = currentIndex.firstIndex(where: { $0.paperHash == incoming.paperHash }) {
                if currentIndex[existingIdx].answerPdfHash == nil, let ansHash = incoming.answerPdfHash {
                    currentIndex[existingIdx].answerPdfHash = ansHash
                    currentIndex[existingIdx].answerPdfTitle = incoming.answerPdfTitle
                }
                if currentIndex[existingIdx].chapters.isEmpty && !incoming.chapters.isEmpty {
                    currentIndex[existingIdx].chapters = incoming.chapters
                }
            } else if fm.fileExists(atPath: destPDF.path) {
                currentIndex.append(incoming)
                papersImported += 1
            }
        }
        try writePapersIndex(currentIndex)

        var sessionsImported = 0
        var skippedNewer = 0
        for item in validatedSnapshots {
            let snap = item.snapshot
            if let existing = loadSessionSnapshot(sessionId: item.safeSessionId),
               !shouldOverwriteExistingSession(existing, with: snap) {
                skippedNewer += 1
                continue
            }
            let destURL = sessionsDirURL.appendingPathComponent("\(item.safeSessionId).json")
            let snapData = try encoder.encode(snap)
            try snapData.write(to: destURL, options: .atomic)
            sessionsImported += 1
        }

        let liveDocsCount = try copyRegularFilesAtomically(
            from: stagingDir.appendingPathComponent("live_docs", isDirectory: true),
            to: liveDocsDirURL ?? defaultLiveDocsDirURL
        )
        let memoryCount = try copyRegularFilesAtomically(
            from: stagingDir.appendingPathComponent("memory", isDirectory: true),
            to: memoryDirURL ?? defaultMemoryDirURL
        )

        reload()
        return BackupRestoreSummary(
            papersImported: papersImported,
            sessionsImported: sessionsImported,
            skippedNewerSessions: skippedNewer,
            liveDocsRestored: liveDocsCount,
            memoryFilesRestored: memoryCount
        )
    }

    @discardableResult
    public func importBackupFile(
        at url: URL,
        liveDocsDirURL: URL? = nil,
        memoryDirURL: URL? = nil
    ) throws -> BackupRestoreSummary {
        let handle = try FileHandle(forReadingFrom: url)
        let prefix = try handle.read(upToCount: 4) ?? Data()
        try? handle.close()
        if prefix.count >= 4 && prefix[0] == 0x50 && prefix[1] == 0x4B {
            return try importBackupArchive(from: url, liveDocsDirURL: liveDocsDirURL, memoryDirURL: memoryDirURL)
        }
        let jsonData = try Data(contentsOf: url)
        return try importBackupJSONWithDetails(jsonData)
    }

    public func exportBackupData() throws -> Data {
        let allPapers = readPapersIndex()
        var paperItems: [LibraryBackupPaperItem] = []
        for p in allPapers {
            if let data = loadPaperData(paperHash: p.paperHash) {
                paperItems.append(LibraryBackupPaperItem(
                    meta: p,
                    pdfBase64: data.base64EncodedString()
                ))
            }
        }
        let allSnapshots = readAllSnapshots()
        let payload = LibraryBackupPayload(
            schemaVersion: 1,
            exportedAt: Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
            papers: paperItems,
            sessions: allSnapshots
        )
        return try encoder.encode(payload)
    }

    @discardableResult
    public func importBackupData(_ data: Data) throws -> (papersImported: Int, sessionsImported: Int) {
        let summary = try importBackupJSONWithDetails(data)
        return (summary.papersImported, summary.sessionsImported)
    }

    @discardableResult
    public func importBackupJSONWithDetails(_ data: Data) throws -> BackupRestoreSummary {
        try ensureDirectories()
        let payload = try decoder.decode(LibraryBackupPayload.self, from: data)
        var pCount = 0
        var sCount = 0
        var skipped = 0

        for item in payload.papers {
            if let pdfData = Data(base64Encoded: item.pdfBase64) {
                let res = try importPaper(
                    pdfData: pdfData,
                    title: item.meta.paperTitle,
                    pageCount: item.meta.pageCount
                )
                if !res.deduplicated {
                    pCount += 1
                }
                if !item.meta.chapters.isEmpty && res.record.chapters.isEmpty {
                    try updateChapters(forPaperHash: res.record.paperHash, chapters: item.meta.chapters)
                }
            }
        }
        for snap in payload.sessions {
            if let existing = loadSessionSnapshot(sessionId: snap.session.sessionId),
               !shouldOverwriteExistingSession(existing, with: snap) {
                skipped += 1
                continue
            }
            let url = sessionsDirURL.appendingPathComponent("\(snap.session.sessionId).json")
            let snapData = try encoder.encode(snap)
            try snapData.write(to: url, options: .atomic)
            sCount += 1
        }
        reload()
        return BackupRestoreSummary(
            papersImported: pCount,
            sessionsImported: sCount,
            skippedNewerSessions: skipped
        )
    }

    private func shouldOverwriteExistingSession(_ existing: SessionSnapshot, with incoming: SessionSnapshot) -> Bool {
        if incoming.flushedAtTs != existing.flushedAtTs {
            return incoming.flushedAtTs > existing.flushedAtTs
        }
        if incoming.updatedAt != existing.updatedAt {
            return incoming.updatedAt > existing.updatedAt
        }
        return incoming.events.count > existing.events.count
    }

    private func copyRegularFilesAtomically(from sourceDir: URL, to destDir: URL) throws -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceDir.path),
              let files = try? fm.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return 0
        }
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        var restored = 0
        for src in files {
            let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard !isDir, !src.lastPathComponent.hasPrefix(".") else { continue }
            let dst = destDir.appendingPathComponent(src.lastPathComponent)
            let tmp = destDir.appendingPathComponent(".\(src.lastPathComponent).tmp_\(UUID().uuidString)")
            if fm.fileExists(atPath: tmp.path) {
                try? fm.removeItem(at: tmp)
            }
            try fm.copyItem(at: src, to: tmp)
            if fm.fileExists(atPath: dst.path) {
                _ = try fm.replaceItemAt(dst, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: dst)
            }
            restored += 1
        }
        return restored
    }

    private func readPapersIndex() -> [PaperRecord] {
        guard let data = try? Data(contentsOf: papersIndexURL),
              let list = try? decoder.decode([PaperRecord].self, from: data) else {
            return []
        }
        return list
    }

    private func writePapersIndex(_ list: [PaperRecord]) throws {
        let data = try encoder.encode(list)
        try data.write(to: papersIndexURL, options: .atomic)
    }

    private func readAllSnapshots() -> [SessionSnapshot] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: sessionsDirURL, includingPropertiesForKeys: nil) else {
            return []
        }
        var results: [SessionSnapshot] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let snap = try? decoder.decode(SessionSnapshot.self, from: data) {
                results.append(snap)
            }
        }
        return results
    }

    private func readAllSessionSummaries() -> [SessionSummary] {
        readAllSnapshots().map { $0.makeSummary() }
    }

    private func validatedSafeIdentifier(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == raw,
              !raw.contains("/"),
              !raw.contains("\\"),
              !raw.contains(".."),
              raw != "." else {
            throw ZipArchiveError.unsafePath(raw)
        }
        return raw
    }
}
