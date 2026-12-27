import Foundation

enum Day {
    static func calendar(_ zone: TimeZone = .current) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = zone
        result.firstWeekday = 2
        return result
    }

    static func key(_ date: Date, zone: TimeZone = .current) -> String {
        let c = calendar(zone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ key: String) -> Date? {
        guard key.utf8.count == 10 else { return nil }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar().date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: 12
        )), self.key(date) == key else { return nil }
        return date
    }

    static func offset(_ n: Int, from date: Date) -> Date {
        calendar().date(byAdding: .day, value: n, to: date) ?? date
    }

    static func nextMidnight(_ date: Date) -> Date {
        calendar().startOfDay(for: offset(1, from: date))
    }

    static func allowsYesterday(_ date: Date) -> Bool {
        calendar().component(.hour, from: date) < 4
    }

    static func money(_ cents: Int) -> String {
        String(format: "¥%.2f", Double(cents) / 100)
    }
}
