import Foundation

extension JSONValue {
    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }
}

extension SyncEvent {
    var isVoidBranch: Bool {
        kind == "record.void" || payload["resolved_kind"]?.stringValue == "record.void"
            || payload["voided"]?.boolValue == true
    }

    func validateResolution(among heads: [SyncEvent]) throws {
        guard heads.count > 1, heads.contains(self) else { throw JournalError.stale }
        if !isVoidBranch && heads.contains(where: { $0.isVoidBranch }) {
            throw JournalError.invalid
        }
    }
}

extension LedgerChange {
    // Only live entries need a history lookup. A valid void row remains useful for backup.
    func validateProjection(hasVisibleVoid: () throws -> Bool) throws {
        if case .entry(let entry) = self, !entry.voided, try hasVisibleVoid() {
            throw LedgerError.invalid
        }
    }

    var kind: String {
        switch self {
        case .account: "ledger.account"
        case .entry(let e): e.voided ? "record.void" : "ledger.entry"
        case .recurring: "ledger.recurring"
        case .rate: "ledger.fx"
        }
    }

    func payload() throws -> [String: JSONValue] {
        func fields<T: Encodable>(_ value: T) throws -> [String: JSONValue] {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            return try JSONDecoder().decode([String: JSONValue].self, from: encoder.encode(value))
        }
        switch self {
        case .account(var a):
            a.customPhotoPath = nil
            return try fields(a)
        case .entry(let e):
            var data = try fields(e)
            if e.voided { data["voided_kind"] = .string("ledger.entry") }
            return data
        case .recurring(let r):
            var data = try fields(r)
            switch r.cadence {
            case .everyNDays(let n):
                data["cadence"] = .string("everyNDays")
                data["interval_days"] = .int(Int64(n))
            case .weekly: data["cadence"] = .string("weekly")
            case .monthly: data["cadence"] = .string("monthly")
            case .yearly: data["cadence"] = .string("yearly")
            }
            return data
        case .rate(let f): return try fields(f)
        }
    }

    static func decode(kind: String, payload: [String: JSONValue]) throws -> LedgerChange {
        var data = payload
        func read<T: Decodable>(_ type: T.Type) throws -> T {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(type, from: JSONEncoder().encode(data))
        }
        switch kind {
        case "ledger.account":
            data.removeValue(forKey: "custom_photo_path")
            var account = try read(LedgerAccount.self)
            account.customPhotoPath = nil
            guard !account.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LedgerError.invalid }
            return .account(account)
        case "ledger.entry", "record.void":
            let entry = try read(LedgerEntry.self)
            guard entry.voided == (kind == "record.void") else { throw LedgerError.invalid }
            try LedgerEngine.validateUnlinked(entry)
            return .entry(entry)
        case "ledger.recurring":
            guard let cadence = data["cadence"]?.stringValue else { throw LedgerError.invalid }
            let args: [String: JSONValue] = cadence == "everyNDays" ? ["_0": data["interval_days"] ?? .null] : [:]
            data["cadence"] = .object([cadence: .object(args)])
            let rule = try read(RecurringRule.self)
            try LedgerEngine.validate(rule)
            return .recurring(rule)
        case "ledger.fx":
            let fx = try read(FXRate.self)
            guard fx.rateToCnyMicros > 0, fx.currency != .CNY || fx.rateToCnyMicros == LedgerEngine.scale,
                  !fx.source.isEmpty, SyncDateCodec.parseUTCISO8601(fx.updatedAt) != nil else { throw LedgerError.invalid }
            return .rate(fx)
        default: throw LedgerError.invalid
        }
    }

    func validateEnvelope() throws {
        guard SyncEvent.validID(entityId),
              try JSONValue.object(payload()).validNumberAndDepth(1) else { throw LedgerError.invalid }
    }

    func validate(in book: LedgerSnapshot, restoringHistory: Bool = false) throws {
        try validateEnvelope()
        var updated = book
        switch self {
        case .account(let a):
            guard SyncEvent.validID(a.id), !a.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !book.accounts.contains(where: { $0.id == a.id && $0.currency != a.currency })
            else { throw LedgerError.invalid }
            updated.accounts.removeAll { $0.id == a.id }
            updated.accounts.append(a)
        case .entry(let e):
            guard SyncEvent.validID(e.id) else { throw LedgerError.invalid }
            try LedgerEngine.validate(e, accounts: book.accounts)
            let old = book.entries.first(where: { $0.id == e.id })
            if old == nil && !restoringHistory {
                guard !book.accounts.contains(where: { $0.archived && ($0.id == e.accountId || $0.id == e.targetAccountId) })
                else { throw LedgerError.invalid }
            }
            if let old {
                guard !old.voided else { throw LedgerError.invalid }
                if e.voided {
                    var expected = old
                    expected.voided = true
                    guard expected == e else { throw LedgerError.invalid }
                }
            } else if e.voided { throw LedgerError.invalid }
            updated.entries.removeAll { $0.id == e.id }
            if !e.voided, let id = e.recurringRuleId {
                // The rule must match only when an occurrence is first linked. A posted occurrence is
                // history: moving the rule to another account later must not lock its edits.
                let posted = old?.recurringRuleId == id && old?.type == e.type
                guard posted || book.rules.contains(where: {
                    $0.id == id && $0.accountId == e.accountId && $0.direction.rawValue == e.type.rawValue
                }) || (restoringHistory && (e.type == .expense || e.type == .income)
                       && book.rules.contains(where: { $0.id == id })), !updated.entries.contains(where: {
                    !$0.voided && $0.recurringRuleId == id && $0.businessDate == e.businessDate
                }) else { throw LedgerError.invalid }
            }
            updated.entries.append(e)
        case .recurring(let r):
            guard SyncEvent.validID(r.id),
                  book.accounts.contains(where: { $0.id == r.accountId && $0.currency == r.currency })
            else { throw LedgerError.invalid }
            try LedgerEngine.validate(r)
        case .rate(let f):
            guard f.rateToCnyMicros > 0, f.currency != .CNY || f.rateToCnyMicros == LedgerEngine.scale,
                  !f.source.isEmpty, SyncDateCodec.parseUTCISO8601(f.updatedAt) != nil else { throw LedgerError.invalid }
        }
        _ = try LedgerEngine.balances(updated)
        _ = try LedgerEngine.totals(updated.entries)
    }
}
