import Foundation

// Compiled separately by apple-check.sh. No app container or live records are opened.
@main
enum JournalChecks {
    static func main() throws {
        try ledger()
        try hardening()
        if CommandLine.arguments.contains("--ledger-events") { return }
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
        let resolved = event("e", "resolve", [
            "business_date": .string(key), "resolved_kind": .string("smoke"), "count": .int(2)
        ], entity: "c", parents: ["c", "d"])
        try resolved.validateWire()
        precondition(Journal(heads: [resolved]).value(.smoke, day: key) == 2)
        precondition(Journal(heads: [same]).records.isEmpty)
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

        // 1. Widget spend = legacy P0 facts + live v3 expenses in CNY; nil only when both are silent.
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
        history.entries.append(posted)
        history.rules[0].accountId = "wx"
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
