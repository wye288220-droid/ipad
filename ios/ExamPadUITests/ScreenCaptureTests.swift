import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestV13SeedDemo"]
        app.launch()

        XCUIDevice.shared.orientation = .landscapeLeft
        let splitBtn = app.buttons["分屏"].firstMatch
        XCTAssertTrue(splitBtn.waitForExistence(timeout: 20), "主界面顶部「分屏」按钮未出现")
        let moreBtn = app.buttons["更多"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 10), "顶部「更多」按钮未出现")
        Thread.sleep(forTimeInterval: 1.0)

        // 临时关闭「仅 Apple Pencil 写」以便在模拟卷第 1 题旁划出 2 笔演算笔迹
        moreBtn.tap()
        let pencilSwitch = app.switches["仅 Apple Pencil 写（笔指分离）"].firstMatch
        let targetSwitch = pencilSwitch.exists ? pencilSwitch : app.switches.firstMatch
        if targetSwitch.waitForExistence(timeout: 5), (targetSwitch.value as? String) == "1" {
            targetSwitch.tap()
            Thread.sleep(forTimeInterval: 0.3)
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.6)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.60))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.63)))
        Thread.sleep(forTimeInterval: 0.35)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.66))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.69)))
        Thread.sleep(forTimeInterval: 0.5)

        // 恢复「仅 Apple Pencil 写」，使单指拖拽可直接平顺滚动长卷
        moreBtn.tap()
        if targetSwitch.waitForExistence(timeout: 4), (targetSwitch.value as? String) == "0" {
            targetSwitch.tap()
            Thread.sleep(forTimeInterval: 0.3)
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.6)

        // 1. 慢速上滑至第 1 页末尾与第 2 页开头接缝处，拍摄「无缝去页码长纸」
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
            .press(forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)), withVelocity: .slow, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 0.4)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            .press(forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)), withVelocity: .slow, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 0.9)
        try captureAndSave(name: "01_v13_seamless_paper.jpg")

        // 2. 回到第 1 题位置并点击原位批注标，展开「左看 PDF + 右侧丝滑 AI 对话抽屉」
        let fitBtn = app.buttons["归位"].firstMatch
        XCTAssertTrue(fitBtn.waitForExistence(timeout: 5), "未找到「归位」按钮")
        fitBtn.tap()
        Thread.sleep(forTimeInterval: 0.9)

        let pinBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第 1 题")).firstMatch
        if !pinBtn.waitForExistence(timeout: 5) || !pinBtn.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                .press(forDuration: 0.06, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)), withVelocity: .slow, thenHoldForDuration: 0.08)
            Thread.sleep(forTimeInterval: 0.6)
        }
        XCTAssertTrue(pinBtn.waitForExistence(timeout: 6), "未找到画布原位批注标「第 1 题」")
        pinBtn.tap()
        Thread.sleep(forTimeInterval: 1.2)
        try captureAndSave(name: "02_v13_inline_chat_drawer.jpg")

        // 3. 从抽屉顶栏进入 AI 工作台并切换至「记忆档案」Tab
        let openSettingsBtn = app.buttons["切换 AI 通道与记忆"].firstMatch
        XCTAssertTrue(openSettingsBtn.waitForExistence(timeout: 6), "未找到抽屉「切换 AI 通道与记忆」按钮")
        openSettingsBtn.tap()
        Thread.sleep(forTimeInterval: 0.9)

        let memoryTabBtn = app.buttons["记忆档案"].firstMatch
        XCTAssertTrue(memoryTabBtn.waitForExistence(timeout: 6), "未找到「记忆档案」Tab")
        memoryTabBtn.tap()
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "03_v13_memory_archive.jpg")

        // 4. 切换至「接口设置」Tab 拍摄三通道与 CLI 订阅网关配置
        let settingsTabBtn = app.buttons["接口设置"].firstMatch
        XCTAssertTrue(settingsTabBtn.waitForExistence(timeout: 5), "未找到「接口设置」Tab")
        settingsTabBtn.tap()
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "04_v13_cli_gateway_settings.jpg")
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
