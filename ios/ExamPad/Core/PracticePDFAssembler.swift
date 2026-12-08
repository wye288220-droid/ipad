import Foundation
import PDFKit
import UIKit

/// 主画布当前练习上下文（普通套卷 / 1-3-7 天到期错题重拼二刷 / 同题型真题循环复测）
public enum WorkspacePracticeContext: Equatable, Sendable {
    case regularPaper
    case spacedRedo(itemIds: [String], title: String)
    case typeRetest(module: String, questionType: String, bankQids: [String])
}

/// 伴随当前主画布会话的拼卷与题型元数据
public struct ActivePracticeSessionMetadata: Equatable, Sendable {
    public var context: WorkspacePracticeContext
    public var questionTypesByQid: [String: String]
    public var moduleByQid: [String: String]
    public var bankQidsByQid: [String: String]
    public var spacedItemIdsByQid: [String: String]
    public var usedDemoFallback: Bool
    public var setupHint: String?

    public init(
        context: WorkspacePracticeContext = .regularPaper,
        questionTypesByQid: [String: String] = [:],
        moduleByQid: [String: String] = [:],
        bankQidsByQid: [String: String] = [:],
        spacedItemIdsByQid: [String: String] = [:],
        usedDemoFallback: Bool = false,
        setupHint: String? = nil
    ) {
        self.context = context
        self.questionTypesByQid = questionTypesByQid
        self.moduleByQid = moduleByQid
        self.bankQidsByQid = bankQidsByQid
        self.spacedItemIdsByQid = spacedItemIdsByQid
        self.usedDemoFallback = usedDemoFallback
        self.setupHint = setupHint
    }
}

/// 实时拼装后可直接推送进入 ExamWorkspaceView 全屏主画布的无缝复习试卷
public struct AssembledPracticePaper: Sendable {
    public let pdfData: Data
    public let title: String
    public let subtitle: String
    public let questionIds: [String]
    public let answerKey: [String: AnswerOption]
    public let questionTypesByQid: [String: String]
    public let moduleByQid: [String: String]
    public let bankQidsByQid: [String: String]
    public let spacedItemIdsByQid: [String: String]
    public let pageCount: Int
}

/// 纯原生（UIGraphicsPDFRenderer + PDFKit）无缝复盘/同题型复测拼卷引擎
/// 资料分析强制完整嵌入上方材料文本与表格/图表，共享同一篇材料的多题自动分组不重复印刷，并留足空白演算区
public enum PracticePDFAssembler {
    public static let pageSize = CGSize(width: 794.0, height: 1123.0)

