import XCTest
import PDFKit
import Speech
import SwiftUI
import UIKit
@testable import ExamPad

final class V201HardeningAndUXTests: XCTestCase {
    private func makeTempDir(_ suffix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exampad_v201_\(suffix)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeClock(wallStart: Int64 = 1_776_000_000_000, monoStart: Int64 = 10_000) -> (
        wall: () -> Int64,
        mono: () -> Int64,
        advance: (Int64) -> Void
    ) {
        var curWall = wallStart
        var curMono = monoStart
        return (
            wall: { curWall },
            mono: { curMono },
            advance: { delta in
                curWall += delta
                curMono += delta
            }
        )
    }

    private func makeMultiPagePDF(pageTexts: [String]) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        return renderer.pdfData { ctx in
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: UIColor.black
            ]
            for txt in pageTexts {
                ctx.beginPage()
                (txt as NSString).draw(in: CGRect(x: 42, y: 48, width: 510, height: 740), withAttributes: attrs)
            }
        }
    }

    // MARK: - A1: 磁盘流式 ZIP 打包/解包（含大文件分块、坏包防损、v2.0 JSON 兼容、本地较新防覆盖）
    @MainActor
    func testA1StreamingZipLargeChunkedRoundTripAndFullArchiveRestore() throws {
        let tmpDir = makeTempDir("stream_large")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 验证 2.5MB 大文件以 32KB 分块流式写入与 CRC32 流式解包一致性
        let largeInputURL = tmpDir.appendingPathComponent("large_sample.bin")
        var pattern = Data(capacity: 2_600_000)
        let seedChunk = Data((0..<4096).map { UInt8(($0 * 7 + 13) & 0xFF) })
        for _ in 0..<635 {
            pattern.append(seedChunk)
        }
        try pattern.write(to: largeInputURL)

        let archiveURL = tmpDir.appendingPathComponent("chunked.zip")
        try StreamingZipWriter.writeArchive(
            to: archiveURL,
            entries: [
                StreamingZipSourceEntry(name: "meta.json", data: Data("{\"v\":2}".utf8)),
                StreamingZipSourceEntry(name: "large/big.bin", fileURL: largeInputURL)
            ],
            chunkSize: 32 * 1024
        )
        let extractDir = tmpDir.appendingPathComponent("extracted", isDirectory: true)
        let extracted = try StreamingZipReader.extractArchive(from: archiveURL, to: extractDir, chunkSize: 32 * 1024)
        XCTAssertEqual(extracted.count, 2)
        let restoredLargeData = try Data(contentsOf: extractDir.appendingPathComponent("large/big.bin"))
        XCTAssertEqual(restoredLargeData.count, pattern.count)
        XCTAssertEqual(restoredLargeData, pattern)

        // 验证整库（原卷 + 答案 PDF + 分章 + sessions + live_docs + memory）打包与导入
        let srcRoot = makeTempDir("src_lib")
        let dstRoot = makeTempDir("dst_lib")
        defer {
            try? FileManager.default.removeItem(at: srcRoot)
            try? FileManager.default.removeItem(at: dstRoot)
        }

        let srcLib = PaperLibrary(baseURL: srcRoot)
        let srcLiveDocs = LiveDocsStore(directoryURL: srcLib.defaultLiveDocsDirURL)
        try srcLiveDocs.saveDoc(.personaPrompt, content: "# Custom Persona Prompt v2.0.1")
        try FileManager.default.createDirectory(at: srcLib.defaultMemoryDirURL, withIntermediateDirectories: true)
        try Data("# Learned Memory".utf8).write(to: srcLib.defaultMemoryDirURL.appendingPathComponent("learner_memory.md"))

        let pdfData = makeMultiPagePDF(pageTexts: ["第一章\n第1题 资料分析题干", "第二章\n第2题 增长率"])
        let ansData = makeMultiPagePDF(pageTexts: ["第1题答案：B", "第2题答案：C"])
        let imported = try srcLib.importPaper(pdfData: pdfData, title: "行测母式全书.pdf", pageCount: 2)
        try srcLib.updateChapters(forPaperHash: imported.record.paperHash, chapters: [
            BookChapter(id: "ch1", title: "第一章", startPage: 1, endPage: 1, orderIndex: 0),
            BookChapter(id: "ch2", title: "第二章", startPage: 2, endPage: 2, orderIndex: 1)
        ])
        let ansHash = try srcLib.bindAnswerPDF(toPaperHash: imported.record.paperHash, answerPdfData: ansData, answerTitle: "配套答案.pdf")

        let store = SessionStore(paperHash: imported.record.paperHash, paperTitle: imported.record.paperTitle)
        _ = store.addStroke(samples: [StrokeSample(ts: 1_776_000_001_000, x: 500, y: 300, f: 0.5)], style: PenSlot.fine.defaultStyle())
        try srcLib.saveSessionSnapshot(store.makeSnapshot())

        let fullBackupZip = tmpDir.appendingPathComponent("library_backup.zip")
        try srcLib.exportBackupArchive(to: fullBackupZip)

        let dstLib = PaperLibrary(baseURL: dstRoot)
        let summary = try dstLib.importBackupFile(at: fullBackupZip)
        XCTAssertEqual(summary.papersImported, 1)
        XCTAssertEqual(summary.sessionsImported, 1)
        XCTAssertGreaterThanOrEqual(summary.liveDocsRestored, 3)
        XCTAssertEqual(summary.memoryFilesRestored, 1)
        XCTAssertEqual(dstLib.papers.first?.chapters.count, 2)
        XCTAssertEqual(dstLib.papers.first?.answerPdfHash, ansHash)
        XCTAssertEqual(dstLib.loadAnswerPDFData(forPaperHash: imported.record.paperHash), ansData)

        let dstLiveDocs = LiveDocsStore(directoryURL: dstLib.defaultLiveDocsDirURL)
        XCTAssertTrue(dstLiveDocs.personaPromptMarkdown.contains("Custom Persona Prompt v2.0.1"))
    }

    @MainActor
    func testA1CorruptedZipDoesNotHarmExistingLibraryAndLegacyJsonPlusNewerSessionProtection() throws {
        let tmpDir = makeTempDir("corrupt_and_compat")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let srcLib = PaperLibrary(baseURL: makeTempDir("a1_src"))
        let pdf1 = makeMultiPagePDF(pageTexts: ["第1题 旧库内容"])
        let res1 = try srcLib.importPaper(pdfData: pdf1, title: "母库试卷.pdf", pageCount: 1)

        let olderStore = SessionStore(sessionId: "sess_merge_01", paperHash: res1.record.paperHash, paperTitle: res1.record.paperTitle)
        _ = olderStore.addStroke(samples: [StrokeSample(ts: 1_776_000_001_000, x: 400, y: 200, f: 0.4)], style: PenSlot.fine.defaultStyle())
        let olderSnap = SessionSnapshot(
            session: olderStore.makeSnapshot().session,
            questionIds: olderStore.questionIds,
            events: olderStore.events,
            flushedAtTs: 10_000,
            updatedAt: 10_000
        )
        try srcLib.saveSessionSnapshot(olderSnap)

        // 1. 导出 v2.0 JSON 与 v2.0.1 ZIP 备份
        let legacyJsonData = try srcLib.exportBackupData()
        let legacyJsonURL = tmpDir.appendingPathComponent("legacy_v20.json")
        try legacyJsonData.write(to: legacyJsonURL)

        let goodZipURL = tmpDir.appendingPathComponent("good.zip")
        try srcLib.exportBackupArchive(to: goodZipURL)

        // 篡改 ZIP 字节制造 CRC32 校验失败
        var corruptedBytes = try Data(contentsOf: goodZipURL)
        corruptedBytes[min(80, corruptedBytes.count - 30)] ^= 0xFF
        let badZipURL = tmpDir.appendingPathComponent("corrupted.zip")
        try corruptedBytes.write(to: badZipURL)

        // 构建已存在“更新本地场次”的目标库
        let dstLib = PaperLibrary(baseURL: makeTempDir("a1_dst"))
        let sentinelPdf = makeMultiPagePDF(pageTexts: ["本地已有防丢卷"])
        _ = try dstLib.importPaper(pdfData: sentinelPdf, title: "本地已有防丢卷.pdf", pageCount: 1)
        let newerStore = SessionStore(sessionId: "sess_merge_01", paperHash: res1.record.paperHash, paperTitle: res1.record.paperTitle)
        _ = newerStore.addStroke(samples: [StrokeSample(ts: 1_776_000_001_000, x: 410, y: 220, f: 0.4)], style: PenSlot.fine.defaultStyle())
        _ = newerStore.addStroke(samples: [StrokeSample(ts: 1_776_000_002_000, x: 430, y: 240, f: 0.4)], style: PenSlot.fine.defaultStyle())
        let newerLocalSnap = SessionSnapshot(
            session: newerStore.makeSnapshot().session,
            questionIds: newerStore.questionIds,
            events: newerStore.events,
            flushedAtTs: 50_000,
            updatedAt: 50_000
        )
        try dstLib.saveSessionSnapshot(newerLocalSnap)

        // 损坏 ZIP 必须抛错，且绝不能损坏已有本地试卷和本地较新场次
        XCTAssertThrowsError(try dstLib.importBackupArchive(from: badZipURL))
        XCTAssertEqual(dstLib.papers.count, 1)
        XCTAssertEqual(dstLib.papers.first?.paperTitle, "本地已有防丢卷.pdf")
        XCTAssertEqual(dstLib.loadSessionSnapshot(sessionId: "sess_merge_01")?.flushedAtTs, 50_000)

        // 路径穿越校验必须拒绝
        let traversalZipURL = tmpDir.appendingPathComponent("traversal.zip")
        XCTAssertThrowsError(try StreamingZipWriter.writeArchive(
            to: traversalZipURL,
            entries: [StreamingZipSourceEntry(name: "../evil.txt", data: Data("x".utf8))]
        ))

        // 恶意 manifest.json 包含非法 paperHash ("../evil") 或非法 sessionId ("../evil_sess") 必须拒绝且不伤原库
        let evilManifest = LibraryZipArchiveManifest(
            schemaVersion: 2,
            exportedAt: 100,
            papers: [
                PaperRecord(
                    paperHash: "../evil",
                    paperTitle: "恶意穿越.pdf",
                    pageCount: 1,
                    addedAt: 100,
                    byteLength: 16
                )
            ],
            sessionIds: []
        )
        let evilManifestData = try JSONEncoder().encode(evilManifest)
        let evilManifestZip = tmpDir.appendingPathComponent("evil_manifest.zip")
        try StreamingZipWriter.writeArchive(
            to: evilManifestZip,
            entries: [
                StreamingZipSourceEntry(name: "manifest.json", data: evilManifestData),
                StreamingZipSourceEntry(name: "papers/dummy.pdf", data: pdf1)
            ]
        )
        XCTAssertThrowsError(try dstLib.importBackupArchive(from: evilManifestZip)) { err in
            XCTAssertEqual(err as? ZipArchiveError, .unsafePath("../evil"))
        }
        XCTAssertEqual(dstLib.papers.count, 1)

        // 携带合法 paperHash + 恶意 sessionId ("../evil_sess") 时整包原子拒绝，合法试卷也不得半途写入
        let atomicManifest = LibraryZipArchiveManifest(
            schemaVersion: 2,
            exportedAt: 100,
            papers: [res1.record],
            sessionIds: ["../evil_sess"]
        )
        let evilSessionJson = String(data: try JSONEncoder().encode(olderSnap), encoding: .utf8)!
            .replacingOccurrences(of: "sess_merge_01", with: "../evil_sess")
        let evilSessionZip = tmpDir.appendingPathComponent("evil_session.zip")
        try StreamingZipWriter.writeArchive(
            to: evilSessionZip,
            entries: [
                StreamingZipSourceEntry(name: "manifest.json", data: try JSONEncoder().encode(atomicManifest)),
                StreamingZipSourceEntry(name: "papers/\(res1.record.paperHash).pdf", data: pdf1),
                StreamingZipSourceEntry(name: "sessions/bad.json", data: Data(evilSessionJson.utf8))
            ]
        )
        XCTAssertThrowsError(try dstLib.importBackupArchive(from: evilSessionZip)) { err in
            XCTAssertEqual(err as? ZipArchiveError, .unsafePath("../evil_sess"))
        }
        XCTAssertEqual(dstLib.papers.count, 1, "校验失败必须在写入任何试卷前整包中止")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dstLib.papersDirURL.appendingPathComponent("\(res1.record.paperHash).pdf").path))

        // 导入 v2.0 旧 JSON 与正常 v2.0.1 ZIP 时，均不得覆盖本地较新场次并报告 skippedNewerSessions
        let jsonSummary = try dstLib.importBackupFile(at: legacyJsonURL)
        XCTAssertEqual(jsonSummary.papersImported, 1)
        XCTAssertEqual(jsonSummary.sessionsImported, 0)
        XCTAssertEqual(jsonSummary.skippedNewerSessions, 1)
        XCTAssertEqual(dstLib.loadSessionSnapshot(sessionId: "sess_merge_01")?.events.count, newerLocalSnap.events.count)
    }

    // MARK: - A2: 孤儿答案按引用计数清理 + 删书关联场次选择
    @MainActor
    func testA2OrphanAnswerPdfCleanupAndDeleteSessionsChoice() throws {
        let libRoot = makeTempDir("a2_orphan")
        defer { try? FileManager.default.removeItem(at: libRoot) }
        let lib = PaperLibrary(baseURL: libRoot)

        let pdfA = makeMultiPagePDF(pageTexts: ["教材 A 第1页"])
        let pdfB = makeMultiPagePDF(pageTexts: ["教材 B 第1页"])
        let sharedAnswer = makeMultiPagePDF(pageTexts: ["共用答案解析 PDF"])
        let replacementAnswer = makeMultiPagePDF(pageTexts: ["全新替换答案 PDF"])

        let a = try lib.importPaper(pdfData: pdfA, title: "教材A.pdf", pageCount: 1).record
        let b = try lib.importPaper(pdfData: pdfB, title: "教材B.pdf", pageCount: 1).record

        let sharedAnsHash = try lib.bindAnswerPDF(toPaperHash: a.paperHash, answerPdfData: sharedAnswer, answerTitle: "共用答案.pdf")
        _ = try lib.bindAnswerPDF(toPaperHash: b.paperHash, answerPdfData: sharedAnswer, answerTitle: "共用答案.pdf")

        let sharedAnsURL = lib.papersDirURL.appendingPathComponent("\(sharedAnsHash).pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedAnsURL.path))

        // 为 B 保存一场作答记录
        let storeB = SessionStore(sessionId: "sess_b_1", paperHash: b.paperHash, paperTitle: b.paperTitle)
        _ = storeB.addStroke(samples: [StrokeSample(ts: 1_776_000_001_000, x: 500, y: 200, f: 0.5)], style: PenSlot.fine.defaultStyle())
        try lib.saveSessionSnapshot(storeB.makeSnapshot())

        // 删除 A：因 B 仍引用 sharedAnswer，答案文件不得被误删
        try lib.deletePaper(paperHash: a.paperHash, deleteAssociatedSessions: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedAnsURL.path))

        // 给 B 更换答案后，sharedAnswer 引用归零，应被自动清理
        let newAnsHash = try lib.bindAnswerPDF(toPaperHash: b.paperHash, answerPdfData: replacementAnswer, answerTitle: "新答案.pdf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedAnsURL.path))
        let newAnsURL = lib.papersDirURL.appendingPathComponent("\(newAnsHash).pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: newAnsURL.path))

        // 默认删书（不删场次）应保留 sess_b_1；带 deleteAssociatedSessions=true 则应一并清理场次
        let pdfC = makeMultiPagePDF(pageTexts: ["教材 C 第1页"])
        let c = try lib.importPaper(pdfData: pdfC, title: "教材C.pdf", pageCount: 1).record
        let storeC = SessionStore(sessionId: "sess_c_1", paperHash: c.paperHash, paperTitle: c.paperTitle)
        try lib.saveSessionSnapshot(storeC.makeSnapshot())

        try lib.deletePaper(paperHash: b.paperHash, deleteAssociatedSessions: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: newAnsURL.path))
        XCTAssertNotNil(lib.loadSessionSnapshot(sessionId: "sess_b_1"))

        try lib.deletePaper(paperHash: c.paperHash, deleteAssociatedSessions: true)
        XCTAssertNil(lib.loadSessionSnapshot(sessionId: "sess_c_1"))
    }

    // MARK: - A3 & A4: 历史章节 pageRange 渲染隔离 + 进后台仅自由刷题自动暂停
    @MainActor
    func testA3ChapterPageRangeIsolationAndA4PracticeOnlyBackgroundPause() throws {
        // A3: 第 2 章 (P3...P4) 渲染切片必须从 pageIndex 3 开始，不能偏移成 P1–P2
        let fourPageBook = makeMultiPagePDF(pageTexts: [
            "第1页 第一章 1. 基期",
            "第2页 第一章 2. 现期",
            "第3页 第二章 1. 比重差",
            "第4页 第二章 2. 平均数"
        ])
        let ch2Loaded = PDFStripRenderer.loadPaper(
            pdfData: fourPageBook,
            title: "全书.pdf",
            pageRange: 3...4
        )
        XCTAssertEqual(ch2Loaded?.slices.map(\.block.pageIndex), [3, 4])

        // A4: 仅 .practice 进后台自动 pauseTimer()，模考与软模考保持走表
        let lib = PaperLibrary(baseURL: makeTempDir("a4_lifecycle"))
        let mem = LearningMemoryStore(directoryURL: makeTempDir("a4_mem"))

        let clkPractice = makeClock()
        let practiceStore = SessionStore(mode: .practice, timeLimitMs: nil, nowWallMsFn: clkPractice.wall, nowMonoMsFn: clkPractice.mono)
        _ = practiceStore.addStroke(samples: [StrokeSample(ts: clkPractice.wall(), x: 500, y: 200, f: 0.5)], style: PenSlot.fine.defaultStyle())
        XCTAssertFalse(practiceStore.isPaused)
        ExamPadAppLifecycle.handleScenePhaseTransition(.background, store: practiceStore, library: lib, memoryStore: mem, dueReviewCount: 0)
        XCTAssertTrue(practiceStore.isPaused, "自由刷题退后台必须自动暂停计时")
        XCTAssertNotNil(lib.loadSessionSnapshot(sessionId: practiceStore.sessionId))

        for examMode in [ExamMode.strictExam, ExamMode.softExam] {
            let clk = makeClock()
            let s = SessionStore(mode: examMode, timeLimitMs: 3600_000, nowWallMsFn: clk.wall, nowMonoMsFn: clk.mono)
            _ = s.addStroke(samples: [StrokeSample(ts: clk.wall(), x: 500, y: 200, f: 0.5)], style: PenSlot.fine.defaultStyle())
            ExamPadAppLifecycle.handleScenePhaseTransition(.background, store: s, library: lib, memoryStore: mem, dueReviewCount: 0)
            XCTAssertFalse(s.isPaused, "\(examMode.label) 退后台不得暂停走表")
        }
    }

    // MARK: - B1 / B2 / B3 / B4: 无硬编码局域网 IP + 答案分页 + 一键分享包 + 冒烟自检与 SHA-256
    @MainActor
    func testB1ToB4NetworkDiagnosticsAnswerPaginationSharePackageAndSmokeCheck() throws {
        // B1
        XCTAssertEqual(AIReviewConfig.defaultGatewayURL, "")
        XCTAssertTrue(AIReviewConfig.gatewayURLPlaceholder.contains("100.x"))
        let mcpFallback = HubSyncService.buildMCPAddress(from: "")
        XCTAssertFalse(mcpFallback.contains("192.168.0.2"))
        XCTAssertTrue(mcpFallback.hasSuffix("/mcp"))
        let localNetErr = AIReviewService.formatGatewayTransportError(
            URLError(.cannotConnectToHost),
            gatewayURL: "http://100.88.1.2:8788"
        )
        XCTAssertTrue(localNetErr.contains("本地网络"))
        XCTAssertTrue(localNetErr.contains("Tailscale"))

        // B2: 多页答案翻页与跳页越界保护
        let ansPDF = makeMultiPagePDF(pageTexts: ["答案第1页", "答案第2页 解析要点", "答案第3页"])
        let page2 = try XCTUnwrap(BookChapterParser.renderAnswerPage(answerPDFData: ansPDF, pageIndex: 2))
        XCTAssertEqual(page2.totalPages, 3)
        XCTAssertEqual(page2.pageIndex, 2)
        XCTAssertTrue(page2.text.contains("第2页"))
        XCTAssertNotNil(page2.pageImage)
        let clampedHigh = try XCTUnwrap(BookChapterParser.renderAnswerPage(answerPDFData: ansPDF, pageIndex: 99))
        XCTAssertEqual(clampedHigh.pageIndex, 3)

        // B3 & B4: 复盘分享包 + 端侧导前冒烟自检 + README_FOR_AI SHA-256 清单
        let paperPDF = makeMultiPagePDF(pageTexts: ["1. 某省 2025 年GDP 为 100 亿元。\n2. 比重差求解。"])
        let loaded = try XCTUnwrap(PDFStripRenderer.loadPaper(pdfData: paperPDF, title: "测试卷.pdf"))
        let store = SessionStore(paperHash: loaded.paperHash, paperTitle: loaded.paperTitle, layoutMap: loaded.layoutMap)
        store.setPaper(paperHash: loaded.paperHash, paperTitle: loaded.paperTitle, layoutMap: loaded.layoutMap, loadedPDF: loaded)
        _ = store.addStroke(samples: [StrokeSample(ts: 1_776_000_001_000, x: 520, y: 220, f: 0.5)], style: PenSlot.fine.defaultStyle())
        _ = store.end(reason: .manual)

        let sharePkg = try store.buildReviewSharePackage()
        XCTAssertTrue(sharePkg.smokeCheck.passed)
        XCTAssertNotNil(sharePkg.annotatedPDFData)
        XCTAssertTrue(sharePkg.readmeMarkdown.contains("端侧导前冒烟自检与 SHA-256 校验清单"))
        XCTAssertTrue(sharePkg.readmeMarkdown.contains("schemas/validate.py"))
        XCTAssertTrue(sharePkg.readmeMarkdown.contains("annotated_review.pdf"))
        XCTAssertTrue(sharePkg.readmeMarkdown.contains("sha256:"))

        let validSmoke = SessionStore.validateSessionSmoke(events: store.events)
        XCTAssertTrue(validSmoke.passed)

        // 验证冒烟自检能捕获坏事件（eventId 断号 + ts 倒退）
        XCTAssertFalse(SessionStore.validateSessionSmoke(events: []).passed)
        var broken = store.events
        if broken.count >= 2 {
            let second = broken[1]
            broken[1] = ExamEvent(
                schemaVersion: second.schemaVersion,
                eventId: "e_000999",
                ts: broken[0].ts - 500,
                activeQuestionId: second.activeQuestionId,
                payload: second.payload
            )
            let badSmoke = SessionStore.validateSessionSmoke(events: broken)
            XCTAssertFalse(badSmoke.passed)
            XCTAssertTrue(badSmoke.issues.contains(where: { $0.contains("eventId 不连续") }))
            XCTAssertTrue(badSmoke.issues.contains(where: { $0.contains("时间戳倒退") }))
        }
    }

    // MARK: - C1 / C2 / C3 / C4: 缩放分级缓存 + Pencil 双击 + 语音热词 + 活文档 3 快照回滚与同步
    @MainActor
    func testC1ToC4ZoomTierCachePencilToggleSpeechContextualLiveDocsRollbackAndSync() throws {
        // C1
        XCTAssertEqual(InfiniteExamCanvasView.zoomTier(for: 1.0), 1)
        XCTAssertEqual(InfiniteExamCanvasView.zoomTier(for: 1.8), 2)
        XCTAssertEqual(InfiniteExamCanvasView.zoomTier(for: 2.6), 3)
        XCTAssertEqual(InfiniteExamCanvasView.pageCacheKey(pageIndex: 4, zoomScale: 1.1), "4_1")
        XCTAssertEqual(InfiniteExamCanvasView.pageCacheKey(pageIndex: 4, zoomScale: 1.8), "4_2")
        XCTAssertEqual(InfiniteExamCanvasView.pageCacheKey(pageIndex: 4, zoomScale: 2.5), "4_3")
        let s1 = InfiniteExamCanvasView.renderScale(forZoomTier: 1, screenScale: 2.0)
        let s2 = InfiniteExamCanvasView.renderScale(forZoomTier: 2, screenScale: 2.0)
        let s3 = InfiniteExamCanvasView.renderScale(forZoomTier: 3, screenScale: 2.0)
        XCTAssertLessThan(s1, s2)
        XCTAssertLessThan(s2, s3)

        // C2: Pencil 双击笔/橡皮互切与非绘画工具防误切
        let toEraser = InfiniteExamCanvasView.toggledToolForPencilDoubleTap(currentTool: .bold, lastDrawingTool: .fine)
        XCTAssertEqual(toEraser.nextTool, .eraser)
        XCTAssertEqual(toEraser.rememberedDrawingTool, .bold)
        let backToBold = InfiniteExamCanvasView.toggledToolForPencilDoubleTap(currentTool: .eraser, lastDrawingTool: toEraser.rememberedDrawingTool)
        XCTAssertEqual(backToBold.nextTool, .bold)
        let keepHand = InfiniteExamCanvasView.toggledToolForPencilDoubleTap(currentTool: .hand, lastDrawingTool: .fine)
        XCTAssertEqual(keepHand.nextTool, .hand)

        // C3: 语音热词与请求选项配置
        XCTAssertTrue(VoiceSpeechRecognizer.examDomainContextualStrings.contains("资料分析"))
        XCTAssertTrue(VoiceSpeechRecognizer.examDomainContextualStrings.contains("比重差"))
        XCTAssertTrue(VoiceSpeechRecognizer.examDomainContextualStrings.contains("截位直除"))
        XCTAssertEqual(VoiceSpeechRecognizer.silenceAutoFinishSeconds, 1.8, accuracy: 0.01)
        let speechReq = SFSpeechAudioBufferRecognitionRequest()
        VoiceSpeechRecognizer.applyRequestOptions(speechReq, supportsOnDevice: true, preferOnDeviceFallback: true)
        XCTAssertEqual(speechReq.contextualStrings, VoiceSpeechRecognizer.examDomainContextualStrings)
        XCTAssertTrue(speechReq.requiresOnDeviceRecognition)

        // C4: LiveDocsStore 保留最近 3 份回滚快照与一键回滚 + StudySyncSnapshot 增量向后兼容
        let docsDir = makeTempDir("c4_livedocs")
        defer { try? FileManager.default.removeItem(at: docsDir) }
        let docs = LiveDocsStore(directoryURL: docsDir)
        for i in 1...5 {
            try docs.saveDoc(.methodMemory, content: "版本 \(i)")
        }
        let snaps = docs.listRollbackSnapshots(for: .methodMemory)
        XCTAssertEqual(snaps.count, 3, "每次保存仅保留最近 3 份历史快照")
        XCTAssertEqual(docs.methodMemoryMarkdown, "版本 5\n")
        XCTAssertTrue(try docs.rollbackLatestSnapshot(for: .methodMemory))
        XCTAssertEqual(docs.methodMemoryMarkdown, "版本 4\n")

        let lib = PaperLibrary(baseURL: makeTempDir("c4_lib"))
        let book = try lib.importPaper(pdfData: makeMultiPagePDF(pageTexts: ["第1页\n1. 测试"]), title: "分章书.pdf", pageCount: 1).record
        try lib.updateChapters(forPaperHash: book.paperHash, chapters: [
            BookChapter(id: "ch1", title: "第一章", startPage: 1, endPage: 1, orderIndex: 0)
        ])
        let bookData = try XCTUnwrap(lib.loadPaperData(paperHash: book.paperHash))
        let loadedBook = try XCTUnwrap(PDFStripRenderer.loadPaper(pdfData: bookData, title: book.paperTitle, paperHash: book.paperHash))
        let s = SessionStore(paperHash: book.paperHash, paperTitle: book.paperTitle)
        s.startFreshPaperSession(mode: .practice, timeLimitMs: nil, loaded: loadedBook, chapterId: "ch1", chapterTitle: "第一章")
        _ = s.start()
        _ = s.end(reason: .manual)
        try lib.saveSessionSnapshot(s.makeSnapshot())

        let snapshot = HubSyncService.buildSnapshot(
            papers: lib.papers,
            snapshots: lib.loadAllSessionSnapshots(),
            ledger: [],
            threads: [],
            learnerMemoryMarkdown: "",
            liveDocsSummary: docs.buildSyncSummaryDictionary()
        )
        XCTAssertEqual(snapshot.bookChapterProgress?.first?.completedCount, 1)
        XCTAssertTrue(snapshot.liveDocsSummary?["method_memory"]?.contains("版本 4") == true)

        // 验证缺失 v2.0.1 新字段的旧版 JSON 仍可无损解码
        var jsonObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as! [String: Any]
        jsonObj.removeValue(forKey: "liveDocsSummary")
        jsonObj.removeValue(forKey: "bookChapterProgress")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObj)
        let decodedLegacy = try JSONDecoder().decode(StudySyncSnapshot.self, from: legacyData)
        XCTAssertNil(decodedLegacy.liveDocsSummary)
        XCTAssertNil(decodedLegacy.bookChapterProgress)
    }

    func testKimiPresetActiveModelOmittedTemperatureAndHttp400TemperatureAutoRetry() async throws {
        final class MockTransport: HTTPTransport, @unchecked Sendable {
            var handler: ((URLRequest) throws -> (Data, HTTPURLResponse))?
            private(set) var capturedRequests: [URLRequest] = []
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                capturedRequests.append(request)
                if let handler { return try handler(request) }
                return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        final class MockStore: APIKeyStore, @unchecked Sendable {
            func saveKey(_ key: String, for provider: AIAPIProvider) throws {}
            func loadKey(for provider: AIAPIProvider) -> String? { nil }
            func deleteKey(for provider: AIAPIProvider) throws {}
            func hasKey(for provider: AIAPIProvider) -> Bool { false }
            func saveGatewayToken(_ token: String) throws {}
            func loadGatewayToken() -> String? { nil }
            func deleteGatewayToken() throws {}
            func hasGatewayToken() -> Bool { false }
        }

        // 1. Kimi 预设切至当前在役模型，且常见 Kimi 模型 upfront 省略 temperature 避免 400
        let kimiPreset = try XCTUnwrap(AIAPIProvider.openAICompatibleQuickPresets.first(where: { $0.name == "Kimi" }))
        XCTAssertEqual(kimiPreset.baseURL, "https://api.moonshot.cn/v1")
        XCTAssertEqual(kimiPreset.defaultModel, "kimi-k3.1-pro")

        let service = AIReviewService(transport: MockTransport(), keyStore: MockStore())
        for kimiModel in ["kimi-k3.1-pro", "kimi-k3", "kimi-k2-0711-preview", "kimi-latest", "moonshotai/kimi-k2.5"] {
            let cfg = AIReviewConfig(
                preferredMode: .apiDirect,
                apiProvider: .openAICompatible,
                baseURL: "https://api.moonshot.cn/v1",
                model: kimiModel
            )
            let req = try service.buildURLRequest(config: cfg, apiKey: "sk-kimi-openplatform-1", prompt: "OK", jpegImages: [])
            let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as! [String: Any]
            XCTAssertNil(body["temperature"], "\(kimiModel) 不应发送 temperature=0.2")
        }

        // 2. 未来未知模型首次发送 temperature=0.2 被服务端拒绝（HTTP 400 invalid temperature）时，自动去掉 temperature 重试并成功
        let retryTransport = MockTransport()
        let retryService = AIReviewService(transport: retryTransport, keyStore: MockStore())
        let futureCfg = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .openAICompatible,
            baseURL: "https://api.moonshot.cn/v1",
            model: "moonshot-future-v4"
        )
        var attemptCount = 0
        retryTransport.handler = { req in
            attemptCount += 1
            let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as! [String: Any]
            if attemptCount == 1 {
                XCTAssertNotNil(body["temperature"])
                let err = #"{"error":{"message":"invalid temperature: only 1 is allowed for this model","type":"invalid_request_error"}}"#
                return (Data(err.utf8), HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
            } else {
                XCTAssertNil(body["temperature"])
                let ok = #"{"choices":[{"message":{"content":"OK"}}]}"#
                return (Data(ok.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let reply = try await retryService.testConnection(config: futureCfg, apiKey: "sk-kimi-openplatform-2")
        XCTAssertEqual(reply, "OK")
        XCTAssertEqual(retryTransport.capturedRequests.count, 2)

        // 3. 携带图片时依次触发 temperature 400 与 image_url 400，仍应无缝降级为无 temperature 纯文本重试
        let combinedTransport = MockTransport()
        let combinedService = AIReviewService(transport: combinedTransport, keyStore: MockStore())
        var combinedStep = 0
        combinedTransport.handler = { req in
            combinedStep += 1
            let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as! [String: Any]
            let msgs = try XCTUnwrap(body["messages"] as? [[String: Any]])
            if combinedStep == 1 {
                XCTAssertNotNil(body["temperature"])
                XCTAssertTrue(msgs.first?["content"] is [[String: Any]])
                let err = #"{"error":{"message":"invalid temperature: only 1 is allowed","type":"invalid_request_error"}}"#
                return (Data(err.utf8), HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
            } else if combinedStep == 2 {
                XCTAssertNil(body["temperature"])
                XCTAssertTrue(msgs.first?["content"] is [[String: Any]])
                let err = #"{"error":{"message":"unknown variant image_url","type":"invalid_request_error"}}"#
                return (Data(err.utf8), HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
            } else {
                XCTAssertNil(body["temperature"])
                XCTAssertTrue(msgs.first?["content"] is String)
                let ok = #"{"choices":[{"message":{"content":"已按文本完成解析"}}]}"#
                return (Data(ok.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let analysis = try await combinedService.analyzeWithAPI(
            config: futureCfg,
            apiKey: "sk-kimi-openplatform-3",
            prompt: "第1题复盘",
            jpegImages: [Data([0xFF, 0xD8, 0xFF, 0xD9])]
        )
        XCTAssertEqual(combinedTransport.capturedRequests.count, 3)
        XCTAssertTrue(analysis.contains("已按文本完成解析"))

        // 4. 验证自定义 URLSessionHTTPTransport 已解除 URLSession.shared 60 秒封顶，并验证 SSE 流式解析（含 reasoning_content -> content、中途断流保留已收内容）
        let defaultTransport = URLSessionHTTPTransport()
        XCTAssertGreaterThanOrEqual(defaultTransport.session.configuration.timeoutIntervalForRequest, 240)
        XCTAssertGreaterThanOrEqual(defaultTransport.session.configuration.timeoutIntervalForResource, 600)

        final class MockStreamTransport: StreamingHTTPTransport, @unchecked Sendable {
            var streamHandler: ((URLRequest) throws -> HTTPStreamResult)?
            private(set) var capturedRequests: [URLRequest] = []
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                fatalError("should route through sendStream when StreamingHTTPTransport is adopted")
            }
            func sendStream(_ request: URLRequest) async throws -> HTTPStreamResult {
                capturedRequests.append(request)
                return try streamHandler!(request)
            }
        }
        final class DummyStore2: APIKeyStore, @unchecked Sendable {
            func saveKey(_ key: String, for provider: AIAPIProvider) throws {}
            func loadKey(for provider: AIAPIProvider) -> String? { nil }
            func deleteKey(for provider: AIAPIProvider) throws {}
            func hasKey(for provider: AIAPIProvider) -> Bool { false }
            func saveGatewayToken(_ token: String) throws {}
            func loadGatewayToken() -> String? { nil }
            func deleteGatewayToken() throws {}
            func hasGatewayToken() -> Bool { false }
        }

        let streamTransport = MockStreamTransport()
        streamTransport.streamHandler = { req in
            let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as! [String: Any]
            XCTAssertEqual(body["stream"] as? Bool, true)
            XCTAssertEqual(body["reasoning_effort"] as? String, "low")
            let sseLines = [
                #"data: {"choices":[{"delta":{"reasoning_content":"先检查连通"}}]}"#,
                #"data: {"choices":[{"delta":{"content":"O"}}]}"#,
                #"data: {"choices":[{"delta":{"content":"K"}}]}"#,
                "data: [DONE]"
            ]
            let linesStream = AsyncThrowingStream<String, Error> { cont in
                for l in sseLines { cont.yield(l) }
                cont.finish()
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return .lines(linesStream, resp)
        }
        let streamService = AIReviewService(transport: streamTransport, keyStore: DummyStore2())
        let k3Cfg = AIReviewConfig(
            preferredMode: .apiDirect,
            apiProvider: .openAICompatible,
            baseURL: "https://api.moonshot.cn/v1",
            model: "kimi-k3"
        )
        let streamReply = try await streamService.testConnection(config: k3Cfg, apiKey: "sk-kimi-stream-1")
        XCTAssertEqual(streamReply, "OK")

        // 中途断流但已接收前缀正文时应保留已产出内容，不丢失 Token 成果
        let partialTransport = MockStreamTransport()
        partialTransport.streamHandler = { req in
            let linesStream = AsyncThrowingStream<String, Error> { cont in
                cont.yield(#"data: {"choices":[{"delta":{"content":"列式：现期 / (1 + r)"}}]}"#)
                cont.finish(throwing: URLError(.networkConnectionLost))
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return .lines(linesStream, resp)
        }
        let partialService = AIReviewService(transport: partialTransport, keyStore: DummyStore2())
        let partialReply = try await partialService.analyzeWithAPI(config: k3Cfg, apiKey: "sk-kimi-stream-2", prompt: "讲解第1题", jpegImages: [])
        XCTAssertTrue(partialReply.contains("列式：现期 / (1 + r)"))
        XCTAssertTrue(partialReply.contains("流式传输在中途断开"))
    }
}
