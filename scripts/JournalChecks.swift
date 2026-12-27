import Foundation
import CryptoKit
import Synchronization

// Compiled separately by apple-check.sh. No app container or live records are opened.
@main
enum JournalChecks {
    static func main() throws {
        // Let the SQLite fixture exercise the same selection policy without linking the app database.
        if CommandLine.arguments.contains("--resolution-heads") {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let heads = try JSONDecoder().decode([SyncEvent].self, from: data)
            var allowed: [String] = []
            for head in heads {
                try head.validateWire()
                do {
                    try head.validateResolution(among: heads)
                    allowed.append(head.eventId)
                } catch JournalError.invalid { continue }
            }
            print(String(decoding: try JSONEncoder().encode(allowed), as: UTF8.self))
            return
        }
        try ledger()
        try hardening()
        if CommandLine.arguments.contains("--ledger-events") { return }
        try checkCaptureAndHealth()
        try checkCSV()
        try checkBackup()
        try checkAssistant()
        let key = "2026-12-27"
        func event(_ id: String, _ kind: String, _ values: [String: JSONValue],
                   entity: String? = nil, parents: [String] = []) -> SyncEvent {
            SyncEvent(eventId: id, originId: "phone", originSeq: 1, entityId: entity ?? id,
                      parents: parents, kind: kind, occurredAt: "2026-12-27T16:20:00.000Z",
                      timezone: "Asia/Tokyo", payload: values)
        }
        let old = event("a", "sleep.sample", ["minutes": .int(400)])
        precondition(old.businessDate == "2026-12-28")
        let newer = event("b", "sleep", ["minutes": .null])
        let reset = Journal(heads: [newer, old])
        precondition(reset.value(.sleep, day: old.businessDate) == nil)
        precondition(reset.value(.expense, day: key) == nil)
        let manual = event("c", "smoke", ["business_date": .string(key), "count": .int(0)])
        precondition(Journal(heads: [manual]).value(.smoke, day: key) == 0)
        let same = event("d", "record.void", [:], entity: "c", parents: ["x"])
        let conflict = Journal(heads: [manual, same])
        precondition(conflict.conflicts.count == 1 && conflict.records.isEmpty)
        try same.validateResolution(among: [manual, same])
        mustFail { try manual.validateResolution(among: [manual, same]) }
        let resolved = event("e", "resolve", [
            "business_date": .string(key), "resolved_kind": .string("record.void")
        ], entity: "c", parents: ["c", "d"])
        try resolved.validateWire()
        precondition(Journal(heads: [resolved]).value(.smoke, day: key) == nil)
        precondition(Journal(heads: [same]).records.isEmpty)
        let accepted = event("accepted", "resolve", [
            "business_date": .string(key), "resolved_kind": .string("smoke"), "count": .int(2)
        ], entity: "c", parents: ["c", "alternate"])
        try accepted.validateWire()
        precondition(Journal(heads: [accepted]).value(.smoke, day: key) == 2)

        let edit = event("edit", "ledger.entry", ["voided": .bool(false)], entity: "entry:tea", parents: ["base"])
        let other = event("other", "ledger.entry", [:], entity: edit.entityId, parents: ["base"])
        try edit.validateResolution(among: [other, edit])
        var tea = LedgerFixtures.sample.entries[0]
        var revived = try LedgerChange.entry(tea).payload()
        revived["resolved_kind"] = .string("ledger.entry")
        for tombstone in [
            event("void", "record.void", [:], entity: edit.entityId, parents: ["base"]),
            event("merged", "resolve", ["resolved_kind": .string("record.void")],
                  entity: edit.entityId, parents: ["left", "right"]),
            event("flag", "ledger.entry", ["voided": .bool(true)], entity: edit.entityId, parents: ["base"]),
            event("marked", "ledger.entry", ["resolved_kind": .string("record.void")], entity: edit.entityId)
        ] {
            let fork = [other, tombstone, edit]
            try tombstone.validateResolution(among: fork)
            do {
                try edit.validateResolution(among: fork)
                preconditionFailure("An edit revived a void branch")
            } catch JournalError.invalid {}
            let remote = event("remote", "resolve", revived, entity: edit.entityId,
                               parents: [edit.eventId, tombstone.eventId])
            try remote.validateWire()
            let change = try LedgerChange.decode(kind: remote.effectiveKind, payload: remote.payload)
            let history = [edit, tombstone, remote]
            try change.validateProjection { false }
            do {
                try change.validateProjection { history.contains(where: \.isVoidBranch) }
                preconditionFailure("A remote resolve revived a retired void")
            } catch LedgerError.invalid {}
        }
        tea.voided = true
        try LedgerChange.entry(tea).validateProjection { true }
        precondition(JSONValue.string("true").boolValue == nil && JSONValue.int(1).boolValue == nil)
        do {
            try edit.validateResolution(among: [other, same])
            preconditionFailure("Accepted a non-head")
        } catch JournalError.stale {}

        let initial = event("m1", "mood", ["score": .int(2), "business_date": .string(key)])
        let updated = event("m2", "mood", ["score": .int(5), "business_date": .string(key)],
                            entity: initial.entityId, parents: [initial.eventId])
        let before = Journal(heads: [initial]), after = Journal(heads: [updated])
        precondition(before.records.count == after.records.count && before.value(.mood, day: key) == 2)
        precondition(after.value(.mood, day: key) == 5 && after.conflicts.isEmpty)
        let invalid = [
            event("f", "resolve", [:], parents: ["a"]),
            event("g", "expense", [:], parents: ["a", "b"]),
            event("h", "mood", ["value": .int(Int64.max)]),
            event("i", "life.event", ["note": .string(String(repeating: "x", count: 17000))])
        ]
        for bad in invalid {
            do {
                try bad.validateWire()
                preconditionFailure("Invalid event accepted")
            } catch JournalError.invalid {}
        }
        let midnight = Day.calendar().startOfDay(for: Day.date(key)!)
        precondition(Day.allowsYesterday(midnight))
        precondition(!Day.allowsYesterday(Day.calendar().date(byAdding: .hour, value: 4, to: midnight)!))
        precondition(Day.key(Day.nextMidnight(midnight)) == old.businessDate)
        func scan(_ text: String, _ fact: Fact, _ confidence: Float = 0.99) -> CaptureDraft {
            ReceiptParser.classify([(text, confidence)], fact: fact, id: "test", now: midnight, key: key)
        }
        let payment = scan("实付 ¥1,234.50", .expense)
        precondition(payment.value == 123450 && !payment.needsReview)
        precondition(scan("屏幕使用时间 2小时15分钟", .screen).value == 135)
        precondition(scan("¥8.00", .expense, 0.4).needsReview)
        precondition(scan("退款 ¥12.00", .expense).needsReview)
        precondition(scan("¥10 ¥12", .expense).needsReview)
        precondition(scan("没有金额", .expense).needsReview)
        print("Journal, day, OCR, widget spend, partial projection and recurring history checks passed")
    }
}

