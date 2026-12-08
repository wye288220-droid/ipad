import SwiftUI

/// 可复用的三通道模型与接口配置面板（供主界面 3「模型与记忆」与弹窗「接口设置」共享，零重复逻辑）
public struct AIConfigEditorView: View {
    @Binding public var config: AIReviewConfig
    public let palette: ThemePalette
    public let sideBySideThreshold: CGFloat

    @State private var apiKeyDraft: String = ""
    @State private var keySavedForCurrentProvider: Bool = false
    @State private var gatewayTokenDraft: String = ""
    @State private var gatewayTokenSaved: Bool = false

    @State private var isTestingConnection: Bool = false
    @State private var isTestingGateway: Bool = false
    @State private var feedback: String?

    private let keychain = KeychainHelper()
    private let service = AIReviewService()

    public init(
        config: Binding<AIReviewConfig>,
        palette: ThemePalette,
        sideBySideThreshold: CGFloat = 620
    ) {
        self._config = config
        self.palette = palette
        self.sideBySideThreshold = sideBySideThreshold
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            modeAndThresholdStrip

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    cliGatewaySettingsCard
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    apiDirectSettingsCard
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(minWidth: sideBySideThreshold)

                VStack(alignment: .leading, spacing: 12) {
                    cliGatewaySettingsCard
                    apiDirectSettingsCard
                }
            }

            if config.preferredMode == .subscriptionShare {
                officialAppCard
            }

