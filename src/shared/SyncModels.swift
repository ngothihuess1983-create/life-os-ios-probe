import Foundation

/// Strictly typed JSON value matching `sync-v1.md` payload rules (finite numbers, null for unknown).
public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSONValue")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d) where d.isFinite && d.rounded() == d: return Int(exactly: d)
        default: return nil
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }
}

public enum SyncDateCodec {
    public static func nowUTCISO8601() -> String {
        formatUTCISO8601(Date())
    }

    public static func formatUTCISO8601(_ date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: date)
    }

    public static func parseUTCISO8601(_ string: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.timeZone = TimeZone(secondsFromGMT: 0)
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: string) { return d }
        let noFrac = ISO8601DateFormatter()
        noFrac.timeZone = TimeZone(secondsFromGMT: 0)
        noFrac.formatOptions = [.withInternetDateTime]
        return noFrac.date(from: string)
    }
}

/// Immutable 9-field event matching `hub/docs/sync-v1.md` byte-for-byte.
public struct SyncEvent: Codable, Hashable, Sendable, Identifiable {
    public var id: String { eventId }

    public let eventId: String
    public let originId: String
    public let originSeq: Int64
    public let entityId: String
    public let parents: [String]
    public let kind: String
    /// UTC ISO-8601 string `YYYY-MM-DDTHH:mm:ss[.SSS]Z`
    public let occurredAt: String
    /// IANA timezone identifier (e.g. `Asia/Tokyo` or `UTC`)
    public let timezone: String
    /// JSON object payload (unknown values encoded as `.null`)
    public let payload: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case eventId = "event_id"
        case originId = "origin_id"
        case originSeq = "origin_seq"
        case entityId = "entity_id"
        case parents
        case kind
        case occurredAt = "occurred_at"
        case timezone
        case payload
    }

    public init(
        eventId: String,
        originId: String,
        originSeq: Int64,
        entityId: String,
        parents: [String] = [],
        kind: String,
        occurredAt: String = SyncDateCodec.nowUTCISO8601(),
        timezone: String = TimeZone.current.identifier,
        payload: [String: JSONValue]
    ) {
        self.eventId = eventId
        self.originId = originId
        self.originSeq = originSeq
        self.entityId = entityId
        self.parents = parents
        self.kind = kind
        self.occurredAt = occurredAt
        self.timezone = timezone
        self.payload = payload
    }

    public var payloadPreview: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(payload),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

public struct SyncRequest: Codable, Sendable {
    public let version: Int
    public let replica: String
    public let have: [String: Int64]
    public let events: [SyncEvent]

    public init(version: Int = 1, replica: String, have: [String: Int64], events: [SyncEvent]) {
        self.version = version
        self.replica = replica
        self.have = have
        self.events = events
    }
}

public struct SyncResponse: Codable, Sendable {
    public let version: Int
    public let have: [String: Int64]
    public let events: [SyncEvent]
    public let more: Bool

    public init(version: Int = 1, have: [String: Int64], events: [SyncEvent], more: Bool) {
        self.version = version
        self.have = have
        self.events = events
        self.more = more
    }
}

public struct HubErrorResponse: Codable, Sendable {
    public let error: String
}

public struct HealthStatusResponse: Codable, Sendable {
    public let ok: Bool
}

/// Incoming WS frames from Hub (`hello`, `changed`, `health.pull`).
public struct WSIncomingMessage: Codable, Sendable {
    public let type: String
    public let version: Int?
    public let replica: String?
    public let requestId: String?

    enum CodingKeys: String, CodingKey {
        case type
        case version
        case replica
        case requestId = "request_id"
    }
}

/// Strictly 3-field outgoing `health.result` matching `sync-v1.md` (extra fields trigger close code 1008).
public struct WSHealthResultMessage: Codable, Sendable {
    public let type: String
    public let requestId: String
    /// Must be one of: `ok`, `denied`, `unavailable`, `error`
    public let status: String

    enum CodingKeys: String, CodingKey {
        case type
        case requestId = "request_id"
        case status
    }

    public init(requestId: String, status: String) {
        self.type = "health.result"
        self.requestId = requestId
        self.status = status
    }
}
