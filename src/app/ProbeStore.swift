import Foundation
import GRDB
#if LIFEOS_FULL_TARGET
import WidgetKit
#endif

public enum ProbeStoreError: LocalizedError {
    case eventTampered(String)
    case sequenceConflict(originId: String, seq: Int64)

    public var errorDescription: String? {
        switch self {
        case .eventTampered(let id):
            return "event_conflict: content mismatch for \(id)"
        case .sequenceConflict(let origin, let seq):
            return "sequence_conflict: (\(origin), \(seq)) already occupied"
        }
    }
}

public struct StoredSummary: Sendable, Equatable {
    public let originId: String
    public let totalEvents: Int
    public let todaySmokeCount: Int
    public let todaySpendCents: Int?
    public let latestSleepMinutes: Int?
    public let conflictCount: Int
    public let watermarks: [String: Int64]
    public let recentEvents: [SyncEvent]
}

/// Single-writer local SQLite store (GRDB DatabasePool, WAL mode) aligned with `hub/docs/sync-v1.md`.
public final class ProbeStore: @unchecked Sendable {
    public static let shared: ProbeStore = {
        do {
            return try ProbeStore()
        } catch {
            fatalError("Failed to initialize ProbeStore: \(error)")
        }
    }()

    public let dbPool: DatabasePool
    public let databaseURL: URL
    public let originId: String

    public init(directoryURL: URL? = nil) throws {
        let baseDir: URL
        if let directoryURL {
            baseDir = directoryURL
        } else {
            let appSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            baseDir = appSupport.appendingPathComponent("LifeOS", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)

        // Exclude local SQLite directory from iCloud Backup per Apple guidelines.
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDir = baseDir
        try? mutableDir.setResourceValues(resourceValues)

        let dbURL = baseDir.appendingPathComponent("lifeos.sqlite", isDirectory: false)
        self.databaseURL = dbURL

        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL;")
            try db.execute(sql: "PRAGMA synchronous = FULL;")
            try db.execute(sql: "PRAGMA busy_timeout = 250;")
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }
        let pool = try DatabasePool(path: dbURL.path, configuration: config)
        self.dbPool = pool

        try Self.migrate(pool)
        self.originId = try Self.loadOrCreateOriginId(pool)
    }

    private static func migrate(_ pool: DatabasePool) throws {
        var migrator = DatabaseMigrator()
        // Never enable eraseDatabaseOnSchemaChange on personal data.
        migrator.registerMigration("v1_sync_events") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS events (
                    event_id TEXT PRIMARY KEY,
                    origin_id TEXT NOT NULL,
                    origin_seq INTEGER NOT NULL,
                    entity_id TEXT NOT NULL,
                    parents TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    occurred_at TEXT NOT NULL,
                    timezone TEXT NOT NULL,
                    payload TEXT NOT NULL,
                    UNIQUE(origin_id, origin_seq)
                );
                CREATE INDEX IF NOT EXISTS idx_events_occurred ON events(occurred_at DESC, origin_id, origin_seq);
                CREATE INDEX IF NOT EXISTS idx_events_entity ON events(entity_id);
                CREATE TABLE IF NOT EXISTS sync_cursors (
                    origin_id TEXT PRIMARY KEY,
                    received_seq INTEGER NOT NULL
                );
            """)
        }
        try migrator.migrate(pool)
    }

    private static func loadOrCreateOriginId(_ pool: DatabasePool) throws -> String {
        try pool.write { db in
            if let existing = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'origin_id'") {
                return existing
            }
            let created = "iphone-\(UUID().uuidString.lowercased())"
            try db.execute(sql: "INSERT INTO meta(key, value) VALUES ('origin_id', ?)", arguments: [created])
            try db.execute(
                sql: "INSERT OR IGNORE INTO sync_cursors(origin_id, received_seq) VALUES (?, 0)",
                arguments: [created]
            )
            return created
        }
    }

    /// Appends a new local event atomically (origin_seq = contiguous cursor + 1 + insert + cursor update).
    @discardableResult
    public func appendLocalEvent(
        kind: String,
        entityId: String,
        parents: [String] = [],
        occurredAt: String = SyncDateCodec.nowUTCISO8601(),
        timezone: String = TimeZone.current.identifier,
        payload: [String: JSONValue],
        explicitEventId: String? = nil
    ) throws -> SyncEvent {
        let parentsJSON = try Self.encodeJSON(parents)
        let payloadJSON = try Self.encodeJSON(payload)
        let eventId = explicitEventId ?? "evt-\(UUID().uuidString.lowercased())"

        return try dbPool.write { db in
            if let existing = try Self.fetchEvent(db, eventId: eventId) {
                if existing.kind == kind && existing.entityId == entityId && existing.payload == payload {
                    return existing
                }
                throw ProbeStoreError.eventTampered(eventId)
            }

            let currentSeq = try Int64.fetchOne(
                db,
                sql: "SELECT received_seq FROM sync_cursors WHERE origin_id = ?",
                arguments: [originId]
            ) ?? 0
            let nextSeq = currentSeq + 1

            try db.execute(
                sql: """
                    INSERT INTO events(event_id, origin_id, origin_seq, entity_id, parents, kind, occurred_at, timezone, payload)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [eventId, originId, nextSeq, entityId, parentsJSON, kind, occurredAt, timezone, payloadJSON]
            )
            try db.execute(
                sql: """
                    INSERT INTO sync_cursors(origin_id, received_seq) VALUES (?, ?)
                    ON CONFLICT(origin_id) DO UPDATE SET received_seq = excluded.received_seq
                """,
                arguments: [originId, nextSeq]
            )

