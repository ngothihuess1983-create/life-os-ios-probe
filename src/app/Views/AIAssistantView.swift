import SwiftUI

/// M3 Multi-Model OpenAI-Compatible AI Ledger Assistant UI backed by `AILedgerEngine`, `AIProviderPreset`, and `AIKeychainStore`.
struct AIAssistantView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme

    @State private var config: AIConfiguration = AIConfigurationStore.load()
    @State private var messages: [AIChatMessage] = []
    @State private var inputText = ""
    @State private var sending = false
    @State private var errorMessage: String?
    @State private var showProviderSheet = false

    private let quickPrompts: [String] = [
        "这个月支出去向排名前 5 是什么？",
        "本月还有哪些待扣周期账单？",
        "最近 30 天余额推演有没有变负的风险？",
        "记一笔今天微信喝瑞幸咖啡花了 16.5 元"
    ]

    private var hasKeyConfigured: Bool {
        !config.preset.requiresAPIKey || AIKeychainStore.hasKey(for: config.preset)
    }

    private func sendPrompt(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sending else { return }
        errorMessage = nil
        let priorHistory = messages
        let userMessage = AIChatMessage(role: .user, content: trimmed)
        messages.append(userMessage)
        inputText = ""
        sending = true

        let activeConfig = config
        Task {
            defer { sending = false }
            do {
                let reply = try await AILedgerEngine.send(
                    userText: trimmed,
                    history: priorHistory,
                    config: activeConfig,
                    repository: ProbeStore.shared,
                    today: Date()
                )
                messages.append(reply.assistantMessage)
            } catch {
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
            }
        }
        .sheet(isPresented: $showProviderSheet) {
            AIProviderSettingsSheet(config: $config).privacyCurtain()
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
                    Text("本地查账与自然语言记账")
                        .font(.subheadline.weight(.bold))
                    Text("支持 DeepSeek / 通义千问 / Kimi / 智谱 / OpenAI / 局域网 Hub，写入前必须由你点击确认。")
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
                ScrollView(.horizontal, showsIndicators: false) {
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
    @Binding var config: AIConfiguration
    @Environment(\.dismiss) private var dismiss
    @State private var preset: AIProviderPreset
    @State private var baseURL: String
    @State private var modelName: String
    @State private var apiKey: String
    @State private var testStatus: String?
    @State private var testing = false

    init(config: Binding<AIConfiguration>) {
        _config = config
        let current = config.wrappedValue
        _preset = State(initialValue: current.preset)
        _baseURL = State(initialValue: current.baseURL)
        _modelName = State(initialValue: current.modelName)
        _apiKey = State(initialValue: AIKeychainStore.loadKey(for: current.preset))
    }

    private func selectPreset(_ next: AIProviderPreset) {
        preset = next
        let loaded = AIConfigurationStore.load(for: next)
        baseURL = loaded.baseURL
        modelName = loaded.modelName
        apiKey = AIKeychainStore.loadKey(for: next)
        testStatus = nil
    }

    private func save() {
        let updated = AIConfiguration(
            preset: preset,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            temperature: config.temperature
        )
        AIConfigurationStore.save(updated)
        AIKeychainStore.saveKey(apiKey, for: preset)
        config = updated
        dismiss()
    }

    private func runTest() {
        testing = true
        testStatus = nil
        let candidate = AIConfiguration(
            preset: preset,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            temperature: config.temperature
        )
        let keySnapshot = apiKey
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
                    TextField("模型名称", text: $modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !preset.suggestedModels.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(preset.suggestedModels, id: \.self) { m in
                                    Button(m) { modelName = m }
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 8).padding(.vertical, 5)
                                        .background(modelName == m ? PaperPalette.vermilion.opacity(0.16) : Color.secondary.opacity(0.1), in: Capsule())
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section {
                    SecureField(preset.apiKeyPlaceholder, text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !apiKey.isEmpty {
                        Button("清除此服务商 API Key", role: .destructive) {
                            apiKey = ""
                            AIKeychainStore.clearKey(for: preset)
                        }
                        .font(.caption)
                    }
                } header: {
                    Text("API Key（Keychain 安全存储）")
                } footer: {
                    Text("密钥仅保存在本机 Keychain，绝不写入 UserDefaults、本地备份或家庭局域网同步事件。")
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
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
        }
    }
}
