import Foundation
import Security

enum AIProviderPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case deepseek
    case qwen
    case kimi
    case zhipu
    case siliconflow
    case doubao
    case openai
    case openrouter
    case localHub
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .qwen: return "通义千问 (Qwen)"
        case .kimi: return "Kimi (Moonshot)"
        case .zhipu: return "智谱 (GLM)"
        case .siliconflow: return "硅基流动 (SiliconFlow)"
        case .doubao: return "豆包 (Doubao)"
        case .openai: return "OpenAI"
        case .openrouter: return "OpenRouter"
        case .localHub: return "本地局域网 Hub"
        case .custom: return "自定义 OpenAI 兼容"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .kimi: return "https://api.moonshot.cn/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .siliconflow: return "https://api.siliconflow.cn/v1"
        case .doubao: return "https://ark.cn-beijing.volces.com/api/v3"
        case .openai: return "https://api.openai.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .localHub: return "http://192.168.31.86:8787/v1"
        case .custom: return ""
        }
    }

    var defaultModelName: String {
        switch self {
        case .deepseek: return "deepseek-chat"
        case .qwen: return "qwen-plus"
        case .kimi: return "moonshot-v1-8k"
        case .zhipu: return "glm-4-flash"
        case .siliconflow: return "Qwen/Qwen2.5-72B-Instruct"
        case .doubao: return "doubao-1-5-pro-32k-250115"
        case .openai: return "gpt-4o-mini"
        case .openrouter: return "openai/gpt-4o-mini"
        case .localHub: return "local-ledger"
        case .custom: return ""
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .deepseek: return ["deepseek-chat", "deepseek-reasoner"]
        case .qwen: return ["qwen-plus", "qwen-turbo", "qwen-max"]
        case .kimi: return ["moonshot-v1-8k", "moonshot-v1-32k", "kimi-k2-0711-preview"]
        case .zhipu: return ["glm-4-flash", "glm-4-plus", "glm-4-air"]
        case .siliconflow: return ["Qwen/Qwen2.5-72B-Instruct", "deepseek-ai/DeepSeek-V3"]
        case .doubao: return ["doubao-1-5-pro-32k-250115", "doubao-1-5-lite-32k-250115"]
        case .openai: return ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4o"]
        case .openrouter: return ["openai/gpt-4o-mini", "anthropic/claude-3.5-haiku", "google/gemini-2.5-flash"]
        case .localHub: return ["local-ledger", "qwen2.5:7b"]
        case .custom: return []
        }
    }

    var requiresAPIKey: Bool {
        self != .localHub
    }

    var apiKeyPlaceholder: String {
        switch self {
        case .localHub: return "局域网 Hub 可留空或填写本地鉴权密钥"
        default: return "API Key（仅存本机 Keychain，绝不上传同步）"
        }
    }
}

struct AIConfiguration: Codable, Equatable, Sendable {
    var preset: AIProviderPreset
    var baseURL: String
    var modelName: String
    var temperature: Double

    static func `default`(for preset: AIProviderPreset = .deepseek) -> AIConfiguration {
        AIConfiguration(
            preset: preset,
            baseURL: preset.defaultBaseURL,
            modelName: preset.defaultModelName,
            temperature: 0.2
        )
    }
}

// Persists ONLY non-secret model/endpoint settings in UserDefaults. API keys live strictly in AIKeychainStore.
enum AIConfigurationStore {
    private static let presetKey = "lifeos_ai_preset"
    private static let baseURLPrefix = "lifeos_ai_baseurl_"
    private static let modelNamePrefix = "lifeos_ai_model_"
    private static let temperatureKey = "lifeos_ai_temperature"

    static func load() -> AIConfiguration {
        let rawPreset = UserDefaults.standard.string(forKey: presetKey) ?? AIProviderPreset.deepseek.rawValue
        let preset = AIProviderPreset(rawValue: rawPreset) ?? .deepseek
        return load(for: preset)
    }

    static func load(for preset: AIProviderPreset) -> AIConfiguration {
        let savedBase = UserDefaults.standard.string(forKey: baseURLPrefix + preset.rawValue)
        let savedModel = UserDefaults.standard.string(forKey: modelNamePrefix + preset.rawValue)
        let savedTemp = UserDefaults.standard.object(forKey: temperatureKey) as? Double ?? 0.2
        let baseURL: String
        if let savedBase, !savedBase.isEmpty {
            baseURL = savedBase
        } else {
            baseURL = preset.defaultBaseURL
        }
        let modelName: String
        if let savedModel, !savedModel.isEmpty {
            modelName = savedModel
        } else {
            modelName = preset.defaultModelName
        }
        return AIConfiguration(
            preset: preset,
            baseURL: baseURL,
            modelName: modelName,
            temperature: min(1.0, max(0.0, savedTemp))
        )
    }

    static func save(_ config: AIConfiguration) {
        UserDefaults.standard.set(config.preset.rawValue, forKey: presetKey)
        UserDefaults.standard.set(config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: baseURLPrefix + config.preset.rawValue)
        UserDefaults.standard.set(config.modelName.trimmingCharacters(in: .whitespacesAndNewlines), forKey: modelNamePrefix + config.preset.rawValue)
        UserDefaults.standard.set(min(1.0, max(0.0, config.temperature)), forKey: temperatureKey)
    }
}

// Keychain-only storage for AI provider API keys. NEVER uses UserDefaults, NEVER logged or synced.
enum AIKeychainStore {
    private static let service = "com.savepoint26.lifeos.probe.ai"

