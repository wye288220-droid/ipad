import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestV14SeedDemo"]
        app.launch()

        XCUIDevice.shared.orientation = .landscapeLeft

        // 1. 主界面 1「试卷库」
        let papersTab = app.buttons["试卷库"].firstMatch
        XCTAssertTrue(papersTab.waitForExistence(timeout: 20), "主界面底部「试卷库」Tab 未出现")
        let importBtn = app.buttons["+ 导入 PDF"].firstMatch
        XCTAssertTrue(importBtn.waitForExistence(timeout: 10), "主界面 1「+ 导入 PDF」按钮未出现")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "01_v14_home_papers.jpg")

        // 2. 主界面 2「学情统计」
        let dashboardTab = app.buttons["学情统计"].firstMatch
        XCTAssertTrue(dashboardTab.waitForExistence(timeout: 8), "底部「学情统计」Tab 未出现")
        dashboardTab.tap()
        let calendarHeading = app.staticTexts["近 28 天打卡与用时日历"].firstMatch
        XCTAssertTrue(calendarHeading.waitForExistence(timeout: 8), "主界面 2「学情统计」内容未渲染")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "02_v14_home_dashboard.jpg")

        // 3. 主界面 3「模型与记忆」
        let aiHubTab = app.buttons["模型与记忆"].firstMatch
        XCTAssertTrue(aiHubTab.waitForExistence(timeout: 8), "底部「模型与记忆」Tab 未出现")
        aiHubTab.tap()
        let cliHeading = app.staticTexts["CLI 订阅网关直连"].firstMatch
        XCTAssertTrue(cliHeading.waitForExistence(timeout: 8), "主界面 3「模型与记忆」未渲染")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "03_v14_home_models.jpg")

        // 4. 切为黑夜模式 -> 切回主界面 1 -> 点开试卷进入「黑夜做题页（含白墨钢笔笔锋 + 返回按钮 + 已去拖动）」
        let darkThemeBtn = app.buttons["黑夜"].firstMatch
        XCTAssertTrue(darkThemeBtn.waitForExistence(timeout: 6), "「黑夜」主题切换按钮未出现")
        darkThemeBtn.tap()
        Thread.sleep(forTimeInterval: 0.6)

        papersTab.tap()
        let openMockBtn = app.buttons["open_paper_模拟行测样卷.pdf"].firstMatch
        XCTAssertTrue(openMockBtn.waitForExistence(timeout: 8), "未找到演示试卷入口按钮")
        openMockBtn.tap()

        let backBtn = app.buttons["返回"].firstMatch
        XCTAssertTrue(backBtn.waitForExistence(timeout: 12), "做题页左上角「‹ 返回」按钮未出现")
        XCTAssertTrue(app.buttons["分屏"].firstMatch.waitForExistence(timeout: 8), "做题页右上角「分屏」按钮未出现")
        XCTAssertFalse(app.buttons["拖动"].exists, "做题页底栏不应再出现「拖动」按钮")
        Thread.sleep(forTimeInterval: 1.3)
        try captureAndSave(name: "04_v14_workspace_dark_fountain.jpg")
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