    // MARK: - 1. 从 1/3/7 天到期错题列表拼卷（二刷直入主画布）
    @MainActor
    public static func assembleFromSpacedReview(
        items: [SpacedReviewItem],
        library: PaperLibrary?,
        title: String = "错题空白二刷专练卷"
    ) -> AssembledPracticePaper {
        var paperCache: [String: (doc: PDFDocument, slices: [PDFPageSlice])] = [:]
        if let library {
            for item in items where paperCache[item.paperHash] == nil {
                if let pdfData = library.loadPaperData(paperHash: item.paperHash),
                   let doc = PDFDocument(data: pdfData),
                   let loaded = PDFStripRenderer.loadPaper(
                    pdfData: pdfData,
                    title: item.paperTitle,
                    paperHash: item.paperHash,
                    seamless: SeamlessMergeSettings.isEnabled()
                   ) {
                    paperCache[item.paperHash] = (doc, loaded.slices)
                }
            }
        }

        let workItems = items
        var answerKey: [String: AnswerOption] = [:]
        var questionIds: [String] = []
        var qTypes: [String: String] = [:]
        var modules: [String: String] = [:]
        var spacedIds: [String: String] = [:]

        for (idx, item) in workItems.enumerated() {
            let qid = String(format: "q%03d", idx + 1)
            questionIds.append(qid)
            if let opt = AnswerOption(rawValue: item.correctOption.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) {
                answerKey[qid] = opt
            }
            if let qt = item.questionType, !qt.isEmpty {
                qTypes[qid] = qt
            }
            modules[qid] = item.moduleTag
            spacedIds[qid] = item.id
        }

        let renderer = UIGraphicsPDFRenderer(
            bounds: CGRect(origin: .zero, size: pageSize),
            format: UIGraphicsPDFRendererFormat()
        )
        let inkDark = UIColor(hex: "#09090B")
        let inkMuted = UIColor(hex: "#71717A")
        let borderLight = UIColor(hex: "#E4E4E7")
        let badgeBg = UIColor(hex: "#F4F4F5")
        let dotColor = UIColor(hex: "#D4D4D8")

        let data = renderer.pdfData { ctx in
            let marginX: CGFloat = 52.0
            let contentW = pageSize.width - (marginX * 2)
            var cursorY: CGFloat = 0

            func beginFreshPage(isFirst: Bool) {
                ctx.beginPage()
                if isFirst {
                    drawBannerHeader(
                        title: title,
                        subtitle: "按遗忘曲线自动重拼 · 资料分析附完整材料与统计表，请用钢笔在空白演算区独立作答（默认不剧透旧错因）",
                        badgeText: "共 \(workItems.count) 题 · 无缝主画布二刷",
                        marginX: marginX,
                        contentW: contentW,
                        inkDark: inkDark,
                        inkMuted: inkMuted,
                        borderLight: borderLight
                    )
                    cursorY = 104.0
                } else {
                    cursorY = 44.0
                }
            }

            beginFreshPage(isFirst: true)

            if workItems.isEmpty {
                drawInfoBox(
                    "暂无到期二刷错题。完成自动判分并将错题加入计划后，即可在此拼出无缝二刷试卷。",
                    rect: CGRect(x: marginX, y: cursorY, width: contentW, height: 110),
                    bg: badgeBg,
                    ink: inkMuted
                )
                return
            }

            var printedMaterialFingerprints = Set<String>()

            for (idx, item) in workItems.enumerated() {
                let cached = paperCache[item.paperHash]

                // 1) 若该题含资料分析材料且同篇材料尚未在本卷印刷，先完整渲染上方材料区
                let passageImg: UIImage? = {
                    guard let pRect = item.passageRect, let pair = cached else { return nil }
                    return PDFStripRenderer.renderRegion(
                        document: pair.doc,
                        slices: pair.slices,
                        canvasRect: pRect.cgRect,
                        scale: 2.0,
                        theme: .light
                    )
                }()
                let cleanMatText = (item.materialText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let matImgs = (item.materialImagesBase64 ?? []).compactMap { BankQuestionItem.decodeDataURLImage($0) }
                let matFingerprint: String? = {
                    if let pRect = item.passageRect {
                        return "rect:\(item.paperHash):\(Int(pRect.x)):\(Int(pRect.y)):\(Int(pRect.width)):\(Int(pRect.height))"
                    }
                    if !cleanMatText.isEmpty {
                        return "text:\(cleanMatText.prefix(120))"
                    }
                    return nil
                }()

                if let fp = matFingerprint, !printedMaterialFingerprints.contains(fp),
                   (passageImg != nil || !cleanMatText.isEmpty || !matImgs.isEmpty) {
                    printedMaterialFingerprints.insert(fp)
                    let matH = estimateMaterialBlockHeight(
                        passageImg: passageImg,
                        materialText: cleanMatText,
                        materialImages: matImgs,
                        contentW: contentW
                    )
                    if cursorY + matH + 30 > pageSize.height - 40 {
                        beginFreshPage(isFirst: false)
                    }
                    cursorY = drawMaterialSection(
                        title: "【\(item.moduleTag)共享材料】来源：\(item.paperTitle)",
                        passageImage: passageImg,
                        materialText: cleanMatText,
                        materialImages: matImgs,
                        atY: cursorY,
                        marginX: marginX,
                        contentW: contentW,
                        inkDark: inkDark,
                        badgeBg: badgeBg,
                        borderLight: borderLight
                    )
                    cursorY += 14.0
                }

                // 2) 渲染本题题干与选项 + 充足空白点阵演算区
                let qImg: UIImage? = cached.flatMap { pair in
                    PDFStripRenderer.renderRegion(
                        document: pair.doc,
                        slices: pair.slices,
                        canvasRect: item.canvasRect.cgRect,
                        scale: 2.0,
                        theme: .light
                    )
                }
                let qBlockH: CGFloat = {
                    if let img = qImg, img.size.width > 0 {
                        let ratio = img.size.height / img.size.width
                        return min(240.0, max(120.0, (contentW - 16.0) * ratio))
                    }
                    return estimateTextHeight(item.stemText ?? "【\(item.questionLabel)】", width: contentW - 24, font: UIFont.systemFont(ofSize: 13.5)) + 96.0
                }()
                let scratchH: CGFloat = 220.0
                let totalNeeded = 28.0 + qBlockH + 8.0 + scratchH + 16.0

                if cursorY + totalNeeded > pageSize.height - 32.0 {
                    beginFreshPage(isFirst: false)
                }

                let headerBar = CGRect(x: marginX, y: cursorY, width: contentW, height: 24)
                badgeBg.setFill()
                UIBezierPath(roundedRect: headerBar, cornerRadius: 5).fill()
                drawParagraph(
                    "第 \(idx + 1) 题  ·  \(item.questionLabel)  |  \(item.moduleTag)  |  \(item.stageBadgeText)  |  \(item.paperTitle)",
                    in: headerBar.insetBy(dx: 10, dy: 4),
                    font: UIFont.systemFont(ofSize: 11.5, weight: .semibold),
                    color: inkDark
                )
                cursorY += 28.0

                let qRect = CGRect(x: marginX, y: cursorY, width: contentW, height: qBlockH)
                drawCardFrame(qRect, border: borderLight)
                if let img = qImg {
                    drawAspectFitImage(img, in: qRect.insetBy(dx: 8, dy: 6))
                } else {
                    var bodyLines = [item.stemText ?? "【\(item.questionLabel) · \(item.moduleTag)】请参考上方材料与选项完成独立作答。"]
                    if let opts = item.optionsMap {
                        for key in ["A", "B", "C", "D"] {
                            if let val = opts[key] { bodyLines.append("\(key). \(val)") }
                        }
                    }
                    drawParagraph(bodyLines.joined(separator: "\n"), in: qRect.insetBy(dx: 14, dy: 12), font: UIFont.systemFont(ofSize: 13.5), color: inkDark)
                }
                cursorY += qBlockH + 8.0

                let scratchRect = CGRect(x: marginX, y: cursorY, width: contentW, height: scratchH)
                drawScratchBox(scratchRect, label: "第 \(idx + 1) 题空白演算草稿区（不带旧草稿、不剧透错因，直接钢笔演算）", border: borderLight, dotColor: dotColor, inkMuted: inkMuted)
                cursorY += scratchH + 16.0
            }
        }

        let pdfDoc = PDFDocument(data: data)
        return AssembledPracticePaper(
            pdfData: data,
            title: title,
            subtitle: "到期错题无缝重拼卷（含资料分析完整材料）",
            questionIds: questionIds.isEmpty ? ["q001"] : questionIds,
            answerKey: answerKey,
            questionTypesByQid: qTypes,
            moduleByQid: modules,
            bankQidsByQid: [:],
            spacedItemIdsByQid: spacedIds,
            pageCount: pdfDoc?.pageCount ?? 1
        )
    }

    // MARK: - 2. 从 ERRRC/xingcezhenti 召回相似真题拼成同题型复测卷（不剧透答案）
    public static func assembleFromBankQuestions(
        questions: [BankQuestionItem],
        targetModule: String,
        targetQuestionType: String
    ) -> AssembledPracticePaper {
        let title = "同题型复测卷 · \(targetQuestionType)"
        var answerKey: [String: AnswerOption] = [:]
        var questionIds: [String] = []
        var qTypes: [String: String] = [:]
        var modules: [String: String] = [:]
        var bankQids: [String: String] = [:]

        for (idx, q) in questions.enumerated() {
            let qid = String(format: "q%03d", idx + 1)
            questionIds.append(qid)
            if let opt = q.answerOption {
                answerKey[qid] = opt
            }
            qTypes[qid] = q.questionType.isEmpty ? targetQuestionType : q.questionType
            modules[qid] = q.module.isEmpty ? targetModule : q.module
            bankQids[qid] = q.qid
        }

        let renderer = UIGraphicsPDFRenderer(
            bounds: CGRect(origin: .zero, size: pageSize),
            format: UIGraphicsPDFRendererFormat()
        )
        let inkDark = UIColor(hex: "#09090B")
        let inkMuted = UIColor(hex: "#71717A")
        let borderLight = UIColor(hex: "#E4E4E7")
        let badgeBg = UIColor(hex: "#F4F4F5")
        let dotColor = UIColor(hex: "#D4D4D8")

        let data = renderer.pdfData { ctx in
            let marginX: CGFloat = 52.0
            let contentW = pageSize.width - (marginX * 2)
            var cursorY: CGFloat = 0

            func beginFreshPage(isFirst: Bool) {
                ctx.beginPage()
                if isFirst {
                    drawBannerHeader(
                        title: title,
                        subtitle: "模块：\(targetModule) · 专项巩固真题（资料分析已附完整材料与图表 · 答案隐藏至交卷判分揭晓）",
                        badgeText: "共 \(questions.count) 题 · 目标全对无卡壳",
                        marginX: marginX,
                        contentW: contentW,
                        inkDark: inkDark,
                        inkMuted: inkMuted,
                        borderLight: borderLight
                    )
                    cursorY = 104.0
                } else {
                    cursorY = 44.0
                }
            }

            beginFreshPage(isFirst: true)

            if questions.isEmpty {
                drawInfoBox(
                    "暂无匹配同题型真题，请检查本地 xingcezhenti 目录配置。",
                    rect: CGRect(x: marginX, y: cursorY, width: contentW, height: 110),
                    bg: badgeBg,
                    ink: inkMuted
                )
                return
            }

            var printedMaterials = Set<String>()

            for (idx, q) in questions.enumerated() {
                let matText = q.materialText.trimmingCharacters(in: .whitespacesAndNewlines)
                let matImgs = q.materialImages.compactMap { BankQuestionItem.decodeDataURLImage($0) }
                let stemImgs = q.stemImages.compactMap { BankQuestionItem.decodeDataURLImage($0) }

                if !matText.isEmpty || !matImgs.isEmpty {
                    let matFP = "\(matText.prefix(120))|\(matImgs.count)"
                    if !printedMaterials.contains(matFP) {
                        printedMaterials.insert(matFP)
                        let matH = estimateMaterialBlockHeight(
                            passageImg: nil,
                            materialText: matText,
                            materialImages: matImgs,
                            contentW: contentW
                        )
                        if cursorY + matH + 36 > pageSize.height - 40 {
                            beginFreshPage(isFirst: false)
                        }
                        cursorY = drawMaterialSection(
                            title: "【资料分析材料】\(q.paperTitle.isEmpty ? "同题型真题" : q.paperTitle)",
                            passageImage: nil,
                            materialText: matText,
                            materialImages: matImgs,
                            atY: cursorY,
                            marginX: marginX,
                            contentW: contentW,
                            inkDark: inkDark,
                            badgeBg: badgeBg,
                            borderLight: borderLight
                        )
                        cursorY += 14.0
                    }
                }

                // 渲染题干 + 题干配图 + A/B/C/D 选项 + 空白演算区（不渲染 answer 与 explanation，防剧透！）
                let stemFont = UIFont.systemFont(ofSize: 13.5, weight: .medium)
                let optFont = UIFont.systemFont(ofSize: 13.0)
                let stemTextH = estimateTextHeight(q.stem, width: contentW - 24, font: stemFont)
                var optionsText = ""
                for key in ["A", "B", "C", "D"] {
                    if let val = q.options[key], !val.isEmpty {
                        optionsText += "\(key). \(val)\n"
                    }
                }
                let optsH = optionsText.isEmpty ? 20.0 : estimateTextHeight(optionsText, width: contentW - 36, font: optFont)
                let stemImgsH: CGFloat = stemImgs.isEmpty ? 0 : min(180.0, CGFloat(stemImgs.count) * 140.0)
                let qCardH = stemTextH + stemImgsH + optsH + 34.0
                let scratchH: CGFloat = 210.0

                if cursorY + 28.0 + qCardH + scratchH + 18.0 > pageSize.height - 32.0 {
                    beginFreshPage(isFirst: false)
                }

                let qBar = CGRect(x: marginX, y: cursorY, width: contentW, height: 24)
                badgeBg.setFill()
                UIBezierPath(roundedRect: qBar, cornerRadius: 5).fill()
                let metaDesc = [q.year > 0 ? "\(q.year)" : nil, q.region.isEmpty ? nil : q.region, "qid \(q.qid)"]
                    .compactMap { $0 }.joined(separator: " · ")
                drawParagraph(
                    "第 \(idx + 1) 题  ·  [\(q.questionType)]  |  \(q.paperTitle)（\(metaDesc)）",
                    in: qBar.insetBy(dx: 10, dy: 4),
                    font: UIFont.systemFont(ofSize: 11.5, weight: .semibold),
                    color: inkDark
                )
                cursorY += 28.0

                let cardRect = CGRect(x: marginX, y: cursorY, width: contentW, height: qCardH)
                drawCardFrame(cardRect, border: borderLight)

                var innerY = cardRect.minY + 10.0
                drawParagraph(q.stem, in: CGRect(x: marginX + 12, y: innerY, width: contentW - 24, height: stemTextH + 4), font: stemFont, color: inkDark)
                innerY += stemTextH + 6.0

                for img in stemImgs {
                    let box = CGRect(x: marginX + 16, y: innerY, width: contentW - 32, height: 132)
                    drawAspectFitImage(img, in: box)
                    innerY += 136.0
                }

                if !optionsText.isEmpty {
                    drawParagraph(optionsText, in: CGRect(x: marginX + 18, y: innerY, width: contentW - 36, height: optsH + 4), font: optFont, color: inkDark)
                }
                cursorY += qCardH + 8.0

                let scratchRect = CGRect(x: marginX, y: cursorY, width: contentW, height: scratchH)
                drawScratchBox(scratchRect, label: "第 \(idx + 1) 题复测演算草稿区（作答后点左上「交卷」自动判分并推进题型掌握状态）", border: borderLight, dotColor: dotColor, inkMuted: inkMuted)
                cursorY += scratchH + 16.0
            }
        }

        let pdfDoc = PDFDocument(data: data)
        return AssembledPracticePaper(
            pdfData: data,
            title: title,
            subtitle: "题型攻坚复测 · \(targetModule) / \(targetQuestionType)",
            questionIds: questionIds.isEmpty ? ["q001"] : questionIds,
            answerKey: answerKey,
            questionTypesByQid: qTypes,
            moduleByQid: modules,
            bankQidsByQid: bankQids,
            spacedItemIdsByQid: [:],
            pageCount: pdfDoc?.pageCount ?? 1
        )
    }

    // MARK: - 共享绘制辅助

    private static func drawBannerHeader(
        title: String,
        subtitle: String,
        badgeText: String,
        marginX: CGFloat,
        contentW: CGFloat,
        inkDark: UIColor,
        inkMuted: UIColor,
        borderLight: UIColor
    ) {
        drawParagraph(
            title,
            in: CGRect(x: marginX, y: 34, width: contentW - 190, height: 28),
            font: UIFont.boldSystemFont(ofSize: 19),
            color: inkDark
        )
        let rightPara = NSMutableParagraphStyle()
        rightPara.alignment = .right
        NSString(string: badgeText).draw(
            in: CGRect(x: marginX + contentW - 200, y: 38, width: 200, height: 22),
            withAttributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: inkMuted,
                .paragraphStyle: rightPara
            ]
        )
        drawParagraph(
            subtitle,
            in: CGRect(x: marginX, y: 66, width: contentW, height: 22),
            font: UIFont.systemFont(ofSize: 11.5),
            color: inkMuted
        )
        let sep = UIBezierPath()
        sep.move(to: CGPoint(x: marginX, y: 92))
        sep.addLine(to: CGPoint(x: marginX + contentW, y: 92))
        borderLight.setStroke()
        sep.lineWidth = 1.0
        sep.stroke()
    }