    private static func accountKey(for preset: AIProviderPreset) -> String {
        "ai_api_key_" + preset.rawValue
    }

    static func saveKey(_ apiKey: String, for preset: AIProviderPreset) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            clearKey(for: preset)
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey(for: preset)
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func loadKey(for preset: AIProviderPreset) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey(for: preset),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func hasKey(for preset: AIProviderPreset) -> Bool {
        !loadKey(for: preset).isEmpty
    }

    static func clearKey(for preset: AIProviderPreset) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey(for: preset)
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum AILedgerError: LocalizedError, Sendable {
    case missingBaseURL
    case insecureEndpoint(String)
    case missingModelName
    case missingAPIKey(String)
    case httpError(Int, String)
    case invalidResponse(String)
    case toolLoopExceeded
    case invalidAction(String)

    var errorDescription: String? {
        switch self {
        case .missingBaseURL:
            return "请先配置模型接口地址（Base URL）。"
        case .insecureEndpoint(let host):
            return "出于安全考虑，云端接口仅支持 HTTPS；非局域网主机（\(host)）禁止使用明文 HTTP。"
        case .missingModelName:
            return "请先填写模型名称（Model）。"
        case .missingAPIKey(let provider):
            return "请先为「\(provider)」配置 API Key（仅存本机 Keychain）。"
        case .httpError(let status, let detail):
            if status == 401 || status == 403 {
                return "接口鉴权失败（HTTP \(status)），请检查 Keychain 中的 API Key 是否有效。"
            }
            if status == 429 {
                return "请求过于频繁或额度不足（HTTP 429）：\(detail)"
            }
            return "模型服务返回错误（HTTP \(status)）：\(detail)"
        case .invalidResponse(let detail):
            return "无法解析模型返回结果：\(detail)"
        case .toolLoopExceeded:
            return "工具调用轮次超过上限，请换个更具体的问法重试。"
        case .invalidAction(let detail):
            return "记账草稿无效：\(detail)"
        }
    }
}

enum AIChatRole: String, Codable, Sendable {
    case user
    case assistant
}

struct AIToolExecutionSummary: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let toolName: String
    let title: String
    let detail: String
}

struct PendingAIAction: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let entry: LedgerEntry
    let accountName: String
    let targetAccountName: String?
    let summary: String
    var confirmed: Bool
    var dismissed: Bool
}

struct AIChatMessage: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let role: AIChatRole
    let content: String
    let createdAt: Date
    let toolSummaries: [AIToolExecutionSummary]
    let pendingActions: [PendingAIAction]

    init(
        id: String = UUID().uuidString,
        role: AIChatRole,
        content: String,
        createdAt: Date = Date(),
        toolSummaries: [AIToolExecutionSummary] = [],
        pendingActions: [PendingAIAction] = []
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.toolSummaries = toolSummaries
        self.pendingActions = pendingActions
    }
}

struct AILedgerReply: Equatable, Sendable {
    let assistantMessage: AIChatMessage
    let pendingActions: [PendingAIAction]
    let toolSummaries: [AIToolExecutionSummary]
}

// MARK: - OpenAI-Compatible Wire DTOs

private struct AIWireToolCallFunction: Codable, Sendable {
    let name: String
    let arguments: String
}

private struct AIWireToolCall: Codable, Sendable {
    let id: String
    let type: String
    let function: AIWireToolCallFunction
}

private struct AIWireMessage: Codable, Sendable {
    let role: String
    let content: String?
    let toolCallId: String?
    let toolCalls: [AIWireToolCall]?

    enum CodingKeys: String, CodingKey {
        case role
        case content
        case toolCallId = "tool_call_id"
        case toolCalls = "tool_calls"
    }
}

private struct AIWireFunctionSpec: Encodable, Sendable {
    let name: String
    let description: String
    let parameters: JSONValue
}

private struct AIWireToolSpec: Encodable, Sendable {
    let type: String
    let function: AIWireFunctionSpec
}

private struct AIWirePingRequest: Encodable, Sendable {
    let modelName: String
    let messages: [AIWireMessage]
    let maxTokens: Int

    enum CodingKeys: String, CodingKey {
        case modelName = "model"
        case messages
        case maxTokens = "max_tokens"
    }
}

private struct AIWireChatRequest: Encodable, Sendable {
    let modelName: String
    let messages: [AIWireMessage]
    let tools: [AIWireToolSpec]
    let toolChoice: String
    let temperature: Double

    enum CodingKeys: String, CodingKey {
        case modelName = "model"
        case messages
        case tools
        case toolChoice = "tool_choice"
        case temperature
    }
}

private struct AIWireChoice: Decodable, Sendable {
    let index: Int?
    let message: AIWireMessage
    let finishReason: String?

    enum CodingKeys: String, CodingKey {
        case index
        case message
        case finishReason = "finish_reason"
    }
}

private struct AIWireChatResponse: Decodable, Sendable {
    let choices: [AIWireChoice]
}

private struct AIWireErrorBody: Decodable, Sendable {
    let message: String?
    let type: String?
}

private struct AIWireErrorEnvelope: Decodable, Sendable {
    let error: AIWireErrorBody?
    let message: String?
}

// MARK: - Multi-Model AI Ledger Assistant Engine

enum AILedgerEngine {
    private static let maxToolRounds = 5

