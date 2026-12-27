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
        case .localHub: return "http://192.168.1.100:8787/v1"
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

    @discardableResult
    static func save(_ config: AIConfiguration) -> Bool {
        // A URL with embedded user info or query parameters must never enter preferences.
        guard (try? AILedgerEngine.resolveCompletionsURL(from: config.baseURL)) != nil else { return false }
        UserDefaults.standard.set(config.preset.rawValue, forKey: presetKey)
        UserDefaults.standard.set(config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: baseURLPrefix + config.preset.rawValue)
        UserDefaults.standard.set(config.modelName.trimmingCharacters(in: .whitespacesAndNewlines), forKey: modelNamePrefix + config.preset.rawValue)
        UserDefaults.standard.set(min(1.0, max(0.0, config.temperature)), forKey: temperatureKey)
        return true
    }
}

// Keychain-only storage for AI provider API keys. NEVER uses UserDefaults, NEVER logged or synced.
enum AIKeychainStore {
    private static let service = "com.savepoint26.lifeos.probe.ai"

    private static func query(for preset: AIProviderPreset, baseURL: String) throws -> [String: Any] {
        // A preset-only legacy item has no verifiable endpoint. Never reuse it as a fallback.
        guard let key = AILedgerEngine.canonicalEndpointKey(for: preset, baseURL: baseURL)
        else { throw AILedgerError.missingBaseURL }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "ai_api_key_" + key
        ]
    }

    static func saveKey(_ apiKey: String, for preset: AIProviderPreset, baseURL: String) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try clearKey(for: preset, baseURL: baseURL)
            return
        }
        let item = try query(for: preset, baseURL: baseURL)
        let values: [String: Any] = [
            kSecValueData as String: Data(trimmed.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let newItem = item.merging(values) { _, new in new }
            try AILedgerError.checkKeychainStatus(SecItemAdd(newItem as CFDictionary, nil))
        } else {
            try AILedgerError.checkKeychainStatus(status)
        }
    }

    static func loadKey(for preset: AIProviderPreset, baseURL: String) -> String {
        guard var item = try? query(for: preset, baseURL: baseURL) else { return "" }
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(item as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func hasKey(for preset: AIProviderPreset, baseURL: String) -> Bool {
        !loadKey(for: preset, baseURL: baseURL).isEmpty
    }

    static func clearKey(for preset: AIProviderPreset, baseURL: String) throws {
        let item = try query(for: preset, baseURL: baseURL)
        let status = SecItemDelete(item as CFDictionary)
        if status != errSecItemNotFound { try AILedgerError.checkKeychainStatus(status) }
    }

    // Compatibility for settings that persist the configuration before saving the key.
    static func loadKey(for preset: AIProviderPreset) -> String {
        loadKey(for: preset, baseURL: AIConfigurationStore.load(for: preset).baseURL)
    }

    static func hasKey(for preset: AIProviderPreset) -> Bool {
        !loadKey(for: preset).isEmpty
    }

    @discardableResult
    static func saveKey(_ apiKey: String, for preset: AIProviderPreset) -> Result<Void, Error> {
        Result { try saveKey(apiKey, for: preset, baseURL: AIConfigurationStore.load(for: preset).baseURL) }
    }

    @discardableResult
    static func clearKey(for preset: AIProviderPreset) -> Result<Void, Error> {
        Result { try clearKey(for: preset, baseURL: AIConfigurationStore.load(for: preset).baseURL) }
    }
}

enum AILedgerError: LocalizedError, Sendable {
    case missingBaseURL
    case insecureEndpoint(String)
    case missingModelName
    case missingAPIKey(String)
    case keychainFailed(Int32)
    case httpError(Int, String)
    case invalidResponse(String)
    case toolLoopExceeded
    case invalidAction(String)

    static func checkKeychainStatus(_ status: Int32) throws {
        guard status == errSecSuccess else { throw AILedgerError.keychainFailed(status) }
    }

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
        case .keychainFailed(let status):
            return "本机 Keychain 操作失败（\(status)）。"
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

private struct AINumericAmount: Decodable {
    let amount_yuan: Decimal?
    let amount: Decimal?
}

// Never follow a redirect with a ledger payload or authorization header.
private final class AINoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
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
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg, delegate: AINoRedirect(), delegateQueue: nil)
    }

    private static func isPrivateLANHost(_ host: String) -> Bool {
        if ["localhost", "::1", "[::1]"].contains(host.lowercased()) { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { UInt8($0) }
        guard octets.count == 4, octets.map({ String($0) }).joined(separator: ".") == host else { return false }
        return octets[0] == 10 || octets[0] == 127
            || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 172 && (16...31).contains(octets[1]))
    }

    static func resolveCompletionsURL(from baseURLString: String) throws -> URL {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\\"), !trimmed.contains("%"),
              let parsed = URL(string: trimmed, encodingInvalidCharacters: false),
              let host = parsed.host, !host.isEmpty, parsed.user == nil, parsed.password == nil,
              parsed.query == nil, parsed.fragment == nil,
              (1...65535).contains(parsed.port ?? 443),
              let scheme = parsed.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { throw AILedgerError.missingBaseURL }
        if scheme == "http" && !isPrivateLANHost(host) {
            throw AILedgerError.insecureEndpoint(host)
        }
        let root = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpoint = root.lowercased().hasSuffix("/chat/completions") ? root : root + "/chat/completions"
        guard let url = URL(string: endpoint), url.host == host else { throw AILedgerError.missingBaseURL }
        return url
    }

    static func canonicalEndpointKey(for preset: AIProviderPreset, baseURL: String) -> String? {
        guard let url = try? resolveCompletionsURL(from: baseURL),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = url.scheme?.lowercased()
        parts.host = url.host?.lowercased()
        guard let endpoint = parts.string else { return nil }
        return preset.rawValue + "|" + endpoint
    }

    static func isTrustedLocalEndpoint(preset: AIProviderPreset?, baseURL: String?) -> Bool {
        guard preset == .localHub, let baseURL,
              let url = try? resolveCompletionsURL(from: baseURL), let host = url.host else { return false }
        return isPrivateLANHost(host)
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
                                "description": .string("匹配商户、分类或品牌的关键词，本地 Hub 还可匹配备注")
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
            .map { "\($0.name)(\(LedgerText.accountKindLabel($0.kind)),\($0.currency.rawValue))" }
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

    private static func decodeArguments(_ rawJSON: String, for name: String) -> [String: JSONValue]? {
        guard rawJSON.utf8.count <= 16_384,
              let args = try? JSONDecoder().decode([String: JSONValue].self, from: Data(rawJSON.utf8)),
              let spec = toolDefinitions().first(where: { $0.function.name == name }),
              case .object(let schema) = spec.function.parameters,
              case .object(let properties)? = schema["properties"] else { return nil }
        for (key, value) in args {
            if name == "add_ledger_entry" && (key == "amount_yuan" || key == "amount") { continue }
            guard properties[key] != nil else { return nil }
            if key == "days" || key == "limit" {
                guard let n = value.intValue, key == "days" ? [30, 90].contains(n) : (1...50).contains(n)
                else { return nil }
                continue
            }
            guard let text = value.stringValue else { return nil }
            if key.hasSuffix("_date") && Day.date(text) == nil { return nil }
            if key == "month" && Day.date(text + "-01") == nil { return nil }
            if key == "type" && LedgerType(rawValue: text) == nil { return nil }
        }
        if let from = args["start_date"]?.stringValue, let to = args["end_date"]?.stringValue, from > to {
            return nil
        }
        return args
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

    private static func parseArgCents(_ args: [String: JSONValue], raw: String) -> Int64? {
        guard (args["amount_yuan"] == nil) != (args["amount"] == nil) else { return nil }
        if var text = (args["amount_yuan"] ?? args["amount"])?.stringValue {
            if text.first == "¥" || text.first == "￥" { text.removeFirst() }
            return LedgerText.parseCents(text)
        }
        // Decode the original token directly, avoiding binary rounding of fractional cents.
        guard let amount = try? JSONDecoder().decode(AINumericAmount.self, from: Data(raw.utf8)),
              var value = amount.amount_yuan ?? amount.amount else { return nil }
        return LedgerText.parseCents(NSDecimalString(&value, Locale(identifier: "en_US_POSIX")))
    }

    private static func resolveAccount(
        named query: String?,
        in snapshot: LedgerSnapshot,
        excludingId: String? = nil
    ) -> LedgerAccount? {
        let active = snapshot.accounts.filter { !$0.archived && $0.id != excludingId }
        guard let raw = query?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return excludingId == nil ? active.first(where: { $0.currency == .CNY }) : nil
        }
        let exact = active.filter { $0.id == raw || $0.name.lowercased() == raw.lowercased() }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        let hint = ReceiptParser.inferPaymentChannel(raw)?.accountHintKey
        let matches = active.filter { $0.name.localizedCaseInsensitiveContains(raw) || $0.iconKey.lowercased() == hint }
        return matches.count == 1 ? matches.first : nil
    }

    static func executeToolLocally(
        name: String,
        argumentsJSON: String,
        todayKey: String,
        repository: LedgerRepository,
        autoCommitConfirmed: Bool = false,
        preset: AIProviderPreset? = nil,
        baseURL: String? = nil
    ) -> (resultJSON: String, summary: AIToolExecutionSummary, pendingAction: PendingAIAction?) {
        // An unspecified caller gets the public view, including for keyword matching.
        let includeNotes = isTrustedLocalEndpoint(preset: preset, baseURL: baseURL)
        func failure(_ message: String) -> (String, AIToolExecutionSummary, PendingAIAction?) {
            (encodeToolJSON(.object(["error": .string(message)])),
             AIToolExecutionSummary(id: UUID().uuidString, toolName: name, title: "工具执行失败", detail: message), nil)
        }
        guard Day.date(todayKey) != nil, let args = decodeArguments(argumentsJSON, for: name) else {
            return failure("工具名、日期或参数无效")
        }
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
                    $0.merchant.lowercased().contains(lower) || (includeNotes && $0.note.lowercased().contains(lower))
                }
            }

            let totals: LedgerTotals?
            var byCategory: [String: Int64] = [:]
            var byMerchant: [String: Int64] = [:]
            do {
                totals = try LedgerEngine.totals(expenses)
                for item in expenses {
                    let key = item.category.isEmpty ? "其他" : item.category
                    byCategory[key] = try LedgerEngine.add(byCategory[key, default: 0], item.baseCents)
                    if !item.merchant.isEmpty {
                        byMerchant[item.merchant] = try LedgerEngine.add(byMerchant[item.merchant, default: 0], item.baseCents)
                    }
                }
            } catch {
                return failure("金额溢出或账单数据异常")
            }

            let topCats = byCategory
                .sorted { $0.value > $1.value }
                .prefix(8)
                .map { pair -> JSONValue in
                    .object([
                        "category": .string(pair.key),
                        "expense_cents": .int(pair.value),
                        "expense_display": .string(LedgerText.money(pair.value))
                    ])
                }
            let topMerchants = byMerchant
                .sorted { $0.value > $1.value }
                .prefix(8)
                .map { pair -> JSONValue in
                    .object([
                        "merchant": .string(pair.key),
                        "expense_cents": .int(pair.value),
                        "expense_display": .string(LedgerText.money(pair.value))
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
                "total_expense_display": .string(totals.map { LedgerText.money($0.expenseCents) } ?? "暂无支出记录"),
                "excluded_transfer_and_repayment_count": .int(Int64(excludedTransferCount)),
                "top_categories": .array(topCats),
                "top_merchants": .array(topMerchants)
            ])
            let badgeDetail = totals.map { "\(LedgerText.money($0.expenseCents))（\($0.count) 笔）" } ?? "暂无支出记录"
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
                        || (includeNotes && entry.note.lowercased().contains(lower))
                        || (entry.brandKey?.lowercased().contains(lower) ?? false)
                }
            }

            let items = filtered.prefix(limit).map { entry -> JSONValue in
                let accName = accountsById[entry.accountId]?.name ?? entry.accountId
                let targetName = entry.targetAccountId.flatMap { accountsById[$0]?.name }
                var item: [String: JSONValue] = [
                    "id": .string(entry.id),
                    "business_date": .string(entry.businessDate),
                    "type": .string(entry.type.rawValue),
                    "type_label": .string(LedgerText.entryTypeLabel(entry.type)),
                    "amount_display": .string(LedgerText.money(entry.amountCents, currency: entry.currency)),
                    "base_cny_display": .string(LedgerText.money(entry.baseCents, currency: .CNY)),
                    "account_name": .string(accName),
                    "target_account_name": targetName.map { .string($0) } ?? .null,
                    "category": .string(entry.category),
                    "merchant": .string(entry.merchant),
                    "source": .string(entry.source)
                ]
                if includeNotes { item["note"] = .string(entry.note) }
                return .object(item)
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
                var current = snapshot
                current.entries.removeAll { $0.businessDate > asOfDate }
                let currentBalances = try LedgerEngine.balances(current)
                let curve = try LedgerEngine.projection(snapshot, from: asOfDate, days: horizonDays)
                let projectedBalances = curve.last?.balances ?? currentBalances

                let remainingJSON = remainingMonth.map { item -> JSONValue in
                    let accName = accountsById[item.rule.accountId]?.name ?? item.rule.accountId
                    return .object([
                        "date": .string(item.date),
                        "title": .string(item.rule.title),
                        "amount_display": .string(LedgerText.money(item.rule.amountCents, currency: item.rule.currency)),
                        "account_name": .string(accName),
                        "cadence": .string(LedgerText.cadenceLabel(item.rule.cadence))
                    ])
                }

                let upcomingJSON = upcomingAll.prefix(25).map { item -> JSONValue in
                    let accName = accountsById[item.rule.accountId]?.name ?? item.rule.accountId
                    return .object([
                        "date": .string(item.date),
                        "direction": .string(item.rule.direction.rawValue),
                        "title": .string(item.rule.title),
                        "amount_display": .string(LedgerText.money(item.rule.amountCents, currency: item.rule.currency)),
                        "account_name": .string(accName)
                    ])
                }

                let accountProjectionJSON = snapshot.accounts.filter { !$0.archived }.map { acc -> JSONValue in
                    let nowVal = currentBalances[acc.id] ?? acc.initialCents
                    let futVal = projectedBalances[acc.id] ?? nowVal
                    return .object([
                        "account_name": .string(acc.name),
                        "currency": .string(acc.currency.rawValue),
                        "current_balance": .string(LedgerText.money(nowVal, currency: acc.currency)),
                        "projected_balance": .string(LedgerText.money(futVal, currency: acc.currency))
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
            guard let amountCents = parseArgCents(args, raw: argumentsJSON), amountCents > 0 else {
                let err = "缺少有效正数金额 amount_yuan"
                return (
                    encodeToolJSON(.object(["error": .string(err)])),
                    AIToolExecutionSummary(id: UUID().uuidString, toolName: name, title: "记账参数无效", detail: err),
                    nil
                )
            }

            let rawType = args["type"]?.stringValue?.lowercased() ?? "expense"
            guard let entryType = LedgerType(rawValue: rawType),
                  entryType == .transfer || entryType == .repayment || args["target_account_name"] == nil
            else { return failure("账单类型或目标账户无效") }
            let accountQuery = args["account_name"]?.stringValue
            guard let account = resolveAccount(named: accountQuery, in: snapshot), account.currency == .CNY else {
                let err = "请明确指定唯一的活跃人民币账户"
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
                try LedgerChange.entry(priced).validate(in: snapshot)
                let amountDisplay = LedgerText.money(priced.amountCents, currency: priced.currency)
                let typeLabel = LedgerText.entryTypeLabel(priced.type)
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
        into repository: LedgerRepository
    ) throws -> LedgerEntry {
        let snapshot = try repository.ledgerSnapshot()
        guard !action.dismissed, action.id == action.entry.id, action.entry.source == "ai_assistant",
              !action.entry.voided else { throw JournalError.invalid }
        if let existing = snapshot.entries.first(where: { $0.id == action.entry.id }) {
            guard existing == action.entry else { throw JournalError.stale }
            return existing
        }
        let priced: LedgerEntry
        do {
            priced = try LedgerEngine.priced(action.entry, in: snapshot)
        } catch {
            throw AILedgerError.invalidAction(error.localizedDescription)
        }
        guard !action.confirmed, priced == action.entry,
              snapshot.accounts.contains(where: { !$0.archived && $0.id == priced.accountId && $0.name == action.accountName })
        else { throw JournalError.stale }
        if let target = priced.targetAccountId {
            guard snapshot.accounts.contains(where: { !$0.archived && $0.id == target && $0.name == action.targetAccountName })
            else { throw JournalError.stale }
        }
        try LedgerChange.entry(priced).validate(in: snapshot)
        _ = try repository.save(.entry(priced), replacing: nil)
        return priced
    }

    private static func responseData(for request: URLRequest, session: URLSession) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AILedgerError.invalidResponse("非 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw AILedgerError.httpError(http.statusCode, "服务端未接受请求")
        }
        let limit = 2 * 1024 * 1024
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else {
                throw AILedgerError.invalidResponse("响应超过大小限制")
            }
            data.append(byte)
        }
        return data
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
        defer { session.invalidateAndCancel() }

        let data = try await responseData(for: request, session: session)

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

    // Runs the multi-round OpenAI-compatible chat + tool-calling loop against the supplied repository.
    static func send(
        userText: String,
        history: [AIChatMessage],
        config: AIConfiguration = AIConfigurationStore.load(),
        apiKeyOverride: String? = nil,
        repository: LedgerRepository,
        today: Date = Date()
    ) async throws -> AILedgerReply {
        let trimmedModel = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw AILedgerError.missingModelName
        }
        let endpointURL = try resolveCompletionsURL(from: config.baseURL)
        let resolvedKey = (apiKeyOverride ?? AIKeychainStore.loadKey(for: config.preset, baseURL: config.baseURL))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard resolvedKey.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AILedgerError.invalidAction("密钥包含无效字符")
        }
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

            guard calls.count <= 8, calls.allSatisfy({ $0.type == "function" }) else {
                throw AILedgerError.invalidResponse("工具调用过多或类型错误")
            }
            for call in calls {
                let outcome = executeToolLocally(
                    name: call.function.name,
                    argumentsJSON: call.function.arguments,
                    todayKey: todayKey,
                    repository: repository,
                    autoCommitConfirmed: false,
                    preset: config.preset,
                    baseURL: config.baseURL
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
        let resolvedKey = (apiKeyOverride ?? AIKeychainStore.loadKey(for: config.preset, baseURL: config.baseURL))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard resolvedKey.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AILedgerError.invalidAction("密钥包含无效字符")
        }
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
        defer { session.invalidateAndCancel() }
        let data = try await responseData(for: request, session: session)
        let decoded = try JSONDecoder().decode(AIWireChatResponse.self, from: data)
        guard let first = decoded.choices.first else { throw AILedgerError.invalidResponse("模型返回空 choices") }
        let preview = (first.message.content ?? "OK")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "连接成功 · \(config.preset.displayName) (\(trimmedModel))：\(String(preview.prefix(32)))"
    }
}
