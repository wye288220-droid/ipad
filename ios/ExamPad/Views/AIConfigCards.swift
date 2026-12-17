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
    @State private var isFetchingModels: Bool = false
    @State private var fetchedModels: [String] = []
    @State private var modelFilterText: String = ""
    @State private var modelFetchMessage: String?
    @State private var feedback: String?
    @State private var showGatewayGuideSheet: Bool = false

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
        VStack(alignment: .leading, spacing: 9) {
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
            seedFetchedModelsForUITestIfNeeded()
        }
        .onChange(of: config.apiProvider) { _, _ in
            seedFetchedModelsForUITestIfNeeded()
        }
        .sheet(isPresented: $showGatewayGuideSheet) {
            CLIGatewayAndAppGuideSheet(palette: palette)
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
        .padding(10)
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
                ForEach(AIReviewMode.allCases, id: \.self) { mode in
                    channelModeButton(for: mode)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func channelModeButton(for mode: AIReviewMode) -> some View {
        let isSelected = config.preferredMode == mode
        return Button {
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

    private var pauseThresholdBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("长停笔判定阈值")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(palette.textSecondary)
            HStack(spacing: 6) {
                ForEach(AIReviewConfig.allowedPauseThresholds, id: \.self) { sec in
                    pauseThresholdButton(for: sec)
                }
            }
        }
    }

    private func pauseThresholdButton(for sec: Int) -> some View {
        let isSelected = config.pauseThresholdSec == sec
        return Button {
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

    private var cliGatewaySettingsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("CLI 订阅网关直连")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                Button("连接指引") {
                    showGatewayGuideSheet = true
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(palette.activeBg)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(palette.activeBg.opacity(0.12))
                .cornerRadius(4)
                .buttonStyle(.plain)
                .accessibilityIdentifier("cli_gateway_guide_btn")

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

            labeledField(title: "Gateway URL", text: $config.gatewayURL, placeholder: AIReviewConfig.gatewayURLPlaceholder)

            VStack(alignment: .leading, spacing: 4) {
                Text("CLI 后端")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 5) {
                    ForEach(CLIBackendPreset.allCases, id: \.self) { backend in
                        cliBackendButton(for: backend)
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
                    .padding(.vertical, 5)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                    .accessibilityIdentifier("cli_gateway_token_input")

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
                        .padding(.vertical, 6)
                        .foregroundColor(active ? palette.activeFg : palette.textPrimary)
                        .background(active ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(active ? Color.clear : palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("save_gateway_config_btn")

                Button {
                    testGatewayHealth()
                } label: {
                    Text(isTestingGateway ? "检测中..." : "测试 /health")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isTestingGateway)
                .accessibilityIdentifier("test_gateway_health_btn")
            }
        }
        .padding(10)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.outerRadius)
                .stroke(config.preferredMode == .cliGateway ? palette.activeBg : palette.border, lineWidth: config.preferredMode == .cliGateway ? 1.5 : 1)
        )
    }

    private func cliBackendButton(for backend: CLIBackendPreset) -> some View {
        let isSelected = config.cliBackend == backend
        return Button {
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

    private var apiDirectSettingsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("API 直连（独立运行）")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.textPrimary)
                Spacer()
                if keySavedForCurrentProvider {
                    if config.preferredMode == .apiDirect {
                        Text("通道已开启 · 已存 Key")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(palette.activeFg)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(palette.activeBg)
                            .cornerRadius(4)
                            .accessibilityIdentifier("api_channel_active_badge")
                    } else {
                        Button {
                            config.preferredMode = .apiDirect
                            config.save()
                            feedback = "已切换为当前通道：API 直连（\(config.apiProvider.label) · \(config.model)）"
                        } label: {
                            Text("已存 Key（点击切换为当前通道）")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(palette.textPrimary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(palette.muted)
                                .cornerRadius(4)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.activeBg, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 6) {
                ForEach(AIAPIProvider.allCases, id: \.self) { provider in
                    apiProviderButton(for: provider)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("api_provider_picker")

            labeledField(title: "Base URL", text: $config.baseURL, placeholder: config.apiProvider.defaultBaseURL)

            if config.apiProvider == .openAICompatible {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("快捷接口:")
                            .font(.system(size: 10.5))
                            .foregroundColor(palette.textSecondary)
                        ForEach(AIAPIProvider.openAICompatibleQuickPresets, id: \.name) { preset in
                            Button(preset.name) {
                                config.baseURL = preset.baseURL
                                config.model = preset.defaultModel
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(config.baseURL == preset.baseURL ? palette.activeFg : palette.textPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(config.baseURL == preset.baseURL ? palette.activeBg : palette.muted)
                            .cornerRadius(4)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.border, lineWidth: 0.8))
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("模型名称 (Model · 支持手填任意未来新模型)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 6) {
                    TextField(config.apiProvider.defaultModel, text: $config.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                        .accessibilityIdentifier("api_model_input")

                    Button {
                        fetchLatestModels()
                    } label: {
                        HStack(spacing: 4) {
                            if isFetchingModels {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(isFetchingModels ? "拉取中" : "拉取模型")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(palette.activeFg)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(palette.activeBg)
                        .cornerRadius(AppTheme.innerRadius)
                    }
                    .buttonStyle(.plain)
                    .disabled(isFetchingModels)
                    .accessibilityIdentifier("fetch_models_btn")
                }

                // 快捷预设与历史手填模型胶囊
                let quickModels = combinedQuickModels(for: config.apiProvider)
                if !quickModels.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(quickModels, id: \.self) { mName in
                                let isChosen = (config.model == mName)
                                Button(mName) {
                                    config.model = mName
                                }
                                .font(.system(size: 10.5, weight: isChosen ? .semibold : .medium))
                                .foregroundColor(isChosen ? palette.activeFg : palette.textPrimary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(isChosen ? palette.activeBg : palette.muted)
                                .cornerRadius(4)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(isChosen ? Color.clear : palette.border, lineWidth: 0.8))
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let modelFetchMessage {
                    Text(modelFetchMessage)
                        .font(.system(size: 10.5))
                        .foregroundColor(modelFetchMessage.contains("失败") || modelFetchMessage.contains("未配置") ? AppTheme.destructive : AppTheme.success)
                        .lineLimit(2)
                }

                if !fetchedModels.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10.5))
                                .foregroundColor(palette.textSecondary)
                            TextField("筛选已拉取模型 (\(fetchedModels.count))...", text: $modelFilterText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .font(.system(size: 11))
                                .foregroundColor(palette.textPrimary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(palette.canvasBg)
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(palette.border, lineWidth: 0.8))

                        let filtered = filteredFetchedModels
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(filtered.prefix(24), id: \.self) { mId in
                                    let isChosen = (config.model == mId)
                                    Button(mId) {
                                        config.model = mId
                                    }
                                    .font(.system(size: 10.5, weight: isChosen ? .semibold : .medium))
                                    .foregroundColor(isChosen ? palette.activeFg : palette.textPrimary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(isChosen ? palette.activeBg : palette.muted)
                                    .cornerRadius(4)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(isChosen ? Color.clear : palette.border, lineWidth: 0.8))
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(7)
                    .background(palette.muted.opacity(0.45))
                    .cornerRadius(AppTheme.innerRadius)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("fetched_models_tray")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("API Key（Keychain 隔离加密存储）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.textSecondary)
                HStack(spacing: 6) {
                    SecureField(
                        keySavedForCurrentProvider ? "已保存（留空沿用）" : config.apiProvider.apiKeyPlaceholder,
                        text: $apiKeyDraft
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(palette.muted)
                    .cornerRadius(AppTheme.innerRadius)
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                    .accessibilityIdentifier("api_key_input")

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
                        .padding(.vertical, 6)
                        .foregroundColor(active ? palette.activeFg : palette.textPrimary)
                        .background(active ? palette.activeBg : palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(active ? Color.clear : palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("save_api_config_btn")

                Button {
                    testAPIConnection()
                } label: {
                    Text(isTestingConnection ? "测试中..." : "测试连接")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundColor(palette.textPrimary)
                        .background(palette.muted)
                        .cornerRadius(AppTheme.innerRadius)
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.innerRadius).stroke(palette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isTestingConnection)
                .accessibilityIdentifier("test_api_connection_btn")
            }
        }
        .padding(10)
        .background(palette.surface)
        .cornerRadius(AppTheme.outerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.outerRadius)
                .stroke(config.preferredMode == .apiDirect ? palette.activeBg : palette.border, lineWidth: config.preferredMode == .apiDirect ? 1.5 : 1)
        )
    }

    private func apiProviderButton(for provider: AIAPIProvider) -> some View {
        let isSelected = config.apiProvider == provider
        return Button {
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
                .padding(.vertical, 5)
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

    private var filteredFetchedModels: [String] {
        let q = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return fetchedModels }
        return fetchedModels.filter { $0.lowercased().contains(q) }
    }

    private func combinedQuickModels(for provider: AIAPIProvider) -> [String] {
        var seeds = provider.suggestedModels
        if provider == .openAICompatible {
            let lowerBase = config.baseURL.lowercased()
            if lowerBase.contains("moonshot.cn") || lowerBase.contains("moonshot.ai") {
                seeds = ["kimi-k3.1-pro", "kimi-k3.1-pro-highspeed", "kimi-k3"]
            } else if lowerBase.contains("siliconflow.cn") {
                seeds = ["deepseek-ai/DeepSeek-V3", "deepseek-ai/DeepSeek-R1", "Qwen/Qwen2.5-VL-72B-Instruct"]
            } else if lowerBase.contains("dashscope.aliyuncs.com") {
                seeds = ["qwen-plus", "qwen-vl-max", "qwen-max"]
            } else if lowerBase.contains("openrouter.ai") {
                seeds = ["openai/gpt-4o", "anthropic/claude-sonnet-4", "google/gemini-2.5-pro"]
            }
        }
        var out: [String] = []
        var seen = Set<String>()
        for m in seeds + config.customModels(for: provider) {
            if seen.insert(m).inserted {
                out.append(m)
            }
        }
        return out
    }

    private func seedFetchedModelsForUITestIfNeeded() {
        guard ProcessInfo.processInfo.arguments.contains("-UITestV18SeedDemo"),
              config.apiProvider == .deepseek,
              fetchedModels.isEmpty else {
            return
        }
        fetchedModels = ["deepseek-chat", "deepseek-reasoner", "deepseek-v4-preview"]
        modelFetchMessage = "在线拉取到 3 个可用模型（UI 演练离线样本），点击即可切换或上方手填新模型"
    }

    private func fetchLatestModels() {
        let draft = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeKey = draft.isEmpty ? (keychain.loadKey(for: config.apiProvider) ?? "") : draft
        guard !activeKey.isEmpty else {
            config.save()
            modelFetchMessage = "未配置 \(config.apiProvider.label) API Key，请先输入后再拉取模型（仍可直接手填模型名）"
            return
        }
        if !draft.isEmpty {
            try? keychain.saveKey(draft, for: config.apiProvider)
            apiKeyDraft = ""
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
        }
        _ = config.activateAPIDirectIfKeyAvailable(hasKey: true)

        isFetchingModels = true
        modelFetchMessage = nil
        let cfgSnapshot = config
        Task { @MainActor in
            do {
                let models = try await service.fetchAvailableModels(config: cfgSnapshot, apiKey: activeKey)
                fetchedModels = models
                modelFilterText = ""
                modelFetchMessage = "已开启 API 直连并拉取到 \(models.count) 个可用模型，点击胶囊即可填入"
            } catch {
                modelFetchMessage = "拉取模型失败：\(error.localizedDescription)（仍可上方自由手填模型）"
            }
            isFetchingModels = false
        }
    }

    private func switchProvider(to provider: AIAPIProvider) {
        config.switchProvider(to: provider)
        config.save()
        apiKeyDraft = ""
        keySavedForCurrentProvider = keychain.hasKey(for: provider)
        fetchedModels = []
        modelFilterText = ""
        modelFetchMessage = nil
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
        let trimmedKey = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !trimmedKey.isEmpty {
                try keychain.saveKey(trimmedKey, for: config.apiProvider)
                apiKeyDraft = ""
            }
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
            if config.activateAPIDirectIfKeyAvailable(hasKey: keySavedForCurrentProvider) {
                feedback = "API 配置已保存并已开启 API 直连通道（\(config.apiProvider.label) · \(config.model)）"
            } else {
                config.save()
                feedback = "API 配置已保存（暂未填写 API Key，输入 Key 后将自动开启 API 直连通道）"
            }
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
        let draft = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeKey = draft.isEmpty ? (keychain.loadKey(for: config.apiProvider) ?? "") : draft
        guard !activeKey.isEmpty else {
            config.save()
            feedback = "未配置 API Key，请先输入后再测试"
            return
        }
        if !draft.isEmpty {
            try? keychain.saveKey(draft, for: config.apiProvider)
            apiKeyDraft = ""
            keySavedForCurrentProvider = keychain.hasKey(for: config.apiProvider)
        }
        _ = config.activateAPIDirectIfKeyAvailable(hasKey: true)

        isTestingConnection = true
        feedback = nil
        let cfgSnapshot = config
        Task { @MainActor in
            do {
                let reply = try await service.testConnection(config: cfgSnapshot, apiKey: activeKey)
                feedback = "连接成功（已开启 API 直连 · \(cfgSnapshot.apiProvider.label)）：\(reply)"
            } catch {
                feedback = "连接失败：\(error.localizedDescription)"
            }
            isTestingConnection = false
        }
    }
}
