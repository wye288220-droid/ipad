import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        let app = XCUIApplication()
        app.launch()

        XCUIDevice.shared.orientation = .landscapeLeft
        let splitBtn = app.buttons["分屏"].firstMatch
        XCTAssertTrue(splitBtn.waitForExistence(timeout: 20), "主界面顶部「分屏」按钮未出现")
        let moreBtn = app.buttons["更多"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 10), "顶部「更多」按钮未出现")

        // 临时关闭「仅 Apple Pencil 写」以便在模拟器划出 2 笔真实测试笔迹，展示蓝→红时间着色叠加图与计数
        moreBtn.tap()
        let pencilSwitch = app.switches.firstMatch
        if pencilSwitch.waitForExistence(timeout: 5), (pencilSwitch.value as? String) == "1" {
            pencilSwitch.tap()
            Thread.sleep(forTimeInterval: 0.3)
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.6)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.36))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.40)))
        Thread.sleep(forTimeInterval: 0.4)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.44))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.48)))
        Thread.sleep(forTimeInterval: 0.6)

        // 打开「⋯ 更多」并进入独立端侧「AI 复盘与设置」工作台
        moreBtn.tap()
        if pencilSwitch.waitForExistence(timeout: 3), (pencilSwitch.value as? String) == "0" {
            pencilSwitch.tap()
            Thread.sleep(forTimeInterval: 0.2)
        }
        let aiEntryBtn = app.buttons["AI 复盘与设置"].firstMatch
        XCTAssertTrue(aiEntryBtn.waitForExistence(timeout: 8), "未找到「AI 复盘与设置」入口按钮")
        aiEntryBtn.tap()

        // 1. 横屏「AI 复盘」— 订阅额度（官方 App）模式
        let subBtn = app.buttons["订阅额度（官方 App）"].firstMatch
        XCTAssertTrue(subBtn.waitForExistence(timeout: 8), "未找到「订阅额度（官方 App）」按钮")
        subBtn.tap()
        Thread.sleep(forTimeInterval: 1.5)
        try captureAndSave(name: "01_ai_review_subscription.jpg")

        // 2. 横屏「AI 复盘」— API 直连模式
        let apiBtn = app.buttons["API 直连"].firstMatch
        XCTAssertTrue(apiBtn.waitForExistence(timeout: 5), "未找到「API 直连」按钮")
        apiBtn.tap()
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "02_ai_review_api_direct.jpg")

        // 3. 横屏「AI 复盘」—「接口设置」Tab（切回订阅模式以便黑夜模式预览整洁，先拍设置页）
        let settingsTabBtn = app.buttons["接口设置"].firstMatch
        XCTAssertTrue(settingsTabBtn.waitForExistence(timeout: 5), "未找到「接口设置」Tab")
        settingsTabBtn.tap()
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "03_ai_review_settings.jpg")

        // 切回订阅默认模式再关闭浮层，切换至黑夜护眼主题后重开 AI 复盘验证深色高对比
        let analyzeTabBtn = app.buttons["复盘分析"].firstMatch
        if analyzeTabBtn.exists {
            analyzeTabBtn.tap()
            Thread.sleep(forTimeInterval: 0.4)
            if subBtn.exists { subBtn.tap() }
        }
        let closeBtn = app.buttons["关闭"].firstMatch
        XCTAssertTrue(closeBtn.waitForExistence(timeout: 5), "未找到 AI 复盘「关闭」按钮")
        closeBtn.tap()
        Thread.sleep(forTimeInterval: 0.8)

        moreBtn.tap()
        let darkBtn = app.buttons["黑夜"].firstMatch
        XCTAssertTrue(darkBtn.waitForExistence(timeout: 5), "未找到「黑夜」主题按钮")
        darkBtn.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(aiEntryBtn.waitForExistence(timeout: 5), "未找到「AI 复盘与设置」入口按钮")
        aiEntryBtn.tap()
        Thread.sleep(forTimeInterval: 1.4)
        try captureAndSave(name: "04_ai_review_dark_mode.jpg")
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