extension JournalChecks {
    static func ledger() throws {
        func reject<T>(_ body: () throws -> T) {
            do { _ = try body(); preconditionFailure("Invalid ledger input accepted") }
            catch {}
        }
        var book = LedgerFixtures.sample
        let values = try LedgerEngine.balances(book)
        precondition(values == ["wx": 104350, "bank": 1005000, "card": -30000, "usd": 5400])
        let totals = try LedgerEngine.totals(book.entries)
        precondition(totals == LedgerTotals(incomeCents: 720000, expenseCents: 1650, count: 2))
        precondition(LedgerEngine.spending(book.entries).map(\.id) == ["tea"])
        let missing = try LedgerEngine.totals(Array(book.entries.suffix(2)))
        precondition(missing == nil)
        var large = book.entries[0]
        large.baseCents = 9_007_199_254_740_991
        large.amountCents = large.baseCents
        var busyDay = Array(repeating: large, count: 1024)
        let safe = try LedgerEngine.totals(busyDay)
        precondition(safe?.expenseCents == Int64.max - 1023)
        busyDay.append(large)
        do {
            _ = try LedgerEngine.totals(busyDay)
            preconditionFailure("Daily amount wrapped")
        } catch LedgerError.overflow {}
        var broken = book.entries[2]
        broken.targetAccountId = broken.accountId
        reject { try LedgerChange.entry(broken).validate(in: book) }
        broken.targetAccountId = nil
        reject { try LedgerChange.entry(broken).validate(in: book) }
        broken = book.entries[0]
        broken.baseCents += 1
        reject { try LedgerChange.entry(broken).validate(in: book) }
        reject { try LedgerEngine.convert(Int64.max, from: Int64.max) }
        reject { try LedgerEngine.convert(1, from: 0) }
        let wide = try LedgerEngine.convert(9_000_000_000_000_000, from: 1_000_000)
        let rounded = try LedgerEngine.convert(1, from: 500000)
        precondition(wide == 9_000_000_000_000_000 && rounded == 1)
        let rates: [Int64] = [1000000,7200000,47000,920000,7600000,9100000,220000,5100000,5000,1600000]
        precondition(CurrencyCode.allCases.count == rates.count)
        for (code, rate) in zip(CurrencyCode.allCases, rates) {
            let fx = FXRate(currency: code, rateToCnyMicros: rate, updatedAt: "2026-12-01T00:00:00Z", source: "test")
            try LedgerChange.rate(fx).validate(in: book)
            let cents = try LedgerEngine.convert(1000, from: rate)
            precondition(cents == rate / 1000)
        }
        var cross = book.entries[2]
        cross.id = "cross"
        cross.amountCents = 7200
        cross.targetAccountId = "usd"
        cross = try LedgerEngine.priced(cross, in: book)
        book.entries.append(cross)
        book.rates = []
        let after = try LedgerEngine.balances(book)
        precondition(after["bank"] == 997800 && after["usd"] == 6400)
        reject { try LedgerEngine.priced(cross, in: book) }
        book.entries[0].voided = true
        let voided = try LedgerEngine.balances(book)
        precondition(voided["wx"] == 106000)

        book = LedgerFixtures.sample
        let month = try LedgerEngine.remainingExpenses(book, from: "2026-12-28")
        precondition(month.map(\.date) == ["2026-12-31"])
        let short = try LedgerEngine.projection(book, from: "2026-12-28", days: 30)
        let long = try LedgerEngine.projection(book, from: "2026-12-28", days: 90)
        precondition(short.count == 30 && long.count == 90 && short[2].balances == values)
        precondition(short[3].balances["bank"] == 825000 && short[28].balances["bank"] == 1545000)
        precondition(short.map(\.balances) == long.prefix(30).map(\.balances))
        var r = book.rules[0]
        func dates(_ rule: RecurringRule, _ start: String, _ end: String) throws -> [String] {
            var input = book
            input.rules = [rule]
            return try LedgerEngine.due(input, from: start, through: end).map(\.date)
        }
        r.nextDueDate = "2024-01-31"
        let leap = try dates(r, "2024-01-31", "2024-03-31")
        precondition(leap == ["2024-01-31", "2024-02-29", "2024-03-31"])
        r = try LedgerEngine.setPaused(true, on: "2024-01-31", rule: r)
        let empty = try dates(r, "2024-01-31", "2024-04-01")
        precondition(empty.isEmpty)
        r = try LedgerEngine.setPaused(false, on: "2024-02-29", rule: r)
        let resumed = try dates(r, "2024-01-01", "2024-03-31")
        precondition(resumed == ["2024-02-29", "2024-03-31"])
        r.anchorDay = nil
        r.cadence = .yearly
        let annual = try dates(r, "2025-01-01", "2028-03-01")
        precondition(annual == ["2025-02-28", "2026-02-28", "2027-02-28", "2028-02-29"])
        r.cadence = .weekly
        let weekly = try dates(r, "2024-03-01", "2024-03-14")
        precondition(weekly == ["2024-03-07", "2024-03-14"])
        r.cadence = .everyNDays(3)
        r.nextDueDate = "2026-12-01"
        let paused = try LedgerEngine.setPaused(true, on: "2026-12-01", rule: r)
        r = try LedgerEngine.setPaused(false, on: "2026-12-09", rule: paused)
        let interval = try dates(r, "2026-12-01", "2026-12-16")
        precondition(interval == ["2026-12-10", "2026-12-13", "2026-12-16"])
        book.entries[0].recurringRuleId = r.id
        book.entries[0].accountId = r.accountId
        book.entries[0].businessDate = "2026-12-10"
        let once = try dates(r, "2026-12-10", "2026-12-13")
        precondition(once == ["2026-12-13"])
        var bad = r
        bad.cadence = .everyNDays(0)
        reject { try LedgerEngine.validate(bad) }
        bad = r
        bad.nextDueDate = "2026-02-29"
        reject { try LedgerEngine.validate(bad) }

        let sample = LedgerFixtures.sample
        var local = sample.accounts[0]
        local.customPhotoPath = "local-only.jpg"
        let publicFields = try LedgerChange.account(local).payload()
        precondition(publicFields["custom_photo_path"] == nil)
        var overflowing = sample
        overflowing.accounts[1].initialCents = Int64.max
        reject { try LedgerEngine.balances(overflowing) }
        var invalidRate = sample.rates[0]
        invalidRate.currency = .CNY
        reject { try LedgerChange.rate(invalidRate).validate(in: sample) }
        var forged = cross
        forged.targetCents = 1
        reject { try LedgerChange.entry(forged).validate(in: sample) }
        for cadence in [BillCadence.weekly, .monthly, .yearly, .everyNDays(1)] {
            var recurring = sample.rules[0]
            recurring.cadence = cadence
            let change = LedgerChange.recurring(recurring)
            let decoded = try LedgerChange.decode(kind: change.kind, payload: change.payload())
            guard case .recurring(let copy) = decoded, copy == recurring else { preconditionFailure() }
        }
        var changes = sample.accounts.map(LedgerChange.account)
        changes += sample.entries.map(LedgerChange.entry)
        changes += sample.rates.map(LedgerChange.rate)
        changes += sample.rules.map(LedgerChange.recurring)
        changes += [.recurring(paused), .recurring(r), .entry(cross)]
        var cancelled = cross
        cancelled.voided = true
        changes.append(.entry(cancelled))
        var versions = [String: String]()
        var events = [SyncEvent]()
        for change in changes {
            let payload = try change.payload()
            let decoded = try LedgerChange.decode(kind: change.kind, payload: payload)
            let roundTrip = try decoded.payload()
            precondition(roundTrip == payload && decoded.entityId == change.entityId)
            let seq = events.count + 1
            let event = SyncEvent(eventId: "m\(seq)", originId: "phone", originSeq: Int64(seq),
                                  entityId: change.entityId, parents: versions[change.entityId].map { [$0] } ?? [],
                                  kind: change.kind, occurredAt: "2026-12-28T00:00:00Z", timezone: "UTC", payload: payload)
            try event.validateWire()
            versions[change.entityId] = event.eventId
            events.append(event)
        }
        if CommandLine.arguments.contains("--ledger-events") {
            print(String(decoding: try JSONEncoder().encode(events), as: UTF8.self))
        }
    }
}


