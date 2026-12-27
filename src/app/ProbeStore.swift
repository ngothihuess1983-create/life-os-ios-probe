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
        migrator.registerMigration("v3_ledger_core") { db in
            // Generated columns keep the queryable projection and its immutable payload together.
            try db.execute(sql: """
                CREATE TABLE accounts (
                    id TEXT PRIMARY KEY NOT NULL,
                    event_id TEXT UNIQUE NOT NULL REFERENCES events(event_id),
                    body TEXT NOT NULL CHECK(json_valid(body)),
                    custom_photo_path TEXT,
                    name TEXT GENERATED ALWAYS AS (json_extract(body,'$.name')) NOT NULL,
                    kind TEXT GENERATED ALWAYS AS (json_extract(body,'$.kind')) NOT NULL,
                    currency TEXT GENERATED ALWAYS AS (json_extract(body,'$.currency')) NOT NULL,
                    initial_cents INTEGER GENERATED ALWAYS AS (json_extract(body,'$.initial_cents')) NOT NULL CHECK(initial_cents IS NULL OR typeof(initial_cents)='integer'),
                    icon_key TEXT GENERATED ALWAYS AS (json_extract(body,'$.icon_key')) NOT NULL,
                    color_hex TEXT GENERATED ALWAYS AS (json_extract(body,'$.color_hex')) NOT NULL,
                    film_peeled INTEGER GENERATED ALWAYS AS (json_extract(body,'$.film_peeled')) NOT NULL CHECK(film_peeled IS NULL OR typeof(film_peeled)='integer'),
                    archived INTEGER GENERATED ALWAYS AS (json_extract(body,'$.archived')) NOT NULL CHECK(archived IS NULL OR typeof(archived)='integer'),
                    sort_order INTEGER GENERATED ALWAYS AS (json_extract(body,'$.sort_order')) NOT NULL CHECK(sort_order IS NULL OR typeof(sort_order)='integer'),
                    CHECK(currency IN ('CNY','USD','JPY','HKD','EUR','GBP','TWD','CAD','KRW','MYR'))
                );
                CREATE TABLE ledger_entries (
                    id TEXT PRIMARY KEY NOT NULL,
                    event_id TEXT UNIQUE NOT NULL REFERENCES events(event_id),
                    body TEXT NOT NULL CHECK(json_valid(body)),
                    type TEXT GENERATED ALWAYS AS (json_extract(body,'$.type')) NOT NULL,
                    amount_cents INTEGER GENERATED ALWAYS AS (json_extract(body,'$.amount_cents')) NOT NULL CHECK(amount_cents IS NULL OR typeof(amount_cents)='integer'),
                    currency TEXT GENERATED ALWAYS AS (json_extract(body,'$.currency')) NOT NULL,
                    fx_rate_micros INTEGER GENERATED ALWAYS AS (json_extract(body,'$.fx_rate_micros')) NOT NULL CHECK(fx_rate_micros IS NULL OR typeof(fx_rate_micros)='integer'),
                    base_cents INTEGER GENERATED ALWAYS AS (json_extract(body,'$.base_cents')) NOT NULL CHECK(base_cents IS NULL OR typeof(base_cents)='integer'),
                    account_id TEXT GENERATED ALWAYS AS (json_extract(body,'$.account_id')) NOT NULL,
                    target_account_id TEXT GENERATED ALWAYS AS (json_extract(body,'$.target_account_id')),
                    target_cents INTEGER GENERATED ALWAYS AS (json_extract(body,'$.target_cents')) CHECK(target_cents IS NULL OR typeof(target_cents)='integer'),
                    target_rate_micros INTEGER GENERATED ALWAYS AS (json_extract(body,'$.target_rate_micros')) CHECK(target_rate_micros IS NULL OR typeof(target_rate_micros)='integer'),
                    category TEXT GENERATED ALWAYS AS (json_extract(body,'$.category')) NOT NULL,
                    merchant TEXT GENERATED ALWAYS AS (json_extract(body,'$.merchant')) NOT NULL,
                    brand_key TEXT GENERATED ALWAYS AS (json_extract(body,'$.brand_key')),
                    note TEXT GENERATED ALWAYS AS (json_extract(body,'$.note')) NOT NULL,
                    business_date TEXT GENERATED ALWAYS AS (json_extract(body,'$.business_date')) NOT NULL,
                    recurring_rule_id TEXT GENERATED ALWAYS AS (json_extract(body,'$.recurring_rule_id')),
                    source TEXT GENERATED ALWAYS AS (json_extract(body,'$.source')) NOT NULL,
                    voided INTEGER GENERATED ALWAYS AS (json_extract(body,'$.voided')) NOT NULL CHECK(voided IS NULL OR typeof(voided)='integer'),
                    CHECK(type IN ('income','expense','transfer','repayment') AND amount_cents>0 AND fx_rate_micros>0 AND base_cents>=0),
                    CHECK((type IN ('transfer','repayment')) = (target_account_id IS NOT NULL)),
                    CHECK(target_account_id IS NULL OR target_account_id<>account_id),
                    CHECK((target_cents IS NULL) = (target_rate_micros IS NULL)),
                    CHECK(target_cents IS NULL OR (target_account_id IS NOT NULL AND target_cents>0 AND target_rate_micros>0)),
                    CHECK(currency IN ('CNY','USD','JPY','HKD','EUR','GBP','TWD','CAD','KRW','MYR'))
                );
                CREATE TABLE recurring_rules (
                    id TEXT PRIMARY KEY NOT NULL,
                    event_id TEXT UNIQUE NOT NULL REFERENCES events(event_id),
                    body TEXT NOT NULL CHECK(json_valid(body)),
                    direction TEXT GENERATED ALWAYS AS (json_extract(body,'$.direction')) NOT NULL,
                    title TEXT GENERATED ALWAYS AS (json_extract(body,'$.title')) NOT NULL,
                    amount_cents INTEGER GENERATED ALWAYS AS (json_extract(body,'$.amount_cents')) NOT NULL CHECK(amount_cents IS NULL OR typeof(amount_cents)='integer'),
                    currency TEXT GENERATED ALWAYS AS (json_extract(body,'$.currency')) NOT NULL,
                    account_id TEXT GENERATED ALWAYS AS (json_extract(body,'$.account_id')) NOT NULL,
                    category TEXT GENERATED ALWAYS AS (json_extract(body,'$.category')) NOT NULL,
                    merchant TEXT GENERATED ALWAYS AS (json_extract(body,'$.merchant')) NOT NULL,
                    brand_key TEXT GENERATED ALWAYS AS (json_extract(body,'$.brand_key')),
                    cadence TEXT GENERATED ALWAYS AS (json_extract(body,'$.cadence')) NOT NULL,
                    interval_days INTEGER GENERATED ALWAYS AS (json_extract(body,'$.interval_days')) CHECK(interval_days IS NULL OR typeof(interval_days)='integer'),
                    next_due_date TEXT GENERATED ALWAYS AS (json_extract(body,'$.next_due_date')) NOT NULL,
                    anchor_day INTEGER GENERATED ALWAYS AS (json_extract(body,'$.anchor_day')) CHECK(anchor_day IS NULL OR typeof(anchor_day)='integer'),
                    paused INTEGER GENERATED ALWAYS AS (json_extract(body,'$.paused')) NOT NULL CHECK(paused IS NULL OR typeof(paused)='integer'),
                    paused_since TEXT GENERATED ALWAYS AS (json_extract(body,'$.paused_since')),
                    remind_days_before INTEGER GENERATED ALWAYS AS (json_extract(body,'$.remind_days_before')) NOT NULL CHECK(remind_days_before IS NULL OR typeof(remind_days_before)='integer'),
                    CHECK(direction IN ('income','expense') AND amount_cents>0),
                    CHECK(cadence IN ('weekly','monthly','yearly') OR (cadence='everyNDays' AND interval_days IS NOT NULL AND interval_days>0)),
                    CHECK(paused = (paused_since IS NOT NULL)),
                    CHECK(currency IN ('CNY','USD','JPY','HKD','EUR','GBP','TWD','CAD','KRW','MYR'))
                );
                CREATE TABLE fx_rates (
                    id TEXT PRIMARY KEY NOT NULL,
                    event_id TEXT UNIQUE NOT NULL REFERENCES events(event_id),
                    body TEXT NOT NULL CHECK(json_valid(body)),
                    currency TEXT GENERATED ALWAYS AS (json_extract(body,'$.currency')) NOT NULL,
                    rate_to_cny_micros INTEGER GENERATED ALWAYS AS (json_extract(body,'$.rate_to_cny_micros')) NOT NULL CHECK(rate_to_cny_micros IS NULL OR typeof(rate_to_cny_micros)='integer'),
                    updated_at TEXT GENERATED ALWAYS AS (json_extract(body,'$.updated_at')) NOT NULL,
                    source TEXT GENERATED ALWAYS AS (json_extract(body,'$.source')) NOT NULL,
                    CHECK(id=currency AND rate_to_cny_micros>0 AND (currency<>'CNY' OR rate_to_cny_micros=1000000)),
                    CHECK(currency IN ('CNY','USD','JPY','HKD','EUR','GBP','TWD','CAD','KRW','MYR'))
                );
                CREATE INDEX ledger_by_date ON ledger_entries(business_date DESC);
                CREATE INDEX ledger_by_account ON ledger_entries(account_id, business_date);
                CREATE INDEX ledger_occurrence ON ledger_entries(recurring_rule_id,business_date)
                    WHERE recurring_rule_id IS NOT NULL AND voided=0;
                CREATE VIEW ledger_flows AS
                    SELECT id, account_id, CASE WHEN type='income' THEN amount_cents ELSE -amount_cents END AS delta_cents
                    FROM ledger_entries WHERE voided=0
                    UNION ALL
                    SELECT id, target_account_id, coalesce(target_cents,amount_cents)
                    FROM ledger_entries WHERE voided=0 AND type IN ('transfer','repayment');
                CREATE VIEW ledger_daily AS
                    SELECT business_date, count(*) AS count,
                           sum(CASE WHEN type='income' THEN base_cents ELSE 0 END) AS income_cents,
                           sum(CASE WHEN type='expense' THEN base_cents ELSE 0 END) AS expense_cents
                    FROM ledger_entries WHERE voided=0 AND type IN ('income','expense') GROUP BY business_date;
                """)
            let entities = try String.fetchAll(db, sql: "SELECT DISTINCT entity_id FROM events WHERE kind LIKE 'ledger.%'")
            for entity in entities { try Self.refreshLedger(db, entity: entity, strict: false) }
        }
        migrator.registerMigration("v4_void_history") { db in
            // Repair active rows already projected by v3, even if this entity never syncs again.
            try db.execute(sql: """
                DELETE FROM ledger_entries
                WHERE voided=0 AND 'entry:' || id IN (\(Self.visibleVoidsSQL))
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
    func appendLocalEvent(
        kind: String,
        entityId: String,
        parents: [String] = [],
        occurredAt: String = SyncDateCodec.nowUTCISO8601(),
        timezone: String = TimeZone.current.identifier,
        payload: [String: JSONValue],
        explicitEventId: String? = nil,
        capture: CaptureDraft? = nil,
        ledgerChange: LedgerChange? = nil
    ) throws -> SyncEvent {
        try dbPool.write { db in
            try insertLocalEvent(db, kind: kind, entityId: entityId, parents: parents, occurredAt: occurredAt,
                                 timezone: timezone, payload: payload, explicitEventId: explicitEventId,
                                 capture: capture, ledgerChange: ledgerChange)
        }
    }

    private func insertLocalEvent(
        _ db: Database,
        restoringHistory: Bool = false,
        resolutionHeads: [SyncEvent]? = nil,
        kind: String,
        entityId: String,
        parents: [String] = [],
        occurredAt: String = SyncDateCodec.nowUTCISO8601(),
        timezone: String = TimeZone.current.identifier,
        payload: [String: JSONValue],
        explicitEventId: String? = nil,
        capture: CaptureDraft? = nil,
        ledgerChange: LedgerChange? = nil
    ) throws -> SyncEvent {
        let parentsJSON = try Self.encodeJSON(parents)
        let payloadJSON = try Self.encodeJSON(payload)
        let eventId = explicitEventId ?? "evt-\(UUID().uuidString.lowercased())"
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
        if kind == "resolve" {
            // Bind the validated branches to the rows in this transaction, including their payloads.
            guard let resolutionHeads, Set(resolutionHeads) == Set(heads) else { throw JournalError.invalid }
        }
        if let ledgerChange {
            try ledgerChange.validate(in: Self.snapshot(db), restoringHistory: restoringHistory)
            if case .account(let a) = ledgerChange {
                let key = "photo:" + a.id
                try db.execute(sql: "DELETE FROM meta WHERE key=?", arguments: [key])
                if let path = a.customPhotoPath {
                    try db.execute(sql: "INSERT INTO meta(key,value) VALUES (?,?)", arguments: [key, path])
                }
            }
        }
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
        guard (0..<9_007_199_254_740_991).contains(currentSeq) else { throw LedgerError.overflow }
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
        try Self.refreshLedger(db, entity: entityId)
        return inserted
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
            var changedEntities = Set<String>()
            for origin in touchedOrigins {
                var cursor = try Int64.fetchOne(
                    db,
                    sql: "SELECT received_seq FROM sync_cursors WHERE origin_id = ?",
                    arguments: [origin]
                ) ?? 0

                let previous = cursor
                let seqs = try Int64.fetchAll(
                    db,
                    sql: "SELECT origin_seq FROM events WHERE origin_id = ? AND origin_seq > ? ORDER BY origin_seq ASC",
                    arguments: [origin, cursor]
                )
                for seq in seqs {
                    guard cursor < 9_007_199_254_740_991 else { throw LedgerError.overflow }
                    if seq == cursor + 1 {
                        cursor = seq
                    } else if seq > cursor + 1 {
                        break
                    }
                }
                changedEntities.formUnion(try String.fetchAll(db, sql: """
                    SELECT DISTINCT entity_id FROM events WHERE origin_id=? AND origin_seq>? AND origin_seq<=?
                    """, arguments: [origin, previous, cursor]))
                try db.execute(
                    sql: """
                        INSERT INTO sync_cursors(origin_id, received_seq) VALUES (?, ?)
                        ON CONFLICT(origin_id) DO UPDATE SET received_seq = excluded.received_seq
                    """,
                    arguments: [origin, cursor]
                )
            }
            // Remote events are already committed on the Hub. Never let one unprojectable row roll
            // back the page, or every later sync would replay the same failure forever.
            for entity in changedEntities.sorted() { try Self.refreshLedger(db, entity: entity, strict: false) }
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
                let incoming = fields["source"]?.stringValue
                if incoming == "healthkit", previous.payload["source"]?.stringValue == "healthkit",
                   let last = SyncDateCodec.parseUTCISO8601(previous.occurredAt) {
                    guard time >= last else { throw JournalError.stale }
                    // A temporarily unavailable metric must not erase an earlier reading today.
                    if fact == .activity {
                        for (key, value) in fields where value == .null {
                            payload[key] = previous.payload[key] ?? .null
                        }
                        if previous.payload == payload { return }
                    }
                }
                if incoming == "healthkit" || incoming == "shortcut_fallback",
                   (previous.fact == .void || previous.payload["source"]?.stringValue == "manual"
                    || (incoming == "healthkit" && previous.payload["source"]?.stringValue != "healthkit")) {
                    throw JournalError.protectedEntry
                }
            }
        }
        try appendLocalEvent(kind: name, entityId: entity, parents: parent.map { [$0] } ?? [],
                             occurredAt: SyncDateCodec.formatUTCISO8601(time),
                             payload: payload, capture: capture)
    }

    func resolve(_ selection: SyncEvent, among heads: [SyncEvent]) throws {
        try selection.validateResolution(among: heads)
        var payload = selection.payload
        payload["resolved_kind"] = .string(selection.effectiveKind)
        payload["business_date"] = .string(selection.businessDate)
        try dbPool.write { db in
            _ = try insertLocalEvent(db, resolutionHeads: heads, kind: "resolve", entityId: selection.entityId,
                                     parents: heads.map(\.eventId).sorted(), payload: payload)
        }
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
        var spend: Int? = nil
        if !hidden {
            let legacy = book.value(.expense, day: day)
            // An unreadable or overflowing total is unknown. Still publish smoke and sleep.
            spend = try? LedgerEngine.daySpend(legacy: legacy, entries: ledgerSnapshot().entries, day: day)
        }
        let snapshot = WidgetSnapshot(
            updatedAtMs: Int64(now.timeIntervalSince1970 * 1000),
            businessDate: day, hidden: hidden,
            appliedCommands: consumed.map { $0.1.commandId },
            todaySmokeCount: hidden ? nil : book.value(.smoke, day: day),
            todaySpendCents: spend,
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

extension ProbeStore: LedgerRestoreRepository {
    // The read/plan happened outside GRDB. A changed book invalidates the entire plan.
    func applyRestore(_ changes: [LedgerChange], expected: LedgerSnapshot) throws {
        try dbPool.write { db in
            guard try Self.snapshot(db) == expected else { throw JournalError.stale }
            var versions = expected.versions
            for change in changes {
                let event = try insertLocalEvent(db, restoringHistory: true, kind: change.kind, entityId: change.entityId,
                    parents: versions[change.entityId].map { [$0] } ?? [], timezone: "UTC",
                    payload: change.payload(), ledgerChange: change)
                versions[change.entityId] = event.eventId
            }
        }
    }

    func saveCapture(_ entry: LedgerEntry, draft: CaptureDraft) throws {
        let change = LedgerChange.entry(entry)
        var fields = try change.payload()
        fields["fingerprint"] = .string(draft.id)
        try appendLocalEvent(kind: change.kind, entityId: change.entityId, timezone: "UTC",
                             payload: fields, capture: draft, ledgerChange: change)
    }

    @discardableResult
    func save(_ change: LedgerChange, replacing version: String? = nil) throws -> String {
        let event = try appendLocalEvent(kind: change.kind, entityId: change.entityId,
                                         parents: version.map { [$0] } ?? [], timezone: "UTC",
                                         payload: change.payload(), ledgerChange: change)
        return event.eventId
    }

    func ledgerSnapshot() throws -> LedgerSnapshot {
        try dbPool.read { db in try Self.snapshot(db) }
    }

    // A resolve can retire a void head, but never the void itself. Match JSON booleans only.
    private static let visibleVoidsSQL = """
        SELECT e.entity_id FROM events e
        JOIN sync_cursors c ON e.origin_id = c.origin_id AND e.origin_seq <= c.received_seq
        WHERE (e.kind = 'record.void' OR json_extract(e.payload, '$.resolved_kind') = 'record.void'
               OR json_type(e.payload, '$.voided') = 'true')
        """

    // Never choose a winner by timestamp. The original heads remain available to Journal.resolve.
    // Local writes stay strict and roll back. Remote/migrated history that cannot be projected keeps
    // its event and leaves the row absent, exactly like an unresolved conflict.
    private static func refreshLedger(_ db: Database, entity: String, strict: Bool = true) throws {
        guard let colon = entity.firstIndex(of: ":") else { return }
        let id = String(entity[entity.index(after: colon)...])
        let table: String
        switch entity[..<colon] {
        case "account": table = "accounts"
        case "entry": table = "ledger_entries"
        case "recurring": table = "recurring_rules"
        case "fx": table = "fx_rates"
        default: return
        }
        try db.execute(sql: "DELETE FROM \(table) WHERE id=?", arguments: [id])
        let active = try heads(db, entity: entity)
        guard active.count == 1, let event = active.first,
              event.effectiveKind.hasPrefix("ledger.") ||
              (event.effectiveKind == "record.void" && event.payload["voided_kind"]?.stringValue == "ledger.entry")
        else { return }
        do {
            let change = try LedgerChange.decode(kind: event.effectiveKind, payload: event.payload)
            guard change.entityId == entity, SyncEvent.validID(id) else { throw LedgerError.invalid }
            try change.validateProjection {
                try String.fetchOne(db, sql: visibleVoidsSQL + " AND e.entity_id = ? LIMIT 1",
                                    arguments: [entity]) != nil
            }
            let body = try encodeJSON(change.payload())
            // A CHECK failure aborts only this statement; the surrounding transaction stays usable.
            try db.execute(sql: "INSERT INTO \(table)(id,event_id,body) VALUES (?,?,?)",
                           arguments: [id, event.eventId, body])
        } catch {
            if strict { throw error }
            return
        }
        if table == "accounts" {
            try db.execute(sql: """
                UPDATE accounts SET custom_photo_path=(SELECT value FROM meta WHERE key='photo:' || accounts.id)
                WHERE id=?
                """, arguments: [id])
        }
    }

    private static func snapshot(_ db: Database) throws -> LedgerSnapshot {
        var book = LedgerSnapshot()
        let rows = try Row.fetchAll(db, sql: """
            SELECT 'ledger.account' AS kind,event_id,body,custom_photo_path FROM accounts
            UNION ALL SELECT CASE WHEN voided THEN 'record.void' ELSE 'ledger.entry' END,event_id,body,NULL FROM ledger_entries
            UNION ALL SELECT 'ledger.recurring',event_id,body,NULL FROM recurring_rules
            UNION ALL SELECT 'ledger.fx',event_id,body,NULL FROM fx_rates
            """)
        for row in rows {
            let body: String = row["body"]
            let payload = try JSONDecoder().decode([String: JSONValue].self, from: Data(body.utf8))
            let change = try LedgerChange.decode(kind: row["kind"], payload: payload)
            let version: String = row["event_id"]
            book.versions[change.entityId] = version
            switch change {
            case .account(var a):
                a.customPhotoPath = row["custom_photo_path"]
                book.accounts.append(a)
            case .entry(let e): book.entries.append(e)
            case .recurring(let r): book.rules.append(r)
            case .rate(let f): book.rates.append(f)
            }
        }
        book.accounts.sort { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
        book.entries.sort { ($0.businessDate, $0.id) > ($1.businessDate, $1.id) }
        book.rules.sort { ($0.nextDueDate, $0.id) < ($1.nextDueDate, $1.id) }
        book.rates.sort { $0.id < $1.id }
        return book
    }
}