    private static func estimateMaterialBlockHeight(
        passageImg: UIImage?,
        materialText: String,
        materialImages: [UIImage],
        contentW: CGFloat
    ) -> CGFloat {
        var h: CGFloat = 26.0 + 18.0
        if let pImg = passageImg, pImg.size.width > 0 {
            let ratio = pImg.size.height / pImg.size.width
            h += min(340.0, max(160.0, (contentW - 16) * ratio))
        }
        if !materialText.isEmpty {
            h += estimateTextHeight(materialText, width: contentW - 24, font: UIFont.systemFont(ofSize: 13.0)) + 10.0
        }
        if !materialImages.isEmpty {
            h += CGFloat(materialImages.count) * 168.0
        }
        return max(120.0, h)
    }

    @discardableResult
    private static func drawMaterialSection(
        title: String,
        passageImage: UIImage?,
        materialText: String,
        materialImages: [UIImage],
        atY startY: CGFloat,
        marginX: CGFloat,
        contentW: CGFloat,
        inkDark: UIColor,
        badgeBg: UIColor,
        borderLight: UIColor
    ) -> CGFloat {
        var y = startY
        let headerRect = CGRect(x: marginX, y: y, width: contentW, height: 24)
        badgeBg.setFill()
        UIBezierPath(roundedRect: headerRect, cornerRadius: 5).fill()
        drawParagraph(
            title,
            in: headerRect.insetBy(dx: 10, dy: 4),
            font: UIFont.systemFont(ofSize: 11.5, weight: .bold),
            color: inkDark
        )
        y += 28.0

        var bodyH: CGFloat = 12.0
        var imgDrawH: CGFloat = 0
        if let pImg = passageImage, pImg.size.width > 0 {
            let ratio = pImg.size.height / pImg.size.width
            imgDrawH = min(340.0, max(160.0, (contentW - 16) * ratio))
            bodyH += imgDrawH + 8.0
        }
        let textH: CGFloat = materialText.isEmpty ? 0 : estimateTextHeight(materialText, width: contentW - 24, font: UIFont.systemFont(ofSize: 13.0))
        if textH > 0 {
            bodyH += textH + 10.0
        }
        if !materialImages.isEmpty {
            bodyH += CGFloat(materialImages.count) * 168.0
        }

        let boxRect = CGRect(x: marginX, y: y, width: contentW, height: max(90.0, bodyH))
        drawCardFrame(boxRect, border: borderLight)

        var innerY = boxRect.minY + 8.0
        if let pImg = passageImage, imgDrawH > 0 {
            drawAspectFitImage(pImg, in: CGRect(x: marginX + 8, y: innerY, width: contentW - 16, height: imgDrawH))
            innerY += imgDrawH + 8.0
        }
        if textH > 0 {
            drawParagraph(materialText, in: CGRect(x: marginX + 12, y: innerY, width: contentW - 24, height: textH + 4), font: UIFont.systemFont(ofSize: 13.0), color: inkDark)
            innerY += textH + 10.0
        }
        for img in materialImages {
            drawAspectFitImage(img, in: CGRect(x: marginX + 12, y: innerY, width: contentW - 24, height: 160))
            innerY += 168.0
        }
        return boxRect.maxY
    }