extension JournalChecks {
    // Widget spend, partial projections during sync, and posted recurring history.
    static func hardening() throws {
        func reject<T>(_ body: () throws -> T) {
            do { _ = try body(); preconditionFailure("Invalid hardening input accepted") }
            catch {}
        }
        let sample = LedgerFixtures.sample
        var unsafe = sample.accounts[0]
        unsafe.initialCents = 9_007_199_254_740_992
        reject { try LedgerChange.account(unsafe).validate(in: sample) }
        unsafe.initialCents = 0
        unsafe.id = String(repeating: "a", count: 128)
        reject { try LedgerChange.account(unsafe).validate(in: sample) }
        var malformed = try LedgerChange.entry(sample.entries[0]).payload()
        malformed["base_cents"] = .int(1)
        reject { try LedgerChange.decode(kind: "ledger.entry", payload: malformed) }

        // 1. Widget spend combines legacy facts and live expenses only when the total is known.
        let ledgerOnly = try LedgerEngine.daySpend(legacy: nil, entries: sample.entries, day: "2026-12-28")
        let combined = try LedgerEngine.daySpend(legacy: 350, entries: sample.entries, day: "2026-12-28")
        let incomeOnly = try LedgerEngine.daySpend(legacy: nil, entries: sample.entries, day: "2026-12-25")
        let legacyOnly = try LedgerEngine.daySpend(legacy: 350, entries: sample.entries, day: "2026-12-25")
        let silent = try LedgerEngine.daySpend(legacy: nil, entries: sample.entries, day: "2026-12-26")
        precondition(ledgerOnly == 1650 && combined == 2000 && legacyOnly == 350)
        precondition(incomeOnly == nil && silent == nil)
        var spendBook = sample.entries
        spendBook[0].voided = true
        let voidedSpend = try LedgerEngine.daySpend(legacy: nil, entries: spendBook, day: "2026-12-28")
        precondition(voidedSpend == nil)
        var abroad = LedgerEntry(id: "abroad", type: .expense, amountCents: 1000, currency: .USD, baseCents: 0,
                                 accountId: "usd", businessDate: "2026-12-28")
        abroad = try LedgerEngine.priced(abroad, in: sample)
        let mixed = try LedgerEngine.daySpend(legacy: 0, entries: sample.entries + [abroad], day: "2026-12-28")
        precondition(abroad.baseCents == 7200 && mixed == 8850)
        reject { try LedgerEngine.daySpend(legacy: Int.max, entries: sample.entries, day: "2026-12-28") }
        let overflow = try? LedgerEngine.daySpend(legacy: Int.max, entries: sample.entries, day: "2026-12-28")
        precondition(overflow == nil)
        var forgedSpend = sample.entries
        forgedSpend[0].baseCents += 1
        reject { try LedgerEngine.daySpend(legacy: nil, entries: forgedSpend, day: "2026-12-28") }

        // 2. An account absent from the projection (conflict, later page) never blanks or blocks the rest.
        let full = try LedgerEngine.balances(sample)
        var split = sample
        split.accounts.removeAll { $0.id == "card" }
        let healthy = try LedgerEngine.balances(split)
        precondition(healthy == full.filter { $0.key != "card" })
        precondition(LedgerEngine.orphans(split) == ["repay"] && LedgerEngine.orphans(sample).isEmpty)
        var coffee = sample.entries[0]
        coffee.id = "coffee"
        try LedgerChange.entry(coffee).validate(in: split)
        try LedgerChange.account(split.accounts[0]).validate(in: split)
        var orphanWrite = coffee
        orphanWrite.accountId = "card"
        reject { try LedgerChange.entry(orphanWrite).validate(in: split) }
        var corrupt = split
        corrupt.entries[3].targetCents = 1
        reject { try LedgerEngine.balances(corrupt) }
        corrupt = split
        corrupt.entries[0].baseCents += 1
        reject { try LedgerEngine.balances(corrupt) }
        reject { try LedgerChange.entry(coffee).validate(in: corrupt) }
        corrupt = split
        corrupt.entries[0].currency = .USD
        reject { try LedgerEngine.balances(corrupt) }
        let partial = try LedgerEngine.projection(split, from: "2026-12-28", days: 30)
        precondition(partial[2].balances == healthy && partial[3].balances["bank"] == 825000)
        precondition(partial.allSatisfy { $0.balances["card"] == nil })
        var noBank = sample
        noBank.accounts.removeAll { $0.id == "bank" }
        let survivors = try LedgerEngine.balances(noBank)
        precondition(survivors == full.filter { $0.key != "bank" })
        precondition(LedgerEngine.orphans(noBank) == ["move", "pay", "repay"])
        let owed = try LedgerEngine.remainingExpenses(noBank, from: "2026-12-28")
        precondition(owed.map(\.id) == ["rent:2026-12-31"])
        let curve = try LedgerEngine.projection(noBank, from: "2026-12-28", days: 90)
        precondition(curve.count == 90 && curve.allSatisfy { $0.balances == survivors })
        var drifted = sample
        drifted.rules[0].currency = .USD
        reject { try LedgerEngine.due(drifted, from: "2026-12-28", through: "2027-01-31") }
        var duplicated = split
        duplicated.accounts.append(split.accounts[0])
        reject { try LedgerEngine.balances(duplicated) }

        // 3. A posted occurrence stays editable after its rule moves to another account.
        var history = sample
        let posted = LedgerEntry(id: "rent-dec", type: .expense, amountCents: 180000, baseCents: 180000,
                                 accountId: "bank", businessDate: "2026-12-31", recurringRuleId: "rent",
                                 source: "recurring")
        try LedgerChange.entry(posted).validate(in: history)
        var dated = history
        dated.entries.append(posted)
        let projected = try LedgerEngine.projection(dated, from: "2026-12-28", days: 30)
        precondition(projected[0].balances["bank"] == 1005000 && projected[3].balances["bank"] == 825000)
        history.entries.append(posted)
        history.rules[0].accountId = "wx"
        let archive = try LedgerBackupService.exportJSONData(from: history)
        let fresh = CheckLedger(LedgerSnapshot())
        _ = try LedgerBackupService.restore(data: archive, into: fresh)
        precondition(fresh.ledgerSnapshot().entries.contains(posted))
        var edited = posted
        edited.note = "edited after the rule moved"
        try LedgerChange.entry(edited).validate(in: history)
        var flipped = posted
        flipped.type = .income
        reject { try LedgerChange.entry(flipped).validate(in: history) }
        var turnedTransfer = posted
        turnedTransfer.type = .transfer
        turnedTransfer.targetAccountId = "wx"
        reject { try LedgerChange.entry(turnedTransfer).validate(in: history) }
        var cancelledRent = posted
        cancelledRent.voided = true
        try LedgerChange.entry(cancelledRent).validate(in: history)
        var next = posted
        next.id = "rent-jan"
        next.businessDate = "2027-01-31"
        reject { try LedgerChange.entry(next).validate(in: history) }
        next.accountId = "wx"
        try LedgerChange.entry(next).validate(in: history)
        var relinked = sample.entries[1]
        relinked.recurringRuleId = "rent"
        reject { try LedgerChange.entry(relinked).validate(in: history) }
        history.entries.append(next)
        var clash = next
        clash.businessDate = "2026-12-31"
        reject { try LedgerChange.entry(clash).validate(in: history) }
    }
}