            return SyncEvent(
                eventId: eventId,
                originId: originId,
                originSeq: nextSeq,
                entityId: entityId,
                parents: parents,
                kind: kind,
                occurredAt: occurredAt,
                timezone: timezone,
                payload: payload
            )
        }
    }

    /// Ingests remote events in a single transaction, enforcing idempotency, conflict checks,
    /// and strictly contiguous per-origin watermark advancement.
    @discardableResult
    public func ingestRemoteEvents(_ incoming: [SyncEvent]) throws -> Int {
        guard !incoming.isEmpty else { return 0 }
        let sorted = incoming.sorted {
            if $0.originId != $1.originId { return $0.originId < $1.originId }
            return $0.originSeq < $1.originSeq
        }

        return try dbPool.write { db in
            var inserted = 0
            var touchedOrigins = Set<String>()

            for event in sorted {
                let parentsJSON = try Self.encodeJSON(event.parents)
                let payloadJSON = try Self.encodeJSON(event.payload)

                if let existing = try Self.fetchEvent(db, eventId: event.eventId) {
                    if existing == event {
                        touchedOrigins.insert(event.originId)
                        continue
                    }
                    throw ProbeStoreError.eventTampered(event.eventId)
                }

                if let occupiedId = try String.fetchOne(
                    db,
                    sql: "SELECT event_id FROM events WHERE origin_id = ? AND origin_seq = ?",
                    arguments: [event.originId, event.originSeq]
                ), occupiedId != event.eventId {
                    throw ProbeStoreError.sequenceConflict(originId: event.originId, seq: event.originSeq)
                }

                try db.execute(
                    sql: """
                        INSERT INTO events(event_id, origin_id, origin_seq, entity_id, parents, kind, occurred_at, timezone, payload)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        event.eventId,
                        event.originId,
                        event.originSeq,
                        event.entityId,
                        parentsJSON,
                        event.kind,
                        event.occurredAt,
                        event.timezone,
                        payloadJSON
                    ]
                )
                inserted += 1
                touchedOrigins.insert(event.originId)
            }

            // Recompute strictly contiguous watermarks for each touched origin.
            for origin in touchedOrigins {
                var cursor = try Int64.fetchOne(
                    db,
                    sql: "SELECT received_seq FROM sync_cursors WHERE origin_id = ?",
                    arguments: [origin]
                ) ?? 0

                let seqs = try Int64.fetchAll(
                    db,
                    sql: "SELECT origin_seq FROM events WHERE origin_id = ? AND origin_seq > ? ORDER BY origin_seq ASC",
                    arguments: [origin, cursor]
                )
                for seq in seqs {
                    if seq == cursor + 1 {
                        cursor = seq
                    } else if seq > cursor + 1 {
                        break
                    }
                }
                try db.execute(
                    sql: """
                        INSERT INTO sync_cursors(origin_id, received_seq) VALUES (?, ?)
                        ON CONFLICT(origin_id) DO UPDATE SET received_seq = excluded.received_seq
                    """,
                    arguments: [origin, cursor]
                )
            }
            return inserted
        }
    }

    public func currentWatermarks() throws -> [String: Int64] {
        try dbPool.read { db in
            var result: [String: Int64] = [:]
            let rows = try Row.fetchAll(db, sql: "SELECT origin_id, received_seq FROM sync_cursors WHERE received_seq > 0")
            for row in rows {
                let origin: String = row["origin_id"]
                let seq: Int64 = row["received_seq"]
                result[origin] = seq
            }
            return result
        }
    }

    /// Per `sync-v1.md`: client requests may ONLY upload events created by `self.originId` (otherwise Hub returns 409 `invalid_origin`).
    public func localEventsMissing(forPeerHave peerHave: [String: Int64], limit: Int = 128) throws -> [SyncEvent] {
        try dbPool.read { db in
            let afterSeq = peerHave[originId] ?? 0
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT event_id, origin_id, origin_seq, entity_id, parents, kind, occurred_at, timezone, payload
                    FROM events
                    WHERE origin_id = ? AND origin_seq > ?
                    ORDER BY origin_seq ASC
                    LIMIT ?
                """,
                arguments: [originId, afterSeq, limit]
            )
            return try rows.map(Self.decodeRow)
        }
    }

    /// Drains any pending command files dropped by Widget/Intent into the shared container inbox.
    @discardableResult
    public func drainInboxCommands() -> Int {
        let items = SnapshotStore.drainCommands()
        var consumed = 0
        for (url, cmd) in items {
            do {
                let payloadObj: [String: JSONValue]
                if let data = cmd.payload.data(using: .utf8),
                   let decoded = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
                    payloadObj = decoded
                } else {
                    payloadObj = ["raw": .string(cmd.payload)]
                }
                let date = Date(timeIntervalSince1970: Double(cmd.occurredAtMs) / 1000.0)
                _ = try appendLocalEvent(
                    kind: cmd.kind,
                    entityId: cmd.entityId,
                    occurredAt: SyncDateCodec.formatUTCISO8601(date),
                    payload: payloadObj,
                    explicitEventId: "cmd-\(cmd.commandId)"
                )
                try? FileManager.default.removeItem(at: url)
                consumed += 1
            } catch {
                // Keep unreadable/conflicting file for inspection rather than silently losing data.
            }
        }
        return consumed
    }

    public func latestHeadEventId(forEntity entityId: String) -> String? {
        (try? dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT event_id, parents FROM events WHERE entity_id = ? ORDER BY origin_seq DESC",
                arguments: [entityId]
            )
            var referenced = Set<String>()
            var allIds: [String] = []
            for row in rows {
                let eid: String = row["event_id"]
                allIds.append(eid)
                let pStr: String = row["parents"]
                if let pArr = try? JSONDecoder().decode([String].self, from: Data(pStr.utf8)) {
                    referenced.formUnion(pArr)
                }
            }
            return allIds.first(where: { !referenced.contains($0) })
        }) ?? nil
    }

    public func integrityCheck() throws -> String {
        try dbPool.read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check;") ?? "unknown"
        }
    }

    public func summarize(limitRecent: Int = 25) throws -> StoredSummary {
        try dbPool.read { db in
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM events") ?? 0
            let recentRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT event_id, origin_id, origin_seq, entity_id, parents, kind, occurred_at, timezone, payload
                    FROM events
                    ORDER BY occurred_at DESC, origin_id ASC, origin_seq DESC
                    LIMIT ?
                """,
                arguments: [limitRecent]
            )
            let recent = try recentRows.map(Self.decodeRow)

            let startOfToday = Calendar.current.startOfDay(for: Date())
            let allRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT e.event_id, e.origin_id, e.origin_seq, e.entity_id, e.parents, e.kind, e.occurred_at, e.timezone, e.payload
                    FROM events e
                    INNER JOIN sync_cursors c ON c.origin_id = e.origin_id AND e.origin_seq <= c.received_seq
                    ORDER BY e.occurred_at ASC, e.origin_id ASC, e.origin_seq ASC
                """
            )
            let contiguousEvents = try allRows.map(Self.decodeRow)

            var smokeCount = 0
            var spendCents: Int? = nil
            var sleepMinutes: Int? = nil

            var headsByEntity: [String: Set<String>] = [:]
            var referencedParents: [String: Set<String>] = [:]

            for ev in contiguousEvents {
                headsByEntity[ev.entityId, default: []].insert(ev.eventId)
                for p in ev.parents {
                    referencedParents[ev.entityId, default: []].insert(p)
                }

                if let evDate = SyncDateCodec.parseUTCISO8601(ev.occurredAt), evDate >= startOfToday {
                    switch ev.kind {
                    case "smoke.add":
                        smokeCount += ev.payload["count"]?.intValue ?? 1
                    case "expense.add":
                        if let cents = ev.payload["amount_cents"]?.intValue {
                            spendCents = (spendCents ?? 0) + cents
                        }
                    case "sleep.sample":
                        if let mins = ev.payload["minutes"]?.intValue {
                            sleepMinutes = mins
                        }
                    default:
                        break
                    }
                }
            }

            var conflicts = 0
            for (entity, allIds) in headsByEntity {
                let leaves = allIds.subtracting(referencedParents[entity] ?? [])
                if leaves.count > 1 {
                    conflicts += 1
                }
            }

            var watermarks: [String: Int64] = [:]
            let curRows = try Row.fetchAll(db, sql: "SELECT origin_id, received_seq FROM sync_cursors")
            for row in curRows {
                watermarks[row["origin_id"]] = row["received_seq"]
            }

            return StoredSummary(
                originId: originId,
                totalEvents: total,
                todaySmokeCount: smokeCount,
                todaySpendCents: spendCents,
                latestSleepMinutes: sleepMinutes,
                conflictCount: conflicts,
                watermarks: watermarks,
                recentEvents: recent
            )
        }
    }

    @discardableResult
    public func publishWidgetSnapshot(probeToken: String, lastSyncNote: String) -> (AppGroupResolution, String) {
        let resolution = AppGroupResolver.resolve()
        do {
            let summary = try summarize(limitRecent: 5)
            let snapshot = WidgetSnapshot(
                updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                probeToken: probeToken,
                totalEvents: summary.totalEvents,
                todaySmokeCount: summary.todaySmokeCount,
                todaySpendCents: summary.todaySpendCents,
                sleepMinutes: summary.latestSleepMinutes,
                lastSyncNote: lastSyncNote,
                resolvedGroupId: resolution.groupId
            )
            let url = try SnapshotStore.writeSnapshot(snapshot, resolution: resolution)
            #if LIFEOS_FULL_TARGET
            WidgetCenter.shared.reloadAllTimelines()
            #endif
            return (resolution, "OK -> \(url.lastPathComponent)")
        } catch {
            return (resolution, "WARN: \(error.localizedDescription)")
        }
    }

    private static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data = try enc.encode(value)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static func fetchEvent(_ db: Database, eventId: String) throws -> SyncEvent? {
        guard let row = try Row.fetchOne(
            db,
            sql: """
                SELECT event_id, origin_id, origin_seq, entity_id, parents, kind, occurred_at, timezone, payload
                FROM events WHERE event_id = ?
            """,
            arguments: [eventId]
        ) else {
            return nil
        }
        return try decodeRow(row)
    }

    private static func decodeRow(_ row: Row) throws -> SyncEvent {
        let parentsStr: String = row["parents"]
        let payloadStr: String = row["payload"]
        let parents = (try? JSONDecoder().decode([String].self, from: Data(parentsStr.utf8))) ?? []
        let payload = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(payloadStr.utf8))) ?? [:]
        return SyncEvent(
            eventId: row["event_id"],
            originId: row["origin_id"],
            originSeq: row["origin_seq"],
            entityId: row["entity_id"],
            parents: parents,
            kind: row["kind"],
            occurredAt: row["occurred_at"],
            timezone: row["timezone"],
            payload: payload
        )
    }
}
