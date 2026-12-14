import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestV18SeedDemo"]
        app.launch()

        XCUIDevice.shared.orientation = .landscapeLeft

        // 1. 主界面 1「开始空白二刷」-> 重拼 PDF（含资料分析完整材料与选项）直入主画布（02_v18_rebuilt_pdf_redo_canvas.jpg）
        let redoBtn = app.buttons["start_blank_redo_btn"].firstMatch
        XCTAssertTrue(redoBtn.waitForExistence(timeout: 20), "主界面 1「开始空白二刷」按钮未出现")
        redoBtn.tap()

        let backBtn = app.buttons["返回"].firstMatch
        XCTAssertTrue(backBtn.waitForExistence(timeout: 15), "二刷重拼后未进入主画布工作区")
        Thread.sleep(forTimeInterval: 1.2)
        try captureAndSave(name: "02_v18_rebuilt_pdf_redo_canvas.jpg")
        backBtn.tap()

        // 2. 打开内置样卷，复点已激活「细笔」弹出「笔锋手感」三选一快选浮条（01_v18_canvas_nib_picker.jpg）
        let openPaperBtn = app.buttons["open_paper_模拟行测样卷.pdf"].firstMatch
        XCTAssertTrue(openPaperBtn.waitForExistence(timeout: 12), "试卷卡片进入做题按钮未出现")
        openPaperBtn.tap()

        let finePenBtn = app.buttons["dock_fine_pen_btn"].firstMatch
        XCTAssertTrue(finePenBtn.waitForExistence(timeout: 15), "做题页底栏细笔按钮未出现")
        Thread.sleep(forTimeInterval: 0.6)
        finePenBtn.tap()

        let nibPicker = app.otherElements["nib_style_quick_picker"].firstMatch
        XCTAssertTrue(nibPicker.waitForExistence(timeout: 8), "复点细笔未弹出「笔锋手感快选浮条」")
        Thread.sleep(forTimeInterval: 0.8)
        try captureAndSave(name: "01_v18_canvas_nib_picker.jpg")

        // 选中「钢笔锋」验证点击生效并收起，随后点右上角「⋯ 更多」同时展示三主题 + 三档笔锋（03_v18_more_menu_nib_and_theme.jpg）
        let fountainBtn = app.buttons["nib_quick_fountainPen"].firstMatch
        XCTAssertTrue(fountainBtn.waitForExistence(timeout: 5), "笔锋快选浮条缺少钢笔锋选项")
        fountainBtn.tap()
        Thread.sleep(forTimeInterval: 0.5)

        let moreBtn = app.buttons["更多"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 10), "做题页右上角「更多」按钮未出现")
        moreBtn.tap()

        let moreNibBtn = app.buttons["more_nib_fountainPen"].firstMatch
        XCTAssertTrue(moreNibBtn.waitForExistence(timeout: 8), "更多菜单中未出现「笔锋手感」三选一分段按钮")
        Thread.sleep(forTimeInterval: 0.8)
        try captureAndSave(name: "03_v18_more_menu_nib_and_theme.jpg")

        // 收起「更多」弹窗并返回主界面
        let dismissRegion = app.otherElements["PopoverDismissRegion"].firstMatch
        if dismissRegion.exists {
            dismissRegion.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        }
        let exitWorkspaceBtn = app.buttons["返回"].firstMatch
        XCTAssertTrue(exitWorkspaceBtn.waitForExistence(timeout: 8), "返回主界面按钮未出现")
        exitWorkspaceBtn.tap()

        // 4. 切换主界面 3「模型与记忆」展示 DeepSeek 激活 + 自由模型/拉取模型列表 + 铺满 3 卡 + 语音讨论记忆（04_v18_api_deepseek_model_discovery.jpg）
        let modelTabBtn = app.buttons["模型与记忆"].firstMatch
        XCTAssertTrue(modelTabBtn.waitForExistence(timeout: 10), "底部「模型与记忆」Tab 按钮未出现")
        modelTabBtn.tap()

        let masteryHubCard = app.otherElements["type_mastery_hub_card"].firstMatch
        XCTAssertTrue(masteryHubCard.waitForExistence(timeout: 10), "主界面 3「题型攻克进度与真题库状态」卡片未出现")
        let fetchBtn = app.buttons["fetch_models_btn"].firstMatch
        XCTAssertTrue(fetchBtn.waitForExistence(timeout: 10), "API 直连「拉取模型」按钮未出现")
        let fetchedTray = app.otherElements["fetched_models_tray"].firstMatch
        XCTAssertTrue(fetchedTray.waitForExistence(timeout: 8), "在线拉取/快捷模型胶囊托盘未出现")
        if !fetchedTray.isHittable {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
        }
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "04_v18_api_deepseek_model_discovery.jpg")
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