// No live DB, network session, preferences or credentials. The mock commits a copy
// only after every step succeeds, and can fail after any number of staged writes.
private final class CheckLedger: LedgerRestoreRepository {
    private let state: Mutex<LedgerSnapshot>
    private let failAt: Int?

    init(_ initial: LedgerSnapshot = LedgerFixtures.sample, failAt: Int? = nil) {
        state = Mutex(initial)
        self.failAt = failAt
    }

    func ledgerSnapshot() -> LedgerSnapshot { state.withLock { $0 } }

    private func apply(_ change: LedgerChange, to book: inout LedgerSnapshot, restoring: Bool = false) throws -> String {
        try change.validate(in: book, restoringHistory: restoring)
        switch change {
        case .entry(let value):
            book.entries.removeAll { $0.id == value.id }
            book.entries.append(value)
        case .account(let value):
            book.accounts.removeAll { $0.id == value.id }
            book.accounts.append(value)
        case .recurring(let value):
            book.rules.removeAll { $0.id == value.id }
            book.rules.append(value)
        case .rate(let value):
            book.rates.removeAll { $0.id == value.id }
            book.rates.append(value)
        }
        let version = UUID().uuidString
        book.versions[change.entityId] = version
        return version
    }

    func save(_ change: LedgerChange, replacing version: String?) throws -> String {
        try state.withLock { book in
            guard book.versions[change.entityId] == version else { throw JournalError.stale }
            return try apply(change, to: &book)
        }
    }

