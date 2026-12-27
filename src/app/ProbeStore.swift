import Foundation
import GRDB
#if LIFEOS_FULL_TARGET && canImport(WidgetKit)
import WidgetKit
#endif

public enum ProbeStoreError: LocalizedError {
    case eventTampered(String)
    case sequenceConflict(originId: String, seq: Int64)
    case invalidParent(String)

    public var errorDescription: String? {
        switch self {
        case .eventTampered(let id):
            return "event_conflict: content mismatch for \(id)"
        case .sequenceConflict(let origin, let seq):
            return "sequence_conflict: (\(origin), \(seq)) already occupied"
        case .invalidParent(let detail):
            return "invalid_parent: \(detail)"
        }
    }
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
    public let backupExclusionStatus: String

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

        // Exclude local SQLite directory from iCloud Backup and record exact status instead of swallowing errors.
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDir = baseDir
        do {
            try mutableDir.setResourceValues(resourceValues)
            self.backupExclusionStatus = "excluded"
        } catch {
            self.backupExclusionStatus = "warn: \(error.localizedDescription)"
        }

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
        migrator.registerMigration("v2_local_captures") { db in
            try db.execute(sql: "CREATE TABLE captures(fingerprint TEXT PRIMARY KEY, draft BLOB)")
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
    func appendLocalEvent(
        kind: String,
        entityId: String,
        parents: [String] = [],
        occurredAt: String = SyncDateCodec.nowUTCISO8601(),
        timezone: String = TimeZone.current.identifier,
        payload: [String: JSONValue],
        explicitEventId: String? = nil,
        capture: CaptureDraft? = nil
    ) throws -> SyncEvent {
        let parentsJSON = try Self.encodeJSON(parents)
        let payloadJSON = try Self.encodeJSON(payload)
        let eventId = explicitEventId ?? "evt-\(UUID().uuidString.lowercased())"

        return try dbPool.write { db in
            if let existing = try Self.fetchEvent(db, eventId: eventId) {
                let matchesAll = existing.originId == originId
                    && existing.entityId == entityId
                    && existing.parents == parents
                    && existing.kind == kind
                    && existing.occurredAt == occurredAt
                    && existing.timezone == timezone
                    && existing.payload == payload
                if matchesAll {
                    return existing
                }
                throw ProbeStoreError.eventTampered(eventId)
            }

            let heads = try Self.heads(db, entity: entityId)
            guard heads.map(\.eventId).sorted() == parents.sorted() else { throw JournalError.stale }
            if let capture {
                if capture.needsReview {
                    try db.execute(sql: """
                        UPDATE captures SET draft = NULL WHERE fingerprint = ?1 AND draft IS NOT NULL
                        AND NOT EXISTS (SELECT 1 FROM events WHERE json_extract(payload, '$.fingerprint') = ?1)
                        """, arguments: [capture.id])
                    guard db.changesCount == 1 else { throw JournalError.duplicate }
                } else {
                    guard try !Self.containsCapture(db, capture.id) else { throw JournalError.duplicate }
                    try db.execute(sql: "INSERT INTO captures(fingerprint) VALUES (?)", arguments: [capture.id])
                }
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
            try Self.validateGraphIntegrity(db, addedIds: [eventId])
            try db.execute(
                sql: """
                    INSERT INTO sync_cursors(origin_id, received_seq) VALUES (?, ?)
                    ON CONFLICT(origin_id) DO UPDATE SET received_seq = excluded.received_seq
                """,
                arguments: [originId, nextSeq]
            )

            let inserted = SyncEvent(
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
            try inserted.validateWire()
            return inserted
        }
    }

    /// Ingests remote events in a single transaction, enforcing idempotency, conflict/DAG checks,
    /// and strictly contiguous per-origin watermark advancement.
    @discardableResult
    public func ingestRemoteEvents(_ incoming: [SyncEvent]) throws -> Int {
        guard !incoming.isEmpty else { return 0 }
        let sorted = incoming.sorted {
            if $0.originId != $1.originId { return $0.originId < $1.originId }
            return $0.originSeq < $1.originSeq
        }

        return try dbPool.write { db in
            var addedIds: [String] = []
            var touchedOrigins = Set<String>()

            for event in sorted {
                try event.validateWire()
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
                addedIds.append(event.eventId)
                touchedOrigins.insert(event.originId)
            }

            if !addedIds.isEmpty {
                try Self.validateGraphIntegrity(db, addedIds: addedIds)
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
            return addedIds.count
        }
    }

    private static func validateGraphIntegrity(_ db: Database, addedIds: [String]) throws {
        // 1. Cross-entity parent reference check (matches hub/src/store.mjs).
        let wrongEntity = try Int.fetchOne(db, sql: """
            SELECT 1 FROM events child, json_each(child.parents) ref
            JOIN events parent ON parent.event_id = ref.value
            WHERE child.parents <> '[]' AND child.entity_id <> parent.entity_id
            LIMIT 1
        """)
        if wrongEntity != nil {
            throw ProbeStoreError.invalidParent("cross-entity parent reference")
        }

        // 2. Cycle check via recursive CTE.
        let addedJSON = try encodeJSON(addedIds)
        let hasCycle = try Int.fetchOne(db, sql: """
            WITH RECURSIVE ancestors(root, id) AS (
                SELECT e.event_id, p.value FROM events e, json_each(e.parents) p
                WHERE e.event_id IN (SELECT value FROM json_each(?))
                UNION
                SELECT a.root, p.value FROM ancestors a
                JOIN events e ON e.event_id = a.id, json_each(e.parents) p
            )
            SELECT 1 FROM ancestors WHERE root = id LIMIT 1
        """, arguments: [addedJSON])
        if hasCycle != nil {
            throw ProbeStoreError.invalidParent("parent cycle detected")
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

    /// Per `sync-v1.md`: client requests may ONLY upload events created by `self.originId`.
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

    #if LIFEOS_FULL_TARGET && canImport(WidgetKit)
    // Keep processed files until the atomic snapshot acknowledges their IDs.
    private func consumeInbox() -> [(URL, PendingCommand)] {
        let items = SnapshotStore.drainCommands()
        var consumed: [(URL, PendingCommand)] = []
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
                    timezone: cmd.timezone ?? TimeZone.current.identifier,
                    payload: payloadObj,
                    explicitEventId: "cmd-\(cmd.commandId)"
                )
                consumed.append((url, cmd))
            } catch {
                // Keep unreadable/conflicting file for inspection rather than silently losing data.
            }
        }
        return consumed
    }
    #endif

    // Only visible children can retire a visible parent. Keep this query identical
    // for UI, conflict checks, shortcuts, HealthKit and the widget projection.
    static let headsSQL = """
        WITH visible AS (
            SELECT e.* FROM events e
            JOIN sync_cursors c ON c.origin_id = e.origin_id AND e.origin_seq <= c.received_seq
            WHERE (?1 IS NULL OR e.entity_id = ?1)
        ), retired AS (
            SELECT DISTINCT p.value AS id FROM visible v, json_each(v.parents) p
        )
        SELECT * FROM visible WHERE event_id NOT IN (SELECT id FROM retired)
        ORDER BY CASE WHEN length(occurred_at) = 20
                  THEN substr(occurred_at, 1, 19) || '.000Z' ELSE occurred_at END DESC, event_id DESC
    """

    private static func heads(_ db: Database, entity: String? = nil) throws -> [SyncEvent] {
        try Row.fetchAll(db, sql: headsSQL, arguments: [entity]).map(decodeRow)
    }

    public func latestHeadEventId(forEntity entityId: String) throws -> String? {
        try dbPool.read { db in
            let heads = try Self.heads(db, entity: entityId)
            guard heads.count <= 1 else { throw JournalError.stale }
            return heads.first?.eventId
        }
    }

    func journal() throws -> Journal {
        try dbPool.read { db in
            let data = try Data.fetchAll(db, sql: "SELECT draft FROM captures WHERE draft IS NOT NULL ORDER BY rowid DESC")
            let drafts = try data.map { try JSONDecoder().decode(CaptureDraft.self, from: $0) }
            return Journal(heads: try Self.heads(db), drafts: drafts)
        }
    }

    func history(entity: String? = nil) throws -> [SyncEvent] {
        try dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.* FROM events e JOIN sync_cursors c
                ON e.origin_id = c.origin_id AND e.origin_seq <= c.received_seq
                WHERE (?1 IS NULL OR e.entity_id = ?1)
                ORDER BY e.rowid DESC
                """, arguments: [entity]).map(Self.decodeRow)
        }
    }

    func isCaptured(_ id: String) throws -> Bool {
        try dbPool.read { db in try Self.containsCapture(db, id) }
    }

    private static func containsCapture(_ db: Database, _ id: String) throws -> Bool {
        try Int.fetchOne(db, sql: """
            SELECT 1 FROM captures WHERE fingerprint = ?1
            UNION ALL SELECT 1 FROM events WHERE json_extract(payload, '$.fingerprint') = ?1 LIMIT 1
            """, arguments: [id]) != nil
    }

    func stage(_ draft: CaptureDraft) throws {
        let data = try JSONEncoder().encode(draft)
        try dbPool.write { db in
            guard try !Self.containsCapture(db, draft.id) else { throw JournalError.duplicate }
            try db.execute(sql: "INSERT INTO captures(fingerprint, draft) VALUES (?, ?)", arguments: [draft.id, data])
        }
    }

    func discard(_ draft: CaptureDraft) throws {
        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM captures WHERE fingerprint = ? AND draft IS NOT NULL", arguments: [draft.id])
        }
    }

    func record(_ fact: Fact, day: String, fields: [String: JSONValue],
                replacing event: SyncEvent? = nil, capture: CaptureDraft? = nil,
                daily: Bool = false, time: Date = Date()) throws {
        guard Day.date(day) != nil else { throw JournalError.invalid }
        var payload = fields
        payload["business_date"] = .string(day)
        let name = fact.rawValue
        let entity = event?.entityId ?? (daily ? "\(name)-\(day)" : "\(name)-\(UUID().uuidString.lowercased())")
        var parent = event?.eventId
        if daily && event == nil {
            parent = try latestHeadEventId(forEntity: entity)
            if let parent, let previous = try dbPool.read({ db in try Self.fetchEvent(db, eventId: parent) }) {
                if previous.payload == payload && previous.fact == fact { return }
                if fields["source"]?.stringValue == "healthkit",
                   (previous.fact == .void || previous.payload["source"]?.stringValue == "manual") {
                    throw JournalError.protectedEntry
                }
            }
        }
        try appendLocalEvent(kind: name, entityId: entity, parents: parent.map { [$0] } ?? [],
                             occurredAt: SyncDateCodec.formatUTCISO8601(time),
                             payload: payload, capture: capture)
    }

    func resolve(_ selection: SyncEvent, among heads: [SyncEvent]) throws {
        guard heads.contains(selection), heads.count > 1 else { throw JournalError.stale }
        var payload = selection.payload
        payload["resolved_kind"] = .string(selection.effectiveKind)
        payload["business_date"] = .string(selection.businessDate)
        try appendLocalEvent(kind: "resolve", entityId: selection.entityId,
                             parents: heads.map(\.eventId).sorted(), payload: payload)
    }

    public func integrityCheck() throws -> String {
        try dbPool.read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check;") ?? "unknown"
        }
    }

    #if LIFEOS_FULL_TARGET && canImport(WidgetKit)
    private let snapshotLock = NSLock()

    @discardableResult
    func publishWidgetSnapshot() throws -> Journal {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        let consumed = consumeInbox()
        let now = Date()
        let day = Day.key(now)
        let book = try journal()
        let hidden = UserDefaults.standard.bool(forKey: "privateMode")
        let snapshot = WidgetSnapshot(
            updatedAtMs: Int64(now.timeIntervalSince1970 * 1000),
            businessDate: day, hidden: hidden,
            appliedCommands: consumed.map { $0.1.commandId },
            todaySmokeCount: hidden ? nil : book.value(.smoke, day: day),
            todaySpendCents: hidden ? nil : book.value(.expense, day: day),
            sleepMinutes: hidden ? nil : book.value(.sleep, day: day)
        )
        _ = try SnapshotStore.writeSnapshot(snapshot)
        for (url, _) in consumed { try? FileManager.default.removeItem(at: url) }
        WidgetCenter.shared.reloadAllTimelines()
        return book
    }
    #endif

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
        let parents = try JSONDecoder().decode([String].self, from: Data(parentsStr.utf8))
        let payload = try JSONDecoder().decode([String: JSONValue].self, from: Data(payloadStr.utf8))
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
