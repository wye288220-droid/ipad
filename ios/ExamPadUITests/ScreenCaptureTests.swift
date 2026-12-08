import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestV16SeedDemo"]
        app.launch()

        XCUIDevice.shared.orientation = .landscapeLeft

        // 1. 主界面 1「试卷库」：验证顶部「今日到期错题二刷（1/3/7 天）」横幅 + 一键导出错题本 PDF + 答案徽标
        let redoBtn = app.buttons["start_blank_redo_btn"].firstMatch
        XCTAssertTrue(redoBtn.waitForExistence(timeout: 20), "主界面 1 顶部「开始空白二刷」按钮未出现")
        let exportBookBtn = app.buttons["export_mistake_book_btn"].firstMatch
        XCTAssertTrue(exportBookBtn.waitForExistence(timeout: 8), "主界面 1 顶部「导出错题本 PDF」按钮未出现")
        Thread.sleep(forTimeInterval: 0.9)
        try captureAndSave(name: "02_v16_home_spaced_review.jpg")

        // 2. 错题空白二刷工作台：原题高清裁切区 + 空白钢笔演算区 + 默认折叠防剧透错因
        redoBtn.tap()
        let masteredBtn = app.buttons["redo_mastered_btn"].firstMatch
        XCTAssertTrue(masteredBtn.waitForExistence(timeout: 10), "空白二刷工作台底部「做对了」按钮未出现")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "03_v16_clean_redo_canvas.jpg")

        let closeRedoBtn = app.buttons["关闭"].firstMatch
        XCTAssertTrue(closeRedoBtn.waitForExistence(timeout: 6), "空白二刷工作台「关闭」按钮未出现")
        closeRedoBtn.tap()

        // 3. 一键导出「ExamPad 专属错题复习本 PDF」实时渲染预览页
        XCTAssertTrue(exportBookBtn.waitForExistence(timeout: 8), "返回试卷库后未找到「导出错题本 PDF」")
        exportBookBtn.tap()
        let importBookBtn = app.buttons["导入本机试卷库"].firstMatch
        XCTAssertTrue(importBookBtn.waitForExistence(timeout: 10), "错题本 PDF 预览页「导入本机试卷库」按钮未出现")
        Thread.sleep(forTimeInterval: 1.2)
        try captureAndSave(name: "04_v16_mistake_book_pdf_preview.jpg")

        let closePreviewBtn = app.buttons["关闭"].firstMatch
        XCTAssertTrue(closePreviewBtn.waitForExistence(timeout: 6), "错题本预览页「关闭」按钮未出现")
        closePreviewBtn.tap()

        // 4. 进入做题页打开「⋯ 更多 -> 答案与自动判分」查看自动判分成绩单与优先复盘队列
        let openPaperBtn = app.buttons["open_paper_模拟行测样卷.pdf"].firstMatch
        XCTAssertTrue(openPaperBtn.waitForExistence(timeout: 10), "试卷卡片进入做题按钮未出现")
        openPaperBtn.tap()

        let moreBtn = app.buttons["更多"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 12), "做题页右上角「更多」按钮未出现")
        moreBtn.tap()

        let gradingMenuBtn = app.buttons["答案与自动判分"].firstMatch
        XCTAssertTrue(gradingMenuBtn.waitForExistence(timeout: 8), "更多菜单中「答案与自动判分」未出现")
        gradingMenuBtn.tap()

        let enqueueBtn = app.buttons["enqueue_spaced_review_btn"].firstMatch
        XCTAssertTrue(enqueueBtn.waitForExistence(timeout: 10), "判分成绩单「将错题加入 1/3/7 天二刷计划」按钮未出现")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "01_v16_grading_sheet.jpg")
    }

    private func captureAndSave(name: String) throws {
        let rawImage = XCUIScreen.main.screenshot().image
        let resized = resizeToMaxEdge(rawImage, maxLongEdge: 1400)
        guard let jpegData = resized.jpegData(compressionQuality: 0.85) else {
            XCTFail("无法生成 JPEG: \(name)")
            return
        }

        let hostDir = URL(fileURLWithPath: "/tmp/exampad_shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: hostDir, withIntermediateDirectories: true)
        try? jpegData.write(to: hostDir.appendingPathComponent(name), options: .atomic)

        let simTmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("exampad_shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: simTmpDir, withIntermediateDirectories: true)
        try? jpegData.write(to: simTmpDir.appendingPathComponent(name), options: .atomic)

        let attachment = XCTAttachment(data: jpegData, uniformTypeIdentifier: "public.jpeg")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func resizeToMaxEdge(_ image: UIImage, maxLongEdge: CGFloat) -> UIImage {
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        let longEdge = max(pixelW, pixelH)
        guard longEdge > 0 else { return image }

        let ratio = min(1.0, maxLongEdge / longEdge)
        let targetSize = CGSize(
            width: max(1, (pixelW * ratio).rounded()),
            height: max(1, (pixelH * ratio).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
