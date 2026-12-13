import XCTest
import UIKit

final class ScreenCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureFourScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestV17SeedDemo"]
        app.launch()

        XCUIDevice.shared.orientation = .landscapeLeft

        // 1. 先点主界面 1「开始空白二刷」验证：直接重拼成含完整资料分析材料与表格的 PDF 进入主 ExamWorkspaceView 画布
        let redoBtn = app.buttons["start_blank_redo_btn"].firstMatch
        XCTAssertTrue(redoBtn.waitForExistence(timeout: 20), "主界面 1「开始空白二刷」按钮未出现")
        redoBtn.tap()

        let backBtn = app.buttons["返回"].firstMatch
        XCTAssertTrue(backBtn.waitForExistence(timeout: 15), "二刷重拼后未进入主画布工作区")
        Thread.sleep(forTimeInterval: 1.2)
        try captureAndSave(name: "02_v17_rebuilt_pdf_redo_canvas.jpg")
        backBtn.tap()

        // 2. 打开内置样卷，展示画布内原位悬浮语音复盘与贴边题型级诊断浮卡（01_v17_canvas_inline_voice.jpg）
        let openPaperBtn = app.buttons["open_paper_模拟行测样卷.pdf"].firstMatch
        XCTAssertTrue(openPaperBtn.waitForExistence(timeout: 12), "试卷卡片进入做题按钮未出现")
        openPaperBtn.tap()

        let retestBtn = app.buttons["inline_type_retest_btn"].firstMatch
        XCTAssertTrue(retestBtn.waitForExistence(timeout: 15), "画布内原位题型诊断浮卡或「同题型复测」按钮未出现")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "01_v17_canvas_inline_voice.jpg")

        // 3. 点击浮卡「同题型复测」生成同题型新卷直入主画布，随后打开判分成绩单展示「题型攻克闭环评估」（03_v17_type_retest_mastery.jpg）
        retestBtn.tap()
        let disappeared = NSPredicate(format: "exists == false")
        expectation(for: disappeared, evaluatedWith: retestBtn, handler: nil)
        waitForExpectations(timeout: 10)
        Thread.sleep(forTimeInterval: 1.0)

        let moreBtn = app.buttons["更多"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 10), "做题页右上角「更多」按钮未出现")
        moreBtn.tap()

        let gradingMenuBtn = app.buttons["答案与自动判分"].firstMatch
        XCTAssertTrue(gradingMenuBtn.waitForExistence(timeout: 8), "更多菜单中「答案与自动判分」未出现")
        gradingMenuBtn.tap()

        let nextRetestBtn = app.buttons["next_round_type_retest_btn"].firstMatch
        XCTAssertTrue(nextRetestBtn.waitForExistence(timeout: 12), "同题型复测「继续下一轮同题型新题复测」评估卡未出现")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "03_v17_type_retest_mastery.jpg")

        let doneBtn = app.buttons["完成"].firstMatch
        if doneBtn.waitForExistence(timeout: 4) {
            doneBtn.tap()
        }
        let exitWorkspaceBtn = app.buttons["返回"].firstMatch
        XCTAssertTrue(exitWorkspaceBtn.waitForExistence(timeout: 8), "返回主界面按钮未出现")
        exitWorkspaceBtn.tap()

        // 4. 切换主界面 3「模型与记忆」展示题型攻克进度（待攻克 / 复测中 / 已掌握）+ 真题库连接状态（04_v17_memory_type_mastery_hub.jpg）
        let modelTabBtn = app.buttons["模型与记忆"].firstMatch
        XCTAssertTrue(modelTabBtn.waitForExistence(timeout: 10), "底部「模型与记忆」Tab 按钮未出现")
        modelTabBtn.tap()

        let masteryHubCard = app.otherElements["type_mastery_hub_card"].firstMatch
        let probeBtn = app.buttons["探测本地 xingcezhenti 真题库"].firstMatch
        XCTAssertTrue(masteryHubCard.waitForExistence(timeout: 10) || probeBtn.waitForExistence(timeout: 10), "主界面 3「题型攻克进度与真题库状态」卡片未出现")
        let voiceMemorySec = app.otherElements["voice_discussions_memory_section"].firstMatch
        XCTAssertTrue(voiceMemorySec.waitForExistence(timeout: 5), "主界面 3 语音讨论记忆条目未在首屏前置展示")
        Thread.sleep(forTimeInterval: 1.0)
        try captureAndSave(name: "04_v17_memory_type_mastery_hub.jpg")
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