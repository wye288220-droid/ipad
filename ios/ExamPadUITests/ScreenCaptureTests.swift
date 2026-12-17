import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestV20SeedDemo"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft

        // 1. 分章书选择子窗口 + 默认最近优先 + 实心绿圆圈白色数字计数 + 绑定答案状态（01_v20_book_chapter_picker_green_badges.jpg）
        let openBookBtn = app.buttons["open_paper_资料分析逻辑母式 1000 题.pdf"].firstMatch
        scrollUntilHittable(openBookBtn, in: app)
        XCTAssertTrue(openBookBtn.waitForExistence(timeout: 20), "未找到分章书本入口")
        openBookBtn.tap()

        let chapterSheet = app.otherElements["book_chapter_picker_sheet"].firstMatch
        XCTAssertTrue(chapterSheet.waitForExistence(timeout: 12), "点击分章书未弹出章节选择子窗口")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "01_v20_book_chapter_picker_green_badges.jpg")

        let closePickerBtn = app.buttons["close_chapter_picker_btn"].firstMatch
        XCTAssertTrue(closePickerBtn.waitForExistence(timeout: 6), "章节选择弹窗缺少关闭按钮")
        closePickerBtn.tap()

        // 2. 打开《模拟行测样卷.pdf》并提前交卷 -> 左 PDF 右 AI 逻辑构建者分屏复盘（02_v20_post_submit_split_logic_builder_formula.jpg）
        let openPaperBtn = app.buttons["open_paper_模拟行测样卷.pdf"].firstMatch
        scrollUntilHittable(openPaperBtn, in: app, scrollDownFirst: true)
        XCTAssertTrue(openPaperBtn.waitForExistence(timeout: 15), "未找到模拟行测样卷入口")
        openPaperBtn.tap()

        let backBtn = app.buttons["返回"].firstMatch
        XCTAssertTrue(backBtn.waitForExistence(timeout: 15), "未能进入做题工作区")

        let timerBtn = app.buttons["workspace_timer_btn"].firstMatch
        XCTAssertTrue(timerBtn.waitForExistence(timeout: 8), "顶部计时按钮未找到")
        timerBtn.tap()

        let earlySubmitBtn = app.buttons["early_submit_btn"].firstMatch
        XCTAssertTrue(earlySubmitBtn.waitForExistence(timeout: 8), "提前交卷按钮未出现")
        earlySubmitBtn.tap()

        timerBtn.tap()
        let splitReviewBtn = app.buttons["open_split_ai_btn"].firstMatch
        XCTAssertTrue(splitReviewBtn.waitForExistence(timeout: 8), "交卷态未出现「打开左 PDF 右 AI 复盘」按钮")
        splitReviewBtn.tap()

        let voiceMic = app.buttons["ai_drawer_voice_mic_btn"].firstMatch
        XCTAssertTrue(voiceMic.waitForExistence(timeout: 10), "右侧 AI 分屏抽屉未打开")
        XCTAssertTrue(app.buttons["view_bound_answer_btn"].waitForExistence(timeout: 5), "已绑定答案后应出现「查看答案页」按钮")
        XCTAssertTrue(app.buttons["deposit_mother_formula_btn"].waitForExistence(timeout: 5), "AI 回复底部应出现「沉淀母式」按钮")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "02_v20_post_submit_split_logic_builder_formula.jpg")

        // 4. 点更多 -> 底板与场景剧本预览窗（04_v20_annotated_storyboard_preview.jpg）
        let moreBtn = app.buttons["更多"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 8), "更多菜单按钮未找到")
        moreBtn.tap()

        let storyboardItem = app.buttons["底板与场景剧本预览"].firstMatch
        XCTAssertTrue(storyboardItem.waitForExistence(timeout: 8), "更多菜单缺少「底板与场景剧本预览」入口")
        storyboardItem.tap()

        let storyboardSheet = app.otherElements["annotated_storyboard_preview_sheet"].firstMatch
        XCTAssertTrue(storyboardSheet.waitForExistence(timeout: 12), "底板与场景剧本预览窗未弹出")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "04_v20_annotated_storyboard_preview.jpg")

        let closePreviewBtn = app.buttons["close_storyboard_preview_btn"].firstMatch
        if closePreviewBtn.waitForExistence(timeout: 5) {
            closePreviewBtn.tap()
        } else {
            let fallbackClose = app.buttons["关闭"].firstMatch
            if fallbackClose.waitForExistence(timeout: 3) {
                fallbackClose.tap()
            }
        }

        // 返回主界面并切到「模型与记忆」Tab -> 展示外置活文档三件套 + Kimi 预设 + CLI 连接指引（03_v20_live_docs_and_kimi_preset.jpg）
        backBtn.tap()
        let modelTabBtn = app.buttons["模型与记忆"].firstMatch
        XCTAssertTrue(modelTabBtn.waitForExistence(timeout: 10), "底部「模型与记忆」Tab 按钮未出现")
        modelTabBtn.tap()

        let liveDocsCard = app.otherElements["live_docs_editor_card"].firstMatch
        XCTAssertTrue(liveDocsCard.waitForExistence(timeout: 10), "外置活文档三件套卡片未出现")

        let openAICompatBtn = app.buttons["OpenAI 兼容"].firstMatch
        scrollUntilHittable(openAICompatBtn, in: app)
        if openAICompatBtn.waitForExistence(timeout: 6) {
            openAICompatBtn.tap()
        }
        let kimiBtn = app.buttons["Kimi"].firstMatch
        if kimiBtn.waitForExistence(timeout: 5) {
            kimiBtn.tap()
        }
        let kimiLatestPill = app.buttons["kimi-latest"].firstMatch
        app.scrollViews.firstMatch.swipeUp(velocity: .slow)
        scrollUntilHittable(app.secureTextFields["api_key_input"].firstMatch, in: app)
        XCTAssertTrue(kimiLatestPill.waitForExistence(timeout: 5), "切换 Kimi 后应优先展示 moonshot/kimi 快捷模型胶囊")
        XCTAssertTrue(app.buttons["cli_gateway_guide_btn"].waitForExistence(timeout: 5), "CLI 网关卡片缺少「连接指引」按钮")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "03_v20_live_docs_and_kimi_preset.jpg")
    }

    private func scrollUntilHittable(_ element: XCUIElement, in app: XCUIApplication, scrollDownFirst: Bool = false) {
        if scrollDownFirst && !element.isHittable {
            app.scrollViews.firstMatch.swipeDown(velocity: .fast)
        }
        var attempts = 0
        while !element.isHittable && attempts < 4 {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
            attempts += 1
        }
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
