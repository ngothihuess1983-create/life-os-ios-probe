import Foundation

// Compiled separately by apple-check.sh. No app container or live records are opened.
@main
enum JournalChecks {
    static func main() throws {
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
        print("Journal, day and OCR classification checks passed")
    }
}
