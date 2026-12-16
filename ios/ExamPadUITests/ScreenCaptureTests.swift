import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        // 1. 黑夜模式进入新 PDF 弹出三模式选择弹窗（01_v19_dark_mode_launch_modal.jpg）
        let darkApp = XCUIApplication()
        darkApp.launchArguments = ["-UITestV19DarkLaunchModal"]
        darkApp.launch()
        XCUIDevice.shared.orientation = .landscapeLeft

        let launchModal = darkApp.otherElements["exam_mode_launch_sheet"].firstMatch
        XCTAssertTrue(launchModal.waitForExistence(timeout: 20), "黑夜模式进入新 PDF 未弹出三模式选择弹窗")
        let strictCard = darkApp.buttons["launch_mode_card_strict_exam"].firstMatch
        if strictCard.waitForExistence(timeout: 5) {
            strictCard.tap()
        }
        let startBtn = darkApp.buttons["launch_mode_start_btn"].firstMatch
        XCTAssertTrue(startBtn.waitForExistence(timeout: 8), "三模式弹窗缺少「开始做题」按钮")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "01_v19_dark_mode_launch_modal.jpg")
        darkApp.terminate()

        // 2. 答题进行中的干净做题画布：无语音复盘按钮、顶底栏 0pt 未移位、笔迹正常渲染（02_v19_clean_exam_canvas_no_voice.jpg）
        let app = XCUIApplication()
        app.launchArguments = ["-UITestV19SeedDemo"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft

        let openPaperBtn = app.buttons["open_paper_模拟行测样卷.pdf"].firstMatch
        XCTAssertTrue(openPaperBtn.waitForExistence(timeout: 20), "试卷库进入做题按钮未出现")
        openPaperBtn.tap()

        let backBtn = app.buttons["返回"].firstMatch
        XCTAssertTrue(backBtn.waitForExistence(timeout: 15), "未能进入做题工作区")
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertFalse(app.buttons["canvas_inline_voice_btn"].exists, "答题进行中不应显示右下角语音复盘按钮")
        try captureAndSave(name: "02_v19_clean_exam_canvas_no_voice.jpg")

        // 3. 交卷后「左 PDF · 右 AI」分屏复盘界面：左 PDF 聚焦到目标题号+笔迹，右 AI 窗口展示语音输入与列式步骤卡片（03_v19_post_submit_split_pdf_ai_formula.jpg）
        let timerBtn = app.buttons["workspace_timer_btn"].firstMatch
        XCTAssertTrue(timerBtn.waitForExistence(timeout: 8), "顶部计时按钮未找到")
        timerBtn.tap()

        let earlySubmitBtn = app.buttons["early_submit_btn"].firstMatch
        XCTAssertTrue(earlySubmitBtn.waitForExistence(timeout: 8), "提前交卷按钮未出现")
        earlySubmitBtn.tap()

        let voiceBtn = app.buttons["canvas_inline_voice_btn"].firstMatch
        XCTAssertTrue(voiceBtn.waitForExistence(timeout: 8), "交卷后未出现右下角语音复盘按钮")

        timerBtn.tap()
        let splitReviewBtn = app.buttons["open_split_ai_btn"].firstMatch
        XCTAssertTrue(splitReviewBtn.waitForExistence(timeout: 8), "交卷态未出现「打开左 PDF 右 AI 复盘」按钮")
        splitReviewBtn.tap()

        let voiceMic = app.buttons["ai_drawer_voice_mic_btn"].firstMatch
        XCTAssertTrue(voiceMic.waitForExistence(timeout: 10), "右侧 AI 分屏抽屉未打开")
        Thread.sleep(forTimeInterval: 1.2)
        try captureAndSave(name: "03_v19_post_submit_split_pdf_ai_formula.jpg")

        // 返回主界面并切换至「模型与记忆」
        backBtn.tap()
        let modelTabBtn = app.buttons["模型与记忆"].firstMatch
        XCTAssertTrue(modelTabBtn.waitForExistence(timeout: 10), "底部「模型与记忆」Tab 按钮未出现")
        modelTabBtn.tap()

        // 4. 点击「保存 API 配置」后自动高亮「当前通道：API 直连」与状态徽章（04_v19_api_direct_auto_enabled.jpg）
        let saveApiBtn = app.buttons["save_api_config_btn"].firstMatch
        XCTAssertTrue(saveApiBtn.waitForExistence(timeout: 10), "「保存 API 配置」按钮未出现")
        var scrollAttempts = 0
        while !saveApiBtn.isHittable && scrollAttempts < 3 {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
            scrollAttempts += 1
        }
        saveApiBtn.tap()

        let activeBadge = app.staticTexts["api_channel_active_badge"].firstMatch
        XCTAssertTrue(activeBadge.waitForExistence(timeout: 8), "保存 API 配置后未自动高亮「通道已开启 · 已存 Key」徽章")
        let topChannelText = app.staticTexts["当前通道：API 直连"].firstMatch
        XCTAssertTrue(topChannelText.waitForExistence(timeout: 5), "右上角未自动切为「当前通道：API 直连」")
        Thread.sleep(forTimeInterval: 0.8)
        try captureAndSave(name: "04_v19_api_direct_auto_enabled.jpg")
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
