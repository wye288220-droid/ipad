import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestV15SeedDemo"]
        app.launch()

        XCUIDevice.shared.orientation = .landscapeLeft

        // 1. 主界面 2「学情统计」：验证 v1.4 P2 修复（4 列等宽 KPI 卡片 + 趋势曲线 X 轴日期完整露出）
        let dashboardTab = app.buttons["学情统计"].firstMatch
        XCTAssertTrue(dashboardTab.waitForExistence(timeout: 20), "底部「学情统计」Tab 未出现")
        dashboardTab.tap()
        let calendarHeading = app.staticTexts["近 28 天打卡与用时日历"].firstMatch
        XCTAssertTrue(calendarHeading.waitForExistence(timeout: 10), "主界面 2「学情统计」内容未渲染")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "01_v15_dashboard_polished.jpg")

        // 2. 主界面 3「模型与记忆」：验证「跨助手数据互联（MCP / OpenAPI / 深度链接）」+ 三通道配置
        let aiHubTab = app.buttons["模型与记忆"].firstMatch
        XCTAssertTrue(aiHubTab.waitForExistence(timeout: 8), "底部「模型与记忆」Tab 未出现")
        aiHubTab.tap()
        let hubHeading = app.staticTexts["跨助手数据互联（MCP / OpenAPI / 深度链接）"].firstMatch
        XCTAssertTrue(hubHeading.waitForExistence(timeout: 8), "主界面 3「跨助手数据互联」卡片未出现")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "02_v15_hub_mcp_sync.jpg")

        // 3. 通过「今日任务 (exampad://today)」深度链接直达做题页
        let todayDeepLinkBtn = app.buttons["今日任务链接"].firstMatch
        XCTAssertTrue(todayDeepLinkBtn.waitForExistence(timeout: 8), "未找到「今日任务链接」快捷触发按钮")
        todayDeepLinkBtn.tap()

        let backBtn = app.buttons["返回"].firstMatch
        XCTAssertTrue(backBtn.waitForExistence(timeout: 12), "深度链接跳转后做题页「‹ 返回」未出现")
        XCTAssertTrue(app.buttons["分屏"].firstMatch.waitForExistence(timeout: 8), "做题页右上角「分屏」按钮未出现")
        XCTAssertTrue(
            app.staticTexts["今日任务已就绪，可直接落笔开考"].firstMatch.waitForExistence(timeout: 6),
            "深度链接跳转横幅「今日任务已就绪，可直接落笔开考」未出现"
        )
        Thread.sleep(forTimeInterval: 0.4)
        try captureAndSave(name: "04_v15_deeplink_today_launch.jpg")

        // 4. 在做题页打开原位语音 + 思路路径对照分析 AI 对话抽屉
        let moreBtn = app.buttons["更多"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 8), "做题页右上角「更多」按钮未出现")
        moreBtn.tap()

        let openVoiceDrawerBtn = app.buttons["打开原位语音对话"].firstMatch
        XCTAssertTrue(openVoiceDrawerBtn.waitForExistence(timeout: 8), "更多菜单中「打开原位语音对话」未出现")
        openVoiceDrawerBtn.tap()

        let micBtn = app.buttons["语音输入思路"].firstMatch
        XCTAssertTrue(micBtn.waitForExistence(timeout: 10), "原位对话抽屉麦克风按钮未出现")
        let thinkingPill = app.buttons["思路路径对照分析"].firstMatch
        XCTAssertTrue(thinkingPill.waitForExistence(timeout: 8), "「思路路径对照分析」快捷胶囊未出现")
        Thread.sleep(forTimeInterval: 1.2)
        try captureAndSave(name: "03_v15_inline_voice_chat.jpg")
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