    private static func drawCardFrame(_ rect: CGRect, border: UIColor) {
        UIColor.white.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: 6).fill()
        border.setStroke()
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 6)
        path.lineWidth = 0.9
        path.stroke()
    }

    private static func drawScratchBox(_ rect: CGRect, label: String, border: UIColor, dotColor: UIColor, inkMuted: UIColor) {
        drawCardFrame(rect, border: border)
        drawDotGrid(in: rect.insetBy(dx: 12, dy: 22), dotColor: dotColor, spacing: 20.0)
        drawParagraph(label, in: CGRect(x: rect.minX + 12, y: rect.minY + 5, width: rect.width - 24, height: 16), font: UIFont.systemFont(ofSize: 10), color: inkMuted)
    }

    private static func drawInfoBox(_ text: String, rect: CGRect, bg: UIColor, ink: UIColor) {
        bg.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: 8).fill()
        drawParagraph(text, in: rect.insetBy(dx: 16, dy: 18), font: UIFont.systemFont(ofSize: 13), color: ink)
    }

    private static func drawAspectFitImage(_ img: UIImage, in box: CGRect) {
        let aspect = min(box.width / max(1, img.size.width), box.height / max(1, img.size.height))
        let drawW = img.size.width * aspect
        let drawH = img.size.height * aspect
        let target = CGRect(
            x: box.minX + (box.width - drawW) / 2.0,
            y: box.minY + (box.height - drawH) / 2.0,
            width: drawW,
            height: drawH
        )
        img.draw(in: target)
    }

    private static func estimateTextHeight(_ text: String, width: CGFloat, font: UIFont) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = 3.5
        let bounds = NSString(string: text).boundingRect(
            with: CGSize(width: max(60, width), height: 2000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: para],
            context: nil
        )
        return ceil(bounds.height) + 4.0
    }

    private static func drawParagraph(_ text: String, in rect: CGRect, font: UIFont, color: UIColor) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = 3.5
        NSString(string: text).draw(
            in: rect,
            withAttributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: para
            ]
        )
    }

    private static func drawDotGrid(in rect: CGRect, dotColor: UIColor, spacing: CGFloat) {
        dotColor.setFill()
        var y = rect.minY + spacing * 0.5
        while y < rect.maxY {
            var x = rect.minX + spacing * 0.5
            while x < rect.maxX {
                UIBezierPath(ovalIn: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)).fill()
                x += spacing
            }
            y += spacing
        }
    }
}
