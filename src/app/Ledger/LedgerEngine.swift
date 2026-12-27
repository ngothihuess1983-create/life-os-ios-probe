import Foundation

enum LedgerError: Error { case invalid, overflow, missingRate }

enum LedgerEngine {
    static let scale: Int64 = 1_000_000

    // Positive minor units, half-up once at the destination. Swift 6 wide intermediate.
    static func convert(_ cents: Int64, from rate: Int64, to target: Int64 = scale) throws -> Int64 {
        guard cents >= 0, rate > 0, target > 0 else { throw LedgerError.invalid }
        let wide = Int128(cents) * Int128(rate) + Int128(target / 2)
        guard let value = Int64(exactly: wide / Int128(target)) else { throw LedgerError.overflow }
        return value
    }

    static func quote(_ code: CurrencyCode, in book: LedgerSnapshot) throws -> Int64 {
        if code == .CNY { return scale }
        guard let rate = book.rates.first(where: { $0.currency == code }), rate.rateToCnyMicros > 0
        else { throw LedgerError.missingRate }
        return rate.rateToCnyMicros
    }

    static func priced(_ entry: LedgerEntry, in book: LedgerSnapshot) throws -> LedgerEntry {
        var e = entry
        e.fxRateMicros = try quote(e.currency, in: book)
        e.baseCents = try convert(e.amountCents, from: e.fxRateMicros)
        e.targetCents = nil
        e.targetRateMicros = nil
        if let id = e.targetAccountId, let target = book.accounts.first(where: { $0.id == id }),
           target.currency != e.currency {
            let rate = try quote(target.currency, in: book)
            e.targetRateMicros = rate
            e.targetCents = try convert(e.amountCents, from: e.fxRateMicros, to: rate)
        }
        try validate(e, accounts: book.accounts)
        return e
    }

    // Strict: the entry being written must reach every account it names.
    static func validate(_ e: LedgerEntry, accounts: [LedgerAccount]) throws {
        let lookup = firstById(accounts)
        guard lookup[e.accountId] != nil, e.targetAccountId.map({ lookup[$0] != nil }) ?? true
        else { throw LedgerError.invalid }
        _ = try legs(e, accounts: lookup)
    }

    private static func firstById(_ accounts: [LedgerAccount]) -> [String: LedgerAccount] {
        var map = [String: LedgerAccount]()
        for a in accounts where map[a.id] == nil { map[a.id] = a }
        return map
    }

    // Balance legs of one entry that land on projected accounts. Account-independent invariants
    // always hold and a present account is checked in full, so a corrupt leg on an existing account
    // still fails. An absent account (later sync page, unresolved conflict) only drops its own leg.
    static func validateUnlinked(_ entry: LedgerEntry) throws {
        _ = try legs(entry, accounts: [:])
    }

    private static func legs(_ e: LedgerEntry, accounts: [String: LedgerAccount]) throws -> [(id: String, cents: Int64)] {
        guard SyncEvent.validID(e.accountId), e.targetAccountId.map(SyncEvent.validID) ?? true,
              e.recurringRuleId.map(SyncEvent.validID) ?? true,
              e.amountCents > 0, !e.source.isEmpty,
              e.currency != .CNY || e.fxRateMicros == scale,
              try convert(e.amountCents, from: e.fxRateMicros) == e.baseCents
        else { throw LedgerError.invalid }
        _ = try date(e.businessDate)
        let twoLegs = e.type == .transfer || e.type == .repayment
        guard twoLegs == (e.targetAccountId != nil), e.targetAccountId != e.accountId,
              (e.targetCents == nil) == (e.targetRateMicros == nil),
              e.targetAccountId != nil || e.targetCents == nil
        else { throw LedgerError.invalid }
        var result = [(id: String, cents: Int64)]()
        if let source = accounts[e.accountId] {
            guard source.currency == e.currency else { throw LedgerError.invalid }
            result.append((id: e.accountId, cents: e.type == .income ? e.amountCents : -e.amountCents))
        }
        guard let id = e.targetAccountId else { return result }
        if let rate = e.targetRateMicros, let cents = e.targetCents {
            guard cents > 0, try convert(e.amountCents, from: e.fxRateMicros, to: rate) == cents
            else { throw LedgerError.invalid }
        }
        if let target = accounts[id] {
            if target.currency != e.currency {
                guard let rate = e.targetRateMicros, let cents = e.targetCents,
                      target.currency != .CNY || rate == scale else { throw LedgerError.invalid }
                result.append((id: id, cents: cents))
            } else {
                guard e.targetCents == nil else { throw LedgerError.invalid }
                result.append((id: id, cents: e.amountCents))
            }
        }
        return result
    }

