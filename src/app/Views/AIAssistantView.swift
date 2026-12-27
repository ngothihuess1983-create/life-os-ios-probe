import SwiftUI

/// M3 Multi-Model OpenAI-Compatible AI Ledger Assistant UI backed by `AILedgerEngine`, `AIProviderPreset`, and `AIKeychainStore`.
struct AIAssistantView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme

    @State private var messages: [AIChatMessage] = []
    @State private var inputText = ""
    @State private var sending = false
    @State private var sendGen: UInt64 = 0
    @State private var errorMessage: String?
    @State private var sessionNotice: String?
    @State private var showProviderSheet = false

    private var config: AIConfiguration { model.aiConfig }

    private var endpointSessionKey: String {
        AILedgerEngine.canonicalEndpointKey(for: config.preset, baseURL: config.baseURL)
            ?? "\(config.preset.rawValue)|\(config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private var isTrustedLocal: Bool {
        AILedgerEngine.isTrustedLocalEndpoint(preset: config.preset, baseURL: config.baseURL)
    }

    private let quickPrompts: [String] = [
        "这个月支出去向排名前 5 是什么？",
        "本月还有哪些待扣周期账单？",
        "最近 30 天余额推演有没有变负的风险？",
        "记一笔今天微信喝瑞幸咖啡花了 16.5 元"
    ]

    private var hasKeyConfigured: Bool {
        _ = model.aiConfigRevision
        return !config.preset.requiresAPIKey || AIKeychainStore.hasKey(for: config.preset, baseURL: config.baseURL)
    }

    private func sendPrompt(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sending else { return }
        let activeConfig = model.aiConfig
        guard AILedgerEngine.canonicalEndpointKey(for: activeConfig.preset, baseURL: activeConfig.baseURL) != nil else {
            errorMessage = AILedgerError.missingBaseURL.localizedDescription
            return
        }
        let boundKey = AIKeychainStore.loadKey(for: activeConfig.preset, baseURL: activeConfig.baseURL)
        if activeConfig.preset.requiresAPIKey && boundKey.isEmpty {
            errorMessage = AILedgerError.missingAPIKey(activeConfig.preset.displayName).localizedDescription
            return
        }
        errorMessage = nil
        sessionNotice = nil
        let priorHistory = messages
        let userMessage = AIChatMessage(role: .user, content: trimmed)
        messages.append(userMessage)
        inputText = ""
        sending = true
        sendGen &+= 1
        let gen = sendGen

        Task {
            defer {
                if sendGen == gen { sending = false }
            }
            do {
                let reply = try await AILedgerEngine.send(
                    userText: trimmed,
                    history: priorHistory,
                    config: activeConfig,
                    apiKeyOverride: boundKey,
                    repository: ProbeStore.shared,
                    today: Date()
                )
                guard sendGen == gen else { return }
                messages.append(reply.assistantMessage)
            } catch {
                guard sendGen == gen else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func confirmPendingAction(_ action: PendingAIAction, in messageId: String) {
        do {
            _ = try AILedgerEngine.confirmAction(action, into: ProbeStore.shared)
            updateActionState(messageId: messageId, actionId: action.id, confirmed: true, dismissed: false)
            model.reload(sync: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func dismissPendingAction(_ action: PendingAIAction, in messageId: String) {
        updateActionState(messageId: messageId, actionId: action.id, confirmed: false, dismissed: true)
    }

    private func updateActionState(messageId: String, actionId: String, confirmed: Bool, dismissed: Bool) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageId }) else { return }
        var updatedActions = messages[mIdx].pendingActions
        guard let aIdx = updatedActions.firstIndex(where: { $0.id == actionId }) else { return }
        updatedActions[aIdx].confirmed = confirmed
        updatedActions[aIdx].dismissed = dismissed
        let old = messages[mIdx]
        messages[mIdx] = AIChatMessage(
            id: old.id,
            role: old.role,
            content: old.content,
            createdAt: old.createdAt,
            toolSummaries: old.toolSummaries,
            pendingActions: updatedActions
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            providerStatusBar

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if messages.isEmpty {
                            emptyChatCard
                        } else {
                            ForEach(messages) { msg in
                                chatBubble(msg).id(msg.id)
                            }
                        }

                        if sending {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在调用账本工具与 \(config.preset.displayName)…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(PaperPalette.cardSurface(scheme), in: Capsule())
                            .id("typing-indicator")
                        }

                        if let sessionNotice {
                            Text(sessionNotice)
                                .font(.caption)
                                .foregroundStyle(PaperPalette.blueInk(scheme))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(PaperPalette.blueInk(scheme).opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: messages.count) { _, _ in
                    if let lastId = messages.last?.id {
                        withAnimation { proxy.scrollTo(lastId, anchor: .bottom) }
                    }
                }
            }

            composerBar
        }
        .background(Desk())
        .navigationTitle("AI 记账助手")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !messages.isEmpty {
                    Button {
                        messages.removeAll()
                        errorMessage = nil
                    } label: {
                        Image(systemName: "trash")
                            .accessibilityLabel("清空对话")
                    }
                }
                Button {
                    showProviderSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .accessibilityLabel("配置模型与 API Key")
                }
                .disabled(sending)
            }
        }
        .onChange(of: endpointSessionKey) { oldKey, newKey in
            guard oldKey != newKey else { return }
            sendGen &+= 1
            sending = false
            if !messages.isEmpty {
                messages.removeAll()
                sessionNotice = "已切换模型服务商或接口地址，为防止历史账本对话泄露给新服务商，已自动清空原会话。"
            }
        }
        .sheet(isPresented: $showProviderSheet) {
            AIProviderSettingsSheet(initialConfig: model.aiConfig).privacyCurtain()
        }
    }

    private var providerStatusBar: some View {
        Button { showProviderSheet = true } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(hasKeyConfigured ? PaperPalette.sageInk(scheme) : PaperPalette.accent(scheme))
                    .frame(width: 8, height: 8)
                Text("\(config.preset.displayName) · \(config.modelName.isEmpty ? "未填模型" : config.modelName)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(hasKeyConfigured ? "切换模型" : "配置 Key")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(PaperPalette.accent(scheme))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(PaperPalette.drawerSurface(scheme))
        }
        .buttonStyle(.plain)
        .disabled(sending)
    }

    private var emptyChatCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(PaperPalette.accent(scheme).opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: "sparkles")
                        .foregroundStyle(PaperPalette.accent(scheme))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("账本工具查询与自然语言记账")
                        .font(.subheadline.weight(.bold))
                    Text(isTrustedLocal
                         ? "当前连接到本地可信局域网 Hub（完整可见账本备注）；所有记账写入前必须由你点击确认。"
                         : "云端或非本地接口仅接收活跃账户名与查询命中明细（默认省略私人备注且不含密钥）；切换服务商或接口路径会自动清空会话，写入前必须由你确认。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !hasKeyConfigured {
                Button("先配置 API Key（仅存本机 Keychain）") {
                    showProviderSheet = true
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("试试这样问")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                ForEach(quickPrompts, id: \.self) { prompt in
                    Button {
                        sendPrompt(prompt)
                    } label: {
                        HStack {
                            Text(prompt)
                                .font(.caption.weight(.medium))
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.up.circle.fill")
                                .foregroundStyle(PaperPalette.accent(scheme))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(PaperPalette.drawerSurface(scheme), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .disabled(sending)
                }
            }
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func chatBubble(_ msg: AIChatMessage) -> some View {
        let isUser = msg.role == .user
        return VStack(alignment: isUser ? .trailing : .leading, spacing: 8) {
            if !msg.toolSummaries.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(msg.toolSummaries) { tool in
                            HStack(spacing: 4) {
                                Image(systemName: "wrench.and.screwdriver.fill")
                                    .font(.system(size: 9))
                                Text("\(tool.title)：\(tool.detail)")
                                    .font(.caption2)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(PaperPalette.blueInk(scheme).opacity(0.14), in: Capsule())
                            .foregroundStyle(PaperPalette.blueInk(scheme))
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }

            HStack {
                if isUser { Spacer(minLength: 42) }
                Text(msg.content)
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        isUser ? PaperPalette.accent(scheme) : PaperPalette.cardSurface(scheme),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                    .foregroundStyle(isUser ? .white : Color.primary)
                if !isUser { Spacer(minLength: 32) }
            }

            ForEach(msg.pendingActions) { action in
                VStack(alignment: .leading, spacing: 8) {
                    ReceiptStubCard(
                        entry: action.entry,
                        accountName: action.accountName,
                        targetAccountName: action.targetAccountName
                    )
                    HStack(spacing: 10) {
                        if action.confirmed {
                            Label("已确认入账", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(PaperPalette.sageInk(scheme))
                        } else if action.dismissed {
                            Text("已取消此草稿")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Button("确认入账") {
                                confirmPendingAction(action, in: msg.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)

                            Button("取消") {
                                dismissPendingAction(action, in: msg.id)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    private var composerBar: some View {
        HStack(spacing: 10) {
            TextField("问问本月消费，或说「记一笔…」", text: $inputText, axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            Button {
                sendPrompt(inputText)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending ? Color.secondary.opacity(0.4) : PaperPalette.accent(scheme))
            }
            .buttonStyle(.plain)
            .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(PaperPalette.drawerSurface(scheme))
    }
}

private struct AIProviderSettingsSheet: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @State private var preset: AIProviderPreset
    @State private var baseURL: String
    @State private var loadedKeyHost: String?
    @State private var loadedEndpointKey: String?
    @State private var modelName: String
    @State private var apiKey: String
    @State private var keyClearedForHostChange = false
    @State private var saveError: String?
    @State private var testStatus: String?
    @State private var testing = false

    private static func normalizedHost(of rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(string: trimmed)?.host?.lowercased()
    }

    init(initialConfig: AIConfiguration) {
        _preset = State(initialValue: initialConfig.preset)
        _baseURL = State(initialValue: initialConfig.baseURL)
        _loadedKeyHost = State(initialValue: Self.normalizedHost(of: initialConfig.baseURL))
        _loadedEndpointKey = State(initialValue: AILedgerEngine.canonicalEndpointKey(for: initialConfig.preset, baseURL: initialConfig.baseURL))
        _modelName = State(initialValue: initialConfig.modelName)
        _apiKey = State(initialValue: AIKeychainStore.loadKey(for: initialConfig.preset, baseURL: initialConfig.baseURL))
    }

    private func selectPreset(_ next: AIProviderPreset) {
        preset = next
        let loaded = AIConfigurationStore.load(for: next)
        baseURL = loaded.baseURL
        loadedKeyHost = Self.normalizedHost(of: loaded.baseURL)
        loadedEndpointKey = AILedgerEngine.canonicalEndpointKey(for: next, baseURL: loaded.baseURL)
        modelName = loaded.modelName
        apiKey = AIKeychainStore.loadKey(for: next, baseURL: loaded.baseURL)
        keyClearedForHostChange = false
        saveError = nil
        testStatus = nil
    }

    private func validatedDraft() throws -> (config: AIConfiguration, cleanKey: String) {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try AILedgerEngine.resolveCompletionsURL(from: trimmedURL)
        guard !trimmedModel.isEmpty else {
            throw AILedgerError.missingModelName
        }
        guard trimmedKey.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AILedgerError.invalidAction("密钥包含无效控制字符")
        }
        if preset.requiresAPIKey && trimmedKey.isEmpty {
            throw AILedgerError.missingAPIKey(preset.displayName)
        }
        return (
            AIConfiguration(
                preset: preset,
                baseURL: trimmedURL,
                modelName: trimmedModel,
                temperature: model.aiConfig.temperature
            ),
            trimmedKey
        )
    }

    private func save() {
        saveError = nil
        do {
            let (updated, cleanKey) = try validatedDraft()
            if cleanKey.isEmpty {
                try AIKeychainStore.clearKey(for: preset, baseURL: updated.baseURL)
            } else {
                try AIKeychainStore.saveKey(cleanKey, for: preset, baseURL: updated.baseURL)
            }
            guard AIConfigurationStore.save(updated) else {
                throw AILedgerError.missingBaseURL
            }
            model.aiConfig = updated
            model.aiConfigRevision &+= 1
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func runTest() {
        saveError = nil
        testStatus = nil
        let candidate: AIConfiguration
        let keySnapshot: String
        do {
            let validated = try validatedDraft()
            candidate = validated.config
            keySnapshot = validated.cleanKey
        } catch {
            testStatus = error.localizedDescription
            return
        }
        testing = true
        Task {
            defer { testing = false }
            do {
                testStatus = try await AILedgerEngine.testConnection(config: candidate, apiKeyOverride: keySnapshot)
            } catch {
                testStatus = error.localizedDescription
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("模型服务商预设（10 种 OpenAI 兼容）") {
                    Picker("服务商", selection: Binding(
                        get: { preset },
                        set: { selectPreset($0) }
                    )) {
                        ForEach(AIProviderPreset.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    TextField("Base URL", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onChange(of: baseURL) { _, updatedURL in
                            saveError = nil
                            let newHost = Self.normalizedHost(of: updatedURL)
                            let newEndpointKey = AILedgerEngine.canonicalEndpointKey(for: preset, baseURL: updatedURL)
                            if let oldHost = loadedKeyHost, let newHost, newHost != oldHost, !apiKey.isEmpty {
                                apiKey = ""
                                loadedKeyHost = newHost
                                loadedEndpointKey = newEndpointKey
                                keyClearedForHostChange = true
                            } else if let oldEndpoint = loadedEndpointKey, let newEndpointKey, newEndpointKey != oldEndpoint {
                                let existingForEndpoint = AIKeychainStore.loadKey(for: preset, baseURL: updatedURL)
                                apiKey = existingForEndpoint
                                loadedKeyHost = newHost
                                loadedEndpointKey = newEndpointKey
                                keyClearedForHostChange = existingForEndpoint.isEmpty
                            }
                        }
                    TextField("模型名称", text: $modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !preset.suggestedModels.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(preset.suggestedModels, id: \.self) { m in
                                    Button(m) { modelName = m }
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 8).padding(.vertical, 5)
                                        .background(modelName == m ? PaperPalette.vermilion.opacity(0.16) : Color.secondary.opacity(0.1), in: Capsule())
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .buttonStyle(.plain)
                    }
                }

                Section {
                    SecureField(preset.apiKeyPlaceholder, text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: apiKey) { _, updatedKey in
                            saveError = nil
                            keyClearedForHostChange = false
                            if !updatedKey.isEmpty, loadedKeyHost == nil {
                                loadedKeyHost = Self.normalizedHost(of: baseURL)
                            }
                        }
                    if keyClearedForHostChange {
                        Text("检测到接口主机已变更，已自动清空原主机密钥以防误发，请重新输入目标服务商 API Key。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if !apiKey.isEmpty {
                        Button("清空输入框中的 API Key（保存后生效）", role: .destructive) {
                            apiKey = ""
                        }
                        .font(.caption)
                    }
                } header: {
                    Text("API Key（Keychain 安全存储）")
                } footer: {
                    Text("密钥仅保存在本机 Keychain，绝不写入 UserDefaults、本地备份或家庭局域网同步事件；点「取消」不会改动现有已保存密钥。")
                }

                if let saveError {
                    Section {
                        Text(saveError).font(.caption).foregroundStyle(.red)
                    }
                }

                Section {
                    Button(testing ? "正在测试连接…" : "测试连接") { runTest() }
                        .disabled(testing)
                    if let testStatus {
                        Text(testStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("模型配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(testing) }
            }
        }
    }
}
