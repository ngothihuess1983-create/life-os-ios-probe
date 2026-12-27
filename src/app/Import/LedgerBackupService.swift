import Foundation
import CryptoKit

enum LedgerBackupError: LocalizedError, Sendable {
    case corruptedJSON(String)
    case unsupportedFormat(String)
    case checksumMismatch
    case validationFailed([String])

    var errorDescription: String? {
        switch self {
        case .corruptedJSON(let detail):
            return "备份文件 JSON 解析失败，原账本未被修改：\(detail)"
        case .unsupportedFormat(let detail):
            return "不支持的备份格式或版本，原账本未被修改：\(detail)"
        case .checksumMismatch:
            return "备份文件 SHA-256 校验和不匹配，文件可能已损坏或被篡改，原账本未被修改。"
        case .validationFailed(let issues):
            let summary = issues.prefix(3).joined(separator: "；")
            return "备份校验未通过，原账本保持原样：\(summary)"
        }
    }
}

struct LedgerBackupPayload: Codable, Equatable, Sendable {
    let accounts: [LedgerAccount]
    let entries: [LedgerEntry]
    let rules: [RecurringRule]
    let rates: [FXRate]
}

struct LedgerBackupEnvelope: Codable, Equatable, Sendable {
    let format: String
    let schemaVersion: Int
    let exportedAt: String
    let originId: String?
    let customPhotosExcluded: Bool
    let note: String
    let checksumSHA256: String
    let payload: LedgerBackupPayload
}

struct BackupInspectionReport: Equatable, Sendable {
    let isValid: Bool
    let schemaVersion: Int?
    let exportedAt: String?
    let checksumVerified: Bool
    let customPhotosExcluded: Bool
    let accountCount: Int
    let entryCount: Int
    let activeEntryCount: Int
    let voidedEntryCount: Int
    let ruleCount: Int
    let rateCount: Int
    let newAccountCount: Int
    let newEntryCount: Int
    let newRuleCount: Int
    let newRateCount: Int
    let updatedCount: Int
    let warnings: [String]
    let errors: [String]
}

struct BackupRestoreResult: Equatable, Sendable {
    let report: BackupInspectionReport
    let appliedAccounts: Int
    let appliedEntries: Int
    let appliedRules: Int
    let appliedRates: Int
    let skippedUnchanged: Int
}

// A multi-event restore may never fall back to independent save calls.
protocol LedgerRestoreRepository: LedgerRepository {
    func applyRestore(_ changes: [LedgerChange], expected: LedgerSnapshot) throws
}

enum LedgerBackupService {
    static let formatIdentifier = "lifeos.ledger.backup"
    static let currentSchemaVersion = 3
    static let localOnlyExclusionNote = "本地全量账本备份（不含账户自定义本地头像照片，永不经过 iCloud 同步）"

