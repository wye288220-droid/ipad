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
        let fitBtn = app.buttons["归位"].firstMatch

        // 1. 黑夜护眼模式横屏主画布（PDF 智能黑白互换）
        moreBtn.tap()
        let darkBtn = app.buttons["黑夜"].firstMatch
        XCTAssertTrue(darkBtn.waitForExistence(timeout: 5), "未找到「黑夜」主题按钮")
        darkBtn.tap()
        dismissPopover(in: app)
        if fitBtn.exists && fitBtn.isHittable {
            fitBtn.tap()
        }
        Thread.sleep(forTimeInterval: 2.8)
        try captureAndSave(name: "01_landscape_dark.jpg")

        // 2. 米黄护眼模式横屏主画布
        moreBtn.tap()
        let creamBtn = app.buttons["米黄"].firstMatch
        XCTAssertTrue(creamBtn.waitForExistence(timeout: 5), "未找到「米黄」主题按钮")
        creamBtn.tap()
        dismissPopover(in: app)
        Thread.sleep(forTimeInterval: 1.5)
        try captureAndSave(name: "02_landscape_cream.jpg")

        // 3. 白天模式横屏分屏态（验证 P1 分屏适宽完整显示第4列「利润率」+ P2 顶栏 0pt 位移）
        moreBtn.tap()
        let lightBtn = app.buttons["白天"].firstMatch
        XCTAssertTrue(lightBtn.waitForExistence(timeout: 5), "未找到「白天」主题按钮")
        lightBtn.tap()
        dismissPopover(in: app)
        splitBtn.tap()
        Thread.sleep(forTimeInterval: 2.0)
        try captureAndSave(name: "03_landscape_split_fit.jpg")

        // 4. 关闭分屏后展开「⋯ 更多」菜单（展示三档护眼主题 + 界面比例）
        splitBtn.tap()
        Thread.sleep(forTimeInterval: 0.8)
        moreBtn.tap()
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "04_more_menu_themes.jpg")
    }

    private func dismissPopover(in app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.7)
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