    func applyRestore(_ changes: [LedgerChange], expected: LedgerSnapshot) throws {
        try state.withLock { book in
            guard book == expected else { throw JournalError.stale }
            var staged = book
            for (index, change) in changes.enumerated() {
                if index == failAt { throw JournalError.stale }
                _ = try apply(change, to: &staged, restoring: true)
            }
            book = staged
        }
    }
}

extension JournalChecks {
    private static func mustFail<T>(_ body: () throws -> T) {
        do { _ = try body(); preconditionFailure("Expected rejection") } catch {}
    }

    static func checkCaptureAndHealth() throws {
        let date = "2026-12-28"
        func receipt(_ lines: [String], confidence: Float = 0.68) -> ReceiptV2Result {
            ReceiptParser.parseReceiptV2(lines.map { ($0, confidence) }, dateKey: date)
        }
        let wechat = receipt(["微信支付", "支付成功", "瑞幸咖啡", "-16.50", "支付方式", "零钱", "申请退款"])
        precondition(wechat.confidence >= 0.72 && !wechat.needsReview && !wechat.isRefundOrIncome)
        precondition(wechat.merchant == "瑞幸咖啡" && wechat.category == "饮品" && wechat.brandKey == "luckin")
        precondition(wechat.amountCents == 1650 && wechat.accountHintKey == "wechat")
        let alipay = receipt(["支付宝", "商户名称：街角小店", "原价 ¥60.00 优惠 ¥5.00 实付 ¥55.00"])
        precondition(alipay.merchant == "街角小店" && alipay.paymentChannel == "支付宝")
        precondition(alipay.amountCents == 5500 && !alipay.needsReview)
        let meal = receipt(["美团外卖", "划线价", "¥36.80", "优惠 ¥5.00", "实付款", "31.80", "微信支付"])
        precondition(meal.amountCents == 3180 && meal.brandKey == "meituan" && meal.category == "外卖")
        precondition(!meal.needsReview && meal.businessDate == date)
        let digest = SHA256.hash(data: Data("receipt-fixture".utf8)).map { String(format: "%02x", $0) }.joined()
        let draft = CaptureDraft(id: "expense-" + digest, kind: Fact.expense.rawValue, value: 3180,
                                 time: Date(timeIntervalSince1970: 0), day: date, needsReview: true)
        let repo = CheckLedger()
        var reviewed = LedgerFixtures.sample.entries[0]
        reviewed.id = "ocr-" + String(draft.id.dropFirst("expense-".count).prefix(24))
        reviewed.amountCents = Int64(draft.value!)
        reviewed.source = "vision_review"
        let priced = try LedgerEngine.priced(reviewed, in: repo.ledgerSnapshot())
        let change = LedgerChange.entry(priced)
        _ = try repo.save(change, replacing: nil)
        precondition(change.kind == "ledger.entry" && change.entityId == "entry:ocr-" + String(digest.prefix(24)))
        var duplicate = priced
        duplicate.source = "vision"
        mustFail { try repo.save(.entry(duplicate), replacing: nil) }
        precondition(repo.ledgerSnapshot().entries.filter { $0.id == priced.id } == [priced])
        for (merchant, key) in [("饿了么","eleme"), ("京东","jd"), ("霸王茶姬","chagee"),
                                ("罗森","lawson"), ("Apple Store","apple"), ("Steam","steam")] {
            precondition(receipt([merchant, "实付 9.90"]).brandKey == key)
        }
        for status in ["已退款", "部分退款", "收到转账", "收款成功", "支付失败", "待付款"] {
            let invalid = receipt([status, "实付 ¥21.50"])
            precondition(invalid.needsReview && invalid.amountCents == nil)
        }
        for text in ["划价 ¥50", "原价 ¥30", "优惠 ¥1", "~~¥50~~", "¥1\u{0336}2", "实付 ¥1.234",
                     "实付 ¥0", "实付 ¥18.00 实付 ¥12.00", "实付 ¥123456789012345678901"] {
            precondition(receipt([text], confidence: 1).needsReview)
        }
        precondition(receipt(["微信支付", "账户余额 ¥125"]).needsReview)
        precondition(receipt(["支付宝", "应付金额 ¥125"]).needsReview)
        for confidence in [Float.nan, .infinity, 0.64] {
            precondition(receipt(["实付 ¥9.90"], confidence: confidence).needsReview)
        }
        func screen(_ lines: [String]) -> ScreenTimeV2Result {
            ReceiptParser.parseScreenTimeV2(lines.map { ($0, 0.91) }, dateKey: date)
        }
        let usage = screen(["屏幕使用时间", "3小时12分钟", "30分钟", "最常使用",
                            "哔哩哔哩 1小时2分钟", "英雄联盟", "40分钟", "哔哩哔哩 30分钟"])
        precondition(!usage.needsReview && usage.totalMinutes == 192)
        precondition(usage.topApps == [ScreenTimeAppUsage(name: "哔哩哔哩", minutes: 62),
                                       ScreenTimeAppUsage(name: "英雄联盟", minutes: 40)])
        for lines in [["昨日 3小时"], ["日均 2小时"], ["总计 25小时"], ["总计 1小时75分钟"],
                      ["总计 2小时","总计 3小时"], ["最常使用","Bilibili 18分钟"],
                      ["总计 10分钟","最常使用","League 20分钟"]] {
            precondition(screen(lines).needsReview)
        }

        let base = Date(timeIntervalSince1970: 0)
        func at(_ minutes: Int) -> Date { base.addingTimeInterval(TimeInterval(minutes * 60)) }
        let sleep = SleepTimeline.summarize([
            (at(-5), at(120), .unspecified), (at(0), at(30), .deep), (at(5), at(30), .deep),
            (at(30), at(90), .core), (at(50), at(60), .awake), (at(90), at(120), .rem),
            (at(120), at(130), .awake)
        ], from: base, to: at(130))
        precondition(sleep?.totalMinutes == 110 && sleep?.deepMinutes == 30 && sleep?.coreMinutes == 50)
        precondition(sleep?.awakeMinutes == 10 && sleep?.remMinutes == 30 && sleep?.wakeTime == at(120))
        precondition(SleepTimeline.summarize([], from: base, to: at(30)) == nil)
        let missing = SleepTimeline.summarize([(base, at(20), .unspecified)], from: base, to: at(15))
        precondition(missing?.totalMinutes == 15 && missing?.remMinutes == nil)
    }
}

