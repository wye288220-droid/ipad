import Foundation
import Combine

public enum LiveDocKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case personaPrompt = "persona_prompt"
    case methodMemory = "method_memory"
    case progressState = "progress_state"

    public var id: String { rawValue }

    public var filename: String { "\(rawValue).md" }

    public var shortLabel: String {
        switch self {
        case .personaPrompt: return "讲解协议"
        case .methodMemory: return "母式变式库"
        case .progressState: return "实时进度"
        }
    }

    public var subtitle: String {
        switch self {
        case .personaPrompt: return "persona_prompt.md · 逻辑构建者 4 段输出协议"
        case .methodMemory: return "method_memory.md · 可热更母式与变式种子库"
        case .progressState: return "progress_state.md · 交卷自动刷新战况与三段短板"
        }
    }
}

/// 外置「逻辑构建者」活文档三件套（Documents/ExamPadData/live_docs/，支持编辑/导入导出热更新与双通道自动注入）
@MainActor
public final class LiveDocsStore: ObservableObject {
    public static let shared = LiveDocsStore()

    public let directoryURL: URL
    @Published public var personaPromptMarkdown: String = ""
    @Published public var methodMemoryMarkdown: String = ""
    @Published public var progressStateMarkdown: String = ""

    public init(directoryURL: URL? = nil) {
        if let custom = directoryURL {
            self.directoryURL = custom
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.directoryURL = docs
                .appendingPathComponent("ExamPadData", isDirectory: true)
                .appendingPathComponent("live_docs", isDirectory: true)
        }
        try? ensureSeedFilesExist()
        reload()
    }

    public struct RollbackSnapshotInfo: Identifiable, Equatable, Sendable {
        public let id: String
        public let fileURL: URL
        public let createdAtMs: Int64
    }

    public static let maxSnapshotsPerDoc = 3

    public var snapshotsDirectoryURL: URL {
        directoryURL.appendingPathComponent("snapshots", isDirectory: true)
    }

    public func fileURL(for kind: LiveDocKind) -> URL {
        directoryURL.appendingPathComponent(kind.filename, isDirectory: false)
    }

    public func content(for kind: LiveDocKind) -> String {
        switch kind {
        case .personaPrompt: return personaPromptMarkdown
        case .methodMemory: return methodMemoryMarkdown
        case .progressState: return progressStateMarkdown
        }
    }

