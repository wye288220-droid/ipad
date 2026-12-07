import XCTest
import UIKit
@testable import ExamPad

final class SessionStoreTests: XCTestCase {
    private func makeMockClock(wallStart: Int64 = 1_770_000_000_000, monoStart: Int64 = 10_000) -> (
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

    // A1.4 缩放双射不变性：zoom=1 与 zoom=2 同画布位置写笔偏差 < 2pt
    @MainActor
    func testZoomBijectionInvariance() throws {
        let vp1 = CanvasViewport(zoom: 1.0, ox: -400, oy: 0)
        let vp2 = CanvasViewport(zoom: 2.0, ox: -1100, oy: -80)
        let targetCanvas = CanvasPoint(x: 820.5, y: 310.25)

        let screen1 = CanvasCoords.canvasToScreen(cx: targetCanvas.x, cy: targetCanvas.y, viewport: vp1)
        let screen2 = CanvasCoords.canvasToScreen(cx: targetCanvas.x, cy: targetCanvas.y, viewport: vp2)

        let back1 = CanvasCoords.screenToCanvas(sx: screen1.x, sy: screen1.y, viewport: vp1)
        let back2 = CanvasCoords.screenToCanvas(sx: screen2.x, sy: screen2.y, viewport: vp2)

        XCTAssertLessThan(hypot(back1.x - back2.x, back1.y - back2.y), 0.001)
    }

    // A1.5 / A1.6 / A1.7 视口记录、画5笔擦2笔、撤销erase与撤销stroke_add
    @MainActor
    func testStrokesEraseUndoReplay() throws {
        let clock = makeMockClock()
        let store = SessionStore(
            layoutMap: [
                LayoutBlock(blockId: "b_001", source: "pdf_page", pageIndex: 1, canvasRect: [600, 40, 794, 1123], role: "question")
            ],
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )
        _ = store.start()
        _ = store.recordViewport(CanvasViewport(zoom: 1.25, ox: -350, oy: -20))

        for i in 0..<5 {
            let xBase = 650.0 + Double(i) * 40.0
            let samples = [
                StrokeSample(ts: store.currentTs(), x: xBase, y: 120, f: 0.45),
                StrokeSample(ts: store.currentTs() + 12, x: xBase + 15, y: 135, f: 0.65)
            ]
            XCTAssertTrue(store.addStroke(samples: samples, style: PenSlot.fine.defaultStyle()).isOK)
        }
        XCTAssertEqual(store.state.activeStrokes.count, 5)

        // 擦除前两笔
        let eraseRes = store.eraseAtRect([645, 110, 715, 145])
        XCTAssertTrue(eraseRes.isOK)
        XCTAssertEqual(store.state.activeStrokes.count, 3)

        // 撤销擦除 -> 恢复到 5 笔
        let undoErase = store.undo()
        XCTAssertTrue(undoErase.isOK)
        XCTAssertEqual(store.state.activeStrokes.count, 5)

        // 再撤销最后一次 stroke_add -> 剩 4 笔
        let undoStroke = store.undo()
        XCTAssertTrue(undoStroke.isOK)
        XCTAssertEqual(store.state.activeStrokes.count, 4)
    }

    // A1.8 / A1.9 / V2-3 切题回退与扩展至 135 题 + 改选历史
    @MainActor
    func testQuestionSwitchRollbackAndAnswerHistory() throws {
        let clock = makeMockClock()
        let store = SessionStore(nowWallMsFn: clock.wall, nowMonoMsFn: clock.mono)
        _ = store.start()

        XCTAssertTrue(store.switchToQuestion("q002").isOK)
        XCTAssertTrue(store.switchToQuestion("q135").isOK)
        XCTAssertEqual(store.questionIds.count, 135)
        XCTAssertEqual(store.activeQuestionId, "q135")

        let rb = store.switchToQuestion("q001", isRollback: true)
        XCTAssertTrue(rb.isOK)
        if case .questionSwitch(let fromId, let toId, let isRollback)? = rb.event?.payload {
            XCTAssertEqual(fromId, "q135")
            XCTAssertEqual(toId, "q001")
            XCTAssertTrue(isRollback)
        } else {
            XCTFail("Expected questionSwitch payload")
        }

        XCTAssertTrue(store.selectAnswer(.A).isOK)
        XCTAssertTrue(store.selectAnswer(.B).isOK)
        XCTAssertTrue(store.selectAnswer(.A).isOK)
        XCTAssertEqual(store.state.answers["q001"], .A)
    }

    // A1.10 / A1.11 严格模考到点锁定 + 软模考超时标记 + 单调时钟切后台不停表
    @MainActor
    func testStrictTimeoutLockAndSoftExamOvertime() throws {
        let strictClock = makeMockClock()
        let strictStore = SessionStore(
            mode: .strictExam,
            timeLimitMs: 10_000,
            nowWallMsFn: strictClock.wall,
            nowMonoMsFn: strictClock.mono
        )
        _ = strictStore.start()
        strictClock.advance(10_500)
        XCTAssertTrue(strictStore.checkTimeLimit())
        XCTAssertTrue(strictStore.ended)
        XCTAssertTrue(strictStore.locked)

        let rejected = strictStore.addStroke(
            samples: [StrokeSample(ts: strictStore.currentTs(), x: 700, y: 200)],
            style: PenSlot.fine.defaultStyle()
        )
        XCTAssertFalse(rejected.isOK)

        let softClock = makeMockClock()
        let softStore = SessionStore(
            mode: .softExam,
            timeLimitMs: 10_000,
            nowWallMsFn: softClock.wall,
            nowMonoMsFn: softClock.mono
        )
        _ = softStore.start()
        softClock.advance(15_000)
        XCTAssertFalse(softStore.checkTimeLimit())
        XCTAssertFalse(softStore.isWithinTimeLimit())

        let ansRes = softStore.selectAnswer(.C)
        XCTAssertTrue(ansRes.isOK)
        if case .answerSelect(_, _, _, let within)? = ansRes.event?.payload {
            XCTAssertFalse(within)
        } else {
            XCTFail("Expected answerSelect payload")
        }
    }

    // A1.12 / V3-2 / V3-3 30s 节流落盘崩溃恢复 + 纯手写标记 + 拖看自由 + 首笔静默开考零丢失
    @MainActor
    func testRecoveryFlushAndSilentAutoStart() throws {
        let clock = makeMockClock()
        let persistence = InMemorySessionPersistence()
        let store = SessionStore(
            mode: .strictExam,
            layoutMap: [
                LayoutBlock(blockId: "b_001", source: "pdf_page", pageIndex: 1, canvasRect: [600, 40, 794, 1123], role: "question")
            ],
            persistence: persistence,
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )

        // 未开考状态可自由计算柔性边界与偏离，不会触发 start()
        let vpRes = store.recordViewport(CanvasViewport(zoom: 1.0, ox: -500, oy: 0))
        XCTAssertFalse(vpRes.isOK)
        XCTAssertNil(store.startTs)

        // V3-1 边界防拖飞与偏离检测
        let farOff = CanvasViewport(zoom: 1.0, ox: -9000, oy: -9000)
        XCTAssertTrue(CanvasCoords.isPaperOffCenter(viewport: farOff, layoutMap: store.layoutMap, screenWidth: 1024, screenHeight: 768))
        let clamped = CanvasCoords.clampViewportToPaper(viewport: farOff, layoutMap: store.layoutMap, screenWidth: 1024, screenHeight: 768)
        XCTAssertGreaterThan(clamped.ox, -5000)

        // V3-3 直接落笔静默自动开考，且首笔零丢失
        let firstSamples = [
            StrokeSample(ts: clock.wall(), x: 700, y: 120, f: 0.5, alt: 1.2, azi: 0.4),
            StrokeSample(ts: clock.wall() + 10, x: 740, y: 140, f: 0.6, alt: 1.2, azi: 0.4)
        ]
        let strokeRes = store.addStroke(samples: firstSamples, style: PenSlot.bold.defaultStyle(boldColorHex: "#dc2626"))
        XCTAssertTrue(strokeRes.isOK)
        XCTAssertNotNil(store.startTs)
        XCTAssertEqual(store.events.count, 2) // session_start + stroke_add

        // 10 秒内非强制 flush 被节流
        clock.advance(10_000)
        XCTAssertTrue(store.flush(force: false).throttled)

        // 满 30 秒后自动落盘
        clock.advance(25_000)
        let flushed = store.flush(force: false)
        XCTAssertFalse(flushed.throttled)
        XCTAssertGreaterThan(flushed.flushed, 0)

        // 崩溃恢复验证
        clock.advance(5_000)
        XCTAssertNotNil(SessionStore.hasPendingRecovery(persistence: persistence))
        let recovered = SessionStore.recover(persistence: persistence, nowWallMsFn: clock.wall, nowMonoMsFn: clock.mono)
        XCTAssertNotNil(recovered)
        XCTAssertEqual(recovered?.state.activeStrokes.count, 1)
        XCTAssertEqual(recovered?.exportSessionMeta().answerInputMode, "handwriting_ai")
        XCTAssertGreaterThanOrEqual(recovered?.elapsedMs() ?? 0, 40_000)
    }

    // A1.13 / A1.14 / V2-2 严格契约编码（显式 null、无额外键、NaN 过滤、ZIP 魔数）
    @MainActor
    func testStrictEventSchemaContractAndZipExport() throws {
        let clock = makeMockClock()
        let store = SessionStore(
            mode: .practice,
            layoutMap: [
                LayoutBlock(blockId: "b_001", source: "pdf_page", pageIndex: 1, canvasRect: [600, 40, 794, 1123], role: "question")
            ],
            nowWallMsFn: clock.wall,
            nowMonoMsFn: clock.mono
        )
        let badSample = StrokeSample(ts: clock.wall(), x: 650, y: 120, f: Double.nan, alt: Double.infinity, azi: 0.5)
        XCTAssertNil(badSample.f)
        XCTAssertNil(badSample.alt)
        XCTAssertNotNil(badSample.azi)

        _ = store.addStroke(samples: [badSample], style: PenSlot.highlighter.defaultStyle())
        _ = store.selectAnswer(.D)
        _ = store.end(reason: .manual)

        let jsonlData = try store.exportEventsJsonlData()
        let lines = String(decoding: jsonlData, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(lines.count, 4)

        let allowedKeysByType: [String: Set<String>] = [
            "session_start": ["schemaVersion", "eventId", "ts", "type", "activeQuestionId", "mode", "timeLimitMs"],
            "stroke_add": ["schemaVersion", "eventId", "ts", "type", "activeQuestionId", "strokeId", "startTs", "endTs", "layer", "samples"],
            "answer_select": ["schemaVersion", "eventId", "ts", "type", "activeQuestionId", "questionId", "fromOption", "toOption", "withinTimeLimit"],
            "session_end": ["schemaVersion", "eventId", "ts", "type", "activeQuestionId", "reason"]
        ]

        for line in lines {
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            XCTAssertNotNil(obj)
            let type = obj?["type"] as? String ?? ""
            let expectedKeys = allowedKeysByType[type]
            XCTAssertNotNil(expectedKeys)
            XCTAssertEqual(Set(obj!.keys), expectedKeys!)

            if type == "session_start" {
                // practice 模式 timeLimitMs 必须显式为 JSON null，不可缺键
                XCTAssertTrue(obj?["timeLimitMs"] is NSNull)
            }
            if type == "answer_select" {
                // 首次作答 fromOption 必须显式为 JSON null
                XCTAssertTrue(obj?["fromOption"] is NSNull)
            }
            if type == "stroke_add", let samples = obj?["samples"] as? [[String: Any]], let s0 = samples.first {
                XCTAssertNil(s0["f"])
                XCTAssertNil(s0["alt"])
                XCTAssertNotNil(s0["azi"])
                XCTAssertTrue(Set(s0.keys).isSubset(of: ["ts", "x", "y", "f", "alt", "azi"]))
            }
        }

        // ZIP 魔数与文件名检验
        let zipData = try store.exportZipData()
        XCTAssertGreaterThan(zipData.count, 64)
        XCTAssertEqual([zipData[0], zipData[1], zipData[2], zipData[3]], [0x50, 0x4B, 0x03, 0x04])
        let zipAscii = String(decoding: zipData, as: UTF8.self)
        XCTAssertTrue(zipAscii.contains("session.json"))
        XCTAssertTrue(zipAscii.contains("events.jsonl"))
    }

    // v1.1 护眼三主题持久化 + 米黄暖纸 / 黑夜 PDF 柔和黑白互换渲染验证
    @MainActor
    func testAppearanceThemePersistenceAndPDFRendering() throws {
        let suiteName = "exampad_theme_test_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建隔离 UserDefaults")
            return
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        XCTAssertEqual(AppAppearanceTheme.loadSaved(defaults: defaults), .light)
        AppAppearanceTheme.dark.save(to: defaults)
        XCTAssertEqual(AppAppearanceTheme.loadSaved(defaults: defaults), .dark)
        AppAppearanceTheme.cream.save(to: defaults)
        XCTAssertEqual(AppAppearanceTheme.loadSaved(defaults: defaults), .cream)

        let pdfData = MockExamPDFGenerator.generateMockPaperData()
        guard let paper = PDFStripRenderer.loadPaper(pdfData: pdfData, title: "主题样卷.pdf"),
              let firstSlice = paper.slices.first else {
            XCTFail("模拟 PDF 加载失败")
            return
        }

        guard let lightImg = PDFStripRenderer.renderSlice(document: paper.document, slice: firstSlice, scale: 1.0, theme: .light),
              let creamImg = PDFStripRenderer.renderSlice(document: paper.document, slice: firstSlice, scale: 1.0, theme: .cream),
              let darkImg = PDFStripRenderer.renderSlice(document: paper.document, slice: firstSlice, scale: 1.0, theme: .dark) else {
            XCTFail("主题 PDF 切片渲染失败")
            return
        }

        let lightStats = try sampleRGBStats(of: lightImg)
        let creamStats = try sampleRGBStats(of: creamImg)
        let darkStats = try sampleRGBStats(of: darkImg)

        // 白天模式整体高亮白纸；米黄模式纸底暖黄 R > B；黑夜模式深炭底亮度远低于白天
        XCTAssertGreaterThan(lightStats.meanLuma, 200.0)
        XCTAssertGreaterThan(creamStats.meanR, creamStats.meanB + 8.0)
        XCTAssertLessThan(darkStats.meanLuma, 70.0)
        XCTAssertLessThan(darkStats.meanLuma, lightStats.meanLuma - 140.0)
    }

    private func sampleRGBStats(of image: UIImage) throws -> (meanR: Double, meanG: Double, meanB: Double, meanLuma: Double) {
        guard let cg = image.cgImage else {
            throw NSError(domain: "ExamPadTests", code: 1)
        }
        let w = cg.width
        let h = cg.height
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "ExamPadTests", code: 2)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var sumR = 0.0, sumG = 0.0, sumB = 0.0, count = 0.0
        for y in stride(from: 8, to: h, by: 16) {
            for x in stride(from: 8, to: w, by: 16) {
                let idx = (y * w + x) * 4
                sumR += Double(raw[idx])
                sumG += Double(raw[idx + 1])
                sumB += Double(raw[idx + 2])
                count += 1.0
            }
        }
        let r = sumR / count
        let g = sumG / count
        let b = sumB / count
        return (r, g, b, 0.299 * r + 0.587 * g + 0.114 * b)
    }
}
