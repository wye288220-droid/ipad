import XCTest
@testable import ExamPad

final class PaperLibraryTests: XCTestCase {
    private var tempRoot: URL!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("exampad_lib_test_\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        super.tearDown()
    }

    // P1-A CryptoKit SHA-256 精确哈希与等长不同内容防误去重
    @MainActor
    func testSHA256AndEqualLengthDistinction() throws {
        XCTAssertEqual(
            PaperLibrary.sha256Hex(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        let pdfA = Data("%PDF-1.4\nExam-Alpha-Content-12345".utf8)
        let pdfB = Data("%PDF-1.4\nExam-Beta--Content-12345".utf8)
        XCTAssertEqual(pdfA.count, pdfB.count)
        XCTAssertNotEqual(PaperLibrary.sha256Hex(pdfA), PaperLibrary.sha256Hex(pdfB))
    }

    // V2-4 入库、SHA-256 去重、保存场次、删除与完整 JSON 备份导入恢复
    @MainActor
    func testLibraryImportDeduplicateAndBackupRestore() throws {
        let lib = PaperLibrary(baseURL: tempRoot)
        let pdfData = MockExamPDFGenerator.generateMockPaperData()

        let first = try lib.importPaper(pdfData: pdfData, title: "模考卷一.pdf", pageCount: 3)
        XCTAssertFalse(first.deduplicated)
        XCTAssertEqual(lib.papers.count, 1)

        // 重复导入同一二进制应命中去重
        let second = try lib.importPaper(pdfData: pdfData, title: "副本.pdf", pageCount: 3)
        XCTAssertTrue(second.deduplicated)
        XCTAssertEqual(lib.papers.count, 1)
        XCTAssertEqual(second.record.paperHash, first.record.paperHash)

        // 写入场次记录
        let store = SessionStore(
            paperHash: first.record.paperHash,
            paperTitle: first.record.paperTitle
        )
        _ = store.addStroke(
            samples: [StrokeSample(ts: 1_770_000_001_000, x: 700, y: 200, f: 0.5)],
            style: PenSlot.fine.defaultStyle()
        )
        try lib.saveSessionSnapshot(store.makeSnapshot())
        XCTAssertEqual(lib.sessions.count, 1)

        // 导出备份并在全新隔离目录恢复
        let backupData = try lib.exportBackupData()

        let restoreRoot = tempRoot.appendingPathComponent("restored", isDirectory: true)
        let restoredLib = PaperLibrary(baseURL: restoreRoot)
        let counts = try restoredLib.importBackupData(backupData)
        XCTAssertEqual(counts.papersImported, 1)
        XCTAssertEqual(counts.sessionsImported, 1)
        XCTAssertEqual(restoredLib.loadPaperData(paperHash: first.record.paperHash), pdfData)
        XCTAssertNotNil(restoredLib.loadSessionSnapshot(sessionId: store.sessionId))

        // 删除校验
        try lib.deleteSession(sessionId: store.sessionId)
        try lib.deletePaper(paperHash: first.record.paperHash)
        XCTAssertTrue(lib.sessions.isEmpty)
        XCTAssertTrue(lib.papers.isEmpty)
    }
}
