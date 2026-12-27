import Foundation

enum Fact: String, CaseIterable, Identifiable, Sendable {
    case smoke, expense, sleep, activity, mood, screen
    case life = "life.event"
    case milestone
    case profile = "rpg.profile"
    case void = "record.void"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smoke: "抽烟"
        case .expense: "消费"
        case .sleep: "睡眠"
        case .activity: "活动"
        case .mood: "心情"
        case .screen: "屏幕时间"
        case .life: "生活记事"
        case .milestone: "里程碑"
        case .profile: "人物档案"
        case .void: "已作废"
        }
    }

    var icon: String {
        switch self {
        case .smoke: "flame"
        case .expense: "yensign"
        case .sleep: "moon.stars"
        case .activity: "figure.walk"
        case .mood: "face.smiling"
        case .screen: "iphone"
        case .life: "pencil.line"
        case .milestone: "flag"
        case .profile: "person.crop.circle"
        case .void: "archivebox"
        }
    }

    var field: String? {
        switch self {
        case .smoke: "count"
        case .expense: "amount_cents"
        case .sleep, .screen: "minutes"
        case .activity: "steps"
        case .mood: "score"
        default: nil
        }
    }

    var unit: String {
        switch self {
        case .smoke: "支"
        case .expense: "元"
        case .sleep, .screen: "分钟"
        case .activity: "步"
        case .mood: "/ 5"
        default: ""
        }
    }

    func display(_ value: Int?) -> String {
        guard let value else { return "未知" }
        return self == .expense ? Day.money(value) : "\(value) \(unit)"
    }
}

struct CaptureDraft: Codable, Sendable, Identifiable {
    let id: String
    let kind: String
    let value: Int?
    let time: Date
    let day: String
    let needsReview: Bool
    var fact: Fact { Fact(rawValue: kind) ?? .expense }
}

extension SyncEvent {
    var businessDate: String {
        if let key = payload["business_date"]?.stringValue, Day.date(key) != nil { return key }
        guard let time = SyncDateCodec.parseUTCISO8601(occurredAt) else { return "" }
        return Day.key(time, zone: TimeZone(identifier: timezone) ?? .gmt)
    }

    var effectiveKind: String {
        if kind != "resolve" { return kind }
        if let name = payload["resolved_kind"]?.stringValue { return name }
        // Old resolutions predate resolved_kind.
        if entityId.hasPrefix("exp-") { return "expense" }
        if entityId.hasPrefix("sleep-") { return "sleep" }
        if entityId.hasPrefix("smoke-") { return "smoke" }
        return kind
    }

    var fact: Fact? {
        switch effectiveKind {
        case "smoke.add": .smoke
        case "expense.add": .expense
        case "sleep.sample": .sleep
        default: Fact(rawValue: effectiveKind)
        }
    }

    var note: String { payload["note"]?.stringValue ?? "" }
    var label: String {
        guard let fact else { return kind }
        guard let field = fact.field else { return note.isEmpty ? fact.title : note }
        return fact.display(payload[field]?.intValue)
    }

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\z"#, options: .regularExpression) != nil
    }

    func validateWire() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard Self.validID(eventId), Self.validID(originId), Self.validID(entityId), Self.validID(kind),
              (1...9_007_199_254_740_991).contains(originSeq),
              parents.allSatisfy(Self.validID), Set(parents).count == parents.count,
              !parents.contains(eventId), (kind == "resolve" ? parents.count >= 2 : parents.count <= 1),
              occurredAt.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]{3})?Z\z"#, options: .regularExpression) != nil,
              let instant = SyncDateCodec.parseUTCISO8601(String(occurredAt.prefix(19)) + "Z"),
              SyncDateCodec.formatUTCISO8601(instant).prefix(19) == occurredAt.prefix(19),
              TimeZone(identifier: timezone) != nil,
              JSONValue.object(payload).validNumberAndDepth(1),
              try encoder.encode(self).count <= 16_384 else {
            throw JournalError.invalid
        }
    }
}

extension JSONValue {
    static func number(_ value: Int?) -> JSONValue {
        value.map { .int(Int64($0)) } ?? .null
    }

    func validNumberAndDepth(_ depth: Int) -> Bool {
        switch self {
        case .int(let n): return n.magnitude <= 9_007_199_254_740_991
        case .double(let n):
            return n.isFinite && (n.rounded() != n || abs(n) <= 9_007_199_254_740_991)
        case .object(let map):
            return depth <= 32 && map.values.allSatisfy { $0.validNumberAndDepth(depth + 1) }
        case .array(let array):
            return depth <= 32 && array.allSatisfy { $0.validNumberAndDepth(depth + 1) }
        default: return true
        }
    }
}

enum JournalError: LocalizedError {
    case stale, invalid, duplicate, protectedEntry

    var errorDescription: String? {
        switch self {
        case .protectedEntry: "保留了已手工修改或作废的健康记录。"
        case .stale: "版本已变化或有冲突。请重新打开记录，在存档里选择要保留的版本。"
        case .invalid: "记录格式或范围无效，请检查数字、日期和文字长度。"
        case .duplicate: "这张截图已经导入或正在等待核对。"
        }
    }
}

// Active heads arrive in descending UTC instant and then event_id order.
struct Journal: Sendable {
    let records: [SyncEvent]
    let conflicts: [[SyncEvent]]
    let byDay: [String: [SyncEvent]]
    let drafts: [CaptureDraft]

    init(heads: [SyncEvent] = [], drafts: [CaptureDraft] = []) {
        let groups = Dictionary(grouping: heads, by: \.entityId)
        conflicts = groups.values.filter { $0.count > 1 }.sorted { $0[0].entityId < $1[0].entityId }
        let live = heads.filter { groups[$0.entityId]?.count == 1 && $0.fact != nil && $0.fact != .void }
        records = live
        byDay = Dictionary(grouping: live, by: \.businessDate)
        self.drafts = drafts
    }

    func value(_ fact: Fact, day: String, field: String? = nil) -> Int? {
        guard let key = field ?? fact.field else { return nil }
        let matches = (byDay[day] ?? []).filter { $0.fact == fact }
        guard let latest = matches.first else { return nil }
        if fact != .smoke && fact != .expense {
            // The newest sample wins, including explicit null.
            return latest.payload[key]?.intValue
        }
        var sum = 0
        for event in matches {
            guard let n = event.payload[key]?.intValue else { return nil }
            let (next, overflow) = sum.addingReportingOverflow(n)
            guard !overflow else { return nil }
            sum = next
        }
        return sum
    }
}