    private static func canonicalPayloadBytes(_ payload: LedgerBackupPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    private static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func exportJSONData(
        from snapshot: LedgerSnapshot,
        originId: String? = nil
    ) throws -> Data {
        // Strip customPhotoPath so local filesystem paths and local-only photos never enter backup JSON.
        let sanitizedAccounts = snapshot.accounts
            .map { account -> LedgerAccount in
                var copy = account
                copy.customPhotoPath = nil
                return copy
            }
            .sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }

        let sortedEntries = snapshot.entries.sorted { ($0.businessDate, $0.id) < ($1.businessDate, $1.id) }
        let sortedRules = snapshot.rules.sorted { ($0.nextDueDate, $0.id) < ($1.nextDueDate, $1.id) }
        let sortedRates = snapshot.rates.sorted { $0.id < $1.id }

        let payload = LedgerBackupPayload(
            accounts: sanitizedAccounts,
            entries: sortedEntries,
            rules: sortedRules,
            rates: sortedRates
        )
        let checksum = sha256Hex(of: try canonicalPayloadBytes(payload))

        let envelope = LedgerBackupEnvelope(
            format: formatIdentifier,
            schemaVersion: currentSchemaVersion,
            exportedAt: SyncDateCodec.nowUTCISO8601(),
            originId: originId,
            customPhotosExcluded: true,
            note: localOnlyExclusionNote,
            checksumSHA256: checksum,
            payload: payload
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(envelope)
    }

    static func exportJSONData(
        from repository: LedgerRepository,
        originId: String? = nil
    ) throws -> Data {
        let snapshot = try repository.ledgerSnapshot()
        return try exportJSONData(from: snapshot, originId: originId)
    }

    static func localBackupsDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        var dir = appSupport
            .appendingPathComponent("LifeOS", isDirectory: true)
            .appendingPathComponent("LocalBackups", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir
    }

    // Exports a local-only JSON backup file excluded from iCloud Backup.
    static func writeLocalBackupFile(
        from repository: LedgerRepository,
        originId: String? = nil
    ) throws -> URL {
        let data = try exportJSONData(from: repository, originId: originId)
        let dir = try localBackupsDirectory()
        let cal = Day.calendar()
        let now = Date()
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        let stamp = String(
            format: "%04ld%02ld%02ld-%02ld%02ld%02ld",
            comps.year ?? 0, comps.month ?? 0, comps.day ?? 0,
            comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0
        )
        var fileURL = dir.appendingPathComponent("lifeos-ledger-\(stamp)-\(UUID().uuidString).json", isDirectory: false)
        try data.write(to: fileURL, options: [.atomic])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try fileURL.setResourceValues(values)
        return fileURL
    }

    static func listLocalBackups() -> [URL] {
        guard let dir = try? localBackupsDirectory(),
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func inspect(
        data: Data,
        against currentSnapshot: LedgerSnapshot
    ) -> BackupInspectionReport {
        let envelope: LedgerBackupEnvelope
        do {
            envelope = try JSONDecoder().decode(LedgerBackupEnvelope.self, from: data)
        } catch {
            return BackupInspectionReport(
                isValid: false,
                schemaVersion: nil,
                exportedAt: nil,
                checksumVerified: false,
                customPhotosExcluded: true,
                accountCount: 0,
                entryCount: 0,
                activeEntryCount: 0,
                voidedEntryCount: 0,
                ruleCount: 0,
                rateCount: 0,
                newAccountCount: 0,
                newEntryCount: 0,
                newRuleCount: 0,
                newRateCount: 0,
                updatedCount: 0,
                warnings: [],
                errors: ["JSON 解析失败：\(error.localizedDescription)"]
            )
        }

        var errors: [String] = []
        var warnings: [String] = []

        if envelope.format != formatIdentifier {
            errors.append("文件格式标识不匹配（预期 \(formatIdentifier)）")
        }
        if envelope.schemaVersion != currentSchemaVersion {
            errors.append("不支持的备份架构版本 v\(envelope.schemaVersion)（当前支持 v\(currentSchemaVersion)）")
        }

        let checksumVerified: Bool
        do {
            let actualHash = sha256Hex(of: try canonicalPayloadBytes(envelope.payload))
            checksumVerified = actualHash == envelope.checksumSHA256.lowercased()
            if !checksumVerified {
                errors.append("SHA-256 校验和不匹配，文件可能已损坏或被修改")
            }
        } catch {
            checksumVerified = false
            errors.append("无法重算校验和：\(error.localizedDescription)")
        }

        if !envelope.customPhotosExcluded || SyncDateCodec.parseUTCISO8601(envelope.exportedAt) == nil {
            errors.append("备份元数据无效")
        }
        let payload = envelope.payload
        let activeEntries = payload.entries.filter { !$0.voided }
        let voidedEntries = payload.entries.filter(\.voided)

        if payload.accounts.contains(where: { $0.customPhotoPath != nil }) {
            errors.append("备份包含本地照片路径，已拒绝恢复。")
        }

        // Verify uniqueness and Wire/Engine invariants on the standalone backup payload.
        let accountIds = payload.accounts.map(\.id)
        if Set(accountIds).count != accountIds.count {
            errors.append("备份中存在重复的账户 ID")
        }
        let changes = payload.accounts.map(LedgerChange.account) + payload.entries.map(LedgerChange.entry)
            + payload.rules.map(LedgerChange.recurring) + payload.rates.map(LedgerChange.rate)
        do {
            for change in changes { try change.validateEnvelope() }
        } catch {
            errors.append("备份含无效标识符或超出同步范围的整数")
        }
        for acc in payload.accounts {
            if !SyncEvent.validID(acc.id) || acc.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("账户数据无效（ID: \(acc.id)）")
            }
        }

        let entryIds = payload.entries.map(\.id)
        if Set(entryIds).count != entryIds.count {
            errors.append("备份中存在重复的账单 ID")
        }
        let ruleIds = payload.rules.map(\.id)
        if Set(ruleIds).count != ruleIds.count {
            errors.append("备份中存在重复的周期规则 ID")
        }
        let rateIds = payload.rates.map(\.id)
        if Set(rateIds).count != rateIds.count {
            errors.append("备份中存在重复的汇率币种")
        }

        for fx in payload.rates {
            if fx.rateToCnyMicros <= 0
                || (fx.currency == .CNY && fx.rateToCnyMicros != LedgerEngine.scale)
                || fx.source.isEmpty
                || SyncDateCodec.parseUTCISO8601(fx.updatedAt) == nil {
                errors.append("汇率记录无效（\(fx.currency.rawValue)）")
            }
        }

        let candidateBook = LedgerSnapshot(
            accounts: payload.accounts,
            entries: payload.entries,
            rules: payload.rules,
            rates: payload.rates
        )
        var occurrences = Set<String>()
        let ruleSet = Set(ruleIds)
        for entry in payload.entries {
            if let id = entry.recurringRuleId {
                if !ruleSet.contains(id) || (entry.type != .expense && entry.type != .income)
                    || (!entry.voided && !occurrences.insert(id + ":" + entry.businessDate).inserted) {
                    errors.append("周期账单引用或日期重复（\(entry.id)）")
                }
            }
            if !SyncEvent.validID(entry.id) {
                errors.append("账单 ID 不合法（\(entry.id)）")
                continue
            }
            do {
                try LedgerEngine.validate(entry, accounts: payload.accounts)
            } catch {
                errors.append("账单校验失败（\(entry.id)）")
            }
        }
        for rule in payload.rules {
            if !SyncEvent.validID(rule.id) {
                errors.append("周期规则 ID 不合法（\(rule.id)）")
                continue
            }
            if !payload.accounts.contains(where: { $0.id == rule.accountId && $0.currency == rule.currency }) {
                errors.append("周期规则引用了不存在或币种不匹配的账户（\(rule.title)）")
                continue
            }
            do {
                try LedgerEngine.validate(rule)
            } catch {
                errors.append("周期规则校验失败（\(rule.title)）")
            }
        }

        if errors.isEmpty {
            do {
                _ = try LedgerEngine.balances(candidateBook)
                _ = try LedgerEngine.totals(candidateBook.entries)
            } catch {
                errors.append("账本余额或汇总校验失败：\(error.localizedDescription)")
            }
        }

        // Compute merge diff and verify compatibility against current live snapshot.
        let currentAccountsById = Dictionary(currentSnapshot.accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentEntriesById = Dictionary(currentSnapshot.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentRulesById = Dictionary(currentSnapshot.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentRatesById = Dictionary(currentSnapshot.rates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var newAccounts = 0
        var newEntries = 0
        var newRules = 0
        var newRates = 0
        var updatedCount = 0

        for acc in payload.accounts {
            if let existing = currentAccountsById[acc.id] {
                if existing.currency != acc.currency {
                    errors.append("账户「\(acc.name)」币种与当前本地账本冲突（\(existing.currency.rawValue) vs \(acc.currency.rawValue)）")
                } else {
                    var normalizedExisting = existing
                    normalizedExisting.customPhotoPath = nil
                    var normalizedIncoming = acc
                    normalizedIncoming.customPhotoPath = nil
                    if normalizedExisting != normalizedIncoming {
                        updatedCount += 1
                    }
                }
            } else {
                newAccounts += 1
            }
        }

        for fx in payload.rates {
            if let existing = currentRatesById[fx.id] {
                if existing != fx { updatedCount += 1 }
            } else {
                newRates += 1
            }
        }

        for rule in payload.rules {
            if let existing = currentRulesById[rule.id] {
                if existing != rule { updatedCount += 1 }
            } else {
                newRules += 1
            }
        }

        for entry in payload.entries {
            if let existing = currentEntriesById[entry.id] {
                if existing.voided && !entry.voided {
                    warnings.append("账单 \(entry.id) 在本地已作废，恢复时保持作废状态以遵守事件不可逆原则。")
                } else if !existing.voided && existing != entry {
                    updatedCount += 1
                }
            } else {
                newEntries += 1
            }
        }

        return BackupInspectionReport(
            isValid: errors.isEmpty && checksumVerified,
            schemaVersion: envelope.schemaVersion,
            exportedAt: envelope.exportedAt,
            checksumVerified: checksumVerified,
            customPhotosExcluded: envelope.customPhotosExcluded,
            accountCount: payload.accounts.count,
            entryCount: payload.entries.count,
            activeEntryCount: activeEntries.count,
            voidedEntryCount: voidedEntries.count,
            ruleCount: payload.rules.count,
            rateCount: payload.rates.count,
            newAccountCount: newAccounts,
            newEntryCount: newEntries,
            newRuleCount: newRules,
            newRateCount: newRates,
            updatedCount: updatedCount,
            warnings: warnings,
            errors: errors
        )
    }

    // Safely validates and simulates the entire restore BEFORE touching SQLite;
    // any corruption or invariant violation leaves the original database 100% untouched.
    static func restore(
        data: Data,
        into repository: LedgerRepository,
        expectedSnapshot: LedgerSnapshot? = nil
    ) throws -> BackupRestoreResult {
        let liveSnapshot = try repository.ledgerSnapshot()
        if let expectedSnapshot, expectedSnapshot != liveSnapshot { throw JournalError.stale }
        let report = inspect(data: data, against: liveSnapshot)
        guard report.schemaVersion != nil else { throw LedgerBackupError.corruptedJSON("JSON") }
        guard report.checksumVerified else {
            throw LedgerBackupError.checksumMismatch
        }
        guard report.isValid else {
            throw LedgerBackupError.validationFailed(report.errors)
        }

        let envelope: LedgerBackupEnvelope
        do {
            envelope = try JSONDecoder().decode(LedgerBackupEnvelope.self, from: data)
        } catch {
            throw LedgerBackupError.corruptedJSON(error.localizedDescription)
        }

        let payload = envelope.payload

        // Phase 1: Build and validate the entire mutation plan on an in-memory simulation first.
        var simBook = liveSnapshot
        var plannedSteps: [LedgerChange] = []
        var skippedUnchanged = 0
        var appliedAccounts = 0
        var appliedRates = 0
        var appliedRules = 0
        var appliedEntries = Set<String>()

        func plan(_ change: LedgerChange) throws {
            try change.validate(in: simBook, restoringHistory: true)
            plannedSteps.append(change)
            switch change {
            case .rate(let fx):
                appliedRates += 1
                simBook.rates.removeAll { $0.id == fx.id }
                simBook.rates.append(fx)
            case .account(let acc):
                appliedAccounts += 1
                simBook.accounts.removeAll { $0.id == acc.id }
                simBook.accounts.append(acc)
            case .recurring(let rule):
                appliedRules += 1
                simBook.rules.removeAll { $0.id == rule.id }
                simBook.rules.append(rule)
            case .entry(let entry):
                appliedEntries.insert(entry.id)
                simBook.entries.removeAll { $0.id == entry.id }
                simBook.entries.append(entry)
            }
        }

        for fx in payload.rates {
            if simBook.rates.contains(fx) { skippedUnchanged += 1; continue }
            try plan(.rate(fx))
        }
        for var account in payload.accounts {
            let existing = simBook.accounts.first { $0.id == account.id }
            account.customPhotoPath = existing?.customPhotoPath
            if existing == account { skippedUnchanged += 1; continue }
            try plan(.account(account))
        }
        for rule in payload.rules {
            if simBook.rules.contains(rule) { skippedUnchanged += 1; continue }
            try plan(.recurring(rule))
        }

        // Replay tombstones first so a replacement may reuse a voided occurrence.
        for entry in payload.entries.filter({ $0.voided }) + payload.entries.filter({ !$0.voided }) {
            let existing = simBook.entries.first { $0.id == entry.id }
            if existing == entry || existing?.voided == true {
                skippedUnchanged += 1
                continue
            }
            var active = entry
            active.voided = false
            if existing != active { try plan(.entry(active)) }
            if entry.voided { try plan(.entry(entry)) }
        }

        guard let atomic = repository as? any LedgerRestoreRepository else {
            throw LedgerBackupError.validationFailed(["当前存储不支持事务恢复"])
        }
        try atomic.applyRestore(plannedSteps, expected: liveSnapshot)

        return BackupRestoreResult(
            report: report,
            appliedAccounts: appliedAccounts,
            appliedEntries: appliedEntries.count,
            appliedRules: appliedRules,
            appliedRates: appliedRates,
            skippedUnchanged: skippedUnchanged
        )
    }
}