    public func buildSyncSummaryDictionary() -> [String: String] {
        [
            LiveDocKind.personaPrompt.rawValue: String(personaPromptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)),
            LiveDocKind.methodMemory.rawValue: String(methodMemoryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)),
            LiveDocKind.progressState.rawValue: String(progressStateMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        ]
    }

    public func reload() {
        personaPromptMarkdown = readFileOrDefault(.personaPrompt)
        methodMemoryMarkdown = readFileOrDefault(.methodMemory)
        progressStateMarkdown = readFileOrDefault(.progressState)
    }

    public func saveDoc(_ kind: LiveDocKind, content: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let normalized = content.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        let targetURL = fileURL(for: kind)
        if fm.fileExists(atPath: targetURL.path),
           let existingData = try? Data(contentsOf: targetURL),
           let existingText = String(data: existingData, encoding: .utf8),
           existingText != normalized {
            try createRollbackSnapshot(for: kind, content: existingText)
        }
        try Data(normalized.utf8).write(to: targetURL, options: .atomic)
        switch kind {
        case .personaPrompt: personaPromptMarkdown = normalized
        case .methodMemory: methodMemoryMarkdown = normalized
        case .progressState: progressStateMarkdown = normalized
        }
    }

    public func listRollbackSnapshots(for kind: LiveDocKind) -> [RollbackSnapshotInfo] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: snapshotsDirectoryURL, includingPropertiesForKeys: nil) else {
            return []
        }
        let prefix = "\(kind.rawValue)__"
        return files
            .filter { $0.pathExtension == "md" && $0.lastPathComponent.hasPrefix(prefix) }
            .compactMap { url in
                let stem = url.deletingPathExtension().lastPathComponent
                let tsStr = String(stem.dropFirst(prefix.count).split(separator: "_").first ?? "0")
                let ts = Int64(tsStr) ?? 0
                return RollbackSnapshotInfo(id: url.lastPathComponent, fileURL: url, createdAtMs: ts)
            }
            .sorted {
                if $0.createdAtMs != $1.createdAtMs { return $0.createdAtMs > $1.createdAtMs }
                return $0.id > $1.id
            }
    }

    public func canRollback(for kind: LiveDocKind) -> Bool {
        !listRollbackSnapshots(for: kind).isEmpty
    }

    @discardableResult
    public func rollbackLatestSnapshot(for kind: LiveDocKind) throws -> Bool {
        let snaps = listRollbackSnapshots(for: kind)
        guard let latest = snaps.first else { return false }
        let data = try Data(contentsOf: latest.fileURL)
        guard let restored = String(data: data, encoding: .utf8) else { return false }
        let normalized = restored.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try Data(normalized.utf8).write(to: fileURL(for: kind), options: .atomic)
        try? FileManager.default.removeItem(at: latest.fileURL)
        switch kind {
        case .personaPrompt: personaPromptMarkdown = normalized
        case .methodMemory: methodMemoryMarkdown = normalized
        case .progressState: progressStateMarkdown = normalized
        }
        return true
    }

    private func createRollbackSnapshot(for kind: LiveDocKind, content: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: snapshotsDirectoryURL, withIntermediateDirectories: true)
        let tsMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
        let shortId = String(UUID().uuidString.prefix(6))
        let name = "\(kind.rawValue)__\(tsMs)_\(shortId).md"
        let snapURL = snapshotsDirectoryURL.appendingPathComponent(name, isDirectory: false)
        try Data(content.utf8).write(to: snapURL, options: .atomic)

        let all = listRollbackSnapshots(for: kind)
        if all.count > Self.maxSnapshotsPerDoc {
            for obsolete in all.dropFirst(Self.maxSnapshotsPerDoc) {
                try? fm.removeItem(at: obsolete.fileURL)
            }
        }
    }

    public func importMarkdown(for kind: LiveDocKind, data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "LiveDocsStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Markdown 文件为空或编码不支持"])
        }
        try saveDoc(kind, content: text)
    }

    public func resetDocToTemplate(_ kind: LiveDocKind) throws {
        try saveDoc(kind, content: Self.defaultTemplate(for: kind))
    }

    /// 右侧 AI 讲完题后一键「沉淀母式」追加条目至 method_memory.md
    public func appendMethodEntry(
        title: String,
        motherFormula: String,
        variantRule: String,
        pitfall: String
    ) throws {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFormula = motherFormula.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVariant = variantRule.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPitfall = pitfall.trimmingCharacters(in: .whitespacesAndNewlines)

        let entry = """

        ### \(cleanTitle.isEmpty ? "新增母式" : cleanTitle)
        - **母式**：`\(cleanFormula.isEmpty ? "见复盘推导" : cleanFormula)`
        - **变式识别**：\(cleanVariant)
        - **避坑/误差边界**：\(cleanPitfall)
        """
        let current = methodMemoryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        try saveDoc(.methodMemory, content: current + "\n" + entry)
    }

    /// 从 AI 回复中抽取母式卡并沉淀至 method_memory.md
    public func appendMethodFromAIReply(questionLabel: String, replyContent: String) throws {
        let lines = replyContent
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
        let formulaLine = lines.first {
            $0.contains("列式") || $0.contains("母式") || $0.contains("=") || $0.contains("≈")
        } ?? (lines.first ?? "通用估算模型")
        let pitfallLine = lines.last {
            $0.contains("避坑") || $0.contains("防错") || $0.contains("误差") || $0.contains("短板")
        } ?? "优先做量纲与选项间距核验，避免硬算。"
        try appendMethodEntry(
            title: "\(questionLabel) · 沉淀母式",
            motherFormula: String(formulaLine.prefix(120)),
            variantRule: "结合 \(questionLabel) 题型特征映射，先定结构后估算。",
            pitfall: String(pitfallLine.prefix(120))
        )
    }

    /// 每次交卷后自动滚动刷新 progress_state.md（<= 1 页高密度状态）
    public func refreshProgressState(
        library: PaperLibrary,
        typeMasteryStore: TypeMasteryStore,
        recentBreakdowns: [QuestionTimeBreakdown],
        latestChapterLabel: String? = nil
    ) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let nowText = fmt.string(from: Date())

        let totalFinished = library.sessions.filter { $0.endTs != nil }.count
        var lines: [String] = []
        lines.append("# ExamPad 实时战况与三段耗时快照 (`progress_state.md`)")
        lines.append("- 最近刷新：\(nowText) · 累计已完成场次：\(totalFinished) 场")
        if let latestChapterLabel, !latestChapterLabel.isEmpty {
            lines.append("- **当前主攻**：\(latestChapterLabel)")
        } else if let latestPaper = library.papers.first {
            let cnt = library.completionCount(forPaperHash: latestPaper.paperHash)
            lines.append("- **当前主攻**：《\(latestPaper.paperTitle)》（累计刷题 \(cnt) 次）")
        }

        // 书本/章节绿圆圈计数摘要
        let topBooks = Array(library.papers.prefix(4))
        if !topBooks.isEmpty {
            lines.append("")
            lines.append("## 书本与章节完成进度（绿圆圈计次）")
            for book in topBooks {
                if book.chapters.isEmpty {
                    let c = library.completionCount(forPaperHash: book.paperHash)
                    lines.append("- \(book.paperTitle)：已完成 **\(c)** 次（单卷无分章）")
                } else {
                    let chSummary = book.chapters.prefix(6).map { ch in
                        let c = library.completionCount(forPaperHash: book.paperHash, chapterId: ch.id)
                        return "\(ch.title): \(c)次"
                    }.joined(separator: " ｜ ")
                    lines.append("- \(book.paperTitle)：\(chSummary)")
                }
            }
        }

        // 三段耗时短板汇总
        if !recentBreakdowns.isEmpty {
            let rMs = recentBreakdowns.map(\.readingLocatingMs).reduce(0, +)
            let mMs = recentBreakdowns.map(\.modelingPauseMs).reduce(0, +)
            let cMs = recentBreakdowns.map(\.calculationScratchMs).reduce(0, +)
            let denom = max(Int64(1), rMs + mMs + cMs)
            let rPct = Int((Double(rMs) * 100.0 / Double(denom)).rounded())
            let mPct = Int((Double(mMs) * 100.0 / Double(denom)).rounded())
            let cPct = max(0, 100 - rPct - mPct)

            lines.append("")
            lines.append("## 近期三段能力耗时分布与短板")
            lines.append("- 读题找数 **\(rPct)%**（\(rMs / 1000)s）· 建模卡顿 **\(mPct)%**（\(mMs / 1000)s）· 草稿计算 **\(cPct)%**（\(cMs / 1000)s）")
            if let worst = recentBreakdowns.max(by: { $0.totalMs < $1.totalMs }) {
                lines.append("- 本场最慢题：\(worst.questionLabel)（\(worst.moduleTag) · \(worst.totalMs / 1000)s · 涂改 \(worst.eraseCount) 次）")
            }
        }

        let counts = typeMasteryStore.statusCounts()
        lines.append("")
        lines.append("## 题型攻克与跨 AI 记忆状态")
        lines.append("- 待攻克 \(counts.unmastered) 项 · 复测中 \(counts.retesting) 项 · 已掌握 \(counts.mastered) 项")

        try? saveDoc(.progressState, content: lines.joined(separator: "\n"))
    }

    /// 双通道（App 内 AI 对话 + 导出 README_FOR_AI / 外部官方 App 剪贴板）统一注入文本
    public func buildInjectedContext(
        memoryContext: String,
        answerExcerpt: String? = nil,
        includeMethodMemory: Bool = true
    ) -> String {
        var blocks: [String] = []
        blocks.append(personaPromptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines))
        blocks.append(progressStateMarkdown.trimmingCharacters(in: .whitespacesAndNewlines))
        if includeMethodMemory {
            blocks.append(methodMemoryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let ans = answerExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines), !ans.isEmpty {
            blocks.append("## 配套官方答案/解析参考（用于核对最终结论与防止估算偏移）\n\(ans)")
        }
        let cleanMem = memoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanMem.isEmpty {
            blocks.append("## 跨 AI 历史错因记忆档案\n\(cleanMem)")
        }
        return blocks.filter { !$0.isEmpty }.joined(separator: "\n\n---\n\n")
    }

    private func ensureSeedFilesExist() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        for kind in LiveDocKind.allCases {
            let url = fileURL(for: kind)
            if !FileManager.default.fileExists(atPath: url.path) {
                let text = Self.defaultTemplate(for: kind)
                try Data(text.utf8).write(to: url, options: .atomic)
            }
        }
    }

    private func readFileOrDefault(_ kind: LiveDocKind) -> String {
        let url = fileURL(for: kind)
        if let data = try? Data(contentsOf: url),
           let str = String(data: data, encoding: .utf8),
           !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return str
        }
        return Self.defaultTemplate(for: kind)
    }

    public nonisolated static func defaultTemplate(for kind: LiveDocKind) -> String {
        switch kind {
        case .personaPrompt:
            return """
            # ExamPad「逻辑构建者」讲解协议 (`persona_prompt.md`)

            你是服务于**逻辑构建者（Engineering / Physics First-Principles Thinker）**的考公行测专属导师。严禁盲目多位数硬算，必须结合附带的 PDF 原卷底板、①②③ 做题场景剧本与手写笔迹，严格按以下四段结构输出：

            1. **【物理/工程本质与不变量】**：用 1–2 句话点破题目背后的守恒量、单调性、几何杠杆或极值量纲结构。
            2. **【母式 → 本题变式映射（独立算式卡）】**：先列出通用母式，再给出本题变式与代入步骤，**必须使用独立 ```formula 代码块（或以 `列式：` 开头的独立行）逐行呈现**，严禁挤在长段落里。
            3. **【工程误差预算估算】**：先看四个选项的相对间距（容忍误差 ±5% / ±1% / ±0.5%），再决定取两位还是三位有效数字，用 2–3 步直接锁定唯一选项。
            4. **【做题场景与三段耗时复盘】**：对照 PDF 底板上的 `① ② ③` 场景序号及「读题找数 / 建模卡顿 / 草稿计算（含涂改）」三段耗时，精准指出能力短板与下一轮专项微训练动作。
            """

        case .methodMemory:
            return """
            # 动态母式与变式种子库 (`method_memory.md`)

            > 极简可删改起点模板；平时可在「模型与记忆」编辑或导入 `.md` 热更新，也可在复盘聊天中点「沉淀母式」自动追加。

            ### 1. 乘积与比值一阶微扰母式（工程线性化）
            - **母式**：`(A·B) 增速 ≈ r_A + r_B + r_A·r_B`；`A/B 增量 ≈ (A/B) · (r_A - r_B) / (1 + r_B)`
            - **变式识别**：两期比重差、平均数增长率、混合增长率微调（优先判负正符号再估绝对值，`|差值| < |a - b|`）。
            - **避坑/误差边界**：当 `|r_A|, |r_B| < 15%` 且选项差 > 0.2% 时可忽略二阶小量直接心算。

            ### 2. 质心与杠杆力矩守恒母式（线段十字交叉）
            - **母式**：`M_1 · (x - x_1) = M_2 · (x_2 - x) ⇔ M_1 / M_2 = |x_2 - x| / |x - x_1|`
            - **变式识别**：混合增长率、混合浓度、男女平均分/人均比例（永远以**分母基期量**为杠杆质量）。
            - **避坑/误差边界**：禁止直接用增量当作质量，先画数轴标出两极再定偏向中点哪侧。

            ### 3. 工程误差预算与有效数字截断
            - **母式**：`允许相对误差 Δ = min(|Opt_i - Opt_j|) / (2 · Opt_mid)`
            - **变式识别**：所有资料分析比值、倍数、现基期计算。
            - **避坑/误差边界**：选项首两位全不同直接截 2 位；差距 2%–5% 截 3 位并向中间项微调 1 个最小刻度，拒绝竖式硬算 5 位数。

            ### 4. 守恒量与参考系切换（工程化归）
            - **母式**：`总量 W = 效率 P × 时间 t`（设最小公倍数为无量纲总功）或`相对速度 v_rel = v_1 ∓ v_2`
            - **变式识别**：工程多队合作、牛吃草、行程相遇追及、溶液往返置换。
            - **避坑/误差边界**：遇到比例和份数时第一时间切换参考系或设整数总功，避免引入多未知数方程。
            """

        case .progressState:
            return """
            # ExamPad 实时战况与三段耗时快照 (`progress_state.md`)
            - 状态：已初始化，等待完成首轮章节或模考交卷后自动滚动刷新当前进度与能力短板。
            """
        }
    }
}