            if let feedback {
                statusBanner(feedback, isError: feedback.contains("失败") || feedback.contains("未配置"))
            }
        }
        .onAppear {
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
            gatewayTokenSaved = keychain.hasGatewayToken()
        }
    }

    private var modeAndThresholdStrip: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                channelPickerBlock
                pauseThresholdBlock
            }
            .frame(minWidth: 520)

            VStack(alignment: .leading, spacing: 10) {
                channelPickerBlock
                pauseThresholdBlock
            }
        }
        .padding(12)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.border, lineWidth: 1))
    }

    private var channelPickerBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("默认工作通道")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(palette.textSecondary)
            HStack(spacing: 6) {
                ForEach(AIReviewMode.allCases) { mode in
                    let isSelected = config.preferredMode == mode
                    Button {
                        config.preferredMode = mode
                        config.save()
                    } label: {
                        Text(mode.shortLabel)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var pauseThresholdBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("长停笔判定阈值")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(palette.textSecondary)
            HStack(spacing: 6) {
                ForEach(AIReviewConfig.allowedPauseThresholds, id: \.self) { sec in
                    let isSelected = config.pauseThresholdSec == sec
                    Button {
                        config.pauseThresholdSec = sec
                        config.save()
                    } label: {
                        Text("\(sec)s")
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .monospacedDigit()
                            .frame(width: 48)
                            .padding(.vertical, 7)
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var cliGatewaySettingsCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("CLI 订阅网关直连")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Text(gatewayTokenSaved ? "钥匙串已存口令" : "无口令/可选")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(palette.muted)
                    .cornerRadius(4)
            }

            Text("本机 / 云主机跑 cli_gateway 直调订阅 CLI（不另花 API 费）")
                .font(.system(size: 11))
                .foregroundColor(palette.textSecondary)
                .lineLimit(2)

            labeledField(title: "Gateway URL", text: $config.gatewayURL, placeholder: AIReviewConfig.defaultGatewayURL)

            VStack(alignment: .leading, spacing: 4) {
                Text("CLI 后端")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 5) {
                    ForEach(CLIBackendPreset.allCases) { backend in
                        let isSelected = config.cliBackend == backend
                        Button {
                            config.cliBackend = backend
                            config.save()
                        } label: {
                            Text(backend.label)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                                .background(isSelected ? palette.activeBg : palette.muted)
                                .cornerRadius(AppTheme.innerRadius)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("访问口令 (Keychain: provider.cliGateway)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 6) {
                    SecureField(
                        gatewayTokenSaved ? "已存口令（留空沿用）" : "Bearer Token（若网关开启校验）",
                        text: $gatewayTokenDraft
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

                    if gatewayTokenSaved {
                        Button("清除") {
                            try? keychain.deleteGatewayToken()
                            gatewayTokenSaved = false
                            gatewayTokenDraft = ""
                            feedback = "已移除 CLI 网关访问口令"
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(AppTheme.destructive)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    saveGatewayConfiguration()
                } label: {
                    let active = config.preferredMode == .cliGateway
                    Text("保存网关配置")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(active ? palette.activeFg : palette.textPrimary)
                        .background(active ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(active ? Color.clear : palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    testGatewayHealth()
                } label: {
                    Text(isTestingGateway ? "检测中..." : "测试 /health")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isTestingGateway)
            }
        }
        .padding(12)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.outerRadius)
                .stroke(config.preferredMode == .cliGateway ? palette.activeBg : palette.border, lineWidth: config.preferredMode == .cliGateway ? 1.5 : 1)
        )
    }

    private var apiDirectSettingsCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("API 直连（独立运行）")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                if keySavedForCurrentProvider {
                    Text("钥匙串已存 Key")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(palette.activeBg)
                        .cornerRadius(4)
                }
            }

            HStack(spacing: 6) {
                ForEach(AIAPIProvider.allCases) { provider in
                    let isSelected = config.apiProvider == provider
                    Button {
                        switchProvider(to: provider)
                    } label: {
                        Text(provider.label)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .foregroundColor(isSelected ? palette.activeFg : palette.textPrimary)
                            .background(isSelected ? palette.activeBg : palette.muted)
                            .cornerRadius(AppTheme.innerRadius)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            labeledField(title: "Base URL", text: $config.baseURL, placeholder: config.apiProvider.defaultBaseURL)
            labeledField(title: "模型名称 (Model)", text: $config.model, placeholder: config.apiProvider.defaultModel)

            VStack(alignment: .leading, spacing: 4) {
                Text("API Key（Keychain 隔离加密存储）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 6) {
                    SecureField(
                        keySavedForCurrentProvider ? "已保存（留空沿用）" : "sk-... / AIza...",
                        text: $apiKeyDraft
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))

                    if keySavedForCurrentProvider {
                        Button("清除") {
                            clearCurrentAPIKey()
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(AppTheme.destructive)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    saveConfiguration()
                } label: {
                    let active = config.preferredMode == .apiDirect
                    Text("保存 API 配置")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(active ? palette.activeFg : palette.textPrimary)
                        .background(active ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(active ? Color.clear : palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    testAPIConnection()
                } label: {
                    Text(isTestingConnection ? "测试中..." : "测试连接")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isTestingConnection)
            }
        }
        .padding(12)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.outerRadius)
                .stroke(config.preferredMode == .apiDirect ? palette.activeBg : palette.border, lineWidth: config.preferredMode == .apiDirect ? 1.5 : 1)
        )
    }

    private var officialAppCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(palette.textPrimary)
            VStack(alignment: .leading, spacing: 2) {
                Text("官方 App 投喂（零成本兜底通道已激活）")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Text("做题复盘时自动生成「蓝→红时序叠加图」与完整跨 AI 记忆 Prompt，一键通过系统分享面板发送给 iPad 上的 ChatGPT / Gemini / Claude 官方 App。")
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.textSecondary)
            }
            Spacer()
        }
        .padding(12)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(RoundedRectangle(cornerRadius: AppTheme.outerRadius).stroke(palette.activeBg, lineWidth: 1.5))
    }

    private func labeledField(title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(palette.textSecondary)
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .font(.system(size: 12.5))
                .foregroundColor(palette.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(palette.muted)
                .cornerRadius(AppTheme.innerRadius)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
        }
    }

    private func statusBanner(_ msg: String, isError: Bool) -> some View {
        Text(msg)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(isError ? AppTheme.destructive : palette.textPrimary)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isError ? AppTheme.lockedBg.opacity(palette.theme == .dark ? 0.2 : 1.0) : palette.muted)
            .cornerRadius(AppTheme.innerRadius)
            .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(isError ? AppTheme.lockedBorder : palette.border, lineWidth: 1))
    }

    private func switchProvider(to provider: AIAPIProvider) {
        let oldProvider = config.apiProvider
        config.apiProvider = provider
        if config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || config.baseURL == oldProvider.defaultBaseURL {
            config.baseURL = provider.defaultBaseURL
        }
        if config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || config.model == oldProvider.defaultModel {
            config.model = provider.defaultModel
        }
        apiKeyDraft = ""
        keySavedForCurrentProvider = keychain.hasKey(for: provider)
        feedback = nil
    }

    private func saveGatewayConfiguration() {
        config.save()
        let trimmed = gatewayTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !trimmed.isEmpty {
                try keychain.saveGatewayToken(trimmed)
                gatewayTokenDraft = ""
            }
            gatewayTokenSaved = keychain.hasGatewayToken()
            feedback = "CLI 网关配置已保存（后端: \(config.cliBackend.label)）" + (gatewayTokenSaved ? "，口令已存入 Keychain" : "")
        } catch {
            feedback = "保存网关口令失败：\(error.localizedDescription)"
        }
    }

    private func testGatewayHealth() {
        config.save()
        let draft = gatewayTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeToken = draft.isEmpty ? (keychain.loadGatewayToken() ?? "") : draft
        if !draft.isEmpty {
            try? keychain.saveGatewayToken(draft)
            gatewayTokenDraft = ""
            gatewayTokenSaved = keychain.hasGatewayToken()
        }

        isTestingGateway = true
        feedback = nil
        Task { @MainActor in
            do {
                let status = try await service.testGatewayHealth(config: config, token: activeToken)
                feedback = status
            } catch {
                feedback = "网关检测失败：\(error.localizedDescription)"
            }
            isTestingGateway = false
        }
    }

    private func saveConfiguration() {
        config.save()
        let trimmedKey = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !trimmedKey.isEmpty {
                try keychain.saveKey(trimmedKey, for: config.apiProvider)
                apiKeyDraft = ""
            }
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
            feedback = "API 配置已保存" + (keySavedForCurrentProvider ? "（密钥已安全存入系统钥匙串）" : "")
        } catch {
            feedback = "保存密钥失败：\(error.localizedDescription)"
        }
    }

    private func clearCurrentAPIKey() {
        do {
            try keychain.deleteKey(for: config.apiProvider)
            apiKeyDraft = ""
            keySavedForCurrentProvider = false
            feedback = "已从系统钥匙串移除 \(config.apiProvider.label) 密钥"
        } catch {
            feedback = "清除密钥失败：\(error.localizedDescription)"
        }
    }

    private func testAPIConnection() {
        config.save()
        let draft = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeKey = draft.isEmpty ? (keychain.loadKey(for: config.apiProvider) ?? "") : draft
        guard !activeKey.isEmpty else {
            feedback = "未配置 API Key，请先输入后再测试"
            return
        }
        if !draft.isEmpty {
            try? keychain.saveKey(draft, for: config.apiProvider)
            apiKeyDraft = ""
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
        }

        isTestingConnection = true
        feedback = nil
        Task { @MainActor in
            do {
                let reply = try await service.testConnection(config: config, apiKey: activeKey)
                feedback = "连接成功：\(reply)"
            } catch {
                feedback = "连接失败：\(error.localizedDescription)"
            }
            isTestingConnection = false
        }
    }
}