extension JournalChecks {
    static func checkCSV() throws {
        precondition(LedgerText.parseCents("1,234.5") == 123450)
        precondition(LedgerText.parseCents("90071992547409.91") == 9_007_199_254_740_991)
        precondition(LedgerText.money(Int64.min) == "-¥92,233,720,368,547,758.08")
        for text in ["90071992547409.92", "-1", "0", "1.005", "1,23.4", "12,34", "1.", "1e2", "1 2"] {
            precondition(LedgerText.parseCents(text) == nil)
        }
        let repo = CheckLedger()
        let header = "交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注"
        let fallback = header + "\n2026-12-28,消费,店,/,支出,12.34,/,支付成功,F1,/,/"
            + "\n2026-12-28,消费,店,/,支出,\"12,34\",/,支付成功,F2,/,/"
        let initial = try BillCSVImporter.preview(text: fallback, snapshot: repo.ledgerSnapshot(), defaultAccountId: "wx")
        let changed = try BillCSVImporter.preview(text: fallback, snapshot: repo.ledgerSnapshot(), defaultAccountId: "bank")
        precondition(initial.readyRows.map(\.accountId) == ["wx"] && changed.readyRows.map(\.accountId) == ["bank"])
        precondition(initial.readyRows[0].id == changed.readyRows[0].id && changed.totalExpenseCents == 1234)
        precondition(changed.skippedRows.map(\.rowNumber) == [3])
        let imported = try BillCSVImporter.commit(changed, into: repo, defaultAccountId: "bank")
        precondition(imported.importedCount == 1 && repo.ledgerSnapshot().entries.last?.accountId == "bank")
        let row = "2026-12-28 08:00:00,商户消费,美团,\"午餐,套餐\",支出,￥28.50,零钱,支付成功,TEST001\t,/,/"
        let wx = "\u{FEFF}微信支付账单明细\r\n" + String(repeating: "说明\r\n", count: 15)
            + [header, row, row,
               "2026-12-28,商户消费,店,/,支出,25,零钱,部分退款,T2,/,/",
               "2026-12-28,信用卡还款,信用卡,/,支出,200,工资卡,支付成功,T3,/,/",
               "2026-12-28,转账,未知,/,支出,200,零钱,支付成功,T4,/,/",
               "2026-02-30,消费,店,/,支出,1,零钱,支付成功,T5,/,/",
               "2026-12-28,消费,店,/,支出,1.234,零钱,支付成功,T6,/,/"].joined(separator: "\r\n")
        let bytes = Data([0]) + Data(wx.utf8)
        let preview = try BillCSVImporter.preview(data: bytes.dropFirst(), snapshot: repo.ledgerSnapshot())
        precondition(preview.source == .wechat && preview.totalDataRows == 7)
        precondition(preview.readyRows.map(\.type) == [.expense, .repayment] && preview.skippedRows.count == 4)
        precondition(preview.readyRows[0].rowNumber == 18 && preview.readyRows[0].note == "午餐,套餐")
        precondition(preview.totalExpenseCents == 2850 && preview.duplicateRows.count == 1)
        let committed = try BillCSVImporter.commit(preview, into: repo)
        precondition(committed.importedCount == 2 && committed.importedExpenseCents == 2850)
        let replay = try BillCSVImporter.commit(preview, into: repo)
        precondition(replay.importedCount == 0 && replay.duplicateSkippedCount == 3)

        let alipay = "交易时间,交易分类,交易对方,收/支,金额（元）,交易状态,交易订单号\n"
            + "2026/12/28 09:30:00,餐饮,瑞幸咖啡,支出,16.50,交易成功,TEST001\n"
            + "2026/12/28 09:31:00,工资,测试,收入,100,交易成功,/"
        let gb = Data(base64Encoded: "vbvS18qxvOQsvbvS17fWwOAsvbvS17bUt70sytUv1qcsvfC27qOo1KqjqSy9u9LX17TMrCy9u9LXtqm1pbrFCjIwMjYvMTIvMjggMDk6MzA6MDAsss3S+yzI8NDSv6e3yCzWp7P2LDE2LjUwLL270tezybmmLFRFU1QwMDEKMjAyNi8xMi8yOCAwOTozMTowMCy5pNfKLLLiytQsytXI6ywxMDAsvbvS17PJuaYsLw==")!
        let decoded = try BillCSVImporter.decodeCSVData(gb)
        precondition(decoded == alipay)
        let first = try BillCSVImporter.importCSV(data: gb, into: repo)
        let second = try BillCSVImporter.importCSV(data: Data(alipay.utf8), into: repo)
        precondition(first.source == .alipay && first.importedCount == 2)
        precondition(first.importedExpenseCents == 1650 && first.importedIncomeCents == 10000)
        precondition(second.importedCount == 0 && second.duplicateSkippedCount == 2)
        precondition(BillCSVImporter.parseCSVRecords("\"甲\"\"乙\",\"丙\n丁\"") == [["甲\"乙", "丙\n丁"]])
        for bad in ["交易时间,交易单号,收/支", "未知表头", header + "\n\"未闭合"] {
            mustFail { try BillCSVImporter.preview(text: bad, snapshot: repo.ledgerSnapshot()) }
        }
        mustFail { try BillCSVImporter.preview(text: wx, snapshot: LedgerSnapshot()) }
    }