    private static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 60
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieStorage = nil
        return URLSession(configuration: cfg)
    }

    private static func isPrivateLANHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower.hasSuffix(".local") {
            return true
        }
        if lower.hasPrefix("192.168.") || lower.hasPrefix("10.") {
            return true
        }
        if lower.hasPrefix("172.") {
            let octets = lower.split(separator: ".").compactMap { Int($0) }
            if octets.count == 4 && (16...31).contains(octets[1]) {
                return true
            }
        }
        return false
    }

    static func resolveCompletionsURL(from baseURLString: String) throws -> URL {
        let trimmed = baseURLString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, let parsed = URL(string: trimmed), let host = parsed.host else {
            throw AILedgerError.missingBaseURL
        }
        let scheme = (parsed.scheme ?? "").lowercased()
        if scheme == "http" {
            guard isPrivateLANHost(host) else {
                throw AILedgerError.insecureEndpoint(host)
            }
        } else if scheme != "https" {
            throw AILedgerError.missingBaseURL
        }

        let endpointString: String
        if trimmed.lowercased().hasSuffix("/chat/completions") {
            endpointString = trimmed
        } else {
            endpointString = trimmed + "/chat/completions"
        }
        guard let url = URL(string: endpointString) else {
            throw AILedgerError.missingBaseURL
        }
        return url
    }

    private static func toolDefinitions() -> [AIWireToolSpec] {
        [
            AIWireToolSpec(
                type: "function",
                function: AIWireFunctionSpec(
                    name: "query_spending",
                    description: "统计指定月份、日期范围、分类或商户的真实消费支出（自动严格剔除转账与信用卡还款）。",
                    parameters: .object([
                        "type": .string("object"),
                        "properties": .object([
                            "month": .object([
                                "type": .string("string"),
                                "description": .string("按月份统计，格式 YYYY-MM，例如 2026-12")
                            ]),
                            "start_date": .object([
                                "type": .string("string"),
                                "description": .string("开始日期 YYYY-MM-DD（含）")
                            ]),
                            "end_date": .object([
                                "type": .string("string"),
                                "description": .string("结束日期 YYYY-MM-DD（含）")
                            ]),
                            "category": .object([
                                "type": .string("string"),
                                "description": .string("可选分类筛选，如 餐饮、饮品、外卖、交通")
                            ]),
                            "merchant": .object([
                                "type": .string("string"),
                                "description": .string("可选商户关键词筛选，如 瑞幸、美团")
                            ])
                        ])
                    ])
                )
            ),
            AIWireToolSpec(
                type: "function",
                function: AIWireFunctionSpec(
                    name: "search_entries",
                    description: "按关键词、账户、类型或日期范围检索账本流水记录。",
                    parameters: .object([
                        "type": .string("object"),
                        "properties": .object([
                            "keyword": .object([
                                "type": .string("string"),
                                "description": .string("匹配商户、分类、备注的关键词")
                            ]),
                            "account": .object([
                                "type": .string("string"),
                                "description": .string("账户名称或 ID，如 微信钱包、支付宝")
                            ]),
                            "type": .object([
                                "type": .string("string"),
                                "enum": .array([.string("expense"), .string("income"), .string("transfer"), .string("repayment")]),
                                "description": .string("可选记录类型筛选")
                            ]),
                            "start_date": .object([
                                "type": .string("string"),
                                "description": .string("开始日期 YYYY-MM-DD")
                            ]),
                            "end_date": .object([
                                "type": .string("string"),
                                "description": .string("结束日期 YYYY-MM-DD")
                            ]),
                            "limit": .object([
                                "type": .string("integer"),
                                "description": .string("返回条数上限，默认 20，最大 50")
                            ])
                        ])
                    ])
                )
            ),
            AIWireToolSpec(
                type: "function",
                function: AIWireFunctionSpec(
                    name: "inspect_upcoming_recurring",
                    description: "查看本月剩余待扣周期账单以及未来 30 天（或 90 天）账户余额步进预测。",
                    parameters: .object([
                        "type": .string("object"),
                        "properties": .object([
                            "days": .object([
                                "type": .string("integer"),
                                "description": .string("预测天数，30 或 90，默认 30")
                            ]),
                            "as_of_date": .object([
                                "type": .string("string"),
                                "description": .string("基准日期 YYYY-MM-DD，默认今天")
                            ])
                        ])
                    ])
                )
            ),
            AIWireToolSpec(
                type: "function",
                function: AIWireFunctionSpec(
                    name: "add_ledger_entry",
                    description: "根据用户描述生成一笔结构化账单草稿（支持支出、收入、转账、还款），供用户一键确认入账。",
                    parameters: .object([
                        "type": .string("object"),
                        "properties": .object([
                            "type": .object([
                                "type": .string("string"),
                                "enum": .array([.string("expense"), .string("income"), .string("transfer"), .string("repayment")]),
                                "description": .string("记账类型，默认 expense")
                            ]),
                            "amount_yuan": .object([
                                "type": .string("number"),
                                "description": .string("金额（元，正数，最多两位小数），如 28.5")
                            ]),
                            "merchant": .object([
                                "type": .string("string"),
                                "description": .string("商户或对方名称，如 瑞幸咖啡")
                            ]),
                            "category": .object([
                                "type": .string("string"),
                                "description": .string("分类名称，如 餐饮、饮品、外卖、交通、日用、工资")
                            ]),
                            "account_name": .object([
                                "type": .string("string"),
                                "description": .string("扣款/入账账户名称，留空默认选首个常用人民币账户")
                            ]),
                            "target_account_name": .object([
                                "type": .string("string"),
                                "description": .string("转账或还款时的目标账户名称")
                            ]),
                            "business_date": .object([
                                "type": .string("string"),
                                "description": .string("记账日期 YYYY-MM-DD，默认今天")
                            ]),
                            "note": .object([
                                "type": .string("string"),
                                "description": .string("备注说明")
                            ])
                        ]),
                        "required": .array([.string("amount_yuan")])
                    ])
                )
            )
        ]
    }

    private static func buildSystemPrompt(snapshot: LedgerSnapshot, todayKey: String) -> String {
        let activeAccounts = snapshot.accounts
            .filter { !$0.archived }
            .map { "\($0.name)(\(LedgerFormat.accountKindLabel($0.kind)),\($0.currency.rawValue))" }
            .joined(separator: "、")
        let accountLine = activeAccounts.isEmpty ? "暂无活跃账户" : activeAccounts
        return """
        你是 Life OS 的本地个人记账助手。今天日期是 \(todayKey)。
        当前活跃账户：\(accountLine)。
        工作原则：
        1. 回答任何关于消费、账单、预算、余额或周期扣款的问题前，必须先调用工具查询真实账本，绝不编造数字。
        2. 支出统计严格排除转账（transfer）和信用卡还款（repayment）。若某时间段没有记录，诚实说明「暂无记录」，不伪造 0 平均值。
        3. 当用户要求记一笔账时，调用 add_ledger_entry 生成待确认草稿，并在回复中清晰复述金额、账户、分类、商户与日期，提醒用户点击卡片确认入账。
        4. 回复简明清晰、不讲空话，金额使用精确人民币格式（如 ¥28.50）。
        """
    }

    private static func decodeArguments(_ rawJSON: String) -> [String: JSONValue] {
        guard let data = rawJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func encodeToolJSON(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private static func parseArgCents(_ args: [String: JSONValue]) -> Int64? {
        let rawVal = args["amount_yuan"] ?? args["amount"]
        guard let rawVal else { return nil }
        switch rawVal {
        case .int(let n):
            guard n > 0 else { return nil }
            return LedgerFormat.parseCents(String(n))
        case .double(let d):
            guard d.isFinite, d > 0 else { return nil }
            return LedgerFormat.parseCents(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), d))
        case .string(let s):
            let cleaned = s.replacingOccurrences(of: "¥", with: "")
                .replacingOccurrences(of: "￥", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return LedgerFormat.parseCents(cleaned)
        default:
            return nil
        }
    }

    private static func resolveAccount(
        named query: String?,
        in snapshot: LedgerSnapshot,
        excludingId: String? = nil
    ) -> LedgerAccount? {
        let active = snapshot.accounts.filter { !$0.archived && $0.id != excludingId }
        if let raw = query?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let lower = raw.lowercased()
            if let exact = active.first(where: { $0.id == raw || $0.name.lowercased() == lower }) {
                return exact
            }
            if let partial = active.first(where: {
                $0.name.lowercased().contains(lower) || lower.contains($0.name.lowercased())
            }) {
                return partial
            }
            if let inferred = ReceiptParser.inferPaymentChannel(raw),
               let hint = inferred.accountHintKey?.lowercased(),
               let byIcon = active.first(where: { $0.iconKey.lowercased() == hint }) {
                return byIcon
            }
        }
        return active.first(where: { $0.currency == .CNY }) ?? active.first
    }

    static func executeToolLocally(
        name: String,
        argumentsJSON: String,
        todayKey: String,
        repository: LedgerRepository = ProbeStore.shared,
        autoCommitConfirmed: Bool = false
    ) -> (resultJSON: String, summary: AIToolExecutionSummary, pendingAction: PendingAIAction?) {
        let args = decodeArguments(argumentsJSON)
        let snapshot: LedgerSnapshot
        do {
            snapshot = try repository.ledgerSnapshot()
        } catch {
            let errJSON = encodeToolJSON(.object(["error": .string(error.localizedDescription)]))
            let summary = AIToolExecutionSummary(
                id: UUID().uuidString,
                toolName: name,
                title: "账本读取失败",
                detail: error.localizedDescription
            )
            return (errJSON, summary, nil)
        }

        let accountsById = Dictionary(snapshot.accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        switch name {
        case "query_spending":
            let monthArg = args["month"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let startArg = args["start_date"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let endArg = args["end_date"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let categoryArg = args["category"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let merchantArg = args["merchant"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

            let effectiveMonth = (monthArg?.isEmpty == false)
                ? monthArg
                : ((startArg == nil && endArg == nil) ? String(todayKey.prefix(7)) : nil)

            func matchesWindow(_ entry: LedgerEntry) -> Bool {
                if let month = effectiveMonth, !entry.businessDate.hasPrefix(month) { return false }
                if let start = startArg, !start.isEmpty, entry.businessDate < start { return false }
                if let end = endArg, !end.isEmpty, entry.businessDate > end { return false }
                return true
            }

            let excludedTransferCount = snapshot.entries.filter {
                !$0.voided && ($0.type == .transfer || $0.type == .repayment) && matchesWindow($0)
            }.count

            var expenses = LedgerEngine.spending(snapshot.entries).filter(matchesWindow)
            if let cat = categoryArg, !cat.isEmpty {
                let lower = cat.lowercased()
                expenses = expenses.filter { $0.category.lowercased().contains(lower) }
            }
            if let merch = merchantArg, !merch.isEmpty {
                let lower = merch.lowercased()
                expenses = expenses.filter {
                    $0.merchant.lowercased().contains(lower) || $0.note.lowercased().contains(lower)
                }
            }

            let totals = try? LedgerEngine.totals(expenses)
            var byCategory: [String: Int64] = [:]
            var byMerchant: [String: Int64] = [:]
            for item in expenses {
                let catKey = item.category.isEmpty ? "其他" : item.category
                byCategory[catKey] = LedgerFormat.safeAdd(byCategory[catKey, default: 0], item.baseCents) ?? byCategory[catKey, default: 0]
                if !item.merchant.isEmpty {
                    byMerchant[item.merchant] = LedgerFormat.safeAdd(byMerchant[item.merchant, default: 0], item.baseCents) ?? byMerchant[item.merchant, default: 0]
                }
            }

            let topCats = byCategory
                .sorted { $0.value > $1.value }
                .prefix(8)
                .map { pair -> JSONValue in
                    .object([
                        "category": .string(pair.key),
                        "expense_cents": .int(pair.value),
                        "expense_display": .string(LedgerFormat.money(pair.value))
                    ])
                }
            let topMerchants = byMerchant
                .sorted { $0.value > $1.value }
                .prefix(8)
                .map { pair -> JSONValue in
                    .object([
                        "merchant": .string(pair.key),
                        "expense_cents": .int(pair.value),
                        "expense_display": .string(LedgerFormat.money(pair.value))
                    ])
                }

            let startLabel = startArg ?? "起"
            let endLabel = endArg ?? "止"
            let windowLabel = effectiveMonth ?? "\(startLabel) ~ \(endLabel)"
            let resultObj: JSONValue = .object([
                "window": .string(windowLabel),
                "has_records": .bool(totals != nil),
                "expense_count": .int(Int64(totals?.count ?? 0)),
                "total_expense_cents": totals.map { .int($0.expenseCents) } ?? .null,
                "total_expense_display": .string(totals.map { LedgerFormat.money($0.expenseCents) } ?? "暂无支出记录"),
                "excluded_transfer_and_repayment_count": .int(Int64(excludedTransferCount)),
                "top_categories": .array(topCats),
                "top_merchants": .array(topMerchants)
            ])
            let badgeDetail = totals.map { "\(LedgerFormat.money($0.expenseCents))（\($0.count) 笔）" } ?? "暂无支出记录"
            let summary = AIToolExecutionSummary(
                id: UUID().uuidString,
                toolName: name,
                title: "查询支出 · \(windowLabel)",
                detail: badgeDetail
            )
            return (encodeToolJSON(resultObj), summary, nil)

        case "search_entries":
            let keyword = args["keyword"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let accountQuery = args["account"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let typeRaw = args["type"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let startArg = args["start_date"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let endArg = args["end_date"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let limit = min(50, max(1, args["limit"]?.intValue ?? 20))

            var filtered = snapshot.entries.filter { !$0.voided }
            if let start = startArg, !start.isEmpty {
                filtered = filtered.filter { $0.businessDate >= start }
            }
            if let end = endArg, !end.isEmpty {
                filtered = filtered.filter { $0.businessDate <= end }
            }
            if let typeRaw, let parsedType = LedgerType(rawValue: typeRaw) {
                filtered = filtered.filter { $0.type == parsedType }
            }
            if let accountQuery, !accountQuery.isEmpty {
                let lower = accountQuery.lowercased()
                let matchingIds = Set(snapshot.accounts.filter {
                    $0.id.lowercased() == lower || $0.name.lowercased().contains(lower)
                }.map(\.id))
                filtered = filtered.filter {
                    matchingIds.contains($0.accountId)
                        || ($0.targetAccountId.map { matchingIds.contains($0) } ?? false)
                }
            }
            if let keyword, !keyword.isEmpty {
                let lower = keyword.lowercased()
                filtered = filtered.filter { entry in
                    entry.merchant.lowercased().contains(lower)
                        || entry.category.lowercased().contains(lower)
                        || entry.note.lowercased().contains(lower)
                        || (entry.brandKey?.lowercased().contains(lower) ?? false)
                }
            }

            let items = filtered.prefix(limit).map { entry -> JSONValue in
                let accName = accountsById[entry.accountId]?.name ?? entry.accountId
                let targetName = entry.targetAccountId.flatMap { accountsById[$0]?.name }
                return .object([
                    "id": .string(entry.id),
                    "business_date": .string(entry.businessDate),
                    "type": .string(entry.type.rawValue),
                    "type_label": .string(LedgerFormat.entryTypeLabel(entry.type)),
                    "amount_display": .string(LedgerFormat.money(entry.amountCents, currency: entry.currency)),
                    "base_cny_display": .string(LedgerFormat.money(entry.baseCents, currency: .CNY)),
                    "account_name": .string(accName),
                    "target_account_name": targetName.map { .string($0) } ?? .null,
                    "category": .string(entry.category),
                    "merchant": .string(entry.merchant),
                    "note": .string(entry.note),
                    "source": .string(entry.source)
                ])
            }
            let resultObj: JSONValue = .object([
                "total_matched": .int(Int64(filtered.count)),
                "returned": .int(Int64(items.count)),
                "entries": .array(items)
            ])
            let summary = AIToolExecutionSummary(
                id: UUID().uuidString,
                toolName: name,
                title: "检索账单",
                detail: "命中 \(filtered.count) 笔"
            )
            return (encodeToolJSON(resultObj), summary, nil)

        case "inspect_upcoming_recurring":
            let rawDays = args["days"]?.intValue ?? 30
            let horizonDays = rawDays >= 60 ? 90 : 30
            let asOfArg = args["as_of_date"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let asOfDate = (asOfArg.flatMap { Day.date($0) != nil ? $0 : nil }) ?? todayKey

            do {
                let remainingMonth = try LedgerEngine.remainingExpenses(snapshot, from: asOfDate)
                let startDateObj = Day.date(asOfDate) ?? Date()
                let endDateObj = Day.offset(horizonDays - 1, from: startDateObj)
                let endKey = Day.key(endDateObj)
                let upcomingAll = try LedgerEngine.due(snapshot, from: asOfDate, through: endKey)
                let currentBalances = try LedgerEngine.balances(snapshot)
                let curve = try LedgerEngine.projection(snapshot, from: asOfDate, days: horizonDays)
                let projectedBalances = curve.last?.balances ?? currentBalances

                let remainingJSON = remainingMonth.map { item -> JSONValue in
                    let accName = accountsById[item.rule.accountId]?.name ?? item.rule.accountId
                    return .object([
                        "date": .string(item.date),
                        "title": .string(item.rule.title),
                        "amount_display": .string(LedgerFormat.money(item.rule.amountCents, currency: item.rule.currency)),
                        "account_name": .string(accName),
                        "cadence": .string(LedgerFormat.cadenceLabel(item.rule.cadence))
                    ])
                }

                let upcomingJSON = upcomingAll.prefix(25).map { item -> JSONValue in
                    let accName = accountsById[item.rule.accountId]?.name ?? item.rule.accountId
                    return .object([
                        "date": .string(item.date),
                        "direction": .string(item.rule.direction.rawValue),
                        "title": .string(item.rule.title),
                        "amount_display": .string(LedgerFormat.money(item.rule.amountCents, currency: item.rule.currency)),
                        "account_name": .string(accName)
                    ])
                }

                let accountProjectionJSON = snapshot.accounts.filter { !$0.archived }.map { acc -> JSONValue in
                    let nowVal = currentBalances[acc.id] ?? acc.initialCents
                    let futVal = projectedBalances[acc.id] ?? nowVal
                    return .object([
                        "account_name": .string(acc.name),
                        "currency": .string(acc.currency.rawValue),
                        "current_balance": .string(LedgerFormat.money(nowVal, currency: acc.currency)),
                        "projected_balance": .string(LedgerFormat.money(futVal, currency: acc.currency))
                    ])
                }

                let pausedCount = snapshot.rules.filter(\.paused).count
                let resultObj: JSONValue = .object([
                    "as_of_date": .string(asOfDate),
                    "horizon_days": .int(Int64(horizonDays)),
                    "remaining_this_month_count": .int(Int64(remainingMonth.count)),
                    "remaining_this_month_expenses": .array(remainingJSON),
                    "upcoming_in_horizon_count": .int(Int64(upcomingAll.count)),
                    "upcoming_in_horizon": .array(upcomingJSON),
                    "paused_rules_count": .int(Int64(pausedCount)),
                    "account_projections": .array(accountProjectionJSON)
                ])
                let summary = AIToolExecutionSummary(
                    id: UUID().uuidString,
                    toolName: name,
                    title: "周期账单预测（\(horizonDays)天）",
                    detail: "本月剩 \(remainingMonth.count) 笔 · 未来共 \(upcomingAll.count) 笔"
                )
                return (encodeToolJSON(resultObj), summary, nil)
            } catch {
                let errJSON = encodeToolJSON(.object(["error": .string(error.localizedDescription)]))
                let summary = AIToolExecutionSummary(
                    id: UUID().uuidString,
                    toolName: name,
                    title: "周期账单预测失败",
                    detail: error.localizedDescription
                )
                return (errJSON, summary, nil)
            }

        case "add_ledger_entry":
            guard let amountCents = parseArgCents(args), amountCents > 0 else {
                let err = "缺少有效正数金额 amount_yuan"
                return (
                    encodeToolJSON(.object(["error": .string(err)])),
                    AIToolExecutionSummary(id: UUID().uuidString, toolName: name, title: "记账参数无效", detail: err),
                    nil
                )
            }

            let rawType = args["type"]?.stringValue?.lowercased() ?? "expense"
            let entryType = LedgerType(rawValue: rawType) ?? .expense
            let accountQuery = args["account_name"]?.stringValue
            guard let account = resolveAccount(named: accountQuery, in: snapshot) else {
                let err = "暂无可用的活跃账本账户，请先在钱包创建账户"
                return (
                    encodeToolJSON(.object(["error": .string(err)])),
                    AIToolExecutionSummary(id: UUID().uuidString, toolName: name, title: "缺少可用账户", detail: err),
                    nil
                )
            }

            var targetAccount: LedgerAccount?
            if entryType == .transfer || entryType == .repayment {
                let targetQuery = args["target_account_name"]?.stringValue
                targetAccount = resolveAccount(named: targetQuery, in: snapshot, excludingId: account.id)
                guard targetAccount != nil else {
                    let err = "转账或还款需要两个不同的活跃账户，请指定目标账户名称"
                    return (
                        encodeToolJSON(.object(["error": .string(err)])),
                        AIToolExecutionSummary(id: UUID().uuidString, toolName: name, title: "缺少目标账户", detail: err),
                        nil
                    )
                }
            }

            let merchantRaw = args["merchant"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let noteRaw = args["note"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let inferred = ReceiptParser.inferMerchantAndCategory(merchantRaw.isEmpty ? noteRaw : merchantRaw)
            let categoryRaw = args["category"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let finalCategory: String
            if !categoryRaw.isEmpty {
                finalCategory = categoryRaw
            } else if entryType == .transfer {
                finalCategory = "转账"
            } else if entryType == .repayment {
                finalCategory = "还款"
            } else {
                finalCategory = inferred.category
            }

            let dateArg = args["business_date"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let businessDate = (dateArg.flatMap { Day.date($0) != nil ? $0 : nil }) ?? todayKey

            let rawEntry = LedgerEntry(
                id: "ai-" + UUID().uuidString.lowercased(),
                type: entryType,
                amountCents: amountCents,
                currency: account.currency,
                fxRateMicros: LedgerEngine.scale,
                baseCents: amountCents,
                accountId: account.id,
                targetAccountId: targetAccount?.id,
                targetCents: nil,
                targetRateMicros: nil,
                category: finalCategory,
                merchant: merchantRaw,
                brandKey: inferred.brandKey,
                note: noteRaw,
                businessDate: businessDate,
                recurringRuleId: nil,
                source: "ai_assistant",
                voided: false
            )

            do {
                let priced = try LedgerEngine.priced(rawEntry, in: snapshot)
                let amountDisplay = LedgerFormat.money(priced.amountCents, currency: priced.currency)
                let typeLabel = LedgerFormat.entryTypeLabel(priced.type)
                let subject = priced.merchant.isEmpty ? priced.category : priced.merchant
                let actionSummary: String
                if let targetName = targetAccount?.name {
                    actionSummary = "\(typeLabel) \(amountDisplay) · \(account.name) → \(targetName)"
                } else {
                    actionSummary = "\(typeLabel) \(amountDisplay) · \(subject)（\(account.name)）"
                }

                var action = PendingAIAction(
                    id: priced.id,
                    entry: priced,
                    accountName: account.name,
                    targetAccountName: targetAccount?.name,
                    summary: actionSummary,
                    confirmed: false,
                    dismissed: false
                )

                if autoCommitConfirmed {
                    _ = try repository.save(.entry(priced), replacing: nil)
                    action.confirmed = true
                    let payload = encodeToolJSON(.object([
                        "status": .string("committed"),
                        "entry_id": .string(priced.id),
                        "summary": .string(actionSummary),
                        "business_date": .string(priced.businessDate)
                    ]))
                    let summary = AIToolExecutionSummary(
                        id: UUID().uuidString,
                        toolName: name,
                        title: "已入账",
                        detail: actionSummary
                    )
                    return (payload, summary, action)
                }

                let payload = encodeToolJSON(.object([
                    "status": .string("pending_user_confirmation"),
                    "entry_id": .string(priced.id),
                    "summary": .string(actionSummary),
                    "business_date": .string(priced.businessDate),
                    "message": .string("草稿已通过金额与账本规则校验，请向用户简明复述明细并等待用户点击确认入账。")
                ]))
                let summary = AIToolExecutionSummary(
                    id: UUID().uuidString,
                    toolName: name,
                    title: "生成待确认账单",
                    detail: actionSummary
                )
                return (payload, summary, action)
            } catch {
                let err = error.localizedDescription
                return (
                    encodeToolJSON(.object(["error": .string(err)])),
                    AIToolExecutionSummary(id: UUID().uuidString, toolName: name, title: "账单校验失败", detail: err),
                    nil
                )
            }

        default:
            let err = "未知工具：\(name)"
            return (
                encodeToolJSON(.object(["error": .string(err)])),
                AIToolExecutionSummary(id: UUID().uuidString, toolName: name, title: "未知工具", detail: err),
                nil
            )
        }
    }

    @discardableResult
    static func confirmAction(
        _ action: PendingAIAction,
        into repository: LedgerRepository = ProbeStore.shared
    ) throws -> LedgerEntry {
        let snapshot = try repository.ledgerSnapshot()
        if let existing = snapshot.entries.first(where: { $0.id == action.entry.id }) {
            return existing
        }
        let priced: LedgerEntry
        do {
            priced = try LedgerEngine.priced(action.entry, in: snapshot)
        } catch {
            throw AILedgerError.invalidAction(error.localizedDescription)
        }
        _ = try repository.save(.entry(priced), replacing: nil)
        return priced
    }

    private static func callCompletionsAPI(
        url: URL,
        apiKey: String,
        config: AIConfiguration,
        wireMessages: [AIWireMessage],
        tools: [AIWireToolSpec]
    ) async throws -> AIWireMessage {
        let reqBody = AIWireChatRequest(
            modelName: config.modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: wireMessages,
            tools: tools,
            toolChoice: "auto",
            temperature: config.temperature
        )
        let bodyData = try JSONEncoder().encode(reqBody)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if config.preset == .openrouter {
            request.setValue("Life OS", forHTTPHeaderField: "X-Title")
        }

        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AILedgerError.invalidResponse("非 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let errEnvelope = try? JSONDecoder().decode(AIWireErrorEnvelope.self, from: data)
            let rawDetail = errEnvelope?.error?.message
                ?? errEnvelope?.message
                ?? String(data: data.prefix(240), encoding: .utf8)
                ?? "未知服务端错误"
            throw AILedgerError.httpError(http.statusCode, rawDetail)
        }

        let decoded: AIWireChatResponse
        do {
            decoded = try JSONDecoder().decode(AIWireChatResponse.self, from: data)
        } catch {
            throw AILedgerError.invalidResponse(error.localizedDescription)
        }
        guard let first = decoded.choices.first else {
            throw AILedgerError.invalidResponse("模型返回空 choices")
        }
        return first.message
    }

    // Runs the multi-round OpenAI-compatible chat + tool-calling loop against ProbeStore + LedgerEngine.
    static func send(
        userText: String,
        history: [AIChatMessage],
        config: AIConfiguration = AIConfigurationStore.load(),
        apiKeyOverride: String? = nil,
        repository: LedgerRepository = ProbeStore.shared,
        today: Date = Date()
    ) async throws -> AILedgerReply {
        let trimmedModel = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw AILedgerError.missingModelName
        }
        let endpointURL = try resolveCompletionsURL(from: config.baseURL)
        let resolvedKey = (apiKeyOverride ?? AIKeychainStore.loadKey(for: config.preset))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if config.preset.requiresAPIKey && resolvedKey.isEmpty {
            throw AILedgerError.missingAPIKey(config.preset.displayName)
        }

        let todayKey = Day.key(today)
        let initialSnapshot = try repository.ledgerSnapshot()
        let systemPrompt = buildSystemPrompt(snapshot: initialSnapshot, todayKey: todayKey)
        let tools = toolDefinitions()

        var wireMessages: [AIWireMessage] = [
            AIWireMessage(role: "system", content: systemPrompt, toolCallId: nil, toolCalls: nil)
        ]

        // Include recent conversation history (capped at 16 messages to keep latency and token cost lean).
        for msg in history.suffix(16) {
            wireMessages.append(AIWireMessage(
                role: msg.role.rawValue,
                content: msg.content,
                toolCallId: nil,
                toolCalls: nil
            ))
        }
        wireMessages.append(AIWireMessage(
            role: "user",
            content: userText.trimmingCharacters(in: .whitespacesAndNewlines),
            toolCallId: nil,
            toolCalls: nil
        ))

        var collectedSummaries: [AIToolExecutionSummary] = []
        var collectedActions: [PendingAIAction] = []

        for _ in 0..<maxToolRounds {
            let replyMessage = try await callCompletionsAPI(
                url: endpointURL,
                apiKey: resolvedKey,
                config: config,
                wireMessages: wireMessages,
                tools: tools
            )

            let calls = replyMessage.toolCalls ?? []
            if calls.isEmpty {
                let text = (replyMessage.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let fallbackText: String
                if !text.isEmpty {
                    fallbackText = text
                } else if !collectedActions.isEmpty {
                    fallbackText = "已为你准备好待确认账单，请核对下方卡片后点击确认入账。"
                } else {
                    fallbackText = "已完成查询，但模型未返回文字说明。"
                }
                let assistantMsg = AIChatMessage(
                    role: .assistant,
                    content: fallbackText,
                    toolSummaries: collectedSummaries,
                    pendingActions: collectedActions
                )
                return AILedgerReply(
                    assistantMessage: assistantMsg,
                    pendingActions: collectedActions,
                    toolSummaries: collectedSummaries
                )
            }

            wireMessages.append(AIWireMessage(
                role: "assistant",
                content: replyMessage.content,
                toolCallId: nil,
                toolCalls: calls
            ))

            for call in calls {
                let outcome = executeToolLocally(
                    name: call.function.name,
                    argumentsJSON: call.function.arguments,
                    todayKey: todayKey,
                    repository: repository,
                    autoCommitConfirmed: false
                )
                collectedSummaries.append(outcome.summary)
                if let pending = outcome.pendingAction {
                    collectedActions.append(pending)
                }
                wireMessages.append(AIWireMessage(
                    role: "tool",
                    content: outcome.resultJSON,
                    toolCallId: call.id,
                    toolCalls: nil
                ))
            }
        }

        throw AILedgerError.toolLoopExceeded
    }

    // Lightweight connectivity test for the AI settings screen (no tools, minimal tokens).
    static func testConnection(
        config: AIConfiguration = AIConfigurationStore.load(),
        apiKeyOverride: String? = nil
    ) async throws -> String {
        let trimmedModel = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw AILedgerError.missingModelName
        }
        let endpointURL = try resolveCompletionsURL(from: config.baseURL)
        let resolvedKey = (apiKeyOverride ?? AIKeychainStore.loadKey(for: config.preset))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if config.preset.requiresAPIKey && resolvedKey.isEmpty {
            throw AILedgerError.missingAPIKey(config.preset.displayName)
        }

        let ping = AIWirePingRequest(
            modelName: trimmedModel,
            messages: [AIWireMessage(role: "user", content: "回复 OK", toolCallId: nil, toolCalls: nil)],
            maxTokens: 16
        )
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(ping)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !resolvedKey.isEmpty {
            request.setValue("Bearer \(resolvedKey)", forHTTPHeaderField: "Authorization")
        }
        if config.preset == .openrouter {
            request.setValue("Life OS", forHTTPHeaderField: "X-Title")
        }

        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AILedgerError.invalidResponse("非 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let errEnvelope = try? JSONDecoder().decode(AIWireErrorEnvelope.self, from: data)
            let detail = errEnvelope?.error?.message
                ?? errEnvelope?.message
                ?? String(data: data.prefix(200), encoding: .utf8)
                ?? "未知服务端错误"
            throw AILedgerError.httpError(http.statusCode, detail)
        }
        let decoded = try JSONDecoder().decode(AIWireChatResponse.self, from: data)
        let preview = (decoded.choices.first?.message.content ?? "OK")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "连接成功 · \(config.preset.displayName) (\(trimmedModel))：\(String(preview.prefix(32)))"
    }
}
