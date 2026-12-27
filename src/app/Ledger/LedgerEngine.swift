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

    static func validate(_ e: LedgerEntry, accounts: [LedgerAccount]) throws {
        guard e.amountCents > 0, !e.source.isEmpty,
              accounts.contains(where: { $0.id == e.accountId && $0.currency == e.currency }),
              e.currency != .CNY || e.fxRateMicros == scale,
              try convert(e.amountCents, from: e.fxRateMicros) == e.baseCents
        else { throw LedgerError.invalid }
        _ = try date(e.businessDate)
        let twoLegs = e.type == .transfer || e.type == .repayment
        guard twoLegs == (e.targetAccountId != nil) else { throw LedgerError.invalid }
        if let id = e.targetAccountId {
            guard id != e.accountId, let target = accounts.first(where: { $0.id == id })
            else { throw LedgerError.invalid }
            if target.currency != e.currency {
                guard let rate = e.targetRateMicros, let cents = e.targetCents, cents > 0,
                      target.currency != .CNY || rate == scale,
                      try convert(e.amountCents, from: e.fxRateMicros, to: rate) == cents
                else { throw LedgerError.invalid }
                return
            }
        }
        guard e.targetCents == nil, e.targetRateMicros == nil else { throw LedgerError.invalid }
    }

    private static func add(_ a: Int64, _ b: Int64) throws -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        if overflow { throw LedgerError.overflow }
        return sum
    }

    static func balances(_ book: LedgerSnapshot) throws -> [String: Int64] {
        var result = [String: Int64]()
        for a in book.accounts {
            guard result[a.id] == nil else { throw LedgerError.invalid }
            result[a.id] = a.initialCents
        }
        for e in book.entries where !e.voided {
            try validate(e, accounts: book.accounts)
            result[e.accountId] = try add(result[e.accountId, default: 0], e.type == .income ? e.amountCents : -e.amountCents)
            if let id = e.targetAccountId {
                result[id] = try add(result[id, default: 0], e.targetCents ?? e.amountCents)
            }
        }
        return result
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
        guard rule.amountCents > 0, !rule.title.isEmpty, rule.remindDaysBefore >= 0,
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
                guard let first = c.date(from: parts),
                      let month = c.date(byAdding: .month, value: rule.cadence == .monthly ? 1 : 12, to: first),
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
        var list = [LedgerDue]()
        for var rule in book.rules where !rule.paused {
            try validate(rule)
            guard book.accounts.contains(where: { $0.id == rule.accountId && $0.currency == rule.currency })
            else { throw LedgerError.invalid }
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
        var values = try balances(book)
        return try (0..<days).map { offset in
            guard let d = calendar.date(byAdding: .day, value: offset, to: start) else { throw LedgerError.invalid }
            let key = Day.key(d, zone: .gmt)
            for item in grouped[key] ?? [] {
                let r = item.rule
                values[r.accountId] = try add(values[r.accountId, default: 0], r.direction == .income ? r.amountCents : -r.amountCents)
            }
            return BalanceStep(date: key, balances: values)
        }
    }
}
