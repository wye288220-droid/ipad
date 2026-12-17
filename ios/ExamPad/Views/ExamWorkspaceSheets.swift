import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 二进制导出包装，用于原生 SwiftUI .fileExporter（避免 UIActivityViewController 在 iPad 无 sourceRect 崩溃）
public struct BinaryExportDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.zip, .plainText, .json, .data] }
    public var data: Data
    public var fileURL: URL?

    public init(data: Data = Data(), fileURL: URL? = nil) {
        self.data = data
        self.fileURL = fileURL
    }

    public init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
        self.fileURL = nil
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            return try FileWrapper(url: fileURL, options: [])
        }
        return FileWrapper(regularFileWithContents: data)
    }
}

/// 瞬时按压样式（无默认延迟动画，保证 120Hz 笔触切换即点即切）
struct InstantDockButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
    }
}

// MARK: - 可选答题卡弹窗（默认关闭，支持 1–135 扩展与回退）
struct OptionalAnswerCardSheet: View {
    @ObservedObject var store: SessionStore
    let palette: ThemePalette
    let onSelectQuestion: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Text("当前：\(store.activeQuestionId.uppercased())")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(palette.textPrimary)
                    Spacer()
                    ForEach(AnswerOption.allCases, id: \.self) { opt in
                        let selected = store.state.answers[store.activeQuestionId] == opt
                        Button(opt.rawValue) {
                            _ = store.selectAnswer(opt)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundColor(selected ? palette.activeFg : palette.textPrimary)
                        .background(selected ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                }
                .padding(.horizontal)

                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                        ForEach(store.questionIds, id: \.self) { qid in
                            let isCur = store.activeQuestionId == qid
                            let ans = store.state.answers[qid]
                            Button {
                                onSelectQuestion(qid)
                            } label: {
                                VStack(spacing: 2) {
                                    Text(qid.replacingOccurrences(of: "q", with: ""))
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                    Text(ans?.rawValue ?? "—")
                                        .font(.system(size: 10))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .foregroundColor(isCur ? palette.activeFg : palette.textPrimary)
                                .background(isCur ? palette.activeBg : (ans != nil ? palette.muted : palette.surface))
                                .cornerRadius(AppTheme.innerRadius)
                                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                HStack {
                    Button("扩展至 135 题") {
                        store.ensureQuestionCount(atLeast: 135)
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("长按回退当前题记录") {
                        _ = store.switchToQuestion(store.activeQuestionId, isRollback: true)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
            }
            .navigationTitle("可选答题卡与题号导航")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 本地试卷库与历史场次弹窗
struct PaperLibrarySheet: View {
    @ObservedObject var library: PaperLibrary
    let currentSessionId: String
    let onLoadPaper: (PaperRecord) -> Void
    let onResumeSession: (SessionSummary) -> Void
    let onExportSessionZip: (SessionSummary) -> Void
    let onExportBackup: () -> Void
    let onImportBackup: () -> Void

    @State private var confirmDeletePaper: PaperRecord?
    @State private var confirmDeleteSession: SessionSummary?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("本地试卷库（SHA-256 指纹去重）") {
                    if library.papers.isEmpty {
                        Text("暂无已保存 PDF 试卷")
                            .foregroundColor(AppTheme.textSecondary)
                    } else {
                        ForEach(library.papers) { paper in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(paper.paperTitle)
                                        .font(.system(size: 14, weight: .semibold))
                                    Text("\(paper.pageCount) 页 · \(ByteCountFormatter.string(fromByteCount: Int64(paper.byteLength), countStyle: .file))")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(AppTheme.textSecondary)
                                }
                                Spacer()
                                Button("开卷") { onLoadPaper(paper) }
                                    .buttonStyle(.bordered)
                                Button(role: .destructive) {
                                    confirmDeletePaper = paper
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                Section("历史做题场次") {
                    if library.sessions.isEmpty {
                        Text("暂无历史场次记录")
                            .foregroundColor(AppTheme.textSecondary)
                    } else {
                        ForEach(library.sessions) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.paperTitle ?? item.sessionId)
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text("\(item.mode.label) · \(item.status) · \(item.eventCount) 事件")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(AppTheme.textSecondary)
                                }
                                Spacer()
                                if item.sessionId != currentSessionId {
                                    Button("续做") { onResumeSession(item) }
                                        .buttonStyle(.bordered)
                                }
                                Button("ZIP") { onExportSessionZip(item) }
                                    .buttonStyle(.bordered)
                                Button(role: .destructive) {
                                    confirmDeleteSession = item
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                Section("本机离线备份与迁移") {
                    Button("导出完整离线备份 (.zip)", action: onExportBackup)
                    Button("从备份文件恢复 (.zip / .json)", action: onImportBackup)
                }
            }
            .navigationTitle("本地试卷库与场次")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .alert("确认删除试卷？", isPresented: .constant(confirmDeletePaper != nil)) {
                let assocCount = confirmDeletePaper.map { library.associatedSessionCount(forPaperHash: $0.paperHash) } ?? 0
                if assocCount > 0 {
                    Button("仅删试卷（保留 \(assocCount) 场记录）", role: .destructive) {
                        if let p = confirmDeletePaper {
                            try? library.deletePaper(paperHash: p.paperHash, deleteAssociatedSessions: false)
                        }
                        confirmDeletePaper = nil
                    }
                    Button("一并删除关联场次（\(assocCount) 场）", role: .destructive) {
                        if let p = confirmDeletePaper {
                            try? library.deletePaper(paperHash: p.paperHash, deleteAssociatedSessions: true)
                        }
                        confirmDeletePaper = nil
                    }
                } else {
                    Button("删除", role: .destructive) {
                        if let p = confirmDeletePaper {
                            try? library.deletePaper(paperHash: p.paperHash, deleteAssociatedSessions: false)
                        }
                        confirmDeletePaper = nil
                    }
                }
                Button("取消", role: .cancel) { confirmDeletePaper = nil }
            } message: {
                let assocCount = confirmDeletePaper.map { library.associatedSessionCount(forPaperHash: $0.paperHash) } ?? 0
                if assocCount > 0 {
                    Text("\(confirmDeletePaper?.paperTitle ?? "")（关联 \(assocCount) 场作答记录，默认建议保留场次）")
                } else {
                    Text(confirmDeletePaper?.paperTitle ?? "")
                }
            }
            .alert("确认删除场次记录？", isPresented: .constant(confirmDeleteSession != nil)) {
                Button("取消", role: .cancel) { confirmDeleteSession = nil }
                Button("删除", role: .destructive) {
                    if let s = confirmDeleteSession {
                        try? library.deleteSession(sessionId: s.sessionId)
                    }
                    confirmDeleteSession = nil
                }
            } message: {
                Text(confirmDeleteSession?.sessionId ?? "")
            }
        }
    }
}