    static func add(_ a: Int64, _ b: Int64) throws -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        if overflow { throw LedgerError.overflow }
        return sum
    }

    // One balance per projected account. Never blanks healthy accounts because another one is
    // missing from the projection; see `orphans` for the entries that lost a leg.
    static func balances(_ book: LedgerSnapshot) throws -> [String: Int64] {
        var accounts = [String: LedgerAccount]()
        var result = [String: Int64]()
        for a in book.accounts {
            guard accounts.updateValue(a, forKey: a.id) == nil else { throw LedgerError.invalid }
            result[a.id] = a.initialCents
        }
        for e in book.entries where !e.voided {
            for leg in try legs(e, accounts: accounts) {
                result[leg.id] = try add(result[leg.id, default: 0], leg.cents)
            }
        }
        return result
    }

    // Live entries naming an account that is not projected right now, sorted by ID.
    static func orphans(_ book: LedgerSnapshot) -> [String] {
        let present = Set(book.accounts.map(\.id))
        return book.entries.filter { e in
            !e.voided && (!present.contains(e.accountId) || e.targetAccountId.map { !present.contains($0) } ?? false)
        }.map(\.id).sorted()
    }

    static func spending(_ entries: [LedgerEntry]) -> [LedgerEntry] {
        entries.filter { !$0.voided && $0.type == .expense }
    }

    // nil preserves an unlogged day. Filter by businessDate before calling for a day/month.
    static func totals(_ entries: [LedgerEntry]) throws -> LedgerTotals? {
        var result = LedgerTotals()
        for e in entries where !e.voided && (e.type == .income || e.type == .expense) {
            guard e.amountCents > 0, try convert(e.amountCents, from: e.fxRateMicros) == e.baseCents,
                  e.currency != .CNY || e.fxRateMicros == scale else { throw LedgerError.invalid }
            if e.type == .income { result.incomeCents = try add(result.incomeCents, e.baseCents) }
            else { result.expenseCents = try add(result.expenseCents, e.baseCents) }
            result.count += 1
        }
        return result.count == 0 ? nil : result
    }

    // Widget spend for one business day: legacy P0 `expense` facts plus live v3 expenses in CNY.
    // nil only when neither source recorded spending that day. Income-only days stay unknown.
    static func daySpend(legacy: Int?, entries: [LedgerEntry], day: String) throws -> Int? {
        guard let ledger = try totals(spending(entries).filter { $0.businessDate == day }) else { return legacy }
        guard let cents = Int(exactly: ledger.expenseCents) else { throw LedgerError.overflow }
        guard let legacy else { return cents }
        let (sum, overflow) = legacy.addingReportingOverflow(cents)
        if overflow { throw LedgerError.overflow }
        return sum
    }

    private static var calendar: Calendar { Day.calendar(.gmt) }

    private static func date(_ key: String) throws -> Date {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard key.utf8.count == 10, parts.count == 3, (1...9999).contains(parts[0]),
              let value = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              Day.key(value, zone: .gmt) == key else { throw LedgerError.invalid }
        return value
    }

    static func validate(_ rule: RecurringRule) throws {
        let start = try date(rule.nextDueDate)
        guard rule.amountCents > 0, !rule.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              SyncEvent.validID(rule.accountId), (0...3_652_059).contains(rule.remindDaysBefore),
              rule.paused == (rule.pausedSince != nil) else { throw LedgerError.invalid }
        if let since = rule.pausedSince { _ = try date(since) }
        if case .everyNDays(let n) = rule.cadence, !(1...3652059).contains(n) { throw LedgerError.invalid }
        if let anchor = rule.anchorDay {
            guard rule.cadence == .monthly || rule.cadence == .yearly,
                  (1...31).contains(anchor), let days = calendar.range(of: .day, in: .month, for: start),
                  min(anchor, days.count) == calendar.component(.day, from: start) else { throw LedgerError.invalid }
        }
    }

    private static func advance(_ rule: inout RecurringRule, until lower: Date) throws {
        let c = calendar
        var current = try date(rule.nextDueDate)
        while current < lower {
            let next: Date?
            switch rule.cadence {
            case .everyNDays, .weekly:
                let n: Int
                if case .everyNDays(let interval) = rule.cadence { n = interval } else { n = 7 }
                let gap = c.dateComponents([.day], from: current, to: lower).day ?? 1
                next = c.date(byAdding: .day, value: ((gap + n - 1) / n) * n, to: current)
            case .monthly, .yearly:
                let anchor = rule.anchorDay ?? c.component(.day, from: current)
                rule.anchorDay = anchor
                var parts = c.dateComponents([.year, .month], from: current)
                parts.day = 1
                // Jump directly to the target month (or anniversary year), then clamp once.
                let stride = rule.cadence == .monthly ? 1 : 12
                let gap = c.dateComponents([.month], from: current, to: lower).month ?? 0
                let jump = max(1, gap / stride) * stride
                guard let first = c.date(from: parts),
                      let month = c.date(byAdding: .month, value: jump, to: first),
                      let days = c.range(of: .day, in: .month, for: month) else { throw LedgerError.invalid }
                next = c.date(byAdding: .day, value: min(anchor, days.count) - 1, to: month)
            }
            guard let next, next > current, c.component(.year, from: next) <= 9999 else { throw LedgerError.invalid }
            current = next
        }
        rule.nextDueDate = Day.key(current, zone: .gmt)
    }

    // Pause interval is [pausedSince, resumeDay). The original cadence survives clamping.
    static func setPaused(_ paused: Bool, on day: String, rule: RecurringRule) throws -> RecurringRule {
        try validate(rule)
        let when = try date(day)
        var result = rule
        if paused == rule.paused { return result }
        if let since = rule.pausedSince {
            guard day >= since else { throw LedgerError.invalid }
            try advance(&result, until: when)
        }
        result.paused = paused
        result.pausedSince = paused ? day : nil
        return result
    }

    static func due(_ book: LedgerSnapshot, from start: String, through end: String) throws -> [LedgerDue] {
        let lower = try date(start)
        let upper = try date(end)
        guard lower <= upper else { throw LedgerError.invalid }
        let posted = Set(book.entries.compactMap { e in
            e.voided ? nil : e.recurringRuleId.map { $0 + ":" + e.businessDate }
        })
        let accounts = firstById(book.accounts)
        var list = [LedgerDue]()
        for var rule in book.rules where !rule.paused {
            try validate(rule)
            // The bill is still owed while its account is absent; projection skips that leg.
            if let account = accounts[rule.accountId], account.currency != rule.currency {
                throw LedgerError.invalid
            }
            try advance(&rule, until: lower)
            while rule.nextDueDate <= end {
                let item = LedgerDue(date: rule.nextDueDate, rule: rule)
                if !posted.contains(item.id) { list.append(item) }
                if item.date == end { break }
                let current = try date(item.date)
                guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: current) else { throw LedgerError.invalid }
                try advance(&rule, until: tomorrow)
            }
        }
        return list.sorted { ($0.date, $0.rule.id) < ($1.date, $1.rule.id) }
    }

    static func remainingExpenses(_ book: LedgerSnapshot, from today: String) throws -> [LedgerDue] {
        let now = try date(today)
        guard let month = calendar.dateInterval(of: .month, for: now),
              let last = calendar.date(byAdding: .day, value: -1, to: month.end) else { throw LedgerError.invalid }
        return try due(book, from: today, through: Day.key(last, zone: .gmt)).filter { $0.rule.direction == .expense }
    }

    // One closing balance per calendar day, including today's unposted occurrences.
    static func projection(_ book: LedgerSnapshot, from today: String, days: Int) throws -> [BalanceStep] {
        let start = try date(today)
        guard days == 30 || days == 90, let last = calendar.date(byAdding: .day, value: days - 1, to: start)
        else { throw LedgerError.invalid }
        let items = try due(book, from: today, through: Day.key(last, zone: .gmt))
        let grouped = Dictionary(grouping: items, by: \.date)
        // Future-dated entries replace their own recurring occurrence only on the posting day.
        let accounts = firstById(book.accounts)
        var opening = book
        opening.entries = book.entries.filter { $0.businessDate <= today }
        let future = Dictionary(grouping: book.entries.filter { !$0.voided && $0.businessDate > today },
                                by: \.businessDate)
        var values = try balances(opening)
        return try (0..<days).map { offset in
            guard let d = calendar.date(byAdding: .day, value: offset, to: start) else { throw LedgerError.invalid }
            let key = Day.key(d, zone: .gmt)
            for entry in future[key] ?? [] {
                for leg in try legs(entry, accounts: accounts) {
                    values[leg.id] = try add(values[leg.id, default: 0], leg.cents)
                }
            }
            for item in grouped[key] ?? [] {
                let r = item.rule
                guard let current = values[r.accountId] else { continue }
                values[r.accountId] = try add(current, r.direction == .income ? r.amountCents : -r.amountCents)
            }
            return BalanceStep(date: key, balances: values)
        }
    }
}