    static func checkBackup() throws {
        var book = LedgerFixtures.sample
        book.accounts[0].customPhotoPath = "private-avatar.jpg"
        book.entries[1].voided = true
        let data = try LedgerBackupService.exportJSONData(from: book)
        let text = String(decoding: data, as: UTF8.self)
        precondition(!text.contains("private-avatar"))
        let envelope = try JSONDecoder().decode(LedgerBackupEnvelope.self, from: data)
        let canonical = JSONEncoder()
        canonical.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try canonical.encode(envelope.payload)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        precondition(hash == envelope.checksumSHA256 && hash.count == 64)

        let empty = CheckLedger(LedgerSnapshot())
        let result = try LedgerBackupService.restore(data: data, into: empty)
        precondition(result.report.checksumVerified && result.appliedEntries == 4 && result.appliedAccounts == 4)
        let restored = empty.ledgerSnapshot()
        precondition(restored.entries.first(where: { $0.id == "pay" })?.voided == true)
        let again = try LedgerBackupService.restore(data: data, into: empty)
        precondition(again.appliedEntries == 0 && restored == empty.ledgerSnapshot())

        let original = LedgerSnapshot(accounts: [book.accounts[0]])
        let live = CheckLedger(original)
        let altered = Data(text.replacingOccurrences(of: "1650", with: "1651").utf8)
        let report = LedgerBackupService.inspect(data: altered, against: original)
        precondition(!report.checksumVerified && !report.isValid)
        var forged = book
        forged.entries[0].baseCents += 1
        let rehashed = try LedgerBackupService.exportJSONData(from: forged)
        let invalid = LedgerBackupService.inspect(data: rehashed, against: original)
        precondition(invalid.checksumVerified && !invalid.isValid)
        for bad in [Data(data.dropLast(10)), altered, rehashed, Data("{}".utf8)] {
            mustFail { try LedgerBackupService.restore(data: bad, into: live) }
            precondition(live.ledgerSnapshot() == original)
        }
        let interrupted = CheckLedger(original, failAt: 2)
        mustFail { try LedgerBackupService.restore(data: data, into: interrupted) }
        precondition(interrupted.ledgerSnapshot() == original)
        var preview = original
        preview.versions["account:wx"] = "older-version"
        do {
            _ = try LedgerBackupService.restore(data: data, into: live, expectedSnapshot: preview)
            preconditionFailure("Restored against a stale preview")
        } catch JournalError.stale {}
        precondition(live.ledgerSnapshot() == original)
        _ = try LedgerBackupService.restore(data: data, into: live, expectedSnapshot: original)
        precondition(live.ledgerSnapshot().accounts.first(where: { $0.id == "wx" })?.customPhotoPath == "private-avatar.jpg")
    }
}

extension JournalChecks {
    static func checkAssistant() throws {
        var book = LedgerFixtures.sample
        book.entries[0].note = "private-marker"
        let repo = CheckLedger(book)
        let today = "2026-12-28"
        func call(_ name: String, _ args: String = "{}") throws -> [String: JSONValue] {
            let reply = AILedgerEngine.executeToolLocally(name: name, argumentsJSON: args,
                                                         todayKey: today, repository: repo)
            return try JSONDecoder().decode([String: JSONValue].self, from: Data(reply.resultJSON.utf8))
        }
        let expense = try call("query_spending")
        precondition(expense["total_expense_cents"] == .int(1650) && expense["expense_count"] == .int(1))
        precondition(expense["excluded_transfer_and_repayment_count"] == .int(2))
        let unknown = try call("query_spending", #"{"month":"2026-11"}"#)
        precondition(unknown["total_expense_cents"] == .null && unknown["has_records"] == .bool(false))
        let search = try call("search_entries", #"{"keyword":"瑞幸","type":"expense","limit":1}"#)
        precondition(search["returned"] == .int(1) && search["total_matched"] == .int(1))
        guard case .array(let hits)? = search["entries"], case .object(let first)? = hits.first else {
            preconditionFailure("Missing search results")
        }
        precondition(first["note"] == nil)
        func checkNotes(_ provider: AIProviderPreset, _ baseURL: String?, local: Bool) throws {
            precondition(AILedgerEngine.isTrustedLocalEndpoint(preset: provider, baseURL: baseURL) == local)
            func result(_ name: String, _ args: String) throws -> [String: JSONValue] {
                let response = AILedgerEngine.executeToolLocally(name: name, argumentsJSON: args,
                    todayKey: today, repository: repo, preset: provider, baseURL: baseURL)
                if !local { precondition(!response.resultJSON.contains("private-marker")) }
                return try JSONDecoder().decode([String: JSONValue].self, from: Data(response.resultJSON.utf8))
            }
            let visible = try result("search_entries", #"{"keyword":"瑞幸"}"#)
            guard case .array(let rows)? = visible["entries"], case .object(let row)? = rows.first else {
                preconditionFailure("Missing merchant result")
            }
            precondition(row["note"] == (local ? JSONValue.string("private-marker") : nil))
            let byNote = try result("search_entries", #"{"keyword":"private-marker"}"#)
            let spending = try result("query_spending", #"{"merchant":"private-marker"}"#)
            precondition(byNote["total_matched"] == .int(local ? 1 : 0))
            precondition(spending["expense_count"] == .int(local ? 1 : 0))
        }
        for provider in AIProviderPreset.allCases {
            try checkNotes(provider, provider.defaultBaseURL, local: provider == .localHub)
        }
        try checkNotes(.localHub, "https://example.invalid/v1", local: false)
        try checkNotes(.localHub, "https://192.168.1.1.example.invalid", local: false)
        try checkNotes(.localHub, "https://172.32.0.1", local: false)
        try checkNotes(.localHub, nil, local: false)
        try checkNotes(.custom, "https://10.0.0.2", local: false)
        try checkNotes(.localHub, "https://172.31.0.1:8443/v1", local: true)

        func slot(_ url: String, _ preset: AIProviderPreset = .custom) -> String {
            guard let key = AILedgerEngine.canonicalEndpointKey(for: preset, baseURL: url)
            else { preconditionFailure("Missing endpoint key") }
            return key
        }
        let key = slot("HTTPS://EXAMPLE.invalid:8443/Team/V1")
        precondition(key == slot("https://example.invalid:8443/Team/V1"))
        precondition(key != slot("https://example.invalid:8443/team/V1"))
        precondition(key != slot("https://example.invalid:8444/Team/V1"))
        precondition(key != slot("https://example.invalid:8443/Team/V1", .localHub))
        precondition(slot("http://10.0.0.2") != slot("https://10.0.0.2"))
        try AILedgerError.checkKeychainStatus(0)
        do {
            try AILedgerError.checkKeychainStatus(-50)
            preconditionFailure("Ignored failed Keychain status")
        } catch AILedgerError.keychainFailed(-50) {}
        let upcoming = try call("inspect_upcoming_recurring", #"{"days":30}"#)
        precondition(upcoming["remaining_this_month_count"] == .int(1))
        precondition(upcoming["upcoming_in_horizon_count"] == .int(2))
        let draft = AILedgerEngine.executeToolLocally(name: "add_ledger_entry",
            argumentsJSON: #"{"account_name":"wx","merchant":"瑞幸","amount_yuan":18.05}"#,
            todayKey: today, repository: repo)
        guard let action = draft.pendingAction else { preconditionFailure("missing AI draft") }
        precondition(action.entry.amountCents == 1805 && action.entry.brandKey == "luckin")
        precondition(!action.confirmed && repo.ledgerSnapshot().entries.count == 4)
        var discarded = action
        discarded.dismissed = true
        mustFail { try AILedgerEngine.confirmAction(discarded, into: repo) }
        try AILedgerEngine.confirmAction(action, into: repo)
        try AILedgerEngine.confirmAction(action, into: repo)
        precondition(repo.ledgerSnapshot().entries.count == 5)
        for bad in [#"{"amount_yuan":1.005}"#, #"{"amount_yuan":-1}"#, #"{"amount_yuan":"1e3"}"#,
                    #"{"amount_yuan":1,"account_name":"missing"}"#, #"{"amount_yuan":1,"type":"bogus"}"#,
                    #"{"amount_yuan":1,"type":"transfer"}"#, #"{"amount_yuan":1,"business_date":"2026-02-30"}"#,
                    #"{"amount_yuan":1,"type":"repayment","account_name":"wx","target_account_name":"wx"}"#] {
            let response = try call("add_ledger_entry", bad)
            precondition(response["error"] != nil)
        }
        for (name, args) in [("query_spending", "{"), ("query_spending", #"{"month":"2026-13"}"#),
                             ("inspect_upcoming_recurring", #"{"days":0}"#), ("search_entries", #"{"limit":"all"}"#)] {
            let response = try call(name, args)
            precondition(response["error"] != nil)
        }
        precondition(repo.ledgerSnapshot().entries.count == 5)
        for root in ["https://example.invalid/v1", "http://10.0.0.2", "http://172.16.1.1:8080",
                     "http://192.168.0.2/v1", "http://127.0.0.1", "http://localhost"] {
            let endpoint = try AILedgerEngine.resolveCompletionsURL(from: root + "/")
            let unchanged = try AILedgerEngine.resolveCompletionsURL(from: endpoint.absoluteString)
            precondition(endpoint == unchanged && endpoint.absoluteString == root + "/chat/completions")
        }
        precondition(AIProviderPreset.localHub.defaultBaseURL == "http://192.168.1.100:8787/v1")
        for bad in ["http://example.invalid","http://10.evil.invalid","http://192.168.1.1.example.invalid",
                    "http://172.32.0.1", "http://172.16.0.999", "http://192.168.0.1@evil.invalid",
                    "ftp://localhost", "https://name@example.invalid", "https://example.invalid?x=1"] {
            mustFail { try AILedgerEngine.resolveCompletionsURL(from: bad) }
            var invalid = AIConfiguration.default(for: .custom)
            invalid.baseURL = bad
            precondition(!AIConfigurationStore.save(invalid))
        }
    }
}
